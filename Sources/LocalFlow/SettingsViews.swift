import AppKit
import FlowEngine
import SwiftUI

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var engine: FlowEngine
    @State var confirmingClear = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "Settings", subtitle: "Everything runs locally. Changes apply instantly.")
                    .padding(.bottom, 6)
                shortcutCard
                microphoneCard
                modelCard
                outputCard
                appearanceCard
                permissionsCard
                historyCard
            }
            .pageLayout()
        }
        .alert("Clear all history?", isPresented: $confirmingClear) {
            Button("Clear History", role: .destructive) { engine.clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes \(engine.history.count) transcripts from this Mac. Your dictionary and settings are kept.")
        }
    }

    // MARK: Cards

    private var shortcutCard: some View {
        SettingsCard("Shortcut", systemImage: "keyboard") {
            SettingRow("Dictation key", detail: "Hold to talk, release to paste.") {
                Picker("Dictation key", selection: $engine.settings.hotkey) {
                    ForEach(DictationHotkey.allCases) { hotkey in
                        Text(hotkey.displayName).tag(hotkey)
                    }
                }
                .labelsHidden()
                .frame(width: 210)
            }
            SettingRow(
                "Double-tap for hands-free",
                detail: "Double-tap \(engine.settings.hotkey.keyLabel) to keep recording without holding it; tap again to finish."
            ) {
                Toggle("Double-tap for hands-free", isOn: $engine.settings.doubleTapHandsFree)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            if engine.settings.hotkey == .fn {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(Theme.textSecondary)
                    Text("Set System Settings ▸ Keyboard ▸ ‘Press 🌐 key to’ → Do Nothing, so macOS doesn't open the emoji picker or start its own dictation.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Open Keyboard Settings") { openKeyboardSettings() }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.subtleFill)
                )
            }
        }
    }

    private var microphoneCard: some View {
        SettingsCard("Microphone", systemImage: "mic") {
            SettingRow("Input device", detail: "Used from the next recording.") {
                Picker("Input device", selection: $engine.settings.inputDeviceUID) {
                    Text("System default").tag(String?.none)
                    ForEach(engine.inputDevices) { device in
                        Text(device.isSystemDefault ? "\(device.name) (current default)" : device.name)
                            .tag(Optional(device.id))
                    }
                    if let uid = engine.settings.inputDeviceUID,
                       !engine.inputDevices.contains(where: { $0.id == uid }) {
                        Text("Unavailable device").tag(Optional(uid))
                    }
                }
                .labelsHidden()
                .frame(width: 260)
            }
        }
    }

    private var modelCard: some View {
        SettingsCard("Model", systemImage: "cpu") {
            SettingRow("Speech model", detail: "Switching downloads the new model once, then loads it.") {
                Picker("Speech model", selection: $engine.settings.model) {
                    ForEach(ParakeetModel.allCases) { model in
                        Text("\(model.displayName) · ~\(model.approximateSizeMB) MB").tag(model)
                    }
                }
                .labelsHidden()
                .frame(width: 330)
            }
            HStack(alignment: .center, spacing: 10) {
                ModelStateIndicator(state: engine.modelState)
                Text(ModelStatusText.detailed(engine.modelState, model: engine.settings.model))
                    .font(.system(size: 12))
                    .foregroundStyle(isModelFailed ? Theme.danger : Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Reload") { engine.reloadModel() }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .disabled(isModelBusy)
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([engine.modelDirectory])
                }
                .buttonStyle(PillButtonStyle(kind: .secondary))
            }
            if case .downloading(let progress) = engine.modelState {
                ProgressView(value: min(max(progress, 0), 1))
                    .progressViewStyle(.linear)
                    .tint(Theme.textPrimary)
            }
            Text("Runs 100% on-device on the Apple Neural Engine. Audio never leaves your Mac.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
        }
    }

    private var outputCard: some View {
        SettingsCard("Output", systemImage: "text.cursor") {
            SettingRow("Auto-paste", detail: "Paste into the focused text field. When off, transcripts are only copied to the clipboard.") {
                Toggle("Auto-paste", isOn: $engine.settings.autoPaste)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            SettingRow("Restore clipboard", detail: "Put your previous clipboard contents back after pasting.") {
                Toggle("Restore clipboard", isOn: $engine.settings.restoreClipboard)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!engine.settings.autoPaste)
            }
        }
    }

    private var appearanceCard: some View {
        SettingsCard("Appearance & sound", systemImage: "speaker.wave.2") {
            SettingRow("Show flow bar when idle", detail: "The small pill at the bottom of your screen. It always appears while recording.") {
                Toggle("Show flow bar when idle", isOn: $engine.settings.showIdleFlowBar)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            SettingRow("Play sounds", detail: "A soft cue when recording starts and stops.") {
                Toggle("Play sounds", isOn: $engine.settings.playSounds)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }
    }

    private var permissionsCard: some View {
        SettingsCard("Permissions", systemImage: "lock.shield") {
            PermissionRow(
                title: "Microphone",
                detail: "Required to hear your voice.",
                status: engine.microphonePermission,
                action: { engine.requestMicrophonePermission() }
            )
            PermissionRow(
                title: "Accessibility",
                detail: "Lets LocalFlow paste into other apps.",
                status: engine.accessibilityPermission,
                action: { engine.requestAccessibilityPermission() }
            )
        }
    }

    private var historyCard: some View {
        SettingsCard("History", systemImage: "clock.arrow.circlepath") {
            SettingRow(
                "Clear history",
                detail: "\(engine.history.count) \(engine.history.count == 1 ? "transcript" : "transcripts") stored on this Mac."
            ) {
                Button("Clear history…") { confirmingClear = true }
                    .buttonStyle(PillButtonStyle(kind: .destructive))
                    .disabled(engine.history.isEmpty)
            }
        }
    }

    // MARK: Helpers

    private var isModelFailed: Bool {
        if case .failed = engine.modelState { return true }
        return false
    }

    private var isModelBusy: Bool {
        switch engine.modelState {
        case .downloading, .loading: return true
        case .notLoaded, .ready, .failed: return false
        }
    }

    private func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct SettingsCard<Content: View>: View {
    let title: String
    let systemImage: String
    let content: Content

    init(_ title: String, systemImage: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            content
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

private struct SettingRow<Control: View>: View {
    let title: String
    let detail: String?
    let control: Control

    init(_ title: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let status: PermissionStatus
    let action: () -> Void

    var body: some View {
        SettingRow(title, detail: detail) {
            HStack(spacing: 10) {
                PermissionBadge(status: status)
                if status != .granted {
                    Button("Grant…", action: action)
                        .buttonStyle(PillButtonStyle(kind: .primary))
                }
            }
        }
    }
}

// MARK: - Dictionary

struct DictionaryView: View {
    enum Field: Hashable { case spoken, written }

    @ObservedObject var engine: FlowEngine
    @State var spoken = ""
    @State var written = ""
    @FocusState var focusedField: Field?

    init(engine: FlowEngine) {
        _engine = ObservedObject(wrappedValue: engine)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(
                    title: "Dictionary",
                    subtitle: "Fix words Parakeet gets wrong — every transcript is corrected automatically. Matching ignores case and only replaces whole words."
                )
                addCard
                entriesCard
            }
            .pageLayout()
        }
    }

    private var addCard: some View {
        HStack(spacing: 10) {
            TextField("Spoken (e.g. local flow)", text: $spoken)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .spoken)
                .onSubmit { focusedField = .written }
            Image(systemName: "arrow.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
            TextField("Written (e.g. LocalFlow)", text: $written)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .written)
                .onSubmit { addEntry() }
            Button("Add") { addEntry() }
                .buttonStyle(PillButtonStyle(kind: .primary))
                .disabled(!canAdd)
        }
        .padding(16)
        .card()
    }

    @ViewBuilder
    private var entriesCard: some View {
        let entries = engine.settings.dictionary
        if entries.isEmpty {
            VStack(spacing: 6) {
                Text("No words yet")
                    .font(Theme.display(.title3))
                Text("Add a name, brand or term Parakeet mishears — for example “local flow” → “LocalFlow”.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.vertical, 36)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            .card()
        } else {
            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    DictionaryRow(
                        entry: entry,
                        showsDivider: entry.id != entries.first?.id,
                        onDelete: { engine.settings.dictionary.removeAll { $0.id == entry.id } }
                    )
                }
            }
            .card()
        }
    }

    private var canAdd: Bool {
        !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func addEntry() {
        let spokenText = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let writtenText = written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spokenText.isEmpty, !writtenText.isEmpty else { return }
        if let index = engine.settings.dictionary.firstIndex(where: {
            $0.spoken.caseInsensitiveCompare(spokenText) == .orderedSame
        }) {
            engine.settings.dictionary[index].written = writtenText
        } else {
            engine.settings.dictionary.append(DictionaryEntry(spoken: spokenText, written: writtenText))
        }
        spoken = ""
        written = ""
        focusedField = .spoken
    }
}

private struct DictionaryRow: View {
    let entry: DictionaryEntry
    let showsDivider: Bool
    @State var isHovering = false
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(entry.spoken)
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
            Image(systemName: "arrow.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
            Text(entry.written)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            IconButton(systemImage: "trash", help: "Remove", tint: Theme.danger.opacity(0.85), action: onDelete)
                .opacity(isHovering ? 1 : 0.45)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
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
    }
}
