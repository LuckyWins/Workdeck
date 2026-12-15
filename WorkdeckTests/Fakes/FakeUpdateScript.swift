import Foundation
import Synchronization
@testable import Workdeck

/// What happened, in order, from any thread: `check`, `install`, and what a test's streams printed.
final class UpdateEventLog: Sendable {
    let entries = Mutex<[String]>([])

    func append(_ entry: String) {
        entries.withLock { $0.append(entry) }
    }

    var all: [String] {
        entries.withLock { $0 }
    }
}

/// `install.sh` answering in memory: no script runs, the feed is never read and nothing is installed.
@MainActor
final class FakeUpdateScript: UpdateScriptRunning {
    let answer: UpdateCheck
    let installStatus: Int32
    /// Where `check` and `install` note themselves, when a test wants their order.
    let log: UpdateEventLog?
    /// The scripts `check` was given, from whatever thread asked.
    let checked = Mutex<[URL]>([])
    /// The scripts `install` was given, in order.
    private(set) var installed: [URL] = []

    init(_ answer: UpdateCheck, installStatus: Int32 = 0, log: UpdateEventLog? = nil) {
        self.answer = answer
        self.installStatus = installStatus
        self.log = log
    }

    var checkedScripts: [URL] {
        checked.withLock { $0 }
    }

    nonisolated func check(_ script: URL) -> UpdateCheck {
        checked.withLock { $0.append(script) }
        log?.append("check")
        return answer
    }

    func install(_ script: URL) -> Int32 {
        installed.append(script)
        log?.append("install")
        return installStatus
    }
}
