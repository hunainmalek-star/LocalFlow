// AudioCapture.swift — microphone capture via AVAudioEngine, converted on the fly to 16 kHz mono Float32.

import Accelerate
import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

enum AudioCaptureError: LocalizedError {
    case noInputDevice
    case formatUnavailable
    case engineStartFailed(String)

    var errorDescription: String? {
        switch self {
        case .noInputDevice: return "No audio input device is available."
        case .formatUnavailable: return "The input device reported an unusable audio format."
        case .engineStartFailed(let reason): return "The audio engine failed to start: \(reason)"
        }
    }
}

/// Result of one capture session.
struct CapturedAudio: Sendable {
    /// 16 kHz mono Float32 samples.
    var samples: [Float]
    /// Highest per-buffer RMS seen during the session, in dBFS (-160 when nothing was captured).
    var peakDecibels: Float

    var duration: TimeInterval { Double(samples.count) / Double(AudioCapture.targetSampleRate) }
}

/// Owns one AVAudioEngine. Control calls (`start`, `stop`, `cancel`, `invalidate`) are serialized on a
/// private queue in call order; completions run on that queue. The tap callback converts each hardware
/// buffer incrementally with a single AVAudioConverter into a reused output buffer and appends the
/// result to a pre-reserved sample array under a lock.
final class AudioCapture: @unchecked Sendable {
    static let targetSampleRate = 16_000
    /// Initial reservation: 60 s of audio, so ordinary dictations never reallocate in the tap.
    private static let initialReservation = targetSampleRate * 60

    /// Called (on the control queue) when the engine was stopped by the system mid-capture,
    /// e.g. the input device disappeared. The captured audio is still available via `stop`.
    var onInterruption: (@Sendable () -> Void)?

    private let controlQueue = DispatchQueue(label: "com.local.localflow.audio-control", qos: .userInitiated)

    // Control-queue state.
    private var engine: AVAudioEngine?
    private var engineDeviceKey: String?
    private var needsRebuild = false
    private var configObserver: NSObjectProtocol?
    private var isCapturing = false

    // Tap-thread state (only touched by the tap while running, by the control queue otherwise).
    private var converter: AVAudioConverter?
    private var outputBuffer: AVAudioPCMBuffer?
    private var pendingInput: AVAudioPCMBuffer?
    private var draining = false
    private var inputBlock: AVAudioConverterInputBlock?
    private let outputFormat: AVAudioFormat?

    // Shared state guarded by `lock`.
    private let lock = NSLock()
    private var samples: [Float] = []
    private var latestRMS: Float = 0
    private var peakRMS: Float = 0

