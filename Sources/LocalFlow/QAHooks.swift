// QAHooks.swift — developer QA hooks, active only when launched with LOCALFLOW_QA=1.
// Lets scripts/qa.swift drive the real app (start/stop/cancel dictation, switch hub pages, snapshot
// windows) through distributed notifications and logs engine state transitions to stdout.

import AppKit
import Combine
import FlowEngine

@MainActor
enum QAHooks {
    static let notificationName = Notification.Name("com.local.localflow.qa")
    private static var cancellables = Set<AnyCancellable>()
    private static var observer: NSObjectProtocol?
    private static let outputDirectory = URL(fileURLWithPath: "/tmp/localflow-qa", isDirectory: true)
    private static let clock = Date()

    static var isEnabled: Bool { ProcessInfo.processInfo.environment["LOCALFLOW_QA"] == "1" }

    static func install(engine: FlowEngine, showPage: @escaping (HubPage) -> Void) {
        guard isEnabled, observer == nil else { return }
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        engine.$phase.removeDuplicates().sink { log("phase \($0)") }.store(in: &cancellables)
        engine.$modelState.removeDuplicates().sink { log("model \($0)") }.store(in: &cancellables)
        engine.$notice.removeDuplicates().sink { log("notice \($0 ?? "nil")") }.store(in: &cancellables)
        engine.$history.map(\.first).removeDuplicates().sink { entry in
            guard let entry else { return }
            log(String(format: "transcript audio=%.2fs inference=%.3fs text=%@",
                       entry.audioDuration, entry.processingTime, entry.text))
        }.store(in: &cancellables)

        observer = DistributedNotificationCenter.default().addObserver(
            forName: notificationName, object: nil, queue: .main
        ) { note in
            let command = note.object as? String ?? ""
            MainActor.assumeIsolated { handle(command, engine: engine, showPage: showPage) }
        }
        log("QA hooks installed")
    }

    private static func handle(_ command: String, engine: FlowEngine, showPage: (HubPage) -> Void) {
        log("command \(command)")
        let parts = command.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts.first {
        case "toggle-history": engine.toggleRecording(target: .historyOnly)
        case "toggle-front": engine.toggleRecording(target: .frontmostApp)
        case "start-ptt": engine.startRecording(mode: .pushToTalk, target: .frontmostApp)
        case "stop": engine.stopRecording()
        case "cancel": engine.cancelRecording()
        case "page":
            if parts.count > 1, let page = HubPage(rawValue: parts[1]) { showPage(page) }
        case "snapshot": snapshot(label: parts.count > 1 ? parts[1] : "snap")
        case "model":
            if parts.count > 1, let model = ParakeetModel(rawValue: parts[1]) { engine.settings.model = model }
        case "dict":
            let pair = parts.count > 1 ? parts[1].split(separator: "=", maxSplits: 1).map(String.init) : []
            if pair.count == 2 { engine.settings.dictionary.append(DictionaryEntry(spoken: pair[0], written: pair[1])) }
        case "stats":
            let rss = residentMemoryMB()
            log(String(format: "rss=%.1fMB history=%d", rss, engine.history.count))
        default: log("unknown command")
        }
    }

    /// CGWindowListCreateImage is obsoleted in the macOS 15 SDK but still exported; a process may always
    /// capture its own windows, so this needs no Screen Recording permission. Resolved at runtime.
    private typealias WindowImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private static let windowImage: WindowImageFn? = {
        guard let handle = dlopen(nil, RTLD_NOW), let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(symbol, to: WindowImageFn.self)
    }()

    private static func snapshot(label: String) {
        guard let windowImage else { return log("CGWindowListCreateImage unavailable") }
        let windows = NSApp.windows.filter {
            $0.isVisible && $0.windowNumber > 0 && ($0 is NSPanel || $0.styleMask.contains(.titled))
        }
        for window in windows {
            // kCGWindowListOptionIncludingWindow = 8; boundsIgnoreFraming (1) | bestResolution (8).
            let number = UInt32(truncatingIfNeeded: window.windowNumber)
            guard let image = windowImage(.null, 8, number, 1 | 8)?.takeRetainedValue() else {
                log("capture failed for window \(window.windowNumber)")
                continue
            }
            let name = window is NSPanel ? "flowbar" : (window.title.isEmpty ? "window\(window.windowNumber)" : "hub")
            let url = outputDirectory.appendingPathComponent("\(label)-\(name).png")
            if let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                try? data.write(to: url)
                log("wrote \(url.path)")
            }
        }
    }

    private static func residentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : -1
    }

    private static func log(_ message: String) {
        print(String(format: "[QA %8.3f] ", Date().timeIntervalSince(clock)) + message)
        fflush(stdout)
    }
}
