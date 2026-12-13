import AppKit
import FlowEngine
import SwiftUI

struct HomeView: View {
    @ObservedObject var engine: FlowEngine
    @State var query = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                banners
                RecordCard(engine: engine)
                historySection
            }
            .pageLayout()
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text("Welcome back")
                .font(Theme.display(.largeTitle))
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                StatPill(text: "🔥 \(engine.stats.dayStreak) day streak")
                StatPill(text: "\(engine.stats.totalWords.formatted()) words")
                StatPill(text: "\(engine.stats.wordsPerMinute) WPM")
            }
        }
    }

    // MARK: Banners

    @ViewBuilder
    private var banners: some View {
        let hasBanner = engine.microphonePermission != .granted
            || engine.accessibilityPermission != .granted
            || modelBannerVisible
            || engine.notice != nil
            || engine.history.isEmpty
        if hasBanner {
            VStack(spacing: 12) {
                if engine.microphonePermission != .granted {
                    Banner(
                        systemImage: "mic.slash.fill",
                        tint: Theme.danger,
                        title: "Microphone access is off",
                        message: "LocalFlow needs the microphone to hear you. Audio is processed on this Mac and never leaves it.",
                        actionTitle: "Allow microphone",
                        action: { engine.requestMicrophonePermission() }
                    )
                }
                if engine.accessibilityPermission != .granted {
                    Banner(
                        systemImage: "hand.raised.fill",
                        tint: Theme.warning,
                        title: "Enable Accessibility so LocalFlow can paste into other apps",
                        message: "Until then, transcripts are copied to your clipboard instead of pasted.",
                        actionTitle: "Enable Accessibility",
                        action: { engine.requestAccessibilityPermission() }
                    )
                }
                modelBanner
                if let notice = engine.notice {
                    Banner(systemImage: "info.circle.fill", tint: Theme.textSecondary, title: notice)
                }
                if engine.history.isEmpty {
                    FirstRunHint(
                        keyLabel: engine.settings.hotkey.keyLabel,
                        doubleTap: engine.settings.doubleTapHandsFree
                    )
                }
            }
        }
    }

    private var modelBannerVisible: Bool {
        switch engine.modelState {
        case .downloading, .loading, .failed: return true
        case .notLoaded, .ready: return false
        }
    }

    @ViewBuilder
    private var modelBanner: some View {
        let model = engine.settings.model
        switch engine.modelState {
        case .downloading(let progress):
            Banner(
                systemImage: "arrow.down.circle.fill",
                tint: Theme.textPrimary,
                title: "Downloading \(model.shortName) — \(ModelStatusText.percent(progress))",
                message: "One-time download of ~\(model.approximateSizeMB) MB. After this, everything runs offline on your Mac.",
                progress: progress
            )
        case .loading:
            Banner(
                systemImage: "cpu",
                tint: Theme.textPrimary,
                title: "Loading \(model.shortName) onto the Neural Engine…",
                message: "You can start dictating now — transcription begins as soon as the model is ready.",
                isBusy: true
            )
        case .failed(let message):
            Banner(
                systemImage: "exclamationmark.triangle.fill",
                tint: Theme.danger,
                title: "The speech model failed to load",
                message: message,
                actionTitle: "Retry",
                action: { engine.reloadModel() }
            )
        case .notLoaded, .ready:
            EmptyView()
        }
    }

    // MARK: History

    private var historySection: some View {
        let groups = HistoryDay.group(filteredHistory)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                Text("History")
                    .font(Theme.display(.title2))
                Spacer(minLength: 12)
                SearchField(text: $query)
                    .frame(width: 260)
            }
            if engine.history.isEmpty {
                EmptyHistory(keyLabel: engine.settings.hotkey.keyLabel)
            } else if groups.isEmpty {
                Text("No transcripts match “\(query)”.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 32)
            } else {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(groups) { day in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(day.title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.textSecondary)
                                .textCase(.uppercase)
                                .padding(.leading, 4)
                            VStack(spacing: 0) {
                                ForEach(day.entries) { entry in
                                    HistoryRow(
                                        entry: entry,
                                        engine: engine,
                                        showsDivider: entry.id != day.entries.first?.id
                                    )
                                }
                            }
                            .card()
                        }
                    }
                }
            }
        }
    }

    private var filteredHistory: [TranscriptEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return engine.history }
        return engine.history.filter { $0.text.localizedCaseInsensitiveContains(trimmed) }
    }
}