    init() {
        outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Double(Self.targetSampleRate), channels: 1, interleaved: false)
        inputBlock = { [unowned self] _, status in
            if let buffer = self.pendingInput {
                self.pendingInput = nil
                status.pointee = .haveData
                return buffer
            }
            status.pointee = self.draining ? .endOfStream : .noDataNow
            return nil
        }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    }

    /// Latest raw buffer RMS (linear, 0...1). Cheap; polled by the UI meter at ~30 Hz.
    var currentRMS: Float {
        lock.lock()
        defer { lock.unlock() }
        return latestRMS
    }

    // MARK: Control

    /// Start capturing from `deviceUID` (nil or missing → system default input).
    func start(deviceUID: String?, completion: @escaping @Sendable (Error?) -> Void) {
        controlQueue.async {
            do {
                try self.startOnQueue(deviceUID: deviceUID)
                completion(nil)
            } catch {
                Log.audio.error("Capture start failed: \(error.localizedDescription, privacy: .public)")
                self.teardownTapAndStop()
                completion(error)
            }
        }
    }

    /// Stop capturing and hand back everything recorded in this session.
    func stop(completion: @escaping @Sendable (CapturedAudio) -> Void) {
        controlQueue.async {
            completion(self.stopOnQueue())
        }
    }

    /// Stop capturing and discard the audio.
    func cancel() {
        controlQueue.async {
            _ = self.stopOnQueue()
        }
    }

    /// Force a fresh AVAudioEngine on the next start (device list or default input changed).
    func invalidate() {
        controlQueue.async {
            self.needsRebuild = true
            if !self.isCapturing { self.releaseEngine() }
        }
    }

    /// Async conveniences for non-UI callers (diagnostics).
    func start(deviceUID: String?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            start(deviceUID: deviceUID) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func stop() async -> CapturedAudio {
        await withCheckedContinuation { continuation in
            stop { continuation.resume(returning: $0) }
        }
    }

    // MARK: Queue implementation

    private func startOnQueue(deviceUID: String?) throws {
        if isCapturing { _ = stopOnQueue() }

        var deviceID: AudioDeviceID? = nil
        if let deviceUID {
            deviceID = AudioDevices.inputDeviceID(forUID: deviceUID)
            if deviceID == nil {
                Log.audio.info("Preferred input device is gone; using the system default")
            }
        }
        if deviceID == nil, AudioDevices.defaultInputDeviceID() == nil {
            throw AudioCaptureError.noInputDevice
        }
        let deviceKey = deviceID.map { "id:\($0)" } ?? "default"

        if needsRebuild || engine == nil || engineDeviceKey != deviceKey {
            releaseEngine()
            try buildEngine(deviceID: deviceID)
            engineDeviceKey = deviceKey
            needsRebuild = false
        }
        guard let engine else { throw AudioCaptureError.noInputDevice }

        let input = engine.inputNode
        let hardwareFormat = input.outputFormat(forBus: 0)
        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0, let outputFormat else {
            throw AudioCaptureError.formatUnavailable
        }
        guard let converter = AVAudioConverter(from: hardwareFormat, to: outputFormat) else {
            throw AudioCaptureError.formatUnavailable
        }
        converter.downmix = true
        self.converter = converter
        pendingInput = nil
        draining = false

        let ratio = outputFormat.sampleRate / hardwareFormat.sampleRate
        let expectedCapacity = AVAudioFrameCount((Double(4096) * ratio).rounded(.up)) + 256
        if outputBuffer == nil || (outputBuffer?.frameCapacity ?? 0) < expectedCapacity {
            outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: expectedCapacity)
        }

        lock.lock()
        samples = []
        samples.reserveCapacity(Self.initialReservation)
        latestRMS = 0
        peakRMS = 0
        lock.unlock()

        input.installTap(onBus: 0, bufferSize: 1024, format: hardwareFormat) { [weak self] buffer, _ in
            self?.process(buffer, ratio: ratio)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            needsRebuild = true
            throw AudioCaptureError.engineStartFailed(error.localizedDescription)
        }
        isCapturing = true
    }

    private func stopOnQueue() -> CapturedAudio {
        teardownTapAndStop()
        let wasCapturing = isCapturing
        isCapturing = false
        if wasCapturing { drainConverter() }
        converter = nil
        pendingInput = nil

        lock.lock()
        let captured = samples
        samples = []
        let peak = peakRMS
        latestRMS = 0
        peakRMS = 0
        lock.unlock()

        return CapturedAudio(samples: captured, peakDecibels: Self.decibels(peak))
    }

    private func teardownTapAndStop() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func buildEngine(deviceID: AudioDeviceID?) throws {
        let engine = AVAudioEngine()
        if let deviceID {
            guard let unit = engine.inputNode.audioUnit else { throw AudioCaptureError.noInputDevice }
            var id = deviceID
            let status = AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                &id, UInt32(MemoryLayout<AudioDeviceID>.size))
            if status != noErr {
                Log.audio.error("Selecting input device failed (\(status)); using the system default")
            }
        }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self, weak engine] _ in
            guard let self else { return }
            self.controlQueue.async {
                guard let engine, engine === self.engine else { return }
                self.handleConfigurationChange(engine)
            }
        }
        self.engine = engine
    }

    private func releaseEngine() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        teardownTapAndStop()
        engine = nil
        engineDeviceKey = nil
    }

    private func handleConfigurationChange(_ engine: AVAudioEngine) {
        needsRebuild = true
        guard isCapturing else {
            releaseEngine()
            return
        }
        // Some devices post spurious changes while the engine keeps running; only a stopped engine
        // means the capture was really interrupted.
        if !engine.isRunning {
            Log.audio.info("Audio configuration changed mid-recording; stopping capture")
            onInterruption?()
        }
    }

    // MARK: Tap (audio thread)

    private func process(_ buffer: AVAudioPCMBuffer, ratio: Double) {
        guard let converter, let inputBlock, let outputFormat else { return }
        let needed = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 256
        if (outputBuffer?.frameCapacity ?? 0) < needed {
            outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: needed)
        }
        guard let out = outputBuffer else { return }
        out.frameLength = 0
        pendingInput = buffer
        var error: NSError?
        let status = converter.convert(to: out, error: &error, withInputFrom: inputBlock)
        pendingInput = nil
        if status == .error {
            if let error { Log.audio.error("Conversion failed: \(error.localizedDescription, privacy: .public)") }
            return
        }
        append(out)
    }

    private func drainConverter() {
        guard let converter, let inputBlock, let out = outputBuffer else { return }
        pendingInput = nil
        draining = true
        out.frameLength = 0
        var error: NSError?
        let status = converter.convert(to: out, error: &error, withInputFrom: inputBlock)
        draining = false
        if status != .error { append(out) }
    }

    private func append(_ out: AVAudioPCMBuffer) {
        let count = Int(out.frameLength)
        guard count > 0, let channel = out.floatChannelData?[0] else { return }
        var rms: Float = 0
        vDSP_rmsqv(channel, 1, &rms, vDSP_Length(count))
        lock.lock()
        samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count))
        latestRMS = rms
        if rms > peakRMS { peakRMS = rms }
        lock.unlock()
    }

    static func decibels(_ rms: Float) -> Float {
        rms > 0 ? max(-160, 20 * log10f(rms)) : -160
    }

    /// Meter scale: -55 dBFS → 0, -10 dBFS → 1, linear in dB.
    static func normalizedLevel(decibels: Float) -> Float {
        min(1, max(0, (decibels + 55) / 45))
    }

    static func normalizedLevel(rms: Float) -> Float {
        normalizedLevel(decibels: decibels(rms))
    }
}
