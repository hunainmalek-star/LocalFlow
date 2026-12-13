// FlowEngine.swift — the engine's public facade consumed by the UI.
// OWNER: backend engineer. The PUBLIC API below is the frontend/backend contract and is frozen:
// names, signatures, isolation and semantics must stay exactly as declared. Implementation bodies,
// private members and additional internal types/files are the backend's to write.

import AppKit
import Combine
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

    // MARK: Lifecycle

    /// Call once from applicationDidFinishLaunching. Loads settings + history, refreshes permissions and
    /// devices, installs the global hotkey monitor, and starts loading the Parakeet model in the background
    /// (downloading it on first run). Must return immediately (no blocking work on the main thread).
    public func start() {}

    /// Stop recording, remove monitors, flush history to disk. Call from applicationWillTerminate.
    public func shutdown() {}

    // MARK: Dictation

    /// Start capturing the microphone. No-op unless `phase == .idle` (or `.error`).
    /// If the model is still loading, recording proceeds and transcription waits for the model.
    public func startRecording(mode: RecordingMode, target: InsertionTarget) {}

    /// Stop capturing and transcribe. Recordings shorter than ~0.3 s or silent are discarded (back to idle).
    /// The finished transcript is inserted at the start-time target, prepended to `history`, and `phase`
    /// returns to `.idle`.
    public func stopRecording() {}

    /// Stop capturing and discard the audio (flow bar ✕ button, Escape key).
    public func cancelRecording() {}

    /// Convenience for buttons/menus: idle → start hands-free; recording → stop.
    public func toggleRecording(target: InsertionTarget) {}

    // MARK: Model

    /// Retry or reload the model for `settings.model` (e.g. after `.failed`).
    public func reloadModel() {}

    /// Folder that holds the downloaded CoreML bundles (for "Show in Finder").
    public var modelDirectory: URL { URL(fileURLWithPath: NSHomeDirectory()) }

    // MARK: History

    public func updateEntry(id: TranscriptEntry.ID, text: String) {}
    public func deleteEntry(id: TranscriptEntry.ID) {}
    public func clearHistory() {}

    // MARK: Text output

    /// Put `text` on the general pasteboard.
    public func copyToClipboard(_ text: String) {}

    /// Paste `text` into the frontmost app (same mechanism as dictation; e.g. "Paste last transcript").
    public func pasteIntoFrontmostApp(_ text: String) {}

    // MARK: Permissions & devices

    /// Shows the system microphone prompt if undetermined; otherwise opens System Settings ▸ Privacy ▸ Microphone.
    public func requestMicrophonePermission() {}

    /// Shows the Accessibility trust prompt / opens System Settings ▸ Privacy ▸ Accessibility.
    public func requestAccessibilityPermission() {}

    /// Re-check both permissions and the input device list (call when the hub becomes key).
    public func refreshSystemState() {}
}

/// Headless entry points used by the app's command-line flags for verification. Real pipeline, no UI.
public enum FlowDiagnostics {
    /// Load `model`, transcribe an audio file (any format AVAudioFile reads) and return the text.
    /// Prints timing (model load, inference, audio duration) to stdout.
    public static func transcribeFile(_ url: URL, model: ParakeetModel) async throws -> String { "" }

    /// Record `seconds` of microphone audio through the same capture path the app uses, transcribe it,
    /// print timing + peak level, and return the text.
    public static func recordAndTranscribe(seconds: Double, model: ParakeetModel) async throws -> String { "" }
}
