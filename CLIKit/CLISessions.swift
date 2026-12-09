import Foundation

/// `workdeck sessions`: the live Claude Code and Codex sessions, read without touching their event files.
enum CLISessions {
    /// Both agents' live sessions in the notch's order. The stores never delete or trim files and never watch
    /// (watching would create the folder); a missing folder means no sessions.
    static func live(in environment: CLIEnvironment) -> [ClaudeSession] {
        let claude = ClaudeSessionStore(
            directory: environment.sessionsDirectory,
            liveness: environment.liveness,
            interrupts: TranscriptInterruptReader.standard(home: environment.home),
            ownsFiles: false,
            clock: environment.now
        )
        let codex = ClaudeSessionStore(
            directory: environment.codexSessionsDirectory,
            liveness: environment.liveness,
            agent: .codex,
            oneSessionPerProcess: false,
            ownsFiles: false,
            clock: environment.now
        )
        claude.reload()
        codex.reload()
        return (claude.sessions + codex.sessions).sorted(by: ClaudeSessionStore.displayOrder)
    }

    nonisolated static func lines(_ sessions: [ClaudeSession], now: Date) -> [String] {
        guard !sessions.isEmpty else { return ["No live sessions."] }
        return sessions.map { line($0, now: now) }
    }

    private nonisolated static func line(_ session: ClaudeSession, now: Date) -> String {
        let mark: String
        var status: String
        switch session.status {
        case .working:
            mark = "✻"
            status = "working"
            if let action = session.action.map(CLIText.sanitized), !action.isEmpty {
                status += " · " + action
            }
        case .compacting:
            mark = "✻"
            status = "compacting"
        case .waiting:
            mark = "◐"
            status = "waiting for you"
        case .idle:
            mark = "·"
            status = "idle · " + CLIText.age(now.timeIntervalSince(session.since))
        }
        let account = session.agent == .codex ? "codex" : (session.instance ?? "main")
        var text = [
            mark,
            CLIText.padded(CLIText.truncated(CLIText.sanitized(session.projectName), to: 13), to: 13),
            CLIText.padded(CLIText.sanitized(account), to: 6),
            status,
        ].joined(separator: " ")
        if !session.agents.isEmpty { text += "  ✦\(session.agents.count)" }
        return text
    }
}
