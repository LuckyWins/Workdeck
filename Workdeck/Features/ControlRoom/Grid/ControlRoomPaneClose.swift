import Foundation

/// What the × in a pane's header does (pane close spec): a chat that is idle with an empty prompt box ends at once,
/// anything else asks first. Every doubt (no state, an unknown or menu screen, no capture) asks.
nonisolated enum ControlRoomPaneClose: Equatable, Sendable {
    case now
    case ask(Reason)

    nonisolated enum Reason: Equatable, Sendable {
        case working, waitingForYou, draft, unreadable
    }

    /// `status` is the chat's state as the list shows it (`nil` when it has none); `screen` what the writer read from
    /// its pane (`nil` when it could not).
    static func decide(status: SessionStatus?, screen: ChatScreen?) -> ControlRoomPaneClose {
        switch status {
        case .working?, .compacting?: return .ask(.working)
        case .waiting?: return .ask(.waitingForYou)
        case .idle?: break
        case nil: return .ask(.unreadable)
        }
        switch screen {
        case .promptEmpty?: return .now
        case .promptWithDraft?: return .ask(.draft)
        default: return .ask(.unreadable)
        }
    }
}
