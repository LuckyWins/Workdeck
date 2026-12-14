import Foundation
import Synchronization
@testable import Workdeck

/// `install.sh` answering in memory: no script runs, the feed is never read and nothing is installed.
@MainActor
final class FakeUpdateScript: UpdateScriptRunning {
    let answer: UpdateCheck
    let installStatus: Int32
    /// The scripts `check` was given, from whatever thread asked.
    let checked = Mutex<[URL]>([])
    /// The scripts `install` was given, in order.
    private(set) var installed: [URL] = []
    /// What happens while it installs, such as recording the order of what was printed.
    var whileInstalling: () -> Void = {}

    init(_ answer: UpdateCheck, installStatus: Int32 = 0) {
        self.answer = answer
        self.installStatus = installStatus
    }

    var checkedScripts: [URL] {
        checked.withLock { $0 }
    }

    nonisolated func check(_ script: URL) -> UpdateCheck {
        checked.withLock { $0.append(script) }
        return answer
    }

    func install(_ script: URL) -> Int32 {
        installed.append(script)
        whileInstalling()
        return installStatus
    }
}
