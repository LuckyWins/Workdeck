import Foundation

/// A chat at its account's plan limit (dialogs spec §5).
nonisolated struct ChatLimit: Hashable, Sendable {
    /// From this share of a window on it may be the one that stopped a chat: the weekly one often does at 98–99 %.
    static let nearlyFullPercent: Double = 90

    /// The account's name; `main` is the main one.
    var account: String
    /// The window that is full and when it starts again, as the account's usage says; `nil` when it does not tell.
    var window: UsageWindowKind?
    var resetsAt: Date?
    /// The chat's turn had not ended.
    var stoppedMidTask: Bool

    /// The limit `session` is at: its account's window that is `full` (`FullWindows.stopping`), else what `mark` was
    /// about; `nil` when it is at none. A mark means a turn cut short, also once it ended and only the next window holds
    /// the chat: a chat that went on has no mark any more.
    static func of(_ session: ClaudeSession, full: UsageWindow?, mark: LimitMark?) -> ChatLimit? {
        guard full != nil || mark?.hasEnded == false else { return nil }
        let window = full ?? mark?.window
        return ChatLimit(
            account: session.instance ?? ClaudeInstance.mainName, window: window?.kind, resetsAt: window?.resetsAt,
            stoppedMidTask: mark != nil || isMidTurn(session)
        )
    }

    /// Whether a limit may be what a silent chat waits at: a window of its account is nearly full.
    static func isNear(_ usage: UsageSnapshot?, now: Date) -> Bool {
        usage?.currentWindows(at: now).contains { $0.usedPercent >= nearlyFullPercent } ?? false
    }

    private static func isMidTurn(_ session: ClaudeSession) -> Bool {
        switch session.status {
        case .working, .waiting: true
        case .compacting: session.statusBeforeCompact != .idle
        case .idle: false
        }
    }
}

/// An account's full windows, and whether its chats stop at them: with paid extra usage they work on while a window reads
/// 100 %, and the usage does not say so. Kept from one look to the next.
nonisolated struct FullWindows: Equatable, Sendable {
    /// What was under way as a window filled may end within this time; a chat that works later works on past it.
    static let workingOnAfter: TimeInterval = 60

    private struct Full: Equatable {
        var window: UsageWindow
        /// When it was first seen full.
        let since: Date
        var isWorkedPast = false
    }

    private var full: [Full] = []

    /// The window that stops the account's chats; of two, the one that holds them longer. `nil` when none is full, or
    /// chats work on past it: then only what a chat itself says (`LimitMark`) counts, until the reset.
    var stopping: UsageWindow? { holding?.window }
    /// When that window was first seen full.
    var stoppingSince: Date? { holding?.since }

    private var holding: Full? {
        full.filter { !$0.isWorkedPast && $0.window.isFull }.max { $0.window.resetsAt < $1.window.resetsAt }
    }

    /// Takes the account's usage as it is now and when a chat of it last worked (`ClaudeSession.lastWorkAt`).
    mutating func update(usage: UsageSnapshot?, lastWorkAt: Date?, now: Date) {
        let current = usage?.currentWindows(at: now) ?? []
        full = UsageWindowKind.allCases.compactMap { kind in
            let read = current.first { $0.kind == kind }
            var known = full.first { $0.window.kind == kind && $0.window.resetsAt > now }
            if let read, let last = known?.window, !read.isSamePeriod(as: last) {
                known = nil
            }
            if let read {
                known?.window = read
            }
            // Worked past, it stays so until the reset, also when it reads lower meanwhile or is not reported.
            if let known, known.isWorkedPast { return known }
            guard let read, read.isFull else { return nil }
            var entry = known ?? Full(window: read, since: min(now, usage?.capturedAt ?? now))
            entry.isWorkedPast = lastWorkAt.map { $0 >= entry.since.addingTimeInterval(Self.workingOnAfter) } ?? false
            return entry
        }
    }
}

/// What said that a chat reached its limit besides its account's usage: a `rate_limit` failure or the line on its
/// screen. It holds until the chat moves (the caller drops it), the window it was about resets, or the account's usage
/// shows it was no plan limit.
nonisolated struct LimitMark: Equatable, Sendable {
    enum Sign: Sendable {
        case failure
        case screen
    }

    /// Once the 5-hour window of the mark's time is over, which of the two it was is not known any more: from this share
    /// on it was the weekly one.
    static let weekAlonePercent: Double = 98

    let at: Date
    let sign: Sign
    /// The window it is about, as last read: once that starts again, the account's usage no longer says which it was.
    private(set) var window: UsageWindow?
    private(set) var hasEnded = false

    init(at: Date, sign: Sign) {
        self.at = at
        self.sign = sign
    }

    /// Takes the account's usage as it is now. A mark that ended stays ended: a window that fills later, or is all that is
    /// left once this one reset, did not stop the chat.
    mutating func update(usage: UsageSnapshot?, now: Date) {
        guard !hasEnded else { return }
        let fiveHour = period(of: .fiveHour, in: usage, now: now)
        let week = period(of: .sevenDay, in: usage, now: now)
        if isOverruled(by: usage) || window.map({ $0.resetsAt <= now || ($0.kind == .fiveHour ? fiveHour : week) == .over }) == true {
            hasEnded = true
            return
        }
        // The fullest that ran at the time; of two alike, the longer.
        let nearest = [fiveHour, week].compactMap(\.nearlyFullWindow).max { ($0.usedPercent, $0.resetsAt) < ($1.usedPercent, $1.resetsAt) }
        if let nearest, nearest.usedPercent >= window?.usedPercent ?? 0 {
            window = nearest
        }
        // Over with the 5-hour window, unless the week explains it. Without news of that window it holds.
        hasEnded = fiveHour == .over && (window?.usedPercent ?? 0) < Self.weekAlonePercent
    }

    /// A passing API limit fails a turn under the same name: usage captured since that shows room in both windows says it
    /// was one. The line on the screen is only ever about the plan.
    private func isOverruled(by usage: UsageSnapshot?) -> Bool {
        guard sign == .failure, let usage, usage.capturedAt > at else { return false }
        return [usage.fiveHour, usage.sevenDay].allSatisfy { ($0?.usedPercent ?? 0) < AccountChoice.highPercent }
    }

    /// What usage says of the period of a window that held the mark.
    private enum Period: Equatable {
        case running(UsageWindow)
        case over
        /// Not read, or read before the mark without it: it may have begun since.
        case unknown

        var nearlyFullWindow: UsageWindow? {
            if case .running(let window) = self, window.usedPercent >= ChatLimit.nearlyFullPercent { window } else { nil }
        }
    }

    private func period(of kind: UsageWindowKind, in usage: UsageSnapshot?, now: Date) -> Period {
        guard let usage else { return .unknown }
        guard let window = kind == .fiveHour ? usage.fiveHour : usage.sevenDay, window.resetsAt > at else {
            // A window that reset and was not used since is absent, so usage captured after the mark tells that it did.
            return usage.capturedAt > at ? .over : .unknown
        }
        // Reset times of one period differ by minutes between their sources.
        let start = window.resetsAt.addingTimeInterval(-kind.duration - UsageSnapshot.samePeriodTolerance)
        return start > at || window.resetsAt <= now ? .over : .running(window)
    }
}

private nonisolated extension UsageWindow {
    var isFull: Bool { usedPercent >= AccountChoice.fullPercent }

    func isSamePeriod(as other: UsageWindow) -> Bool {
        abs(resetsAt.timeIntervalSince(other.resetsAt)) <= UsageSnapshot.samePeriodTolerance
    }
}
