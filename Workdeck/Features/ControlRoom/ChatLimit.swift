import Foundation

/// A chat at its account's plan limit (dialogs spec §5).
nonisolated struct ChatLimit: Equatable, Sendable {
    /// From this share of a window on it may be the one that stopped a chat: the weekly one often does at 98–99 %.
    static let nearlyFullPercent: Double = 90

    /// The account's name; `main` is the main one.
    var account: String
    /// The window that is full and when it starts again, as the account's usage says; `nil` when it does not tell.
    var window: UsageWindowKind?
    var resetsAt: Date?
    /// The chat's turn had not ended.
    var stoppedMidTask: Bool

    /// The limit `session` is at: its account's window that reads full, else what `mark` was about; `nil` when it is at
    /// none. A mark means a turn cut short, also once it ended and only the next window holds the chat: a chat that
    /// went on has no mark any more.
    static func of(_ session: ClaudeSession, windows: [UsageWindow], mark: LimitMark?, now: Date) -> ChatLimit? {
        // Of two full windows, the one that holds the chat longer.
        let full = windows.filter { $0.usedPercent >= AccountChoice.fullPercent && $0.resetsAt > now }.max { $0.resetsAt < $1.resetsAt }
        guard full != nil || mark?.hasEnded == false else { return nil }
        let window = full ?? mark?.window
        return ChatLimit(
            account: session.instance ?? ClaudeInstance.mainName, window: window?.kind, resetsAt: window?.resetsAt,
            stoppedMidTask: mark != nil || isMidTurn(session)
        )
    }

    /// Whether a limit may be what a silent chat waits at: a window of its account is nearly full.
    static func isNear(_ windows: [UsageWindow], now: Date) -> Bool {
        windows.contains { $0.usedPercent >= nearlyFullPercent && $0.resetsAt > now }
    }

    private static func isMidTurn(_ session: ClaudeSession) -> Bool {
        switch session.status {
        case .working, .waiting: true
        case .compacting: session.statusBeforeCompact != .idle
        case .idle: false
        }
    }
}

/// What said that a chat reached its limit besides its account's usage: a `rate_limit` failure or the line on its
/// screen. It holds until the chat moves (the caller drops it) or the window it was about resets.
nonisolated struct LimitMark: Equatable, Sendable {
    let at: Date
    /// The window it is about, as last read: once that starts again, the account's usage no longer says which it was.
    private(set) var window: UsageWindow?
    private(set) var hasEnded = false

    init(at: Date) {
        self.at = at
    }

    /// Takes the account's usage as it is now. A mark that ended stays ended.
    mutating func update(windows: [UsageWindow], now: Date) {
        guard !hasEnded else { return }
        // The fullest that ran at the time; of two alike, the longer.
        let nearest = windows.filter { $0.usedPercent >= ChatLimit.nearlyFullPercent && ran($0) }
            .max { ($0.usedPercent, $0.resetsAt) < ($1.usedPercent, $1.resetsAt) }
        // Another window that fills later, or is all that is left once this one reset, did not stop the chat.
        if let nearest, nearest.usedPercent >= window?.usedPercent ?? 0 {
            window = nearest
        }
        hasEnded = window.map { $0.resetsAt <= now } ?? isOverUnexplained(windows, now: now)
    }

    /// No window read so far was nearly full: the usage was read too long before. The mark is over once the 5-hour window
    /// of the time is, or, when that is not reported any more, 5 hours later while the week has room.
    private func isOverUnexplained(_ windows: [UsageWindow], now: Date) -> Bool {
        if let fiveHour = windows.first(where: { $0.kind == .fiveHour }),
           start(of: fiveHour) > at || (ran(fiveHour) && fiveHour.resetsAt <= now) {
            return true
        }
        return windows.contains { $0.kind == .sevenDay && ran($0) } && now >= at.addingTimeInterval(UsageWindowKind.fiveHour.duration)
    }

    /// Whether the window's period held the mark.
    private func ran(_ window: UsageWindow) -> Bool {
        start(of: window) <= at && at < window.resetsAt
    }

    /// Reset times of one period differ by minutes between their sources.
    private func start(of window: UsageWindow) -> Date {
        window.resetsAt.addingTimeInterval(-window.kind.duration - UsageSnapshot.samePeriodTolerance)
    }
}
