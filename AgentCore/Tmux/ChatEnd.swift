import Foundation

/// Ending a chat that runs in Workdeck's tmux, from the Chats window or `workdeck`: what the question is about, its words,
/// and whether what it said still holds when it is answered. Ending closes the chat's whole tmux session.
nonisolated struct ChatEnd: Equatable, Sendable {
    /// The chat's ID.
    let chat: String
    let session: String
    let process: Int32
    let state: SessionStatus
    /// Another pane or chat runs in the session, and ends with it.
    let isShared: Bool

    /// `nil` when the chat does not run in Workdeck's tmux. `live` holds every session known, so that another chat in the
    /// same terminal is seen.
    static func of(_ chat: String, live: [ClaudeSession], panes: [TmuxSession], parentPID: (Int32) -> Int32?) -> ChatEnd? {
        func tmuxSession(of session: ClaudeSession) -> String? {
            WorkdeckTmux.sessionName(runningProcess: session.pid, parent: parentPID, in: panes)
        }
        for session in live where session.isChat(chat) {
            guard let process = session.pid, let name = tmuxSession(of: session) else { continue }
            let hasOthers = live.contains { !$0.isChat(chat) && tmuxSession(of: $0) == name }
            return ChatEnd(chat: chat, session: name, process: process, state: session.status,
                           isShared: hasOthers || panes.count { $0.name == name } > 1)
        }
        return nil
    }

    enum Recheck: Equatable, Sendable {
        /// The chat still runs there, in the session of this name now.
        case go(session: String)
        /// More would be lost than the question said, which a chat that became quieter does not: it is asked anew.
        case askAgain(ChatEnd)
        case hasEnded
        /// The chat goes on elsewhere, or its process runs another one (after `/clear`).
        case movedOn
        /// tmux did not say what runs there.
        case unknown
    }

    /// Looks again as the question is answered. The chat is found by its process, never by the session's name. `panes` is a
    /// listing made now, `nil` when it failed.
    func recheck(live: [ClaudeSession], panes: [TmuxSession]?, parentPID: (Int32) -> Int32?) -> Recheck {
        if let panes, let now = Self.of(chat, live: live, panes: panes, parentPID: parentPID), now.process == process {
            let losesMore = (now.isShared && !isShared) || now.state.isBusier(than: state)
            return losesMore ? .askAgain(now) : .go(session: now.session)
        }
        // A process that has just gone can still be listed as live; it has no parent any more.
        let runs = live.contains { $0.pid == process } && parentPID(process) != nil
        guard runs || live.contains(where: { $0.isChat(chat) && $0.pid != process }) else { return .hasEnded }
        return panes == nil ? .unknown : .movedOn
    }

    // MARK: Words

    static let title = "End this chat?"
    static let confirm = "End Chat"
    static let cancel = "Cancel"
    static let isStarting = "It is just starting. Try again in a moment."
    static let hasMovedOn = "The chat is no longer in that terminal."
    static let failed = "tmux could not end the chat."
    /// Said by the command, which has no list to show whether the chat runs.
    static let noAnswer = "tmux did not answer, so it is not known whether the chat runs."

    var text: String {
        var sentences: [String] = []
        switch state {
        case .working, .compacting: sentences.append("It is working. What it is doing stops.")
        case .waiting: sentences.append("It is waiting for your answer.")
        case .idle: break
        }
        if isShared { sentences.append("Another pane or chat runs in the same terminal and ends too.") }
        sentences.append("Text typed in it and not sent is lost. The chat stays in Chats, and you can continue it.")
        return sentences.joined(separator: " ")
    }
}

/// The question about ending `chat`, whose title is drawn and nothing else.
nonisolated struct ChatEndQuestion: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    var chat: ChatSummary
    var end: ChatEnd

    var description: String { "ChatEndQuestion(\(end.chat))" }
    var customMirror: Mirror { Mirror(self, children: ["end": end], displayStyle: .struct) }
}

private extension SessionStatus {
    /// Idle, waiting, at work: the question says more of each than of the one before.
    nonisolated func isBusier(than other: SessionStatus) -> Bool { load > other.load }

    private nonisolated var load: Int {
        switch self {
        case .idle: 0
        case .waiting: 1
        case .working, .compacting: 2
        }
    }
}

private extension ClaudeSession {
    /// Codex's chats are not ended this way.
    nonisolated func isChat(_ id: String) -> Bool { self.id == id && agent == .claudeCode }
}
