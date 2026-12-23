import Foundation
import Synchronization
import Testing
@testable import Workdeck

/// Returns a fixed result and records what it was asked to run.
final class FakeProcessRunner: ProcessRunning {
    private let result: ProcessResult
    private let calls = Mutex<[(URL, [String], TimeInterval)]>([])

    init(_ result: ProcessResult) {
        self.result = result
    }

    var lastCall: (URL, [String], TimeInterval)? { calls.withLock { $0.last } }

    func run(_ executable: URL, arguments: [String], timeout: TimeInterval) -> ProcessResult {
        calls.withLock { $0.append((executable, arguments, timeout)) }
        return result
    }
}

struct SecurityCLICredentialsReaderTests {
    private let json = Data(#"{"claudeAiOauth":{"accessToken":"secret-token","refreshToken":"r"}}"#.utf8) + Data("\n".utf8)

    @Test func runsSecurityWithFixedArguments() throws {
        let runner = FakeProcessRunner(ProcessResult(exitCode: 0, stdout: json, timedOut: false))
        _ = try SecurityCLICredentialsReader(runner: runner).login()
        let call = try #require(runner.lastCall)
        #expect(call.0.path == "/usr/bin/security")
        #expect(call.1 == ["find-generic-password", "-s", "Claude Code-credentials", "-w"])
        #expect(call.2 == 10)
    }

    @Test func returnsTokenOnSuccess() throws {
        let runner = FakeProcessRunner(ProcessResult(exitCode: 0, stdout: json, timedOut: false))
        #expect(try SecurityCLICredentialsReader(runner: runner).login().token == "secret-token")
    }

    @Test func exit44MeansNotFound() {
        let runner = FakeProcessRunner(ProcessResult(exitCode: 44, stdout: Data(), timedOut: false))
        #expect(throws: ClaudeCredentialsError.notFound) {
            try SecurityCLICredentialsReader(runner: runner).login()
        }
    }

    @Test(arguments: [Int32(1), 36, 51, 128, -1])
    func otherExitCodesMeanDenied(code: Int32) {
        let runner = FakeProcessRunner(ProcessResult(exitCode: code, stdout: Data(), timedOut: false))
        #expect(throws: ClaudeCredentialsError.accessDenied) {
            try SecurityCLICredentialsReader(runner: runner).login()
        }
    }

    @Test func timeoutMeansDenied() {
        let runner = FakeProcessRunner(ProcessResult(exitCode: 15, stdout: json, timedOut: true))
        #expect(throws: ClaudeCredentialsError.accessDenied) {
            try SecurityCLICredentialsReader(runner: runner).login()
        }
    }

    @Test func unexpectedOutputIsMalformed() {
        let runner = FakeProcessRunner(ProcessResult(exitCode: 0, stdout: Data("not json\n".utf8), timedOut: false))
        #expect(throws: ClaudeCredentialsError.malformed) {
            try SecurityCLICredentialsReader(runner: runner).login()
        }
    }
}

/// Runs harmless system binaries only; never `security`.
struct SystemProcessRunnerTests {
    @Test func capturesStdoutAndExitCode() {
        let result = SystemProcessRunner().run(URL(filePath: "/bin/sh"), arguments: ["-c", "printf hello; echo oops >&2; exit 3"], timeout: 30)
        #expect(result.exitCode == 3)
        #expect(String(decoding: result.stdout, as: UTF8.self) == "hello")
        #expect(!result.timedOut)
    }

    /// More readers than the shared pool has threads, all waiting on a pipe that stays open: an output that ended is read.
    @Test(.hangGuard)
    func readersThatWaitHoldNoOtherBack() throws {
        let held = Pipe()
        let waiting = (0..<80).map { _ in
            PipeReader(FileHandle(fileDescriptor: held.fileHandleForReading.fileDescriptor, closeOnDealloc: false))
        }
        let ended = Pipe()
        try ended.fileHandleForWriting.write(contentsOf: Data("hello".utf8))
        try ended.fileHandleForWriting.close()
        // Without a thread for it, it would not be read however long this waits.
        #expect(PipeReader(ended.fileHandleForReading).wait(until: .now() + 20) == Data("hello".utf8))
        try held.fileHandleForWriting.close()
        for reader in waiting { #expect(reader.wait(until: .now() + 20) == Data()) }
    }

    @Test(.hangGuard)
    func timesOutAndKillsTheProcess() {
        let start = Date()
        let result = SystemProcessRunner().run(URL(filePath: "/bin/sleep"), arguments: ["30"], timeout: 0.3)
        #expect(result.timedOut)
        #expect(result.stdout.isEmpty)
        // Well under the 30 s sleep: the process was killed, not waited for.
        #expect(Date().timeIntervalSince(start) < 20)
    }

    /// A grandchild that keeps stdout open after the child exited is not waited for: the run returns as it does
    /// when the output never ends (`timedOut`, no output), long before the grandchild's sleep ends.
    @Test(.hangGuard)
    func aGrandchildHoldingThePipeIsNotWaitedFor() {
        let start = Date()
        let result = SystemProcessRunner().run(URL(filePath: "/bin/sh"), arguments: ["-c", "(sleep 30) & printf hi"], timeout: 30)
        #expect(result.timedOut)
        #expect(result.stdout.isEmpty)
        #expect(Date().timeIntervalSince(start) < 20)
    }

    @Test func missingExecutableFails() {
        let result = SystemProcessRunner().run(URL(filePath: "/nonexistent/tool"), arguments: [], timeout: 1)
        #expect(result.exitCode == -1)
        #expect(!result.timedOut)
    }

    @Test(.hangGuard)
    func readsOutputLargerThanThePipeBuffer() {
        // The run's own limit is generous, so a loaded Mac does not cut it off; the wait for the end of the output
        // after exit stays the runner's 5 s at most.
        let result = SystemProcessRunner().run(URL(filePath: "/usr/bin/head"), arguments: ["-c", "200000", "/dev/zero"], timeout: 30)
        #expect(!result.timedOut)
        #expect(result.exitCode == 0)
        #expect(result.stdout.count == 200_000)
    }

    @Test(.hangGuard)
    func killsAProcessThatIgnoresTerminate() {
        let start = Date()
        let result = SystemProcessRunner().run(URL(filePath: "/bin/sh"), arguments: ["-c", "trap '' TERM; sleep 30"], timeout: 0.3)
        #expect(result.timedOut)
        #expect(result.exitCode == SIGKILL)
        #expect(Date().timeIntervalSince(start) < 20)
    }

    /// Workdeck started from a Claude Code session inherits its variables; `open` would pass them on to Terminal.
    @Test func childrenDoNotInheritClaudeCodeSessionVariables() {
        let inherited = [
            "PATH": "/usr/bin:/bin",
            "HOME": "/Users/test",
            "CLAUDE_CONFIG_DIR": "/Users/test/.claude-work",
            "CLAUDECODE": "1",
            "CLAUDE_CODE_SESSION_ID": "0b44e0cb",
            "CLAUDE_CODE_ENTRYPOINT": "cli",
            "CLAUDE_PID": "8114",
        ]
        #expect(SystemProcessRunner.childEnvironment(from: inherited) == ["PATH": "/usr/bin:/bin", "HOME": "/Users/test"])
    }
}
