// TextInserter.swift — clipboard + synthetic ⌘V insertion into the frontmost app.

import AppKit
import ApplicationServices
import CoreGraphics

@MainActor
enum TextInserter {
    enum Outcome {
        /// ⌘V was posted to the frontmost app.
        case pasted
        /// Text left on the clipboard because Accessibility is not granted.
        case copiedNeedsAccessibility
        /// Text left on the clipboard because auto-paste is turned off.
        case copied
    }

    private static let vKeyCode: CGKeyCode = 0x09
    private static let restoreDelay: Duration = .milliseconds(400)
    /// nspasteboard.org convention: clipboard managers skip transient content.
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    /// Put `text` on the general pasteboard (persistently).
    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Paste `text` into the focused field of the frontmost app, or leave it on the clipboard.
    @discardableResult
    static func insert(_ text: String, autoPaste: Bool, restoreClipboard: Bool) -> Outcome {
        guard autoPaste else {
            copy(text)
            return .copied
        }
        guard AXIsProcessTrusted() else {
            copy(text)
            return .copiedNeedsAccessibility
        }

        let pasteboard = NSPasteboard.general
        let snapshot = restoreClipboard ? snapshotItems(of: pasteboard) : nil
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if snapshot != nil {
            pasteboard.setData(Data(), forType: transientType)
        }
        let writtenChangeCount = pasteboard.changeCount

        guard postCommandV() else {
            // Could not synthesize the keystroke; keep the text available on the clipboard.
            copy(text)
            return .copiedNeedsAccessibility
        }

        if let snapshot {
            Task { @MainActor in
                try? await Task.sleep(for: restoreDelay)
                let pasteboard = NSPasteboard.general
                // Only restore if nobody (user or app) replaced our transcript in the meantime.
                guard pasteboard.changeCount == writtenChangeCount else { return }
                pasteboard.clearContents()
                if !snapshot.isEmpty {
                    pasteboard.writeObjects(snapshot)
                }
            }
        }
        return .pasted
    }

    private static func snapshotItems(of pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        var copies: [NSPasteboardItem] = []
        copies.reserveCapacity(items.count)
        for item in items {
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            copies.append(copy)
        }
        return copies
    }

    private static func postCommandV() -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        guard
            let down = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        else {
            Log.output.error("Could not create ⌘V events")
            return false
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}
