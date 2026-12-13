import AppKit
import Combine
import FlowEngine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var hubController: HubWindowController?
    private var flowBarController: FlowBarController?
    private var statusItemController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let engine = FlowEngine.shared
        NSApp.mainMenu = buildMainMenu()
        engine.start()

        let hub = HubWindowController(engine: engine)
        hubController = hub
        flowBarController = FlowBarController(engine: engine)
        statusItemController = StatusItemController(
            engine: engine,
            openHub: { [weak self] in self?.showHub(page: nil) },
            openSettings: { [weak self] in self?.showHub(page: .settings) }
        )
        hub.show(page: .home)
        QAHooks.install(engine: engine) { [weak self] page in self?.showHub(page: page) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // The flow bar panel always counts as visible, so reopen the hub regardless of `flag`.
        showHub(page: nil)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        FlowEngine.shared.shutdown()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    private func showHub(page: HubPage?) {
        hubController?.show(page: page)
    }

    @objc private func showSettings(_ sender: Any?) {
        showHub(page: .settings)
    }

    @objc private func showHubWindow(_ sender: Any?) {
        showHub(page: nil)
    }

    // MARK: Main menu

    private func buildMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        // App menu
        let appMenu = NSMenu(title: "LocalFlow")
        appMenu.addItem(withTitle: "About LocalFlow", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide LocalFlow", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit LocalFlow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        addSubmenu(appMenu, to: mainMenu)

        // Edit menu — routes standard editing shortcuts through the first responder.
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        addSubmenu(editMenu, to: mainMenu)

        // Window menu
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(.separator())
        let hubItem = windowMenu.addItem(withTitle: "LocalFlow Hub", action: #selector(showHubWindow(_:)), keyEquivalent: "0")
        hubItem.target = self
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        addSubmenu(windowMenu, to: mainMenu)
        NSApp.windowsMenu = windowMenu

        return mainMenu
    }

    private func addSubmenu(_ submenu: NSMenu, to menu: NSMenu) {
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        menu.addItem(item)
    }
}

// MARK: - Menu bar item

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let engine: FlowEngine
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let openHub: () -> Void
    private let openSettings: () -> Void
    private var phaseSubscription: AnyCancellable?
    private var showsRecordingIcon: Bool?

    init(engine: FlowEngine, openHub: @escaping () -> Void, openSettings: @escaping () -> Void) {
        self.engine = engine
        self.openHub = openHub
        self.openSettings = openSettings
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu
        updateIcon(for: engine.phase)
        phaseSubscription = engine.$phase.sink { [weak self] phase in
            self?.updateIcon(for: phase)
        }
    }

    private func updateIcon(for phase: DictationPhase) {
        let recording: Bool
        if case .recording = phase { recording = true } else { recording = false }
        guard recording != showsRecordingIcon else { return }
        showsRecordingIcon = recording
        let image = NSImage(
            systemSymbolName: recording ? "waveform.circle.fill" : "waveform",
            accessibilityDescription: recording ? "LocalFlow — recording" : "LocalFlow"
        )
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let status = NSMenuItem(title: statusLine, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        let isRecording: Bool
        if case .recording = engine.phase { isRecording = true } else { isRecording = false }
        let toggle = makeItem(isRecording ? "Stop Dictation" : "Start Dictation", #selector(toggleDictation(_:)))
        toggle.isEnabled = engine.phase != .transcribing
        menu.addItem(toggle)

        let lastText = engine.history.first?.text ?? ""
        let paste = makeItem("Paste Last Transcript", #selector(pasteLastTranscript(_:)))
        paste.isEnabled = !lastText.isEmpty
        menu.addItem(paste)
        let copy = makeItem("Copy Last Transcript", #selector(copyLastTranscript(_:)))
        copy.isEnabled = !lastText.isEmpty
        menu.addItem(copy)

        menu.addItem(.separator())
        menu.addItem(makeItem("Open LocalFlow Hub", #selector(openHubWindow(_:))))
        menu.addItem(makeItem("Settings…", #selector(openSettingsPage(_:)), key: ","))
        menu.addItem(.separator())
        menu.addItem(makeItem("Quit LocalFlow", #selector(quit(_:)), key: "q"))
    }

    private var statusLine: String {
        switch engine.phase {
        case .recording: return "Recording…"
        case .transcribing: return "Transcribing…"
        case .error(let message): return message
        case .idle:
            switch engine.modelState {
            case .ready: return "Ready — hold \(engine.settings.hotkey.keyLabel) to dictate"
            case .downloading(let progress): return "Downloading model… \(ModelStatusText.percent(progress))"
            case .loading: return "Loading model…"
            case .failed: return "Model failed to load"
            case .notLoaded: return "Model not loaded"
            }
        }
    }

    private func makeItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    // MARK: Actions

    @objc private func toggleDictation(_ sender: Any?) {
        engine.toggleRecording(target: .frontmostApp)
    }

    @objc private func pasteLastTranscript(_ sender: Any?) {
        guard let text = engine.history.first?.text, !text.isEmpty else { return }
        engine.pasteIntoFrontmostApp(text)
    }

    @objc private func copyLastTranscript(_ sender: Any?) {
        guard let text = engine.history.first?.text, !text.isEmpty else { return }
        engine.copyToClipboard(text)
    }

    @objc private func openHubWindow(_ sender: Any?) {
        openHub()
    }

    @objc private func openSettingsPage(_ sender: Any?) {
        openSettings()
    }

    @objc private func quit(_ sender: Any?) {
        NSApp.terminate(nil)
    }
}
