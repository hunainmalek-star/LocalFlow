// Contract.swift — shared types between the UI (LocalFlow target) and the engine (FlowEngine target).
// OWNER: orchestrator. Frozen: neither the UI nor the engine may change these declarations.
// The engine's public facade lives in FlowEngine.swift (see the API documented there).

import Foundation

// MARK: - Dictation state

/// How a recording was started.
public enum RecordingMode: String, Sendable, Codable {
    /// Hotkey held down; releasing the hotkey stops and transcribes.
    case pushToTalk
    /// Latched recording (double-tap hotkey, menu, or the in-app button); stopped explicitly.
    case handsFree
}

/// Where the finished transcript goes besides history.
public enum InsertionTarget: String, Sendable, Codable {
    /// Paste into the frontmost app's focused text field (needs Accessibility; falls back to clipboard).
    case frontmostApp
    /// History only (recording started from inside the LocalFlow hub).
    case historyOnly
}

/// The single source of truth for what the flow bar shows.
public enum DictationPhase: Equatable, Sendable {
    case idle
    /// Microphone is live. `startedAt` lets the UI show an elapsed timer.
    case recording(mode: RecordingMode, startedAt: Date)
    /// Audio captured; Parakeet is running (or waiting for the model to finish loading).
    case transcribing
    /// Transient failure shown in the flow bar; the engine returns to `.idle` by itself after ~2.5 s.
    case error(message: String)
}

/// Lifecycle of the local Parakeet model.
public enum ModelState: Equatable, Sendable {
    case notLoaded
    /// First-run download from Hugging Face. `progress` in 0...1.
    case downloading(progress: Double)
    /// Compiling / loading CoreML bundles into the Neural Engine.
    case loading
    case ready
    case failed(message: String)
}

/// Supported local Parakeet checkpoints (FluidAudio CoreML conversions, run on the Apple Neural Engine).
public enum ParakeetModel: String, CaseIterable, Codable, Sendable, Identifiable {
    /// nvidia/parakeet-tdt-0.6b-v2 — English only, best English accuracy. Default.
    case v2English = "v2"
    /// nvidia/parakeet-tdt-0.6b-v3 — 25 European languages.
    case v3Multilingual = "v3"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .v2English: return "Parakeet TDT 0.6B v2 (English)"
        case .v3Multilingual: return "Parakeet TDT 0.6B v3 (Multilingual)"
        }
    }

    public var shortName: String {
        switch self {
        case .v2English: return "Parakeet v2"
        case .v3Multilingual: return "Parakeet v3"
        }
    }

    /// Approximate on-disk size, for the settings UI.
    public var approximateSizeMB: Int {
        switch self {
        case .v2English: return 460
        case .v3Multilingual: return 480
        }
    }
}

/// Modifier-only dictation hotkeys (detected from flagsChanged events).
public enum DictationHotkey: String, CaseIterable, Codable, Sendable, Identifiable {
    case fn
    case rightOption
    case rightCommand
    case rightControl

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fn: return "fn"
        case .rightOption: return "Right ⌥ Option"
        case .rightCommand: return "Right ⌘ Command"
        case .rightControl: return "Right ⌃ Control"
        }
    }

    /// Short label for hints such as "Hold fn to dictate".
    public var keyLabel: String {
        switch self {
        case .fn: return "fn"
        case .rightOption: return "right ⌥"
        case .rightCommand: return "right ⌘"
        case .rightControl: return "right ⌃"
        }
    }

    /// Virtual key code reported in flagsChanged events.
    public var keyCode: UInt16 {
        switch self {
        case .fn: return 63
        case .rightOption: return 61
        case .rightCommand: return 54
        case .rightControl: return 62
        }
    }
}

// MARK: - Settings

/// A word-level correction applied to every transcript ("Dictionary" page).
public struct DictionaryEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    /// What Parakeet writes (matched case-insensitively on word boundaries).
    public var spoken: String
    /// What should be inserted instead.
    public var written: String

    public init(id: UUID = UUID(), spoken: String, written: String) {
        self.id = id
        self.spoken = spoken
        self.written = written
    }
}

