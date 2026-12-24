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
    var count: Int { hasHooks() ? found : 0 }

    private var found = 0
    @ObservationIgnored private var firstSeen: [ClaudeProcess: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private let processes: any ClaudeProcessLooking
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    @ObservationIgnored private let hasHooks: () -> Bool
    @ObservationIgnored private let known: () -> Set<Int32>?

    /// `hasHooks`: main's session hooks are connected. `known`: the processes of the chats that are known; `nil` when that cannot
    /// be told.
    init<C: Clock>(
        processes: any ClaudeProcessLooking, clock: C = ContinuousClock(), hasHooks: @escaping () -> Bool, known: @escaping () -> Set<Int32>?
    ) where C.Instant == ContinuousClock.Instant {
        self.processes = processes
        self.clock = clock
        now = { clock.now }
        self.hasHooks = hasHooks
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
        guard hasHooks(), let known = known() else {
            take([])
            return false
        }
        let seen = await processes.chats(besides: known)
        // Hidden meanwhile: the next showing looks itself.
        if !Task.isCancelled { take(seen) }
        return true
    }

    private func take(_ seen: Set<ClaudeProcess>) {
        let time = now()
        firstSeen = Dictionary(uniqueKeysWithValues: seen.map { ($0, firstSeen[$0] ?? time) })
        let count = firstSeen.values.count { time - $0 >= Self.patience }
        if count != found { found = count }
    }
}
