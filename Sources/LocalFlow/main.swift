// Entry point.
//   LocalFlow                                         → menu bar + hub app
//   LocalFlow --transcribe-file <path> [--model v2|v3] → headless file transcription
//   LocalFlow --mic-test <seconds> [--model v2|v3]     → headless microphone capture + transcription

import AppKit
import FlowEngine
import Foundation

private func failAndExit(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ERROR: \(message)\n".utf8))
    exit(1)
}

/// Value following `flag`, if the flag is present.
private func argumentValue(_ flag: String, in arguments: [String]) -> String?? {
    guard let index = arguments.firstIndex(of: flag) else { return nil }
    let valueIndex = arguments.index(after: index)
    return .some(valueIndex < arguments.endIndex ? arguments[valueIndex] : nil)
}

private func requestedModel(in arguments: [String]) -> ParakeetModel {
    guard let value = argumentValue("--model", in: arguments) else { return .v2English }
    guard let raw = value, let model = ParakeetModel(rawValue: raw) else {
        failAndExit("--model expects one of: \(ParakeetModel.allCases.map(\.rawValue).joined(separator: ", "))")
    }
    return model
}

/// Runs a diagnostic without any UI, keeping the main run loop alive so main-actor and
/// run-loop based work inside the engine keeps flowing, then exits with the result.
private func runHeadless(_ work: @escaping @Sendable () async throws -> String) -> Never {
    Task {
        do {
            let text = try await work()
            print("TRANSCRIPT: \(text)")
            exit(0)
        } catch {
            failAndExit("\(error)")
        }
    }
    RunLoop.main.add(NSMachPort(), forMode: .default)
    while true {
        RunLoop.main.run(mode: .default, before: .distantFuture)
    }
}

let arguments = CommandLine.arguments

if let fileArgument = argumentValue("--transcribe-file", in: arguments) {
    guard let path = fileArgument else { failAndExit("--transcribe-file expects a path") }
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    let model = requestedModel(in: arguments)
    runHeadless { try await FlowDiagnostics.transcribeFile(url, model: model) }
} else if let secondsArgument = argumentValue("--mic-test", in: arguments) {
    guard let raw = secondsArgument, let seconds = Double(raw), seconds > 0 else {
        failAndExit("--mic-test expects a positive number of seconds")
    }
    let model = requestedModel(in: arguments)
    runHeadless { try await FlowDiagnostics.recordAndTranscribe(seconds: seconds, model: model) }
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