// MARK: - Grouping

struct HistoryDay: Identifiable {
    let id: Date
    let title: String
    var entries: [TranscriptEntry]

    static func group(_ entries: [TranscriptEntry]) -> [HistoryDay] {
        let calendar = Calendar.current
        let now = Date()
        var days: [HistoryDay] = []
        var indexByDay: [Date: Int] = [:]
        for entry in entries {
            let day = calendar.startOfDay(for: entry.date)
            if let index = indexByDay[day] {
                days[index].entries.append(entry)
            } else {
                indexByDay[day] = days.count
                days.append(HistoryDay(id: day, title: title(for: day, now: now, calendar: calendar), entries: [entry]))
            }
        }
        return days
    }

    private static func title(for day: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        if calendar.isDate(day, equalTo: now, toGranularity: .year) {
            return day.formatted(.dateTime.weekday(.wide).month(.wide).day())
        }
        return day.formatted(.dateTime.month(.wide).day().year())
    }
}

// MARK: - Rows

private struct HistoryRow: View {
    let entry: TranscriptEntry
    let engine: FlowEngine
    let showsDivider: Bool

    @State var isHovering = false
    @State var isEditing = false
    @State var draft = ""
    @State var copied = false
    @State var copyReset: Task<Void, Never>?

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Text(entry.date.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 72, alignment: .leading)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 6) {
                if isEditing {
                    editor
                } else {
                    Text(entry.text)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textPrimary)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(metadata)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
            }
            if !isEditing {
                actions
                    .opacity(isHovering || copied ? 1 : 0)
                    .allowsHitTesting(isHovering)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(isHovering && !isEditing ? Theme.subtleFill.opacity(0.7) : Color.clear)
        .overlay(alignment: .top) {
            if showsDivider {
                Rectangle()
                    .fill(Theme.border)
                    .frame(height: 1)
                    .padding(.horizontal, 18)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onDisappear { copyReset?.cancel() }
    }

    private var actions: some View {
        HStack(spacing: 2) {
            if copied {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                    Text("Copied")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Theme.success)
                .frame(height: 26)
                .padding(.horizontal, 6)
            } else {
                IconButton(systemImage: "doc.on.doc", help: "Copy") { copy() }
            }
            IconButton(systemImage: "pencil", help: "Edit") {
                draft = entry.text
                isEditing = true
            }
            IconButton(systemImage: "trash", help: "Delete", tint: Theme.danger.opacity(0.85)) {
                engine.deleteEntry(id: entry.id)
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextEditor(text: $draft)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 72, maxHeight: 220)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Theme.subtleFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.border, lineWidth: 1)
                )
            HStack(spacing: 8) {
                Button("Cancel") { isEditing = false }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(trimmedDraft.isEmpty)
            }
        }
    }

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        let text = trimmedDraft
        guard !text.isEmpty else { return }
        if text != entry.text {
            engine.updateEntry(id: entry.id, text: text)
        }
        isEditing = false
    }

    private func copy() {
        engine.copyToClipboard(entry.text)
        copied = true
        copyReset?.cancel()
        copyReset = Task {
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    private var metadata: String {
        let words = entry.wordCount
        return [
            entry.appName ?? "LocalFlow",
            HistoryFormat.duration(entry.audioDuration),
            "\(words) \(words == 1 ? "word" : "words")",
        ].joined(separator: " · ")
    }
}

enum HistoryFormat {
    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return String(format: "%.1fs", seconds) }
        let total = Int(seconds.rounded())
        return String(format: "%dm %02ds", total / 60, total % 60)
    }
}

