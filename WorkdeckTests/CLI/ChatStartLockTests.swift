import Darwin
import Foundation
import Synchronization
import Testing
@testable import Workdeck

/// One start of a chat at a time, across Workdeck and its command. Each `take` opens the file anew, as another process does.
@MainActor
final class ChatStartLockTests {
    private let home = makeTemporaryDirectory()
    private var folder: URL { home.appending(path: "chat-starts") }
    private var locks: ChatStartLocks { ChatStartLocks(folder: folder) }
    private let id = "0f0e0d0c-1111-4222-8333-444455556666"

    deinit { try? FileManager.default.removeItem(at: home) }

    private var files: [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }

    @Test func oneStartAtATime() throws {
        let lock = try #require(locks.take(id).lock)
        #expect(locks.take(id).isBusy)
        #expect(locks.take("another").lock != nil, "another chat waits for nobody")
        lock.release()
        #expect(files.isEmpty, "a file for each chat ever started")
        let next = try #require(locks.take(id).lock)
        // Given back twice, it takes nothing from the one that has it now.
        lock.release()
        #expect(locks.take(id).isBusy)
        next.release()
    }

    @Test func aLockNobodyKeepsIsGivenBack() {
        _ = locks.take(id)
        #expect(locks.take(id).lock != nil)
    }

    /// The system's `lockf` takes the same kind of lock.
    @Test func anotherProcessSeesIt() throws {
        func othersTake() throws -> Bool {
            let other = Process()
            other.executableURL = URL(filePath: "/usr/bin/lockf")
            other.arguments = ["-k", "-s", "-t", "0", folder.appending(path: "\(id).lock").path, "/usr/bin/true"]
            try other.run()
            other.waitUntilExit()
            return other.terminationStatus == 0
        }
        let lock = try #require(locks.take(id).lock)
        #expect(try !othersTake())
        lock.release()
        #expect(try othersTake())
        // The file it left, as a Workdeck that crashed leaves its own, holds nobody up.
        #expect(files == ["\(id).lock"])
        #expect(locks.take(id).lock != nil)
    }

    /// A `claude` or a tmux started meanwhile runs for days, and would keep the lock after a crash.
    @Test func noProgramStartedMeanwhileGetsIt() throws {
        let lock = try #require(locks.take(id).lock)
        defer { lock.release() }
        let file = try #require(realpath(folder.appending(path: "\(id).lock").path, nil))
        defer { free(file) }
        let held = (0..<getdtablesize()).filter { descriptor in
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            return fcntl(descriptor, F_GETPATH, &path) == 0 && strcmp(path, file) == 0
        }
        #expect(held.count == 1 && held.allSatisfy { fcntl($0, F_GETFD) & FD_CLOEXEC != 0 })
    }

    /// The one that gives it back removes the file another may have opened just before.
    @Test func neverTwoHaveIt() {
        let (locks, id) = (locks, id)
        let holders = Atomic(0)
        let taken = Atomic(0)
        let together = Atomic(0)
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            for _ in 0..<2_000 {
                guard case let .taken(lock) = locks.take(id) else { continue }
                taken.add(1, ordering: .relaxed)
                if holders.add(1, ordering: .sequentiallyConsistent).newValue > 1 { together.add(1, ordering: .relaxed) }
                // Long enough for another to come meanwhile.
                usleep(50)
                holders.subtract(1, ordering: .sequentiallyConsistent)
                lock.release()
            }
        }
        #expect(taken.load(ordering: .relaxed) > 100)
        #expect(together.load(ordering: .relaxed) == 0)
    }

    @Test func givenBackLater() async throws {
        let lock = try #require(locks.take(id).lock)
        lock.release(after: .milliseconds(50))
        #expect(locks.take(id).isBusy)
        #expect(await yields { locks.take(id).lock != nil })
    }

    /// No start is refused for want of a lock file.
    @Test func withoutAFolderThereIsNoLock() throws {
        try "x".write(to: folder, atomically: true, encoding: .utf8)
        #expect(locks.take(id).isUnavailable)
        for unsafe in ["", "../c1", "a/b", ".c1"] {
            #expect(ChatStartLocks(folder: home.appending(path: "other")).take(unsafe).isUnavailable)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path) == ["chat-starts"])
    }
}

extension ChatStartLocks.Taken {
    var lock: ChatStartLock? {
        if case let .taken(lock) = self { lock } else { nil }
    }
    var isBusy: Bool {
        if case .busy = self { true } else { false }
    }
    var isUnavailable: Bool {
        if case .unavailable = self { true } else { false }
    }
}
