import Foundation

/// One chat in Control Room's list (control room spec §4). `title` and `preview` are display-only: the title is read
/// from the transcript while the window is open, and the preview names the turn whose words the view looks up. The
/// descriptions and the mirror leave the title out.
nonisolated struct ControlRoomChat: Identifiable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let chat: FeedChat
    var title: String?
    /// The notch's state while live; `nil` once ended.
    var status: SessionStatus?
    /// The name of the Workdeck tmux session it runs in (by pane process); `nil` when it does not.
    var tmuxSession: String?
    var lastActivity: Date
    var preview: TurnKey?
    /// Set while its plan limit has it stopped.
    var stop: ControlRoomChatState.Stop?
    /// The short name of the other Mac it is on, and what it does there. For the screen only, as the title.
    var macName: String?
    /// The computer's own.
    var macFullName: String?
    var macIcon = MacIcon.display
    var step: String?
    /// Without a message since its start, a `/clear` or a resume: in the list only (`ControlRoomController.blank`).
    var isBlank = false
    /// It never had one, as far as is known: "new chat". One that was resumed has the title of what it said before.
    var isNew: Bool { isBlank && title == nil }

    var id: String { chat.sessionID }

    /// What it reads as.
    var state: ControlRoomChatState { ControlRoomChatState(status, stop: stop) }

    var inTmux: Bool { tmuxSession != nil }

    var description: String { "ControlRoomChat(\(chat.sessionID), \(chat.agent.rawValue))" }

    var customMirror: Mirror {
        Mirror(self, children: [
            "chat": chat,
            "status": status as Any,
            "tmuxSession": tmuxSession as Any,
            "lastActivity": lastActivity,
            "preview": preview as Any,
            "stop": stop as Any,
            "isBlank": isBlank,
        ], displayStyle: .struct)
    }

    /// Live chats' rows, grouped. A blank one of another Mac has no title, whatever that Mac says.
    static func live(
        _ sessions: [ClaudeSession],
        chats: [String: FeedChat],
        titles: [String: String],
        previews: [String: TurnKey],
        tmuxSession: (ClaudeSession) -> String?
    ) -> [ControlRoomChat] {
        grouped(sessions.map { session in
            ControlRoomChat(
                chat: chats[session.id] ?? ControlRoomHistory.chat(session),
                title: session.isBlank && MacChatID.split(session.id) != nil ? nil : titles[session.id],
                status: session.status,
                tmuxSession: tmuxSession(session),
                lastActivity: session.lastEventAt,
                preview: previews[session.id],
                isBlank: session.isBlank
            )
        })
    }

    /// The ended chats' rows: held sessions that are not live, did something, and were active `since`; by their end.
    static func ended(
        _ summaries: [String: HeldEvents.Summary],
        live: Set<String>,
        chats: [String: FeedChat],
        titles: [String: String],
        previews: [String: TurnKey],
        since: Date
    ) -> [ControlRoomChat] {
        byEnd(summaries.compactMap { id, summary in
            guard !live.contains(id), summary.hasActivity, summary.last >= since, let chat = chats[id] else { return nil }
            return ControlRoomChat(chat: chat, title: titles[id], status: nil, tmuxSession: nil, lastActivity: summary.last, preview: previews[id])
        })
    }

    /// Each chat's newest turn with words read: its row's preview.
    static func previews(_ keys: some Sequence<TurnKey>) -> [String: TurnKey] {
        var previews: [String: TurnKey] = [:]
        for key in keys where key.end > previews[key.sessionID]?.end ?? .distantPast {
            previews[key.sessionID] = key
        }
        return previews
    }

    /// Live chats grouped by project: projects by their latest activity, chats likewise, newest first, the blank ones last.
    static func grouped(_ rows: [ControlRoomChat]) -> [ControlRoomChat] {
        var latest: [String: Date] = [:]
        for row in rows {
            latest[row.chat.project] = max(latest[row.chat.project] ?? .distantPast, row.lastActivity)
        }
        return rows.sorted { lhs, rhs in
            let left = latest[lhs.chat.project] ?? .distantPast
            let right = latest[rhs.chat.project] ?? .distantPast
            if left != right { return left > right }
            if lhs.chat.project != rhs.chat.project { return lhs.chat.project < rhs.chat.project }
            if lhs.isBlank != rhs.isBlank { return rhs.isBlank }
            if lhs.lastActivity != rhs.lastActivity { return lhs.lastActivity > rhs.lastActivity }
            return lhs.id < rhs.id
        }
    }

    /// Ended chats by their end, newest first.
    static func byEnd(_ rows: [ControlRoomChat]) -> [ControlRoomChat] {
        rows.sorted { ($0.lastActivity, $1.id) > ($1.lastActivity, $0.id) }
    }
}
