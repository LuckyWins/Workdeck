import Foundation

/// What a list row dragged onto a pane carries, as plain text: what names the chat, and nothing else of it.
nonisolated enum ControlRoomDragPayload: Equatable, Sendable {
    /// A live chat, by the name of its session in Workdeck's tmux.
    case session(String)
    /// A chat that ended, by its session ID.
    case ended(String)

    /// tmux allows no colon in a session's name, so none reads as an ended chat.
    private static let endedMark = "ended-chat:"

    init(_ text: String) {
        self = text.hasPrefix(Self.endedMark) ? .ended(String(text.dropFirst(Self.endedMark.count))) : .session(text)
    }

    var text: String {
        switch self {
        case let .session(name): name
        case let .ended(id): Self.endedMark + id
        }
    }
}
