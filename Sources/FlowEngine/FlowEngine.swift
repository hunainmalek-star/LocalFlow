// FlowEngine.swift — the engine's public facade consumed by the UI.
// OWNER: backend engineer. The PUBLIC API below is the frontend/backend contract and is frozen:
// names, signatures, isolation and semantics must stay exactly as declared. Implementation bodies,
// private members and additional internal types/files are the backend's to write.

import AppKit
import ApplicationServices
import AVFoundation
import Combine
import FluidAudio
import Foundation

/// Live microphone level for the flow bar waveform. Separate ObservableObject so ~30 Hz updates
/// re-render only the flow bar, never the hub window.
@MainActor
public final class AudioLevelMeter: ObservableObject {
    /// Smoothed, perceptually scaled level in 0...1 (0 when not recording).
    @Published public private(set) var level: Float = 0
    /// Most recent levels, oldest first, always exactly `AudioLevelMeter.historyCount` values in 0...1.
    @Published public private(set) var recentLevels: [Float] = Array(repeating: 0, count: AudioLevelMeter.historyCount)

    public static let historyCount = 24

    public init() {}

    private var smoothed: Float = 0

    /// Feed the latest raw buffer RMS (linear). Maps dBFS to 0...1 and applies attack/decay smoothing.
    func push(rms: Float) {
        let target = AudioCapture.normalizedLevel(rms: rms)
        let coefficient: Float = target > smoothed ? 0.55 : 0.18
        smoothed += (target - smoothed) * coefficient
        if smoothed < 0.002 { smoothed = 0 }
        level = smoothed
        var levels = recentLevels
        levels.removeFirst()
        levels.append(smoothed)
        recentLevels = levels
    }

    /// Back to silence (not recording).
    func reset() {
        smoothed = 0
        if level != 0 { level = 0 }
        if recentLevels.contains(where: { $0 != 0 }) {
            recentLevels = Array(repeating: 0, count: Self.historyCount)
        }
    }
}

@MainActor
public final class FlowEngine: ObservableObject {
    public static let shared = FlowEngine()

    // MARK: Published state (read-only for the UI)

    @Published public private(set) var phase: DictationPhase = .idle
    @Published public private(set) var modelState: ModelState = .notLoaded
    /// Newest first. Persisted to ~/Library/Application Support/LocalFlow/history.json.
    @Published public private(set) var history: [TranscriptEntry] = []
    @Published public private(set) var stats: UsageStats = .zero
    @Published public private(set) var microphonePermission: PermissionStatus = .notDetermined
    @Published public private(set) var accessibilityPermission: PermissionStatus = .notDetermined
    @Published public private(set) var inputDevices: [AudioInputDevice] = []
    /// One-line, user-facing notice for the flow bar / hub after a dictation, e.g.
    /// "Copied to clipboard — grant Accessibility to auto-paste". Cleared on the next recording.
    @Published public private(set) var notice: String? = nil

    /// Persisted settings. The UI mutates this directly (bindings); the engine persists and applies
    /// changes (model switch → reload, hotkey change → re-register, device change → used next recording).
    @Published public var settings: FlowSettings = FlowSettings()

    /// Waveform data, updated ~30 Hz only while recording.
    public let levelMeter = AudioLevelMeter()

    // MARK: Private state

    private struct RecordingContext: Sendable {
        let session: Int
        var mode: RecordingMode
        let target: InsertionTarget
        let startedAt: Date
        let appName: String?
    }

    private enum HotkeyGesture {
        case idle
        /// Hotkey is down and started the current push-to-talk recording.
        case holding(pressedAt: TimeInterval)
        /// A short tap happened; waiting briefly for a second press to latch hands-free.
        case awaitingSecondTap
        /// The press was consumed (stop / latch); swallow its release.
        case ignoringRelease
    }

    private static let minimumRecordingDuration: TimeInterval = 0.3
    private static let tapThreshold: TimeInterval = 0.3
    private static let doubleTapWindow: Duration = .milliseconds(350)
    private static let maximumRecordingDuration: Duration = .seconds(20 * 60)
    private static let errorDisplayDuration: Duration = .milliseconds(2500)
    private static let accessibilityPollInterval: Duration = .seconds(2)
    /// RMS peak below this (dBFS) means the microphone delivered silence; skip inference.
    private static let silenceThresholdDecibels: Float = -70

    static let accessibilityNotice = "Copied to clipboard — enable Accessibility to auto-paste"
    static let copiedNotice = "Copied to clipboard"
    static let noSpeechNotice = "No speech detected"

