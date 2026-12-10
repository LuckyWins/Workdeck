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
        let base = ["TMUX": "x", "TMUX_TMPDIR": "/y", "PATH": "/usr/bin", "LANG": "de_DE.UTF-8"]
        _ = TmuxServerStarter(supportDirectory: support, runner: runner, environment: base,
                              isExecutable: { _ in true }).start()
        let kept = runner.recorded.first?.environment
        #expect(kept?["TMUX"] == nil)
        #expect(kept?["TMUX_TMPDIR"] == nil)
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
    @Test func exitStatusIsReturned() {
        let runner = SystemProgramRunner()
        #expect(runner.run(["/usr/bin/true"], environment: [:]) == 0)
        #expect(runner.run(["/usr/bin/false"], environment: [:]) == 1)
    }

    @Test func aMissingProgramIsNil() {
        #expect(SystemProgramRunner().run(["/nonexistent/tmux"], environment: [:]) == nil)
    }

    @Test func aProgramThatDoesNotEndInTimeIsNil() {
        let started = ContinuousClock.now
        let status = SystemProgramRunner(timeout: .milliseconds(200)).run(["/bin/sleep", "5"], environment: [:])
        #expect(status == nil)
        #expect(ContinuousClock.now - started < .seconds(3))
    }
}
