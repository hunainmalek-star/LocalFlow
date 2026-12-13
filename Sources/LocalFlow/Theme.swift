import AppKit
import FlowEngine
import SwiftUI

/// Visual language of the hub: warm off-white canvas, white hairline cards, serif display type.
/// Light is the reference look; dark mode uses matching adaptive colours.
enum Theme {
    static let background = adaptive(light: 0xF7F6F3, dark: 0x1B1B1D)
    static let sidebar = adaptive(light: 0xF1EFEA, dark: 0x161618)
    static let card = adaptive(light: 0xFFFFFF, dark: 0x242427)
    static let border = adaptive(light: 0xE8E6E1, dark: 0x35353A)
    static let subtleFill = adaptive(light: 0xF3F1EC, dark: 0x2D2D31)
    static let selection = adaptive(light: 0xE6E3DC, dark: 0x303035)
    static let textPrimary = adaptive(light: 0x1A1A19, dark: 0xF2F2F0)
    static let textSecondary = adaptive(light: 0x6B6964, dark: 0xA4A39F)
    static let textTertiary = adaptive(light: 0x9B9891, dark: 0x76756F)
    static let accentFill = adaptive(light: 0x171717, dark: 0xF2F2F0)
    static let accentText = adaptive(light: 0xFFFFFF, dark: 0x171717)

    static let success = Color(red: 0.20, green: 0.66, blue: 0.36)
    static let warning = Color(red: 0.91, green: 0.56, blue: 0.13)
    static let danger = Color(red: 0.86, green: 0.25, blue: 0.22)
    static let pillFill = Color(red: 11 / 255, green: 11 / 255, blue: 12 / 255)

    static let cornerRadius: CGFloat = 14

    static func display(_ style: Font.TextStyle = .largeTitle) -> Font {
        .system(style, design: .serif)
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return rgb(isDark ? dark : light)
        })
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

// MARK: - Cards

struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
        return content
            .background(shape.fill(Theme.card))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
    }
}

extension View {
    /// White card with a hairline border and 14 pt corners.
    func card() -> some View { modifier(CardBackground()) }

    /// Standard page content width and padding inside the hub.
    func pageLayout() -> some View {
        self
            .padding(.horizontal, 40)
            .padding(.top, 22)
            .padding(.bottom, 40)
            .frame(maxWidth: 880, alignment: .leading)
            .frame(maxWidth: .infinity)
    }
}

struct PageHeader: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Theme.display(.largeTitle))
                .foregroundStyle(Theme.textPrimary)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Buttons

struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive, recording }
    enum Size { case regular, large }

    var kind: Kind = .primary
    var size: Size = .regular
    @Environment(\.isEnabled) var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size == .large ? 15 : 13, weight: .semibold))
            .padding(.horizontal, size == .large ? 22 : 14)
            .padding(.vertical, size == .large ? 11 : 6)
            .foregroundStyle(foreground)
            .background(Capsule(style: .continuous).fill(background))
            .overlay(Capsule(style: .continuous).strokeBorder(borderColor, lineWidth: 1))
            .contentShape(Capsule(style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.5)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }

    private var foreground: Color {
        switch kind {
        case .primary: return Theme.accentText
        case .secondary: return Theme.textPrimary
        case .destructive: return Theme.danger
        case .recording: return .white
        }
    }

    private var background: Color {
        switch kind {
        case .primary: return Theme.accentFill
        case .secondary, .destructive: return Theme.card
        case .recording: return Theme.danger
        }
    }

    private var borderColor: Color {
        switch kind {
        case .primary, .recording: return .clear
        case .secondary, .destructive: return Theme.border
        }
    }
}

/// Small borderless icon button used for row actions.
struct IconButton: View {
    let systemImage: String
    let help: String
    var tint: Color = Theme.textSecondary
    @State var isHovering = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isHovering ? Theme.selection : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { isHovering = $0 }
    }
}

// MARK: - Status helpers shared by the sidebar, settings and menu bar

enum ModelStatusText {
    static func short(_ state: ModelState, model: ParakeetModel) -> String {
        switch state {
        case .notLoaded: return "\(model.shortName) · Not loaded"
        case .downloading(let progress): return "Downloading \(percent(progress))"
        case .loading: return "Loading model…"
        case .ready: return "\(model.shortName) · Ready"
        case .failed: return "Model failed"
        }
    }

    static func detailed(_ state: ModelState, model: ParakeetModel) -> String {
        switch state {
        case .notLoaded:
            return "\(model.shortName) is not loaded yet."
        case .downloading(let progress):
            return "Downloading \(model.shortName) (~\(model.approximateSizeMB) MB) — \(percent(progress)). One-time; afterwards everything runs offline."
        case .loading:
            return "Loading \(model.shortName) onto the Neural Engine…"
        case .ready:
            return "\(model.shortName) is loaded and ready."
        case .failed(let message):
            return "Model failed to load: \(message)"
        }
    }

    static func percent(_ progress: Double) -> String {
        "\(Int((min(max(progress, 0), 1) * 100).rounded()))%"
    }
}

struct PermissionBadge: View {
    let status: PermissionStatus

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule(style: .continuous).fill(color.opacity(0.12)))
    }

    private var label: String {
        switch status {
        case .granted: return "Granted"
        case .denied: return "Not granted"
        case .notDetermined: return "Not requested"
        }
    }

    private var color: Color {
        switch status {
        case .granted: return Theme.success
        case .denied: return Theme.danger
        case .notDetermined: return Theme.warning
        }
    }
}
