import Foundation
@testable import Workdeck

/// A Closed-Lid switch that records what the handler asks of it.
@MainActor
final class FakeLidControl: LidControlling {
    var current: LidReport
    private(set) var reportReads = 0
    private(set) var setCalls: [Bool] = []
    /// The report after a `set`.
    var afterSet: LidReport?
    /// What `set` answers: `nil` when applied.
    var setError: String?

    init(_ report: LidReport = FakeLidControl.sample) {
        current = report
    }

    var report: LidReport {
        reportReads += 1
        return current
    }

    func set(_ on: Bool) async -> String? {
        setCalls.append(on)
        if setError == nil, let afterSet { current = afterSet }
        return setError
    }

    var wasTouched: Bool { reportReads > 0 || !setCalls.isEmpty }

    static let sample = LidReport(
        isActive: false, isWanted: false, needsApproval: false, unavailable: nil, onBattery: true,
        batteryPercent: 64, threshold: 20, thermal: "nominal", notice: nil)
}

/// A tmux start that answers `result`, after `delay`, and counts its calls.
final class FakeTmuxStart: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    let result: String?
    let delay: Duration

    init(result: String? = nil, delay: Duration = .zero) {
        self.result = result
        self.delay = delay
    }

    var count: Int { lock.withLock { calls } }

    var closure: @Sendable () async -> String? {
        { [self] in
            lock.withLock { calls += 1 }
            if delay > .zero { try? await Task.sleep(for: delay) }
            return result
        }
    }
}

/// A peer check that answers `trusted` and counts its calls.
final class FakePeerVerifier: PeerVerifying, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    let trusted: Bool

    init(trusted: Bool) {
        self.trusted = trusted
    }

    var count: Int { lock.withLock { calls } }

    func isTrusted(_ socket: Int32) -> Bool {
        lock.withLock { calls += 1 }
        return trusted
    }
}
