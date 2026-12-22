import Foundation

/// How much longer a test on the main actor waits, counted in time it had. The tests share the main actor: in a full run
/// one turn of a waiting loop comes seconds after the last, and a deadline on the clock passes after one or two looks,
/// before the work waited for had its own turns. So a turn counts for at most `turn`; the rest of it was other tests'.
struct OwnTime {
    static let turn: Duration = .milliseconds(50)

    private var left: Duration
    private var last = ContinuousClock.now

    init(_ budget: Duration) {
        left = budget
    }

    /// Asked once a turn, before waiting for the next.
    mutating func isLeft() -> Bool {
        let now = ContinuousClock.now
        left -= min(now - last, Self.turn)
        last = now
        return left > .zero
    }
}
