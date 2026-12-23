import Foundation

/// `workdeck end ID [--yes]` (end chat spec): ends a chat that runs in Workdeck's tmux, without the app, whose stores see
/// its process go. Without `--yes` it only tells what ends. A chat that has ended already is no failure.
enum CLIEnd {
    static func run(id: String, yes: Bool, environment: CLIEnvironment, launcher: ClaudeLaunching, appLink: (any AppLinking)? = nil,
                    streams: CLIStreams = .standard) async -> CLIResult {
        // The ID of no chat, and no lock's name.
        guard WorkdeckTmux.sessionName(forChat: id) != nil else { return unknown(id) }
        let lock: ChatStartLock
        switch ChatStartLocks(supportDirectory: environment.paths.supportDirectory).take(id) {
        case .taken(let taken): lock = taken
        case .busy: return refusal(ChatEnd.isStarting)
        // Whether it is being started cannot be told.
        case .unavailable: return refusal(ChatEnd.failed)
        }
        defer { lock.release() }
        let runner = CLIResume.tmuxRunner(environment, launcher: launcher, appLink: appLink, streams: streams)
        let live = CLISessions.open(in: environment)
        // Without tmux nothing runs there; `nil` when it did not answer.
        let panes = runner.map { $0.answeredSessions() } ?? []
        guard let session = live.first(where: { $0.id == id && $0.agent == .claudeCode }) else {
            guard let panes else { return refusal(ChatEnd.noAnswer) }
            if let message = unreported(id, live: live, panes: panes, environment: environment) { return refusal(message) }
            return await chat(id, in: environment) == nil ? unknown(id) : CLIResult(out: "", err: "", code: 0)
        }
        guard let runner, let end = panes.flatMap({ ChatEnd.of(id, live: live, panes: $0, parentPID: environment.parentPID) }) else {
            let host = CLIText.sanitized(session.hostName)
            guard session.termProgram == "tmux" else { return refusal("This chat is open in \(host) on this Mac. End it there.") }
            // It says itself that it runs in some tmux: the user's own only when ours answered without it.
            guard panes != nil else { return refusal(ChatEnd.failed) }
            return refusal(runner?.serverAnswers() == true
                ? "This chat is open in another tmux on this Mac. End it there."
                : "This chat is open in tmux on this Mac. Workdeck's own did not answer, so it cannot tell which one. End it there.")
        }
        guard yes else { return await question(end, environment: environment) }
        switch await runner.end(end, live: { CLISessions.open(in: environment) }, parentPID: environment.parentPID) {
        case .ended, .hadEnded: return CLIResult(out: "", err: "", code: 0)
        case .askAgain(let now): return await question(now, environment: environment)
        case .notEnded(let message): return refusal(message)
        }
    }

    /// What would end, with the chat's title on a terminal only.
    private static func question(_ end: ChatEnd, environment: CLIEnvironment) async -> CLIResult {
        let title = environment.isErrorTerminal ? await chat(end.chat, in: environment).map(CLIChats.displayTitle) : nil
        let lines = [ChatEnd.title, title, end.text, "Run workdeck end \(end.chat) --yes to end it."]
        return refusal(lines.compactMap { $0 }.joined(separator: "\n"))
    }

    /// How long a chat may take to tell of itself, as the Chats window waits for one.
    private static let reportWait: TimeInterval = 30

    /// What is said when a session named for the chat runs none that is known; `nil` without one. Its `claude` has not told
    /// of itself yet, or never will: its account has no session hooks, or a pane split beside it outlived the chat.
    private static func unreported(_ id: String, live: [ClaudeSession], panes: [TmuxSession], environment: CLIEnvironment) -> String? {
        let known = Set(live.compactMap { WorkdeckTmux.sessionName(runningProcess: $0.pid, parent: environment.parentPID, in: panes) })
        let unknown = panes.filter { WorkdeckTmux.isSessionName($0.name, forChat: id) && !known.contains($0.name) }
        guard let first = unknown.first else { return nil }
        let isNew = unknown.contains { pane in
            guard let started = pane.panePID.flatMap(environment.liveness.startTime) else { return false }
            return environment.now().timeIntervalSince(started) < reportWait
        }
        return isNew ? ChatEnd.isStarting : "Something still runs in the chat's terminal, and Workdeck cannot tell whether it is the chat. "
            + "Look there: workdeck attach --session \(first.name)"
    }

    private static func chat(_ id: String, in environment: CLIEnvironment) async -> ChatSummary? {
        let instances = ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home).instances
        let links = ChatLinkStore(defaults: environment.appDefaults).links
        return await ChatIndex().scan(instances, links: links).first { $0.id == id }
    }

    private static func unknown(_ id: String) -> CLIResult {
        refusal("No chat with ID \"\(CLIText.sanitized(id))\".")
    }

    private static func refusal(_ message: String) -> CLIResult {
        CLIResult(out: "", err: message + "\n", code: 1)
    }
}
