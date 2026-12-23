import Foundation
import OSLog

/// The text Copy Diagnostics puts on the clipboard: a state snapshot and recent log lines. Never content.
enum DiagnosticsReport {
    static func text(
        appVersion: String,
        now: Date,
        settings: ClaudeCodeSettings,
        statusLineConnected: Bool,
        hooksConnected: Bool,
        sessions: [ClaudeSession],
        accounts: [String] = [],
        logLines: [String]
    ) -> String {
        var lines = [
            "Workdeck \(appVersion) — \(ISO8601DateFormatter().string(from: now))",
            "Status line: \(statusLineConnected ? "connected" : "not connected"); usage API: \(settings.fetchFromAPI ? "on" : "off")",
            "Session hooks: \(hooksConnected ? "connected" : "not connected")",
        ] + accounts + [
            "Indicator: \(settings.isEnabled ? "on" : "off"); mode: \(settings.mode.title); thresholds: \(settings.thresholds.map { "\($0)%" }.joined(separator: ", "))",
            "Keep awake: \(settings.keepAwakeWhileWorking ? "on" : "off"); finished alerts: \(settings.notifyWhenFinished ? "after \(settings.finishedAfterMinutes)m" : "off"); needs-you alerts: \(settings.notifyWhenNeedsYou ? "on" : "off")",
            "",
            "Sessions (\(sessions.count)):",
        ]
        for session in sessions {
            let agents = session.agents.map { agent in
                [agent.type, (agent.modelID ?? agent.model).map(ModelName.display), agent.isBackground ? "bg" : nil, "\(agent.steps) steps"]
                    .compactMap { $0 }
                    .joined(separator: " ")
            }
            let agentText = agents.isEmpty ? "no agents" : "\(agents.count) agent\(agents.count == 1 ? "" : "s"): \(agents.joined(separator: "; "))"
            lines.append("  \(SessionChangeLog.label(session)) \(SessionChangeLog.status(session.status)), \(agentText)")
        }
        lines += ["", "Log (last hour):"] + logLines.map { "  \($0)" }
        return lines.joined(separator: "\n")
    }

    /// This process's Workdeck log entries since `date`, as "HH:mm:ss [category] message". Takes seconds:
    /// call it off the main actor.
    nonisolated static func recentLogLines(since date: Date) -> [String] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
              let entries = try? store.getEntries(at: store.position(date: date), matching: NSPredicate(format: "subsystem == %@", WorkdeckLog.subsystem))
        else { return [] }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return entries.compactMap { $0 as? OSLogEntryLog }.map { "\(formatter.string(from: $0.date)) [\($0.category)] \($0.composedMessage)" }
    }
}

extension DiagnosticsReport {
    /// The report Copy Diagnostics copies and Send Feedback attaches: the last hour of log, read off the main thread
    /// (it takes seconds), with Claude Code's and Codex's state, whether Workdeck's tmux server runs as its launchd job
    /// (asked of tmux and launchd off the main thread too), and how many other Macs are linked.
    @MainActor
    static func recent(
        claudeCode: ClaudeCodeController, codex: CodexController, tmuxServer: TmuxServerStarter, macs: MacsController, visitors: VisitorsController
    ) async -> String {
        let since = Date().addingTimeInterval(-3600)
        async let lines = Task.detached { recentLogLines(since: since) }.value
        async let server = Task.detached { TmuxServerStarter.diagnosticsLine(tmuxServer.serverState()) }.value
        let extra = codex.diagnosticsLines + [await server]
            + MacsDiagnostics.lines(macs: macs.macs, visitors: visitors.visitors, remoteLogin: visitors.isRemoteLoginOn)
        return claudeCode.diagnosticsText(logLines: await lines, extraLines: extra)
    }
}

/// Other Macs in the report: how many and how their links are, no Mac's name, user or address (other Macs spec §11).
nonisolated enum MacsDiagnostics {
    static func lines(macs: [SeenMac], visitors: [VisitorsController.Visitor], remoteLogin: Bool?) -> [String] {
        let states = Dictionary(grouping: macs.map { state($0.status) }) { $0 }.sorted { $0.key < $1.key }.map { "\($0.value.count) \($0.key)" }
        let linked = visitors.count { $0.connectedSince != nil }
        return [
            "Macs seen from here: \(macs.count)" + (macs.isEmpty ? "" : " (\(states.joined(separator: ", ")))"),
            "Macs that see this one: \(visitors.count)" + (visitors.isEmpty ? "" : " (\(linked) connected)")
                + "; Remote Login: \(remoteLogin.map { $0 ? "on" : "off" } ?? "unknown")",
        ]
    }

    private static func state(_ status: MacStatus) -> String {
        switch status {
        case .connected: "connected"
        case .connecting: "connecting"
        case .offline(.noAnswer, _): "no answer"
        case .offline(.otherMac, _): "another Mac at its address"
        case .offline(.newInstallation, _): "Workdeck set up anew there"
        case .offline(.removedThere, _): "removed there"
        case .offline(.notRunning, _): "Workdeck not running"
        case .offline(.nobodyLoggedIn, _): "no one logged in"
        case .offline(.updateThere, _): "older Workdeck there"
        case .offline(.updateHere, _): "newer Workdeck there"
        }
    }
}
