import AppKit
import Combine
import FlowEngine
import SwiftUI

/// Geometry of the flow bar panel. The panel never resizes; the pill animates inside it.
enum FlowBarMetrics {
    /// Large enough for the widest notice pill plus the hover tooltip and shadow.
    static let panelSize = NSSize(width: 460, height: 96)
    /// Hover/click target around the tiny idle pill (bottom-centre of the panel).
    static let hotZoneSize = NSSize(width: 124, height: 40)
    /// Panel bottom above the visible frame; the pill sits `pillBottomInset` higher still (≈10 pt total).
    static let panelBottomOffset: CGFloat = 4
    static let pillBottomInset: CGFloat = 6
}

/// UI-only state of the flow bar that the engine does not own.
@MainActor
final class FlowBarModel: ObservableObject {
    @Published var isHovering = false
    /// Engine notice currently shown in the pill (auto-expires a few seconds after it appears).
    @Published var notice: String?
}

// MARK: - Controller

/// Owns the floating, non-activating panel at the bottom of the screen.
@MainActor
final class FlowBarController {
    private let engine: FlowEngine
    private let model = FlowBarModel()
    private let panel: FlowBarPanel
    private var cancellables = Set<AnyCancellable>()
    private var noticeExpiry: Task<Void, Never>?
    private var wasRecording = false

    init(engine: FlowEngine) {
        self.engine = engine
        panel = FlowBarPanel(size: FlowBarMetrics.panelSize)

        let container = FlowBarContainerView(frame: NSRect(origin: .zero, size: FlowBarMetrics.panelSize))
        let hosting = FlowBarHostingView(rootView: FlowBarView(engine: engine, model: model))
        hosting.sizingOptions = []
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        container.onHoverChange = { [weak self] hovering in
            guard let self, self.model.isHovering != hovering else { return }
            self.model.isHovering = hovering
        }
        panel.contentView = container

        reposition()
        panel.orderFrontRegardless()

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.reposition() }
            .store(in: &cancellables)
        engine.$phase
            .sink { [weak self] phase in self?.phaseDidChange(phase) }
            .store(in: &cancellables)
        engine.$notice
            .removeDuplicates()
            .sink { [weak self] notice in self?.noticeDidChange(notice) }
            .store(in: &cancellables)
    }

    private func phaseDidChange(_ phase: DictationPhase) {
        let isRecording: Bool
        if case .recording = phase { isRecording = true } else { isRecording = false }
        if isRecording && !wasRecording {
            // Follow the user to the screen they're working on and make sure we're above everything.
            noticeExpiry?.cancel()
            model.notice = nil
            reposition()
            panel.orderFrontRegardless()
        }
        wasRecording = isRecording
    }

    private func noticeDidChange(_ notice: String?) {
        noticeExpiry?.cancel()
        noticeExpiry = nil
        model.notice = notice
        guard notice != nil else { return }
        noticeExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            self?.model.notice = nil
        }
    }

    private func reposition() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        else { return }
        let visible = screen.visibleFrame
        let size = FlowBarMetrics.panelSize
        let origin = NSPoint(
            x: (visible.midX - size.width / 2).rounded(),
            y: visible.minY + FlowBarMetrics.panelBottomOffset
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
    }
}

// MARK: - AppKit plumbing

