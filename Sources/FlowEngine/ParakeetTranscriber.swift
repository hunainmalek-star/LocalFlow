// ParakeetTranscriber.swift — thin wrapper around FluidAudio's Parakeet TDT pipeline (CoreML / ANE).

import FluidAudio
import Foundation
import os

/// Progress of a model download + load, mapped from FluidAudio's `DownloadProgress`.
enum ModelLoadProgress: Sendable {
    /// Download fraction in 0...1.
    case downloading(Double)
    /// Compiling / loading the CoreML bundles.
    case loading
}

struct TranscriptionOutput: Sendable {
    var text: String
    /// Seconds of wall-clock inference.
    var processingTime: TimeInterval
}

extension ParakeetModel {
    var asrVersion: AsrModelVersion {
        switch self {
        case .v2English: return .v2
        case .v3Multilingual: return .v3
        }
    }

    /// FluidAudio cache folder for this checkpoint (~/Library/Application Support/FluidAudio/Models/<repo>).
    var cacheDirectory: URL { AsrModels.defaultCacheDirectory(for: asrVersion) }

    /// True when the CoreML bundles are already on disk (no download needed).
    var isCached: Bool { AsrModels.modelsExist(at: cacheDirectory, version: asrVersion) }
}

/// A loaded Parakeet model. All work runs off the main actor (`AsrManager` is an actor; the async
/// methods here are nonisolated and therefore execute on the global concurrent executor).
final class ParakeetTranscriber: Sendable {
    static let sampleRate = 16_000

    let model: ParakeetModel
    private let manager: AsrManager

    private init(model: ParakeetModel, manager: AsrManager) {
        self.model = model
        self.manager = manager
    }

    /// Download (first run) and load `model`, optionally warming the ANE with one second of silence.
    static func load(
        model: ParakeetModel,
        warmUp: Bool,
        progress: (@Sendable (ModelLoadProgress) -> Void)?
    ) async throws -> ParakeetTranscriber {
        var handler: ProgressHandler? = nil
        if let report = progress {
            handler = { @Sendable (update: DownloadProgress) in
                switch update.phase {
                case .listing, .downloading:
                    // Repo loads weight the download phase as the first half of the operation.
                    report(.downloading(min(1, max(0, update.fractionCompleted / 0.5))))
                case .compiling:
                    report(.loading)
                }
            }
        }
        let models = try await AsrModels.downloadAndLoad(version: model.asrVersion, progressHandler: handler)
        progress?(.loading)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        let transcriber = ParakeetTranscriber(model: model, manager: manager)
        if warmUp {
            await transcriber.warmUp()
        }
        return transcriber
    }

    /// Transcribe 16 kHz mono Float32 samples with a fresh decoder state.
    func transcribe(_ samples: [Float]) async throws -> TranscriptionOutput {
        let minimum = ASRConstants.minimumRequiredSamples(forSampleRate: Self.sampleRate)
        var audio = samples
        if audio.count < minimum {
            audio.append(contentsOf: repeatElement(0, count: minimum - audio.count))
        }
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let start = DispatchTime.now().uptimeNanoseconds
        let result = try await manager.transcribe(audio, decoderState: &state)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
        return TranscriptionOutput(text: result.text, processingTime: elapsed)
    }

    /// Run one inference on silence so the first real dictation does not pay ANE warm-up cost.
    func warmUp() async {
        do {
            _ = try await transcribe([Float](repeating: 0, count: Self.sampleRate))
        } catch {
            Log.model.error("Warm-up failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Release the CoreML models.
    func unload() async {
        await manager.cleanup()
    }
}

enum Log {
    static let subsystem = "com.local.localflow"
    static let engine = Logger(subsystem: subsystem, category: "engine")
    static let model = Logger(subsystem: subsystem, category: "model")
    static let audio = Logger(subsystem: subsystem, category: "audio")
    static let hotkey = Logger(subsystem: subsystem, category: "hotkey")
    static let output = Logger(subsystem: subsystem, category: "output")
    static let storage = Logger(subsystem: subsystem, category: "storage")
}
