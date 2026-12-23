import Foundation
import Synchronization

/// A clock the test turns: what sleeps on it wakes when `advance` gets there, however busy the Mac is.
nonisolated final class ManualClock: Clock {
    private struct State {
        var now = ContinuousClock.now
        var sleepers: [UUID: (deadline: ContinuousClock.Instant, wake: CheckedContinuation<Void, any Error>)] = [:]
    }

    private let state = Mutex(State())

    var now: ContinuousClock.Instant { state.withLock { $0.now } }
    var minimumResolution: Duration { .zero }

    func advance(by duration: Duration) {
        let due = state.withLock { state in
            state.now += duration
            let due = state.sleepers.filter { $0.value.deadline <= state.now }
            due.keys.forEach { state.sleepers[$0] = nil }
            return due.values.sorted { $0.deadline < $1.deadline }.map(\.wake)
        }
        due.forEach { $0.resume() }
    }

    /// Waits until exactly these sleeps are left, shortest first. Asked before `advance`: who is not asleep yet would sleep
    /// from the later time on.
    @MainActor
    func holds(_ durations: [Duration]) async -> Bool {
        var time = OwnTime(.seconds(10))
        while left != durations {
            guard time.isLeft() else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    /// How long each sleeper still has, shortest first.
    var left: [Duration] {
        state.withLock { state in state.sleepers.values.map { $0.deadline - state.now }.sorted() }
    }

    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { wake in
                let isOver = state.withLock { state in
                    guard !Task.isCancelled, deadline > state.now else { return true }
                    state.sleepers[id] = (deadline, wake)
                    return false
                }
                if isOver { wake.resume(with: Result { try Task.checkCancellation() }) }
            }
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: id) }?.wake.resume(throwing: CancellationError())
        }
    }
}
