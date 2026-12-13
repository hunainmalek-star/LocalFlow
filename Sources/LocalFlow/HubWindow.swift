import AppKit
import FlowEngine
import SwiftUI

enum HubPage: String, CaseIterable, Identifiable {
    case home, dictionary, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .dictionary: return "Dictionary"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "house"
        case .dictionary: return "book.closed"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
final class HubNavigation: ObservableObject {
    @Published var page: HubPage = .home
}

// MARK: - Window

@MainActor
final class HubWindowController: NSObject, NSWindowDelegate {
    private let engine: FlowEngine
    private let navigation = HubNavigation()
    private let window: NSWindow

    init(engine: FlowEngine) {
        self.engine = engine
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()

        window.title = "LocalFlow"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 820, height: 560)
        window.collectionBehavior.insert(.fullScreenPrimary)

        let hosting = NSHostingView(rootView: HubRootView(navigation: navigation, engine: engine))
        hosting.sizingOptions = []
        window.contentView = hosting
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("LocalFlowHub")
    }

    /// Brings the hub to the front, optionally switching to `page`.
    func show(page: HubPage?) {
        if let page { navigation.page = page }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        engine.refreshSystemState()
    }
}

// MARK: - Root

struct HubRootView: View {
    @ObservedObject var navigation: HubNavigation
    let engine: FlowEngine

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(navigation: navigation, engine: engine)
                .frame(width: 220)
            Rectangle()
                .fill(Theme.border)
                .frame(width: 1)
                .ignoresSafeArea()
            Group {
                switch navigation.page {
                case .home: HomeView(engine: engine)
                case .dictionary: DictionaryView(engine: engine)
                case .settings: SettingsView(engine: engine)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.background.ignoresSafeArea())
        .foregroundStyle(Theme.textPrimary)
    }
}

// MARK: - Sidebar

private struct SidebarView: View {
    @ObservedObject var navigation: HubNavigation
    let engine: FlowEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Wordmark()
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 22)
            ForEach(HubPage.allCases) { page in
                SidebarItem(page: page, isSelected: navigation.page == page) {
                    navigation.page = page
                }
            }
            Spacer(minLength: 16)
            ModelStatusChip(engine: engine)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar.ignoresSafeArea())
    }
}

private struct Wordmark: View {
    private static let glyphHeights: [CGFloat] = [6, 11, 16, 11, 6]

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(0..<Self.glyphHeights.count, id: \.self) { index in
                    Capsule(style: .continuous)
                        .fill(Theme.textPrimary)
                        .frame(width: 3, height: Self.glyphHeights[index])
                }
            }
            .frame(height: 18)
            Text("LocalFlow")
                .font(.system(size: 21, weight: .semibold, design: .serif))
                .foregroundStyle(Theme.textPrimary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SidebarItem: View {
    let page: HubPage
    let isSelected: Bool
    @State var isHovering = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: page.systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                Text(page.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Theme.selection : (isHovering ? Theme.selection.opacity(0.5) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

/// Model status chip at the bottom of the sidebar.
private struct ModelStatusChip: View {
    @ObservedObject var engine: FlowEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ModelStateIndicator(state: engine.modelState)
                Text(ModelStatusText.short(engine.modelState, model: engine.settings.model))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isFailed ? Theme.danger : Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isFailed {
                    Button("Retry") { engine.reloadModel() }
                        .buttonStyle(.link)
                        .font(.system(size: 12, weight: .semibold))
                } else if engine.modelState == .notLoaded {
                    Button("Load") { engine.reloadModel() }
                        .buttonStyle(.link)
                        .font(.system(size: 12, weight: .semibold))
                }
            }
            if case .downloading(let progress) = engine.modelState {
                ProgressView(value: min(max(progress, 0), 1))
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .tint(Theme.textPrimary)
            }
        }
        .padding(12)
        .card()
        .help(ModelStatusText.detailed(engine.modelState, model: engine.settings.model))
    }

    private var isFailed: Bool {
        if case .failed = engine.modelState { return true }
        return false
    }
}

/// Small coloured dot / spinner describing a model state.
struct ModelStateIndicator: View {
    let state: ModelState

    var body: some View {
        Group {
            switch state {
            case .ready:
                Circle().fill(Theme.success).frame(width: 8, height: 8)
            case .failed:
                Circle().fill(Theme.danger).frame(width: 8, height: 8)
            case .notLoaded:
                Circle().fill(Theme.textTertiary).frame(width: 8, height: 8)
            case .loading:
                ProgressView().controlSize(.mini)
            case .downloading:
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(width: 14, height: 14)
    }
}