// MARK: - Record card

private struct RecordCard: View {
    @ObservedObject var engine: FlowEngine

    var body: some View {
        HStack(spacing: 16) {
            recordButton
            if isRecording {
                Button("Cancel") { engine.cancelRecording() }
                    .buttonStyle(PillButtonStyle(kind: .secondary, size: .large))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .card()
    }

    @ViewBuilder
    private var recordButton: some View {
        switch engine.phase {
        case .recording(_, let startedAt):
            Button { engine.toggleRecording(target: .historyOnly) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "stop.fill")
                    Text("Stop")
                    TimelineView(.periodic(from: startedAt, by: 1)) { context in
                        Text(Self.elapsed(from: startedAt, to: context.date))
                            .monospacedDigit()
                            .opacity(0.85)
                    }
                }
            }
            .buttonStyle(PillButtonStyle(kind: .recording, size: .large))
        case .transcribing:
            Button {} label: {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Transcribing…")
                }
            }
            .buttonStyle(PillButtonStyle(kind: .secondary, size: .large))
            .disabled(true)
        case .idle, .error:
            Button { engine.toggleRecording(target: .historyOnly) } label: {
                Label("Start dictating", systemImage: "mic.fill")
            }
            .buttonStyle(PillButtonStyle(kind: .primary, size: .large))
        }
    }

    private var isRecording: Bool {
        if case .recording = engine.phase { return true }
        return false
    }

    private var title: String {
        switch engine.phase {
        case .recording: return "Listening…"
        case .transcribing: return "Transcribing on the Neural Engine…"
        case .error(let message): return message
        case .idle: return "Dictate into your history"
        }
    }

    private var subtitle: String {
        switch engine.phase {
        case .recording: return "Click Stop when you're done. The transcript lands at the top of your history."
        case .transcribing: return "This takes a fraction of a second."
        case .idle, .error:
            return "Or hold \(engine.settings.hotkey.keyLabel) anywhere — text goes straight into the app you're using."
        }
    }

    private static func elapsed(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

// MARK: - Small components

private struct StatPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule(style: .continuous).fill(Theme.card))
            .overlay(Capsule(style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
            .fixedSize()
    }
}

private struct Banner: View {
    let systemImage: String
    let tint: Color
    let title: String
    var message: String? = nil
    var progress: Double? = nil
    var isBusy: Bool = false
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Group {
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                }
            }
            .frame(width: 30, height: 30)
            .background(Circle().fill(tint.opacity(0.1)))
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let message {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let progress {
                    ProgressView(value: min(max(progress, 0), 1))
                        .progressViewStyle(.linear)
                        .tint(Theme.textPrimary)
                        .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(PillButtonStyle(kind: .primary))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

private struct FirstRunHint: View {
    let keyLabel: String
    let doubleTap: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            Text(keyLabel)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.textPrimary)
                .frame(minWidth: 46, minHeight: 46)
                .padding(.horizontal, 6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.subtleFill)
                        .shadow(color: .black.opacity(0.12), radius: 0, x: 0, y: 2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Theme.border, lineWidth: 1)
                )
            VStack(alignment: .leading, spacing: 4) {
                Text(headline)
                    .font(Theme.display(.title3))
                Text("Release and your words are pasted right where your cursor is. Everything runs on this Mac.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var headline: String {
        let hold = "Hold \(keyLabel) to dictate in any app"
        return doubleTap ? hold + " — double-tap for hands-free" : hold
    }
}

private struct EmptyHistory: View {
    let keyLabel: String

    var body: some View {
        VStack(spacing: 8) {
            Text("Nothing here yet")
                .font(Theme.display(.title3))
            Text("Hold \(keyLabel) in any app, or press Start dictating above. Everything you say shows up here — searchable, editable and private to this Mac.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .padding(.vertical, 40)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .card()
    }
}

private struct SearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            TextField("Search transcripts", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Capsule(style: .continuous).fill(Theme.card))
        .overlay(Capsule(style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
    }
}
