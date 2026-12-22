import Foundation

/// What a chat reads as wherever Control Room says it: its pane's header, its row and ring, the feed, the pickers, the
/// question before its terminal ends, and for VoiceOver. That is its session's status, but for a chat its plan limit
/// stopped (dialogs spec §5): Claude Code sends no event as it stops there, so its status goes on saying that it works.
/// The rows hold what was worked out (`stop`), so all of them ask the same.
nonisolated enum ControlRoomChatState: Equatable, Sendable {
    case live(SessionStatus)
    /// Its plan limit stopped it, and nothing came of it since.
    case stopped(Stop)
    case ended

    enum Stop: Equatable, Sendable {
        case atLimit
        /// The limit is over, and the chat does not go on by itself.
        case afterLimit
    }

    /// A chat at its limit works on until nothing came of it for this long: a call may still run.
    static let silence: TimeInterval = 30

    /// `status`: `nil` once the chat ended.
    init(_ status: SessionStatus?, stop: Stop?) {
        self = status.map { status in stop.map(Self.stopped) ?? .live(status) } ?? .ended
    }

    /// How a limit stopped `session`: the one it is at, else one before that did (`stoppedAt`: its last event then). One
    /// that waits for you, or is idle, reads so at a limit too. Its next event brings it back at once.
    static func stop(of session: ClaudeSession, at limit: ChatLimit?, stoppedAt: Date?, now: Date) -> Stop? {
        switch session.status {
        case .waiting, .idle: return nil
        case .working, .compacting: break
        }
        if limit != nil, now.timeIntervalSince(session.lastEventAt) >= silence { return .atLimit }
        return stoppedAt == session.lastEventAt ? .afterLimit : nil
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

    /// "working", "waiting for you", "limit", "stopped", "ended".
    var word: String {
        switch self {
        case let .live(status): SessionsText.statusText(status)
        case .stopped(.atLimit): ControlRoomText.limitMark
        case .stopped(.afterLimit): ControlRoomText.stoppedAfterLimit
        case .ended: ControlRoomText.ended.lowercased()
        }
    }
}
