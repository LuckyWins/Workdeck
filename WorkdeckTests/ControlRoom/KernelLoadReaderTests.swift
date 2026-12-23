import Darwin
import Foundation
import Testing
@testable import Workdeck

/// Reads this Mac as it is (load bar spec §5): only the test's own process is looked at.
struct KernelLoadReaderTests {
    private func own(_ reading: LoadReading?) throws -> LoadProcess {
        try #require(reading?.processes.first { $0.id.pid == getpid() })
    }

    @Test func thisProcessIsRead() throws {
        let reader = KernelLoadReader()
        let before = try own(reader.read())
        #expect(before.parent == getppid())
        #expect(before.file == UserProcesses.file(of: getpid()))
        #expect(before.memory > 10_000_000)

        // Work by this thread's own time: beside other builds it may have to wait for a core.
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start < 50_000_000 {}
        let after = try own(reader.read())
        #expect(after.id == before.id)
        let grown = after.time - before.time
        // Other tests work in this process meanwhile. Units converted twice, or not at all, would be 2 s and 1 ms.
        #expect(grown > 40_000_000 && grown < 1_500_000_000, "\(grown) ns")
    }

    @Test func aReadingIsQuick() throws {
        let reader = KernelLoadReader()
        let fastest = try #require((0..<5).map { _ in ContinuousClock().measure { _ = reader.read() } }.min())
        #expect(fastest < .milliseconds(50))
        #expect(reader.read() != nil)
    }

    @Test func theWholeMacIsRead() async throws {
        let reader = KernelLoadReader()
        let old = try #require(reader.read())
        // A program that asks several times a second, as the tests beside this one do, gets the kernel's last answer again.
        var new = old
        for _ in 0..<30 where new.allTicks == old.allTicks {
            try await Task.sleep(for: .milliseconds(100))
            new = try #require(reader.read())
        }
        #expect(new.allTicks > old.allTicks)
        #expect(new.busyTicks >= old.busyTicks)
        #expect(new.busyTicks - old.busyTicks <= new.allTicks - old.allTicks)
        #expect(new.cores == ProcessInfo.processInfo.activeProcessorCount)
        #expect(new.at > old.at)
    }

    @Test func aFinishedChildIsReadUntilItIsWaitedFor() throws {
        var child: Int32 = 0
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("true"), nil]
        defer { free(arguments[0]) }
        try #require(posix_spawn(&child, "/usr/bin/true", nil, nil, &arguments, nil) == 0)
        // Told once it has ended, and it is left for the wait below.
        var info = siginfo_t()
        waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT)
        let reader = KernelLoadReader()
        let ended = reader.read()?.processes.first { $0.id.pid == child }
        #expect(ended?.parent == getpid())
        waitpid(child, nil, 0)
        #expect(reader.read()?.processes.contains { $0.id == ended?.id } == false)
    }

    @Test func ticksGoOnPastTheirWrap() {
        #expect(KernelLoadReader.growth(from: 10, to: 25) == 15)
        #expect(KernelLoadReader.growth(from: .max - 4, to: 5) == 10)
        // A step back is none, not a whole round.
        #expect(KernelLoadReader.growth(from: 25, to: 24) == 0)
    }

    @Test func filesAreForgottenWithTheirProcess() {
        var files = LoadFiles()
        let one = LoadProcess.ID(pid: 10, start: 1), again = LoadProcess.ID(pid: 10, start: 2)
        #expect(files.file(of: one, command: "sh") { "/bin/sh" } == "/bin/sh")
        #expect(files.file(of: one, command: "sh") { Issue.record("read twice"); return nil } == "/bin/sh")
        #expect(files.file(of: again, command: "sh") { "/bin/zsh" } == "/bin/zsh")
        // It became another program.
        #expect(files.file(of: one, command: "make") { "/usr/bin/make" } == "/usr/bin/make")
        // It cannot be told any more.
        #expect(files.file(of: one, command: "other") { nil } == "/usr/bin/make")
        files.forget(allBut: [again])
        #expect(files.file(of: one, command: "sh") { nil } == nil)
        #expect(files.file(of: again, command: "sh") { nil } == "/bin/zsh")
    }
}