    private let persistence = PersistenceStore()
    private let capture = AudioCapture()
    private var hotkeyMonitor: HotkeyMonitor?
    private var deviceWatcher: AudioDeviceWatcher?
    private var settingsCancellable: AnyCancellable?
    private var appliedSettings = FlowSettings()
    private var started = false

    private var transcriber: ParakeetTranscriber?
    private var modelLoadTask: Task<ParakeetTranscriber?, Never>?
    private var modelGeneration = 0

    private var recording: RecordingContext?
    private var sessionCounter = 0
    private var levelTimer: Timer?
    private var maxDurationTask: Task<Void, Never>?
    private var errorResetTask: Task<Void, Never>?
    private var accessibilityPollTask: Task<Void, Never>?

    private var gesture: HotkeyGesture = .idle
    private var secondTapTask: Task<Void, Never>?

    private var postProcessor = TextPostProcessor(dictionary: [])
    private lazy var startSound: NSSound? = FlowEngine.makeSound("Tink")
    private lazy var stopSound: NSSound? = FlowEngine.makeSound("Pop")

    // MARK: Lifecycle

    /// Call once from applicationDidFinishLaunching. Loads settings + history, refreshes permissions and
    /// devices, installs the global hotkey monitor, and starts loading the Parakeet model in the background
    /// (downloading it on first run). Must return immediately (no blocking work on the main thread).
    public func start() {
        guard !started else { return }
        started = true

        if let saved = persistence.loadSettings() {
            settings = saved
        }
        appliedSettings = settings
        postProcessor = TextPostProcessor(dictionary: settings.dictionary)
        history = persistence.loadHistory()
        stats = UsageStats.compute(from: history)

        settingsCancellable = $settings
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] newValue in
                // @Published emits synchronously on the mutating (main) thread.
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.applySettings(newValue)
                }
            }

        refreshPermissions()
        refreshDevices()
        deviceWatcher = AudioDeviceWatcher { [weak self] in
            // CoreAudio delivers on the main queue (registered with DispatchQueue.main).
            MainActor.assumeIsolated {
                guard let self else { return }
                self.devicesChanged()
            }
        }
        capture.onInterruption = {
            Task { @MainActor in
                FlowEngine.shared.handleCaptureInterruption()
            }
        }

        let monitor = HotkeyMonitor(hotkey: settings.hotkey)
        monitor.onPress = { [weak self] in self?.hotkeyPressed() }
        monitor.onRelease = { [weak self] in self?.hotkeyReleased() }
        monitor.onEscape = { [weak self] in self?.escapePressed() }
        monitor.onOtherKey = { [weak self] in self?.otherKeyPressed() }
        monitor.install()
        hotkeyMonitor = monitor

        startAccessibilityPollingIfNeeded()
        loadModel(settings.model)

        // Show the system microphone prompt at launch rather than on the first hotkey press.
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in
                    FlowEngine.shared.setMicrophonePermission(granted ? .granted : .denied)
                }
            }
        }
    }

    /// Stop recording, remove monitors, flush history to disk. Call from applicationWillTerminate.
    public func shutdown() {
        if recording != nil {
            capture.cancel()
            endRecordingSession()
            phase = .idle
        }
        hotkeyMonitor?.removeMonitors()
        deviceWatcher?.invalidate()
        deviceWatcher = nil
        accessibilityPollTask?.cancel()
        accessibilityPollTask = nil
        errorResetTask?.cancel()
        persistence.saveSettings(settings)
        persistence.flush()
    }

    // MARK: Dictation

    /// Start capturing the microphone. No-op unless `phase == .idle` (or `.error`).
    /// If the model is still loading, recording proceeds and transcription waits for the model.
    public func startRecording(mode: RecordingMode, target: InsertionTarget) {
        switch phase {
        case .idle, .error: break
        case .recording, .transcribing: return
        }

        let micStatus = Self.currentMicrophoneStatus()
        setMicrophonePermission(micStatus)
        switch micStatus {
        case .granted:
            break
        case .denied:
            showError("Microphone access denied")
            return
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in
                    let engine = FlowEngine.shared
                    engine.setMicrophonePermission(granted ? .granted : .denied)
                    guard granted else {
                        engine.showError("Microphone access denied")
                        return
                    }
                    // Push-to-talk only makes sense if the hotkey is still held after the prompt.
                    if mode == .handsFree || engine.hotkeyMonitor?.isPressed == true {
                        engine.startRecording(mode: mode, target: target)
                        if mode == .pushToTalk, case .recording = engine.phase {
                            engine.gesture = .holding(pressedAt: ProcessInfo.processInfo.systemUptime)
                        }
                    }
                }
            }
            return
        }

        errorResetTask?.cancel()
        errorResetTask = nil
        notice = nil

        sessionCounter += 1
        let session = sessionCounter
        let startedAt = Date()
        let appName = target == .frontmostApp ? NSWorkspace.shared.frontmostApplication?.localizedName : nil
        recording = RecordingContext(session: session, mode: mode, target: target, startedAt: startedAt, appName: appName)
        phase = .recording(mode: mode, startedAt: startedAt)
        play(startSound)

        capture.start(deviceUID: settings.inputDeviceUID) { error in
            guard let error else { return }
            Task { @MainActor in
                FlowEngine.shared.captureFailedToStart(session: session, error: error)
            }
        }
        startLevelTimer()
        maxDurationTask = Task { [weak self] in
            try? await Task.sleep(for: Self.maximumRecordingDuration)
            guard !Task.isCancelled, let self, self.recording?.session == session else { return }
            Log.engine.info("Recording reached the 20 minute limit; stopping")
            self.stopRecording()
        }
    }

    /// Stop capturing and transcribe. Recordings shorter than ~0.3 s or silent are discarded (back to idle).
    /// The finished transcript is inserted at the start-time target, prepended to `history`, and `phase`
    /// returns to `.idle`.
    public func stopRecording() {
        guard case .recording = phase, let context = recording else { return }
        endRecordingSession()

        let duration = Date().timeIntervalSince(context.startedAt)
        guard duration >= Self.minimumRecordingDuration else {
            capture.cancel()
            phase = .idle
            return
        }

        play(stopSound)
        phase = .transcribing
        capture.stop { audio in
            Task { @MainActor in
                await FlowEngine.shared.finishRecording(audio, context: context)
            }
        }
    }

    /// Stop capturing and discard the audio (flow bar ✕ button, Escape key).
    public func cancelRecording() {
        guard case .recording = phase else { return }
        capture.cancel()
        endRecordingSession()
        phase = .idle
    }

    /// Convenience for buttons/menus: idle → start hands-free; recording → stop.
    public func toggleRecording(target: InsertionTarget) {
        switch phase {
        case .idle, .error: startRecording(mode: .handsFree, target: target)
        case .recording: stopRecording()
        case .transcribing: break
        }
    }

    // MARK: Model

    /// Retry or reload the model for `settings.model` (e.g. after `.failed`).
    public func reloadModel() {
        loadModel(settings.model)
    }

    /// Folder that holds the downloaded CoreML bundles (for "Show in Finder").
    public var modelDirectory: URL { settings.model.cacheDirectory }

    // MARK: History

    public func updateEntry(id: TranscriptEntry.ID, text: String) {
        guard let index = history.firstIndex(where: { $0.id == id }), history[index].text != text else { return }
        history[index].text = text
        historyDidChange()
    }

    public func deleteEntry(id: TranscriptEntry.ID) {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return }
        history.remove(at: index)
        historyDidChange()
    }

    public func clearHistory() {
        guard !history.isEmpty else { return }
        history.removeAll()
        historyDidChange()
    }

    // MARK: Text output

    /// Put `text` on the general pasteboard.
    public func copyToClipboard(_ text: String) {
        TextInserter.copy(text)
    }

    /// Paste `text` into the frontmost app (same mechanism as dictation; e.g. "Paste last transcript").
    public func pasteIntoFrontmostApp(_ text: String) {
        let outcome = TextInserter.insert(text, autoPaste: true, restoreClipboard: settings.restoreClipboard)
        applyInsertionOutcome(outcome)
    }

    // MARK: Permissions & devices

    /// Shows the system microphone prompt if undetermined; otherwise opens System Settings ▸ Privacy ▸ Microphone.
    public func requestMicrophonePermission() {
        let status = Self.currentMicrophoneStatus()
        setMicrophonePermission(status)
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in
                    FlowEngine.shared.setMicrophonePermission(granted ? .granted : .denied)
                }
            }
        } else {
            openSystemSettings(anchor: "Privacy_Microphone")
        }
    }

    /// Shows the Accessibility trust prompt / opens System Settings ▸ Privacy ▸ Accessibility.
    public func requestAccessibilityPermission() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        setAccessibilityTrusted(trusted)
        if !trusted {
            openSystemSettings(anchor: "Privacy_Accessibility")
            startAccessibilityPollingIfNeeded()
        }
    }

    /// Re-check both permissions and the input device list (call when the hub becomes key).
    public func refreshSystemState() {
        refreshPermissions()
        refreshDevices()
        startAccessibilityPollingIfNeeded()
    }

    // MARK: - Settings

    private func applySettings(_ new: FlowSettings) {
        let old = appliedSettings
        appliedSettings = new
        persistence.saveSettings(new)
        if new.hotkey != old.hotkey {
            secondTapTask?.cancel()
            secondTapTask = nil
            gesture = .idle
            hotkeyMonitor?.setHotkey(new.hotkey)
        }
        if new.model != old.model {
            loadModel(new.model)
        }
        if new.inputDeviceUID != old.inputDeviceUID {
            capture.invalidate()
        }
    }

    // MARK: - Recording internals

    private func endRecordingSession() {
        recording = nil
        levelTimer?.invalidate()
        levelTimer = nil
        maxDurationTask?.cancel()
        maxDurationTask = nil
        secondTapTask?.cancel()
        secondTapTask = nil
        gesture = .idle
        levelMeter.reset()
    }

    private func startLevelTimer() {
        levelTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { _ in
            MainActor.assumeIsolated {
                let engine = FlowEngine.shared
                engine.levelMeter.push(rms: engine.capture.currentRMS)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        levelTimer = timer
    }

    private func captureFailedToStart(session: Int, error: Error) {
        guard recording?.session == session, case .recording = phase else { return }
        endRecordingSession()
        showError("Microphone unavailable")
    }

    private func handleCaptureInterruption() {
        guard case .recording = phase else { return }
        stopRecording()
    }

    private func finishRecording(_ audio: CapturedAudio, context: RecordingContext) async {
        let minimumSamples = Int(Self.minimumRecordingDuration * Double(AudioCapture.targetSampleRate))
        guard audio.samples.count >= minimumSamples else {
            phase = .idle
            return
        }
        guard audio.peakDecibels > Self.silenceThresholdDecibels else {
            notice = Self.noSpeechNotice
            phase = .idle
            return
        }
        guard let transcriber = await readyTranscriber() else {
            showError("Model unavailable")
            return
        }

        let output: TranscriptionOutput
        do {
            output = try await transcriber.transcribe(audio.samples)
        } catch {
            Log.engine.error("Transcription failed: \(error.localizedDescription, privacy: .public)")
            showError("Transcription failed")
            return
        }

        if postProcessor.dictionary != settings.dictionary {
            postProcessor = TextPostProcessor(dictionary: settings.dictionary)
        }
        let text = postProcessor.process(output.text)
        guard !text.isEmpty else {
            notice = Self.noSpeechNotice
            phase = .idle
            return
        }

        if context.target == .frontmostApp {
            let outcome = TextInserter.insert(
                text, autoPaste: settings.autoPaste, restoreClipboard: settings.restoreClipboard)
            applyInsertionOutcome(outcome)
        }

        let entry = TranscriptEntry(
            text: text, rawText: output.text, audioDuration: audio.duration,
            processingTime: output.processingTime, appName: context.appName, model: transcriber.model)
        history.insert(entry, at: 0)
        historyDidChange()
        phase = .idle
    }

    private func applyInsertionOutcome(_ outcome: TextInserter.Outcome) {
        switch outcome {
        case .pasted: break
        case .copied: notice = Self.copiedNotice
        case .copiedNeedsAccessibility:
            notice = Self.accessibilityNotice
            setAccessibilityTrusted(AXIsProcessTrusted())
            startAccessibilityPollingIfNeeded()
        }
    }

    private func showError(_ message: String) {
        errorResetTask?.cancel()
        phase = .error(message: message)
        errorResetTask = Task { [weak self] in
            try? await Task.sleep(for: Self.errorDisplayDuration)
            guard !Task.isCancelled, let self, self.phase == .error(message: message) else { return }
            self.phase = .idle
        }
    }

    private func historyDidChange() {
        stats = UsageStats.compute(from: history)
        persistence.saveHistory(history)
    }

    // MARK: - Hotkey state machine

    private func hotkeyPressed() {
        switch gesture {
        case .awaitingSecondTap:
            // Second press of a double-tap: latch the running recording into hands-free mode.
            secondTapTask?.cancel()
            secondTapTask = nil
            if case .recording(_, let startedAt) = phase, recording != nil {
                recording?.mode = .handsFree
                phase = .recording(mode: .handsFree, startedAt: startedAt)
                gesture = .ignoringRelease
            } else {
                gesture = .idle
            }
            return
        case .holding, .ignoringRelease:
            return
        case .idle:
            break
        }

        switch phase {
        case .recording:
            // Hands-free (or externally started) recording: a press stops it.
            stopRecording()
            gesture = .ignoringRelease
        case .idle, .error:
            startRecording(mode: .pushToTalk, target: .frontmostApp)
            if case .recording = phase {
                gesture = .holding(pressedAt: ProcessInfo.processInfo.systemUptime)
            }
        case .transcribing:
            break
        }
    }

    private func hotkeyReleased() {
        switch gesture {
        case .holding(let pressedAt):
            guard case .recording = phase else {
                gesture = .idle
                return
            }
            let held = ProcessInfo.processInfo.systemUptime - pressedAt
            if held >= Self.tapThreshold {
                gesture = .idle
                stopRecording()
            } else if settings.doubleTapHandsFree {
                gesture = .awaitingSecondTap
                secondTapTask = Task { [weak self] in
                    try? await Task.sleep(for: Self.doubleTapWindow)
                    guard !Task.isCancelled, let self, case .awaitingSecondTap = self.gesture else { return }
                    self.gesture = .idle
                    self.cancelRecording()
                }
            } else {
                gesture = .idle
                cancelRecording()
            }
        case .ignoringRelease:
            gesture = .idle
        case .idle, .awaitingSecondTap:
            break
        }
    }

    private func escapePressed() {
        guard case .recording = phase else { return }
        cancelRecording()
    }

    /// Another key pressed while the hotkey is held for push-to-talk: the hotkey is being used as a
    /// modifier (fn+arrow, fn+Delete, …) — drop the recording silently and swallow the release.
    private func otherKeyPressed() {
        guard case .holding = gesture, case .recording(mode: .pushToTalk, _) = phase else { return }
        cancelRecording()
        gesture = .ignoringRelease
    }

    // MARK: - Model internals

    private func loadModel(_ model: ParakeetModel) {
        modelGeneration += 1
        let generation = modelGeneration
        modelLoadTask?.cancel()
        let previous = transcriber
        transcriber = nil
        modelState = .loading

        modelLoadTask = Task { [weak self] in
            if let previous { await previous.unload() }
            let cached = await Self.modelIsCached(model)
            guard let self, self.modelGeneration == generation else { return nil }
            if !cached { self.modelState = .downloading(progress: 0) }

            let loadStart = Date()
            do {
                let loaded = try await ParakeetTranscriber.load(model: model, warmUp: true) { progress in
                    Task { @MainActor in
                        FlowEngine.shared.applyLoadProgress(progress, generation: generation)
                    }
                }
                guard self.modelGeneration == generation, !Task.isCancelled else {
                    await loaded.unload()
                    return nil
                }
                self.transcriber = loaded
                self.modelState = .ready
                let seconds = Date().timeIntervalSince(loadStart)
                Log.model.info("\(model.rawValue, privacy: .public) ready in \(seconds, format: .fixed(precision: 2))s")
                return loaded
            } catch {
                guard self.modelGeneration == generation else { return nil }
                Log.model.error("Model load failed: \(error.localizedDescription, privacy: .public)")
                self.modelState = .failed(message: error.localizedDescription)
                return nil
            }
        }
    }

    private func applyLoadProgress(_ progress: ModelLoadProgress, generation: Int) {
        guard generation == modelGeneration else { return }
        switch (progress, modelState) {
        case (.downloading(let fraction), .downloading(let current)):
            if fraction >= 1 || fraction - current >= 0.005 {
                modelState = .downloading(progress: fraction)
            }
        case (.loading, .downloading):
            modelState = .loading
        default:
            break
        }
    }

    /// The loaded model, waiting for an in-flight load (including model switches) if necessary.
    private func readyTranscriber() async -> ParakeetTranscriber? {
        while true {
            if let transcriber { return transcriber }
            guard let task = modelLoadTask else { return nil }
            let generation = modelGeneration
            _ = await task.value
            if modelGeneration == generation { return transcriber }
        }
    }

    private nonisolated static func modelIsCached(_ model: ParakeetModel) async -> Bool {
        model.isCached
    }

    // MARK: - Permissions & devices internals

    private static func currentMicrophoneStatus() -> PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    private func setMicrophonePermission(_ status: PermissionStatus) {
        if microphonePermission != status { microphonePermission = status }
    }

    private func setAccessibilityTrusted(_ trusted: Bool) {
        let status: PermissionStatus = trusted ? .granted : .denied
        guard accessibilityPermission != status else { return }
        let wasGranted = accessibilityPermission == .granted
        accessibilityPermission = status
        if trusted, !wasGranted {
            // Global key monitors registered before trust was granted may never fire; re-register.
            hotkeyMonitor?.install()
        }
    }

    private func refreshPermissions() {
        setMicrophonePermission(Self.currentMicrophoneStatus())
        setAccessibilityTrusted(AXIsProcessTrusted())
    }

    private func startAccessibilityPollingIfNeeded() {
        guard accessibilityPermission != .granted, accessibilityPollTask == nil else { return }
        accessibilityPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.accessibilityPollInterval)
                guard let self, !Task.isCancelled else { return }
                self.setAccessibilityTrusted(AXIsProcessTrusted())
                if self.accessibilityPermission == .granted {
                    self.accessibilityPollTask = nil
                    return
                }
            }
        }
    }

    private func refreshDevices() {
        let devices = AudioDevices.inputDevices()
        if devices != inputDevices { inputDevices = devices }
    }

    private func devicesChanged() {
        refreshDevices()
        capture.invalidate()
    }

    private func openSystemSettings(anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Sounds

    private static func makeSound(_ name: String) -> NSSound? {
        guard let sound = NSSound(named: NSSound.Name(name))?.copy() as? NSSound else { return nil }
        sound.volume = 0.3
        return sound
    }

    private func play(_ sound: NSSound?) {
        guard settings.playSounds, let sound else { return }
        if sound.isPlaying { sound.stop() }
        sound.play()
    }
}

