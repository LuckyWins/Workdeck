import Foundation
import Testing
@testable import Workdeck

private final class RecordingRunner: ProgramRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(arguments: [String], environment: [String: String])] = []
    let status: Int32?

    init(status: Int32? = 0) { self.status = status }

    var recorded: [(arguments: [String], environment: [String: String])] {
        lock.withLock { calls }
    }

    func run(_ arguments: [String], environment: [String: String]) -> Int32? {
        lock.withLock { calls.append((arguments, environment)) }
        return status
    }
}

/// A runner that takes a moment and notes how many runs overlap and whether one ran on the main thread.
private final class SlowRunner: ProgramRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var running = 0
    private(set) var mostAtOnce = 0
    private(set) var runs = 0
    private(set) var ranOnMainThread = false

    func run(_ arguments: [String], environment: [String: String]) -> Int32? {
        lock.withLock {
            running += 1
            runs += 1
            mostAtOnce = max(mostAtOnce, running)
            if pthread_main_np() != 0 { ranOnMainThread = true }
        }
        usleep(50_000)
        lock.withLock { running -= 1 }
        return 0
    }
}

struct TmuxServerStarterTests {
    private func makeSupport() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "TmuxServerStarterTests-\(UUID().uuidString)")
            .appending(path: "Support")
    }

    private func cleanUp(_ support: URL) {
        try? FileManager.default.removeItem(at: support.deletingLastPathComponent())
    }

    @Test func startWritesTheConfigurationAndStartsTheServer() throws {
        let support = makeSupport()
        defer { cleanUp(support) }
        let runner = RecordingRunner()
        let starter = TmuxServerStarter(
            supportDirectory: support, runner: runner, environment: ["PATH": "/usr/bin"],
            isExecutable: { $0 == "/opt/homebrew/bin/tmux" })
        #expect(starter.start() == nil)

        let conf = support.appending(path: "tmux.conf")
        #expect(try String(contentsOf: conf, encoding: .utf8) == WorkdeckTmux.configuration)
        let mode = try FileManager.default.attributesOfItem(atPath: conf.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(runner.recorded.count == 1)
        #expect(runner.recorded.first?.arguments
            == WorkdeckTmux.startServerArguments(URL(filePath: "/opt/homebrew/bin/tmux"), configuration: conf))
    }

    @Test func environmentForTheServer() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let runner = RecordingRunner()
        let base = ["TMUX": "x", "TMUX_TMPDIR": "/y", "PATH": "/usr/bin", "LANG": "de_DE.UTF-8",
                    "__CFBundleIdentifier": "com.appcreators.workdeck", "XPC_SERVICE_NAME": "z"]
        _ = TmuxServerStarter(supportDirectory: support, runner: runner, environment: base,
                              isExecutable: { _ in true }).start()
        let kept = runner.recorded.first?.environment
        #expect(kept?["TMUX"] == nil)
        #expect(kept?["TMUX_TMPDIR"] == nil)
        #expect(kept?["__CFBundleIdentifier"] == nil)
        #expect(kept?["XPC_SERVICE_NAME"] == nil)
        #expect(kept?["LANG"] == "de_DE.UTF-8")

        let missing = RecordingRunner()
        _ = TmuxServerStarter(supportDirectory: support, runner: missing, environment: ["PATH": "/usr/bin"],
                              isExecutable: { _ in true }).start()
        #expect(missing.recorded.first?.environment["LANG"] == "en_US.UTF-8")
    }

    @Test func withoutTmuxItSaysSo() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let runner = RecordingRunner()
        let starter = TmuxServerStarter(supportDirectory: support, runner: runner,
                                        environment: ["PATH": "/usr/bin"], isExecutable: { _ in false })
        #expect(starter.start() == "tmux is not installed on this Mac.")
        #expect(runner.recorded.isEmpty)
    }

    @Test func aFailedStartSaysSo() {
        let support = makeSupport()
        defer { cleanUp(support) }
        for status in [1, nil] as [Int32?] {
            let starter = TmuxServerStarter(supportDirectory: support, runner: RecordingRunner(status: status),
                                            environment: [:], isExecutable: { _ in true })
            #expect(starter.start() == "Couldn't start Workdeck's tmux.")
        }
    }

    /// Off the main actor and the cooperative pool, one start at a time.
    @Test @MainActor func backgroundStartsRunOneAtATime() async {
        let support = makeSupport()
        defer { cleanUp(support) }
        let runner = SlowRunner()
        let starter = TmuxServerStarter(supportDirectory: support, runner: runner, environment: ["PATH": "/usr/bin"],
                                        isExecutable: { _ in true })
        async let first = starter.startInBackground()
        async let second = starter.startInBackground()
        async let third = starter.startInBackground()
        let results = await [first, second, third]

        #expect(results == [nil, nil, nil])
        #expect(runner.runs == 3)
        #expect(runner.mostAtOnce == 1)
        #expect(!runner.ranOnMainThread)
    }

    @Test func anUnwritableSupportFolderSaysSo() throws {
        let support = makeSupport()
        defer { cleanUp(support) }
        try FileManager.default.createDirectory(at: support.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: support)
        let runner = RecordingRunner()
        let starter = TmuxServerStarter(supportDirectory: support, runner: runner, environment: [:],
                                        isExecutable: { _ in true })
        #expect(starter.start() == "Couldn't start Workdeck's tmux.")
        #expect(runner.recorded.isEmpty)
    }
}

struct SystemProgramRunnerTests {
    @Test(arguments: [false, true]) func exitStatusIsReturned(disclaims: Bool) {
        let runner = SystemProgramRunner(disclaimsResponsibility: disclaims)
        #expect(runner.run(["/usr/bin/true"], environment: [:]) == 0)
        #expect(runner.run(["/usr/bin/false"], environment: [:]) == 1)
    }

