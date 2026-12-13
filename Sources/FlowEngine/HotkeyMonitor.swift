// HotkeyMonitor.swift — detects press/release of a modifier-only hotkey and the Escape key, system-wide.

import AppKit

/// Global monitors need Accessibility trust; local monitors cover events while LocalFlow is frontmost.
/// Reports edges only (a press is reported once until the matching release).
@MainActor
final class HotkeyMonitor {
    var onPress: (@MainActor () -> Void)?
    var onRelease: (@MainActor () -> Void)?
    var onEscape: (@MainActor () -> Void)?
    /// Any non-Escape keyDown (e.g. fn+arrow) — lets the engine detect the hotkey used as a modifier.
    var onOtherKey: (@MainActor () -> Void)?

    private(set) var hotkey: DictationHotkey
    private(set) var isPressed = false
    private var monitors: [Any] = []

    private static let escapeKeyCode: UInt16 = 53

    // Device-dependent modifier bits (IOKit NX_DEVICE*KEYMASK) — distinguish right-side keys
    // from their left-side twins, which share the device-independent flag.
    private static let rightControlMask: UInt = 0x0000_2000
    private static let rightCommandMask: UInt = 0x0000_0010
    private static let rightOptionMask: UInt = 0x0000_0040

    init(hotkey: DictationHotkey) {
        self.hotkey = hotkey
    }

    func install() {
        removeMonitors()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        // Monitor handlers are delivered on the main thread.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.handle(event)
            }
        }) {
            monitors.append(global)
        } else {
            Log.hotkey.error("Global event monitor could not be installed")
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.handle(event)
            }
            return event
        }) {
            monitors.append(local)
        }
    }

    func setHotkey(_ hotkey: DictationHotkey) {
        guard hotkey != self.hotkey else { return }
        self.hotkey = hotkey
        if isPressed {
            isPressed = false
            onRelease?()
        }
        install()
    }

    func removeMonitors() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
    }

    func handle(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            guard event.keyCode == hotkey.keyCode else { return }
            let down = isHotkeyDown(event.modifierFlags)
            if down, !isPressed {
                isPressed = true
                onPress?()
            } else if !down, isPressed {
                isPressed = false
                onRelease?()
            }
        case .keyDown:
            if event.keyCode == Self.escapeKeyCode {
                if !event.isARepeat { onEscape?() }
            } else {
                onOtherKey?()
            }
        default:
            break
        }
    }

    private func isHotkeyDown(_ flags: NSEvent.ModifierFlags) -> Bool {
        let raw = flags.rawValue
        switch hotkey {
        case .fn: return flags.contains(.function)
        case .rightOption: return raw & Self.rightOptionMask != 0
        case .rightCommand: return raw & Self.rightCommandMask != 0
        case .rightControl: return raw & Self.rightControlMask != 0
        }
    }
}
