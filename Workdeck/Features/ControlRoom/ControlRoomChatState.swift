import Foundation

/// What a chat reads as wherever Control Room says it: its pane's header, its row and ring, the feed, the pickers, the
/// question before its terminal ends, and for VoiceOver. That is its session's status, but for a chat its plan limit
/// stopped (dialogs spec §5): Claude Code sends no event as it stops there, so its status goes on saying that it works.
/// The rows hold what was worked out (`isStopped`), so all of them ask the same.
nonisolated enum ControlRoomChatState: Equatable, Sendable {
    case live(SessionStatus)
    /// At its plan limit, and silent since.
    case stopped
    case ended

    /// A chat at its limit works on until nothing came of it for this long: a call may still run.
    static let silence: TimeInterval = 30

    /// `status`: `nil` once the chat ended; `isStopped`: `stops` for its session.
    init(_ status: SessionStatus?, isStopped: Bool) {
        self = status.map { isStopped ? .stopped : .live($0) } ?? .ended
    }

    /// Whether the limit it is at stopped `session`: one that waits for you, or is idle, reads so there too. Its next event
    /// brings it back at once.
    static func stops(_ session: ClaudeSession, at limit: ChatLimit?, now: Date) -> Bool {
        guard limit != nil, now.timeIntervalSince(session.lastEventAt) >= silence else { return false }
        return switch session.status {
        case .working, .compacting: true
        case .waiting, .idle: false
        }
    }

    var isWorking: Bool { self == .live(.working) }

    /// The ring around its avatar; `nil`: none. A stopped chat's is an idle one's, gray and still.
    var ring: SessionStatus? {
        switch self {
        case let .live(status): status
        case .stopped: .idle
        case .ended: nil
        }
    }

    /// "working", "waiting for you", "limit", "ended".
    var word: String {
        switch self {
        case let .live(status): SessionsText.statusText(status)
        case .stopped: ControlRoomText.limitMark
        case .ended: ControlRoomText.ended.lowercased()
        }
    }
}
