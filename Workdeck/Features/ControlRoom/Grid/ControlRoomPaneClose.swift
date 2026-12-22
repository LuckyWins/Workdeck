import Foundation

/// What the × in a pane's header does (pane close spec): a chat that is idle with an empty prompt box, alone in its
/// tmux session, ends at once; anything else asks first. Every doubt (no state, an unknown or menu screen, no capture,
/// a session not known to hold the chat alone) asks.
nonisolated enum ControlRoomPaneClose: Equatable, Sendable {
    case now
    case ask(Reason)

    nonisolated enum Reason: Equatable, Sendable {
        case working, waitingForYou, draft, unreadable
        /// In the middle of a turn that its plan limit stopped.
        case stoppedAtLimit
        /// Another pane or chat runs in the session, which ending it ends too.
        case sharedTerminal
    }

    /// `state` is what the chat reads as (`nil` when no chat is there); `shared` whether its tmux session
    /// holds another pane or chat (`nil` when that cannot be told); `screen` what the writer read from its pane (`nil`
    /// when it could not). A shared session comes first: it is the one thing ending it does that the pane may not show.
    static func decide(state: ControlRoomChatState?, shared: Bool?, screen: ChatScreen?) -> ControlRoomPaneClose {
        if shared == true { return .ask(.sharedTerminal) }
        switch state {
        case .live(.working)?, .live(.compacting)?: return .ask(.working)
        case .stopped?: return .ask(.stoppedAtLimit)
        case .live(.waiting)?: return .ask(.waitingForYou)
        case .live(.idle)?: break
        case .ended?, nil: return .ask(.unreadable)
        }
        guard shared == false else { return .ask(.unreadable) }
        switch screen {
        case .promptEmpty?: return .now
        case .promptWithDraft?: return .ask(.draft)
        default: return .ask(.unreadable)
        }
    }
}