    @Test(arguments: [false, true]) func aMissingProgramIsNil(disclaims: Bool) {
        let runner = SystemProgramRunner(disclaimsResponsibility: disclaims)
        #expect(runner.run(["/nonexistent/tmux"], environment: [:]) == nil)
        #expect(runner.run([], environment: [:]) == nil)
    }

    @Test(arguments: [false, true]) func aProgramThatDoesNotEndInTimeIsNil(disclaims: Bool) {
        let started = ContinuousClock.now
        let runner = SystemProgramRunner(timeout: .milliseconds(200), disclaimsResponsibility: disclaims)
        #expect(runner.run(["/bin/sleep", "30"], environment: [:]) == nil)
        // The bound only has to be well under the 30 s sleep: a loaded machine can be slow to return.
        #expect(ContinuousClock.now - started < .seconds(20))
    }

    /// A program that ignores SIGTERM is killed after the second wait, and reaped: nothing of it is left.
    @Test(arguments: [false, true]) func aProgramThatIgnoresSigtermIsKilledAndReaped(disclaims: Bool) throws {
        let folder = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // `exec` keeps the shell's process, so the PID written is the one that ignores SIGTERM and sleeps.
        let script = #"echo $$ > "$0.pid"; trap '' TERM; exec /bin/sleep 30"#
        let started = ContinuousClock.now
        let runner = SystemProgramRunner(timeout: .milliseconds(200), disclaimsResponsibility: disclaims)
        #expect(runner.run(["/bin/sh", "-c", script, folder.appending(path: "child").path], environment: [:]) == nil)
        #expect(ContinuousClock.now - started < .seconds(20))
        let pid = try #require(Int32(try String(contentsOf: folder.appending(path: "child.pid"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        // Reaped off the runner's thread: `kill(pid, 0)` finds a zombie too, so ESRCH means it is gone entirely.
        let deadline = ContinuousClock.now + .seconds(15)
        while !(kill(pid, 0) == -1 && errno == ESRCH), ContinuousClock.now < deadline {
            usleep(10_000)
        }
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    /// The given environment only, `arguments[0]` the executable, and nothing on standard input.
    @Test func environmentArgumentsAndInput() {
        let runner = SystemProgramRunner()
        let script = #"[ "$WORKDECK_TEST" = "a b" ] && [ -z "$HOME" ] && [ "$0" = /bin/sh ] && ! read -r line"#
        #expect(runner.run(["/bin/sh", "-c", script], environment: ["WORKDECK_TEST": "a b"]) == 0)
        #expect(runner.run(["/bin/sh", "-c", script], environment: [:]) == 1)
    }

    /// Only standard input, output and error reach the program, each on `/dev/null`.
    @Test func onlyTheStandardDescriptorsAreInherited() throws {
        let file = open("/dev/null", O_RDONLY)
        // At or above 200, clear of anything the test host uses; `F_DUPFD` leaves it open across `exec`.
        let descriptor = fcntl(file, F_DUPFD, 200)
        close(file)
        defer { close(descriptor) }
        try #require(descriptor >= 200)
        let runner = SystemProgramRunner()
        #expect(runner.run(["/bin/test", "-e", "/dev/fd/\(descriptor)"], environment: [:]) == 1)
        for standard in 0...2 {
            #expect(runner.run(["/bin/test", "-c", "/dev/fd/\(standard)"], environment: [:]) == 0)
        }
    }

    @Test func theDisclaimFunctionIsFoundOnThisMac() {
        #expect(ResponsibilityDisclaim.function != nil)
    }

    /// A program started with the disclaim is responsible for itself; without it, the test host's responsible
    /// process is. `responsibility_get_pid_responsible_for_pid` is libSystem's, without a public header.
    @Test func aDisclaimedProgramIsResponsibleForItself() throws {
        typealias Responsible = @convention(c) (pid_t) -> pid_t
        let symbol = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid"))
        let responsible = unsafeBitCast(symbol, to: Responsible.self)
        for disclaims in [false, true] {
            let child = try #require(SystemProgramRunner.spawn(["/bin/sleep", "5"], environment: [:],
                                                               disclaimsResponsibility: disclaims))
            defer {
                kill(child, SIGKILL)
                var status: Int32 = 0
                waitpid(child, &status, 0)
            }
            #expect((responsible(child) == child) == disclaims)
        }
    }

    /// Only Workdeck's tmux disclaims: chats in it never use the app's privacy permissions.
    @Test func theStartersDefaultRunnerDisclaims() {
        let starter = TmuxServerStarter(supportDirectory: FileManager.default.temporaryDirectory)
        #expect((starter.runner as? SystemProgramRunner)?.disclaimsResponsibility == true)
        #expect(SystemProgramRunner().disclaimsResponsibility == false)
    }
}

// In `TerminationHandlerTests`, which runs its SIGTERM tests one at a time: this one ignores SIGTERM process-wide.
extension TerminationHandlerTests {
    /// The app ignores SIGTERM for its own handler; a program the runner starts gets the default action back, as it
    /// would from `Process`, so tmux and the runner's own timeout can end it.
    @Test(arguments: [false, true]) func aProgramTheRunnerStartsEndsOnSigterm(disclaims: Bool) {
        signal(SIGTERM, SIG_IGN)
        defer { signal(SIGTERM, SIG_DFL) }
        let runner = SystemProgramRunner(disclaimsResponsibility: disclaims)
        #expect(runner.run(["/bin/sh", "-c", "kill -TERM $$; exit 0"], environment: [:]) == SIGTERM)
    }
}
