// Persistence.swift — settings.json + history.json in ~/Library/Application Support/LocalFlow/.

import Foundation

/// Reads synchronously (small files, at launch) and writes atomically on a background queue.
/// Writes are debounced; `flush()` performs pending writes synchronously.
final class PersistenceStore: @unchecked Sendable {
    static let debounceInterval: TimeInterval = 0.5

    let directory: URL
    private let settingsURL: URL
    private let historyURL: URL
    private let queue = DispatchQueue(label: "com.local.localflow.persistence", qos: .utility)

    // Guarded by `queue`.
    private var pendingSettings: FlowSettings?
    private var pendingHistory: [TranscriptEntry]?
    private var settingsWorkScheduled = false
    private var historyWorkScheduled = false

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        directory = base.appendingPathComponent("LocalFlow", isDirectory: true)
        settingsURL = directory.appendingPathComponent("settings.json")
        historyURL = directory.appendingPathComponent("history.json")
    }

    // MARK: Loading

    func loadSettings() -> FlowSettings? {
        load(FlowSettings.self, from: settingsURL)
    }

    func loadHistory() -> [TranscriptEntry] {
        load([TranscriptEntry].self, from: historyURL) ?? []
    }

    private func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(T.self, from: data)
        } catch {
            Log.storage.error("Failed to read \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: Saving (debounced)

    func saveSettings(_ settings: FlowSettings) {
        queue.async {
            self.pendingSettings = settings
            guard !self.settingsWorkScheduled else { return }
            self.settingsWorkScheduled = true
            self.queue.asyncAfter(deadline: .now() + Self.debounceInterval) {
                self.settingsWorkScheduled = false
                self.writePendingSettings()
            }
        }
    }

    func saveHistory(_ history: [TranscriptEntry]) {
        queue.async {
            self.pendingHistory = history
            guard !self.historyWorkScheduled else { return }
            self.historyWorkScheduled = true
            self.queue.asyncAfter(deadline: .now() + Self.debounceInterval) {
                self.historyWorkScheduled = false
                self.writePendingHistory()
            }
        }
    }

    /// Write anything pending right now (blocking). Call on shutdown.
    func flush() {
        queue.sync {
            writePendingSettings()
            writePendingHistory()
        }
    }

    private func writePendingSettings() {
        guard let settings = pendingSettings else { return }
        pendingSettings = nil
        write(settings, to: settingsURL)
    }

    private func writePendingHistory() {
        guard let history = pendingHistory else { return }
        pendingHistory = nil
        write(history, to: historyURL)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(value)
            try data.write(to: url, options: [.atomic])
        } catch {
            Log.storage.error("Failed to write \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