/// Borderless floating panel that never becomes key or main, so the user's app keeps focus.
final class FlowBarPanel: NSPanel {
    convenience init(size: NSSize) {
        self.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Content view of the panel: tracks hover over the idle pill's hot zone even while the app is inactive.
final class FlowBarContainerView: NSView {
    var onHoverChange: ((Bool) -> Void)?
    private var hotZoneArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hotZoneArea { removeTrackingArea(hotZoneArea) }
        let zone = FlowBarMetrics.hotZoneSize
        let rect = NSRect(x: bounds.midX - zone.width / 2, y: 0, width: zone.width, height: zone.height)
        let area = NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        hotZoneArea = area
    }

    override func mouseEntered(with event: NSEvent) { onHoverChange?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChange?(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Hosting view that reacts to the first click even though the panel is never key.
final class FlowBarHostingView: NSHostingView<FlowBarView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - SwiftUI

enum FlowBarState: Equatable {
    case hidden
    case idle(hovered: Bool)
    case pushToTalk
    case handsFree
    case transcribing
    case message(String, isError: Bool)

    /// Fixed pill size; `nil` width means "fit the content" (messages).
    var pillWidth: CGFloat? {
        switch self {
        case .hidden: return 40
        case .idle(let hovered): return hovered ? 92 : 40
        case .pushToTalk: return 110
        case .handsFree: return 172
        case .transcribing: return 80
        case .message: return nil
        }
    }

    var pillHeight: CGFloat {
        switch self {
        case .hidden: return 8
        case .idle(let hovered): return hovered ? 24 : 8
        case .pushToTalk, .transcribing, .message: return 32
        case .handsFree: return 34
        }
    }

    var isIdleVisible: Bool {
        if case .idle = self { return true }
        return false
    }
}

struct FlowBarView: View {
    @ObservedObject var engine: FlowEngine
    @ObservedObject var model: FlowBarModel
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    private var state: FlowBarState {
        switch engine.phase {
        case .recording(let mode, _):
            return mode == .handsFree ? .handsFree : .pushToTalk
        case .transcribing:
            return .transcribing
        case .error(let message):
            return .message(message, isError: true)
        case .idle:
            if let notice = model.notice { return .message(notice, isError: false) }
            return engine.settings.showIdleFlowBar ? .idle(hovered: model.isHovering) : .hidden
        }
    }

    var body: some View {
        let state = self.state
        ZStack(alignment: .bottom) {
            if state.isIdleVisible {
                // Fully transparent pixels let clicks fall through to the app below, so the hot zone
                // carries an imperceptible fill to receive hover and clicks around the tiny pill.
                Rectangle()
                    .fill(Color.white.opacity(0.01))
                    .frame(width: FlowBarMetrics.hotZoneSize.width, height: FlowBarMetrics.hotZoneSize.height)
                    .contentShape(Rectangle())
                    .onTapGesture { engine.toggleRecording(target: .frontmostApp) }
                    .accessibilityLabel("Start dictating")
                    .accessibilityAddTraits(.isButton)
            }
            VStack(spacing: 7) {
                if case .idle(hovered: true) = state {
                    FlowBarTooltip(keyLabel: engine.settings.hotkey.keyLabel)
                        .transition(.opacity.combined(with: .offset(y: 4)))
                        .allowsHitTesting(false)
                }
                FlowBarPill(state: state, engine: engine, animated: !reduceMotion)
            }
            .padding(.bottom, FlowBarMetrics.pillBottomInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(
            reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.78),
            value: state
        )
    }
}

private struct FlowBarPill: View {
    let state: FlowBarState
    let engine: FlowEngine
    let animated: Bool

    var body: some View {
        let shape = Capsule(style: .continuous)
        content
            .frame(width: state.pillWidth, height: state.pillHeight)
            .background(shape.fill(Theme.pillFill))
            .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
            .clipShape(shape)
            .shadow(color: .black.opacity(0.28), radius: 8, x: 0, y: 3)
            .opacity(state == .hidden ? 0 : 1)
            .allowsHitTesting(state == .handsFree)
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .hidden:
            Color.clear
        case .idle(let hovered):
            if hovered {
                IdleDots().transition(.opacity)
            } else {
                Color.clear
            }
        case .pushToTalk:
            WaveformBars(meter: engine.levelMeter, barCount: 13, maxHeight: 18)
                .transition(.opacity)
        case .handsFree:
            HStack(spacing: 0) {
                FlowBarCancelButton { engine.cancelRecording() }
                Spacer(minLength: 4)
                WaveformBars(meter: engine.levelMeter, barCount: 13, maxHeight: 18)
                Spacer(minLength: 4)
                FlowBarStopButton { engine.stopRecording() }
            }
            .padding(.horizontal, 6)
            .transition(.opacity)
        case .transcribing:
            ProcessingDots(animated: animated)
                .transition(.opacity)
        case .message(let text, let isError):
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isError ? Color(red: 1, green: 0.45, blue: 0.38) : Color(red: 1, green: 0.8, blue: 0.32))
                Text(text)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: FlowBarMetrics.panelSize.width - 24)
            .transition(.opacity)
        }
    }
}

/// Live waveform. Observes only the level meter so the ~30 Hz updates re-render just these bars.
/// The newest level drives the centre bar and older levels ripple outwards symmetrically.
private struct WaveformBars: View {
    @ObservedObject var meter: AudioLevelMeter
    let barCount: Int
    let maxHeight: CGFloat

    var body: some View {
        let levels = meter.recentLevels
        HStack(spacing: 2.5) {
            ForEach(0..<barCount, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(Color.white)
                    .frame(width: 3, height: barHeight(index: index, levels: levels))
            }
        }
        .frame(height: maxHeight)
        .animation(.easeOut(duration: 0.08), value: meter.level)
    }

    private func barHeight(index: Int, levels: [Float]) -> CGFloat {
        let minHeight: CGFloat = 3
        let center = barCount / 2
        let distance = abs(index - center)
        let sampleIndex = levels.count - 1 - distance
        let level = sampleIndex >= 0 ? CGFloat(levels[sampleIndex]) : 0
        let envelope = 1 - 0.55 * CGFloat(distance) / CGFloat(max(center, 1))
        return minHeight + (maxHeight - minHeight) * min(1, max(0, level * envelope))
    }
}

private struct IdleDots: View {
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<7, id: \.self) { _ in
                Circle()
                    .fill(Color.white.opacity(0.55))
                    .frame(width: 3, height: 3)
            }
        }
    }
}

private struct ProcessingDots: View {
    let animated: Bool

    var body: some View {
        if animated {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { context in
                dots(time: context.date.timeIntervalSinceReferenceDate)
            }
        } else {
            dots(time: nil)
        }
    }

    private func dots(time: TimeInterval?) -> some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                let wave = time.map { 0.5 + 0.5 * sin($0 * 2 * Double.pi * 1.4 - Double(index) * 0.9) } ?? 0.7
                Circle()
                    .fill(Color.white)
                    .frame(width: 5, height: 5)
                    .opacity(0.3 + 0.7 * wave)
                    .scaleEffect(0.8 + 0.3 * wave)
            }
        }
    }
}

private struct FlowBarCancelButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color.white.opacity(0.16))
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 22, height: 22)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Cancel (Esc)")
        .accessibilityLabel("Cancel dictation")
    }
}

private struct FlowBarStopButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color.white)
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(Theme.danger)
                    .frame(width: 9, height: 9)
            }
            .frame(width: 22, height: 22)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Finish and paste")
        .accessibilityLabel("Stop dictation")
    }
}

private struct FlowBarTooltip: View {
    let keyLabel: String

    var body: some View {
        Text("Click or hold \(Text(keyLabel).fontWeight(.bold)) to start dictating")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.pillFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.25), radius: 6, x: 0, y: 2)
    }
}