public struct FlowSettings: Codable, Equatable, Sendable {
    public var model: ParakeetModel = .v2English
    public var hotkey: DictationHotkey = .fn
    /// Double-tap the hotkey to latch hands-free recording.
    public var doubleTapHandsFree: Bool = true
    /// Paste the transcript into the frontmost app (otherwise copy only).
    public var autoPaste: Bool = true
    /// Restore the user's clipboard contents after pasting.
    public var restoreClipboard: Bool = true
    /// Play start/stop sounds.
    public var playSounds: Bool = true
    /// Show the idle flow bar at the bottom of the screen (it always appears while recording).
    public var showIdleFlowBar: Bool = true
    /// CoreAudio device UID of the preferred microphone; nil = system default input.
    public var inputDeviceUID: String? = nil
    public var dictionary: [DictionaryEntry] = []

    public init() {}
}

// MARK: - History

public struct TranscriptEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    /// Current (possibly user-edited) text.
    public var text: String
    /// Exact model output before dictionary replacements and user edits.
    public var rawText: String
    /// Seconds of audio recorded.
    public var audioDuration: TimeInterval
    /// Seconds spent in Parakeet inference.
    public var processingTime: TimeInterval
    /// Localized name of the app that was frontmost when dictation started (nil for history-only).
    public var appName: String?
    public var model: ParakeetModel

    public var wordCount: Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    public init(
        id: UUID = UUID(), date: Date = Date(), text: String, rawText: String,
        audioDuration: TimeInterval, processingTime: TimeInterval, appName: String?, model: ParakeetModel
    ) {
        self.id = id
        self.date = date
        self.text = text
        self.rawText = rawText
        self.audioDuration = audioDuration
        self.processingTime = processingTime
        self.appName = appName
        self.model = model
    }
}

public struct UsageStats: Equatable, Sendable {
    public var totalWords: Int
    /// Words per minute of recorded speech across all history (0 when no audio).
    public var wordsPerMinute: Int
    /// Consecutive calendar days, ending today or yesterday, with at least one transcript.
    public var dayStreak: Int
    public var totalTranscripts: Int

    public static let zero = UsageStats(totalWords: 0, wordsPerMinute: 0, dayStreak: 0, totalTranscripts: 0)

    public init(totalWords: Int, wordsPerMinute: Int, dayStreak: Int, totalTranscripts: Int) {
        self.totalWords = totalWords
        self.wordsPerMinute = wordsPerMinute
        self.dayStreak = dayStreak
        self.totalTranscripts = totalTranscripts
    }

    public static func compute(from history: [TranscriptEntry], now: Date = Date(), calendar: Calendar = .current) -> UsageStats {
        guard !history.isEmpty else { return .zero }
        var words = 0
        var seconds: TimeInterval = 0
        var days = Set<Date>()
        for entry in history {
            words += entry.wordCount
            seconds += entry.audioDuration
            days.insert(calendar.startOfDay(for: entry.date))
        }
        let wpm = seconds > 0 ? Int((Double(words) / (seconds / 60)).rounded()) : 0
        var streak = 0
        var day = calendar.startOfDay(for: now)
        if !days.contains(day), let yesterday = calendar.date(byAdding: .day, value: -1, to: day) {
            day = yesterday
        }
        while days.contains(day) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return UsageStats(totalWords: words, wordsPerMinute: wpm, dayStreak: streak, totalTranscripts: history.count)
    }
}

// MARK: - System

public struct AudioInputDevice: Identifiable, Equatable, Hashable, Sendable {
    /// CoreAudio device UID (stable across reboots).
    public var id: String
    public var name: String
    public var isSystemDefault: Bool

    public init(id: String, name: String, isSystemDefault: Bool) {
        self.id = id
        self.name = name
        self.isSystemDefault = isSystemDefault
    }
}

public enum PermissionStatus: String, Equatable, Sendable {
    case granted
    case denied
    case notDetermined
}