/// Headless entry points used by the app's command-line flags for verification. Real pipeline, no UI.
public enum FlowDiagnostics {
    /// Load `model`, transcribe an audio file (any format AVAudioFile reads) and return the text.
    /// Prints timing (model load, inference, audio duration) to stdout.
    public static func transcribeFile(_ url: URL, model: ParakeetModel) async throws -> String {
        let (transcriber, loadSeconds) = try await loadForDiagnostics(model)
        let samples = try AudioConverter().resampleAudioFile(url)
        let output = try await transcriber.transcribe(samples)
        let audioSeconds = Double(samples.count) / Double(ParakeetTranscriber.sampleRate)
        print(String(
            format: "model load: %.2fs, audio: %.2fs, inference: %.3fs",
            loadSeconds, audioSeconds, output.processingTime))
        await transcriber.unload()
        return output.text
    }

    /// Record `seconds` of microphone audio through the same capture path the app uses, transcribe it,
    /// print timing + peak level, and return the text.
    public static func recordAndTranscribe(seconds: Double, model: ParakeetModel) async throws -> String {
        let (transcriber, loadSeconds) = try await loadForDiagnostics(model)
        let capture = AudioCapture()
        print(String(format: "recording %.1fs from the default input…", seconds))
        let recordStart = Date()
        try await capture.start(deviceUID: nil)
        try await Task.sleep(for: .seconds(max(0, seconds)))
        let audio = await capture.stop()
        let wall = Date().timeIntervalSince(recordStart)
        print(String(
            format: "captured: %.2fs of 16 kHz audio (wall %.2fs), peak level: %.1f dBFS (meter %.2f)",
            audio.duration, wall, audio.peakDecibels,
            AudioCapture.normalizedLevel(decibels: audio.peakDecibels)))
        let output = try await transcriber.transcribe(audio.samples)
        print(String(
            format: "model load: %.2fs, audio: %.2fs, inference: %.3fs",
            loadSeconds, audio.duration, output.processingTime))
        await transcriber.unload()
        return output.text
    }

    /// Loads (and warms up) the model; returns it with the elapsed load time in seconds.
    private static func loadForDiagnostics(_ model: ParakeetModel) async throws -> (ParakeetTranscriber, TimeInterval) {
        let download = model.isCached ? "" : " (first run: downloading ~\(model.approximateSizeMB) MB)"
        print("loading \(model.displayName)\(download)…")
        let start = Date()
        let transcriber = try await ParakeetTranscriber.load(model: model, warmUp: true, progress: nil)
        return (transcriber, Date().timeIntervalSince(start))
    }
}
