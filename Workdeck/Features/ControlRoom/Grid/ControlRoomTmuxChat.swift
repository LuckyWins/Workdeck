import Foundation

/// The chat that runs in one of Workdeck's tmux sessions now (control room terminals spec §5): a pane follows the
/// tmux session, not the chat, so a `/clear` (the same process, a new chat ID) moves the pane to the new chat. `title`
/// is display-only, read from the transcript while the window is open; the descriptions and the mirror leave it out.
nonisolated struct ControlRoomTmuxChat: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let sessionName: String
    let chat: FeedChat
    /// `nil` while blank or untitled: the views say "new chat".
    let title: String?
    let status: SessionStatus
    /// The status's start.
    let since: Date
    let lastActivity: Date
    let isBlank: Bool
    /// Set while its plan limit has it stopped.
    var stop: ControlRoomChatState.Stop?

    /// What it reads as.
    var state: ControlRoomChatState { ControlRoomChatState(status, stop: stop) }
    /// A blank one of another Mac: only the pane it is in shows it.
    var isForItsPaneOnly: Bool { isBlank && MacChatID.split(sessionName) != nil }
    /// Its agent has something under way, which ends with the terminal.
    var isAtWork: Bool { state == .live(.working) || state == .live(.compacting) }

    var description: String { "ControlRoomTmuxChat(\(sessionName), \(chat.sessionID))" }

    var customMirror: Mirror {
        Mirror(self, children: [
            "sessionName": sessionName,
            "chat": chat,
            "status": status,
            "since": since,
            "lastActivity": lastActivity,
            "isBlank": isBlank,
            "stop": stop as Any,
        ], displayStyle: .struct)
    }

    /// Each tmux session's chat, blank ones included. A session with several (Codex's app-server runs every chat of a
    /// window) gives its newest by `lastEventAt`; a session `sessionName` does not place is left out.
    static func bySession(
        _ sessions: [ClaudeSession],
        titles: [String: String],
        sessionName: (ClaudeSession) -> String?
    ) -> [String: ControlRoomTmuxChat] {
        var newest: [String: ClaudeSession] = [:]
        for session in sessions {
            guard let name = sessionName(session) else { continue }
            if let current = newest[name], (current.lastEventAt, current.id) >= (session.lastEventAt, session.id) { continue }
            newest[name] = session
        }
        return newest.reduce(into: [:]) { result, entry in
            let session = entry.value
            result[entry.key] = ControlRoomTmuxChat(
                sessionName: entry.key,
                chat: ControlRoomHistory.chat(session),
                title: session.isBlank ? nil : titles[session.id],
                status: session.status,
                since: session.since,
                lastActivity: session.lastEventAt,
                isBlank: session.isBlank
            )
        }
    }
}
