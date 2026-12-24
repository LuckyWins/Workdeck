import Foundation
import Observation

/// Counts the chats of this Mac that no list can show, as they started before the session hooks were connected (other Macs
/// clarity spec §3): a `claude` in a terminal that no store knows. Of each only its process's ID and start are kept, in memory.
@MainActor @Observable
final class UnseenChats {
    /// How long one must go unknown to count: a chat that just started has not told of itself yet.
    static let patience: Duration = .seconds(30)
    static let interval: Duration = .seconds(60)

    /// Control Room's window is to be seen: nothing is looked for otherwise. What was found stays, so the line does not blink as
    /// the window goes and comes.
    @ObservationIgnored var isShown = false {
        didSet {
            guard isShown != oldValue else { return }
            looking?.cancel()
            looking = isShown ? start() : nil
        }
    }
    /// None without the hooks, whose absence says it.
    var count: Int { hooksDate == nil ? 0 : found }

    /// `nil` too for a date to come: the clock was set back since.
    private var hooksDate: Date? { connectedAt().flatMap { $0 <= date() ? $0 : nil } }

    /// The chats Workdeck knows of came or went, and what was counted may be one of them now: a look at once, or the line would
    /// stand beside it.
    func chatsChanged() {
        guard isShown, found > 0 else { return }
        looking?.cancel()
        looking = start()
    }

    private var found = 0
    @ObservationIgnored private var firstSeen: [ClaudeProcess: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private let processes: any ClaudeProcessLooking
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    @ObservationIgnored private let date: () -> Date
    @ObservationIgnored private let connectedAt: () -> Date?
    @ObservationIgnored private let accountsWithoutHooks: () async -> Set<String>
    @ObservationIgnored private let known: () -> Set<Int32>?

    /// `connectedAt`: since when main has the session hooks; `nil` without them, and when that is not known.
    /// `accountsWithoutHooks`: those whose chats report nothing. `known`: the processes of the chats that are known; `nil` when
    /// that cannot be told.
    init<C: Clock>(
        processes: any ClaudeProcessLooking, clock: C = ContinuousClock(), date: @escaping () -> Date = { Date() },
        connectedAt: @escaping () -> Date?, accountsWithoutHooks: @escaping () async -> Set<String>, known: @escaping () -> Set<Int32>?
    ) where C.Instant == ContinuousClock.Instant {
        self.processes = processes
        self.clock = clock
        now = { clock.now }
        self.date = date
        self.connectedAt = connectedAt
        self.accountsWithoutHooks = accountsWithoutHooks
        self.known = known
    }

    private func start() -> Task<Void, Never> {
        Task { [weak self, clock] in
            var isFirst = true
            while !Task.isCancelled, let hasLooked = await self?.look() {
                try? await clock.sleep(for: hasLooked && isFirst ? Self.patience : Self.interval)
                isFirst = !hasLooked
            }
        }
    }

    /// `false` when there was nothing to look for: the next look is a first one again.
    private func look() async -> Bool {
        // What runs on an account without hooks looks the same, and to quit it would not help.
        guard hooksDate != nil, await accountsWithoutHooks().isEmpty, let known = known() else {
            guard !Task.isCancelled else { return false }
            take([])
            return false
        }
        let seen = await processes.chats(besides: known)
        // Hidden meanwhile: the next showing looks itself.
        if !Task.isCancelled, let hooksDate { take(seen.filter { $0.start < hooksDate }) }
        return true
    }

    private func take(_ seen: Set<ClaudeProcess>) {
        let time = now()
        firstSeen = Dictionary(uniqueKeysWithValues: seen.map { ($0, firstSeen[$0] ?? time) })
        let count = firstSeen.values.count { time - $0 >= Self.patience }
        if count != found { found = count }
    }
}
