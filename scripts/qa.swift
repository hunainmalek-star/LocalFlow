// Sends a QA command to a LocalFlow instance launched with LOCALFLOW_QA=1.
// Usage: swift scripts/qa.swift <command>   e.g. toggle-history | stop | cancel | page:settings | snapshot:home | stats
import Foundation

let command = CommandLine.arguments.dropFirst().first ?? "stats"
DistributedNotificationCenter.default().postNotificationName(
    Notification.Name("com.local.localflow.qa"), object: command, userInfo: nil, deliverImmediately: true)
