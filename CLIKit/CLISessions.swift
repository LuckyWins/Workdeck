import Foundation

/// `workdeck sessions`: the live Claude Code and Codex sessions, read without touching their event files.
enum CLISessions {
    /// Both agents' live sessions in the notch's order, as the lists show them: without those that wait for their first
    /// prompt.
    static func live(in environment: CLIEnvironment) -> [ClaudeSession] {
        open(in: environment).filter { !$0.isBlank }
    }

    /// Every session that has a chat open, in the same order. A chat resumed and not written to since is among them: what
    /// starts a chat asks here. The stores never delete or trim files and never watch (watching would create the folder);
    /// a missing folder means no sessions.
    static func open(in environment: CLIEnvironment) -> [ClaudeSession] {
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
        return (claude.sessions + claude.blankSessions + codex.sessions + codex.blankSessions).sorted(by: ClaudeSessionStore.displayOrder)
    }

    nonisolated static func lines(_ sessions: [ClaudeSession], now: Date) -> [String] {
        guard !sessions.isEmpty else { return ["No live sessions."] }
        return sessions.map { StyledLine(row($0, now: now)).plainText }
    }

    /// The account column: `codex` for a Codex session, otherwise its instance.
    nonisolated static func accountName(_ session: ClaudeSession) -> String {
        session.agent == .codex ? "codex" : (session.instance ?? ClaudeInstance.mainName)
    }

    /// One session's row: the status mark, the project (13 columns), the account (6), the status with the current
    /// step, and `✦N` running agents. `workingMark` replaces `✻` for a busy session (the view animates it); with
    /// `width`, the step is shortened so the row fits and `✦N` stays.
    nonisolated static func row(_ session: ClaudeSession, now: Date, workingMark: String = "✻",
                                accountRole: StyleRole = .plain, projectRole: StyleRole = .secondary,
                                width: Int? = nil) -> [StyledSpan] {
        let project = CLIText.truncated(CLIText.sanitized(session.projectName), to: 13)
        let account = CLIText.sanitized(accountName(session))
        let agents = session.agents.isEmpty ? "" : "✦\(session.agents.count)"
        let mark: StyledSpan
        var status: [StyledSpan]
        switch session.status {
        case .working:
            mark = StyledSpan(workingMark, .working)
            status = [StyledSpan("working", .working)]
            if var action = session.action.map(CLIText.sanitized), !action.isEmpty {
                if let width {
                    // Mark, project, account, `working · `, then `  ✦N`.
                    let used = 2 + 14 + max(6, CLIText.displayWidth(account)) + 1 + 10 + (agents.isEmpty ? 0 : 2 + CLIText.displayWidth(agents))
                    action = CLIText.truncated(action, to: max(1, width - used))
                }
                status += [StyledSpan(" · ", .dim), StyledSpan(action)]
            }
        case .compacting:
            mark = StyledSpan(workingMark, .working)
            status = [StyledSpan("compacting", .working)]
        case .waiting:
            mark = StyledSpan("◐", .waiting)
            status = [StyledSpan("waiting for you", .waiting)]
        case .idle:
            mark = StyledSpan("·", .dim)
            status = [StyledSpan("idle · " + CLIText.age(now.timeIntervalSince(session.since)), .dim)]
        }
        var spans = [
            mark,
            StyledSpan(" "),
            StyledSpan(project, projectRole),
            StyledSpan(String(repeating: " ", count: max(0, 13 - CLIText.displayWidth(project))) + " "),
            StyledSpan(account, accountRole),
            StyledSpan(String(repeating: " ", count: max(0, 6 - CLIText.displayWidth(account))) + " "),
        ] + status
        if !agents.isEmpty {
            spans += [StyledSpan("  "), StyledSpan(agents, .agents)]
        }
        return spans
    }
}
