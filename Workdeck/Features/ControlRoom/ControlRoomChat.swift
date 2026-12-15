import Foundation

/// One chat in Control Room's list (control room spec §4). `title` and `preview` are display-only: the title is read
/// from the transcript while the window is open, and the preview names the turn whose words the view looks up. The
/// descriptions and the mirror leave the title out.
nonisolated struct ControlRoomChat: Identifiable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let chat: FeedChat
    var title: String?
    /// The notch's state while live; `nil` once ended.
    var status: SessionStatus?
    /// Runs in Workdeck's tmux (by pane process).
    var inTmux: Bool
    var lastActivity: Date
    var preview: TurnKey?

    var id: String { chat.sessionID }

    var description: String { "ControlRoomChat(\(chat.sessionID), \(chat.agent.rawValue))" }

    var customMirror: Mirror {
        Mirror(self, children: [
            "chat": chat,
            "status": status as Any,
            "inTmux": inTmux,
            "lastActivity": lastActivity,
            "preview": preview as Any,
        ], displayStyle: .struct)
    }

    /// Live chats grouped by project: projects by their latest activity, chats likewise, newest first.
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
            if lhs.lastActivity != rhs.lastActivity { return lhs.lastActivity > rhs.lastActivity }
            return lhs.id < rhs.id
        }
    }

    /// Ended chats by their end, newest first.
    static func byEnd(_ rows: [ControlRoomChat]) -> [ControlRoomChat] {
        rows.sorted { ($0.lastActivity, $1.id) > ($1.lastActivity, $0.id) }
    }
}
