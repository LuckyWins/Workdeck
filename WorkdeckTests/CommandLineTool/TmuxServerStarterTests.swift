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

/// tmux and launchd as the starter sees them: the server answers once a job's bootstrap or the old spawn started it,
/// and a job booted out while it runs ends its server.
private final class FakeLaunchd: ProgramRunning, @unchecked Sendable {
    enum Call: Equatable {
        case answers, foregroundCheck, print, bootout, bootstrap, startServer, other
    }

    private let lock = NSLock()
    private var calls: [(arguments: [String], environment: [String: String])] = []
    private var serverAnswers: Bool
    private var loaded: Bool
    private var jobRuns: Bool
    private var answerChecks = 0
    private var endedARunningJob = false
    /// The answer check from which a server that is still coming up answers (1 is the first).
    let answersFromCheck: Int?
    /// `tmux -D -V`'s status: 1 for a tmux older than 3.2.
    let foregroundStatus: Int32?
    let bootstrapStatus: Int32?
    /// A bootstrapped job whose server comes up (else it never answers).
    let jobServes: Bool
    let spawnStatus: Int32?

    /// `launchctl print` does not end in time.
    let printFails: Bool

    init(serverRuns: Bool = false, jobRuns: Bool = false, answersFromCheck: Int? = nil, printFails: Bool = false,
         foregroundStatus: Int32? = 0, bootstrapStatus: Int32? = 0, jobServes: Bool = true, spawnStatus: Int32? = 0) {
        self.printFails = printFails
        serverAnswers = serverRuns
        loaded = jobRuns
        self.jobRuns = jobRuns
        self.answersFromCheck = answersFromCheck
        self.foregroundStatus = foregroundStatus
        self.bootstrapStatus = bootstrapStatus
        self.jobServes = jobServes
        self.spawnStatus = spawnStatus
    }

    var recorded: [(arguments: [String], environment: [String: String])] { lock.withLock { calls } }
    /// A job was booted out while its server ran: its chats would have ended.
    var endedARunningServer: Bool { lock.withLock { endedARunningJob } }
    /// The calls without the repeated answer checks while the starter waits.
    var sequence: [Call] {
        recorded.map { Self.kind(of: $0.arguments) }.reduce(into: []) { result, call in
            if call == .answers, result.last == .answers { return }
            result.append(call)
        }
    }

    static func kind(of arguments: [String]) -> Call {
        if arguments.contains("list-sessions") { return .answers }
        if arguments.suffix(2) == ["-D", "-V"] { return .foregroundCheck }
        if arguments.first == "/bin/launchctl", arguments.count > 1 {
            switch arguments[1] {
            case "print": return .print
            case "bootout": return .bootout
            case "bootstrap": return .bootstrap
            default: return .other
            }
        }
        if arguments.last == "start-server" { return .startServer }
        return .other
    }

    func run(_ arguments: [String], environment: [String: String]) -> Int32? {
        lock.withLock {
            calls.append((arguments, environment))
            switch Self.kind(of: arguments) {
            case .answers:
                answerChecks += 1
                if let answersFromCheck, answerChecks >= answersFromCheck { serverAnswers = true }
                return serverAnswers ? 0 : 1
            case .foregroundCheck: return foregroundStatus
            case .print: return 0
            case .bootout:
                guard loaded else { return 3 }
                if jobRuns { endedARunningJob = true }
                loaded = false
                jobRuns = false
                return 0
            case .bootstrap:
                guard bootstrapStatus == 0, !loaded else { return bootstrapStatus == 0 ? 5 : bootstrapStatus }
                loaded = true
                if jobServes {
                    jobRuns = true
                    serverAnswers = true
                }
                return 0
            case .startServer:
                if spawnStatus == 0 { serverAnswers = true }
                return spawnStatus
            case .other: return 0
            }
        }
    }

    /// `launchctl print`: 113 for a job launchd does not hold, its `pid = …` line while it runs.
    func read(_ arguments: [String]) -> TmuxCallResult? {
        lock.withLock {
            calls.append((arguments, [:]))
            if printFails { return nil }
            guard loaded else { return TmuxCallResult(status: 113, output: "") }
            let state = jobRuns ? "\tstate = running\n\tpid = 4242\n" : "\tstate = not running\n"
            return TmuxCallResult(status: 0, output: "gui/501/x = {\n\tactive count = 1\n\(state)}\n")
        }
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
    private let tmux = URL(filePath: "/opt/homebrew/bin/tmux")

    private func makeSupport() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "TmuxServerStarterTests-\(UUID().uuidString)")
            .appending(path: "Support")
    }

    private func cleanUp(_ support: URL) {
        try? FileManager.default.removeItem(at: support.deletingLastPathComponent())
    }

    private func starter(_ support: URL, _ launchd: FakeLaunchd, environment: [String: String] = ["PATH": "/usr/bin"],
                         socketName: String = WorkdeckTmux.socketName,
                         label: String = TmuxServerStarter.standardLabel) -> TmuxServerStarter {
        TmuxServerStarter(supportDirectory: support, runner: launchd, environment: environment,
                          isExecutable: { $0 == "/opt/homebrew/bin/tmux" }, socketName: socketName, label: label,
                          answerTimeout: .milliseconds(300), call: { launchd.read($0) })
    }

    private func jobFile(_ support: URL) -> URL { support.appending(path: "tmux-server.plist") }

    private func readJob(_ support: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: jobFile(support))
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func theStandardJobIsWorkdecksOwn() {
        #expect(TmuxServerStarter.standardLabel == "com.appcreators.workdeck.tmux")
    }

    /// Exactly the job's keys: a server in the foreground, started once now, never again by launchd, and never at login.
    @Test func theJobsPropertyList() throws {
        let job = TmuxServerJob(label: "com.appcreators.workdeck.tmux-test-1",
                                arguments: ["/opt/homebrew/bin/tmux", "-D", "-u", "-L", "workdeck-test-1", "-f", "/s/tmux.conf"],
                                environment: ["PATH": "/usr/bin", "LANG": "de_DE.UTF-8"])
        let decoded = try #require(PropertyListSerialization.propertyList(from: try job.propertyList(), format: nil)
            as? [String: Any])
        #expect(Set(decoded.keys) == ["Label", "ProgramArguments", "EnvironmentVariables", "RunAtLoad", "KeepAlive",
                                      "AbandonProcessGroup", "ProcessType", "StandardInPath", "StandardOutPath",
                                      "StandardErrorPath"])
        #expect(decoded["Label"] as? String == "com.appcreators.workdeck.tmux-test-1")
        #expect(decoded["ProgramArguments"] as? [String]
            == ["/opt/homebrew/bin/tmux", "-D", "-u", "-L", "workdeck-test-1", "-f", "/s/tmux.conf"])
        #expect(decoded["EnvironmentVariables"] as? [String: String] == ["PATH": "/usr/bin", "LANG": "de_DE.UTF-8"])
        #expect(decoded["RunAtLoad"] as? Bool == true)
        #expect(decoded["KeepAlive"] as? Bool == false)
        #expect(decoded["AbandonProcessGroup"] as? Bool == true)
        #expect(decoded["ProcessType"] as? String == "Interactive")
        for key in ["StandardInPath", "StandardOutPath", "StandardErrorPath"] {
            #expect(decoded[key] as? String == "/dev/null")
        }
    }

    /// Nothing answers: the configuration and the job are written, then the job is booted out and bootstrapped.
    @Test func startRunsTheServerAsALaunchdJob() throws {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd()
        #expect(starter(support, launchd).start() == nil)

        let conf = support.appending(path: "tmux.conf")
        #expect(try String(contentsOf: conf, encoding: .utf8) == WorkdeckTmux.configuration)
        for file in [conf, jobFile(support)] {
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
        #expect(launchd.sequence == [.answers, .foregroundCheck, .print, .bootout, .bootstrap, .answers])
        let calls = launchd.recorded.map(\.arguments)
        try #require(calls.count >= 5)
        let service = "gui/\(getuid())"
        #expect(calls[0] == WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listSessions))
        #expect(calls[1] == WorkdeckTmux.foregroundCheckArguments(tmux))
        #expect(calls[2] == ["/bin/launchctl", "print", "\(service)/com.appcreators.workdeck.tmux"])
        #expect(calls[3] == ["/bin/launchctl", "bootout", "\(service)/com.appcreators.workdeck.tmux"])
        #expect(calls[4] == ["/bin/launchctl", "bootstrap", service, jobFile(support).path])
        let job = try readJob(support)
        #expect(job["Label"] as? String == "com.appcreators.workdeck.tmux")
        #expect(job["ProgramArguments"] as? [String] == WorkdeckTmux.foregroundServerArguments(tmux, configuration: conf))
        // Nothing in Library/LaunchAgents: the server never starts at login.
        #expect(!jobFile(support).path.contains("LaunchAgents"))
    }

    /// A server that answers, however it was started, keeps running: no job is booted out or bootstrapped.
    @Test func aServerThatAnswersIsLeftAlone() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(serverRuns: true)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers])
        #expect(!FileManager.default.fileExists(atPath: jobFile(support).path))
    }

    /// The app's environment as `open` hands it on from a terminal where an agent ran `make install`: the launch context,
    /// tmux's own variables, the agent's and the shell's, and a secret the shell exported.
    private static let launchedFromAnAgent = [
        "HOME": "/Users/me", "USER": "me", "LOGNAME": "me", "SHELL": "/bin/zsh", "PATH": "/usr/bin:/opt/agent/bin",
        "TMPDIR": "/var/folders/x/T/", "LANG": "de_DE.UTF-8", "LC_CTYPE": "UTF-8", "LC_ALL": "de_DE.UTF-8",
        "SSH_AUTH_SOCK": "/private/tmp/com.apple.launchd.x/Listeners", "__CF_USER_TEXT_ENCODING": "0x1F5:0x0:0x0",
        "COMMAND_MODE": "unix2003",
        "__CFBundleIdentifier": "com.appcreators.workdeck", "XPC_SERVICE_NAME": "z", "XPC_FLAGS": "0x0",
        "TMUX": "/tmp/tmux-501/default,1,0", "TMUX_TMPDIR": "/y", "TMUX_PANE": "%1",
        "CLAUDECODE": "1", "CLAUDE_CONFIG_DIR": "/Users/me/.claude-dev", "CLAUDE_CODE_ENTRYPOINT": "cli", "AI_AGENT": "a",
        "GIT_EDITOR": "true", "MAKEFLAGS": "-j", "MAKELEVEL": "1", "MFLAGS": "", "COREPACK_ENABLE_AUTO_PIN": "0",
        "TERM": "xterm-256color", "TERM_PROGRAM": "Apple_Terminal", "TERM_PROGRAM_VERSION": "455", "TERM_SESSION_ID": "w0",
        "PWD": "/Users/me/p", "OLDPWD": "/", "SHLVL": "3", "_": "/usr/bin/make", "SECRET_TOKEN": "s", "LC": "no locale",
    ]

    /// The job's environment is the server's: only what a chat's login shell needs of the app's (an allowlist), so
    /// nothing of whoever launched Workdeck (a terminal, an agent, `make`) reaches the chats; `zsh -il` sets the rest.
    @Test func environmentForTheServer() throws {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd()
        _ = starter(support, launchd, environment: Self.launchedFromAnAgent).start()
        let expected = [
            "HOME": "/Users/me", "USER": "me", "LOGNAME": "me", "SHELL": "/bin/zsh", "PATH": "/usr/bin:/opt/agent/bin",
            "TMPDIR": "/var/folders/x/T/", "LANG": "de_DE.UTF-8", "LC_CTYPE": "UTF-8", "LC_ALL": "de_DE.UTF-8",
            "SSH_AUTH_SOCK": "/private/tmp/com.apple.launchd.x/Listeners", "__CF_USER_TEXT_ENCODING": "0x1F5:0x0:0x0",
            "COMMAND_MODE": "unix2003",
        ]
        #expect(try readJob(support)["EnvironmentVariables"] as? [String: String] == expected)
        for call in launchd.recorded where FakeLaunchd.kind(of: call.arguments) != .print {
            #expect(call.environment == expected)
        }

        let missing = FakeLaunchd()
        _ = starter(support, missing, environment: ["PATH": "/usr/bin"]).start()
        #expect(try readJob(support)["EnvironmentVariables"] as? [String: String]
            == ["PATH": "/usr/bin", "LANG": "en_US.UTF-8"])
    }

    /// The spawn the job falls back to gets the same environment.
    @Test func theFallbackSpawnGetsTheServersEnvironment() throws {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(bootstrapStatus: 5)
        #expect(starter(support, launchd, environment: Self.launchedFromAnAgent).start() == nil)
        let spawn = try #require(launchd.recorded.last { FakeLaunchd.kind(of: $0.arguments) == .startServer })
        #expect(Set(spawn.environment.keys) == ["HOME", "USER", "LOGNAME", "SHELL", "PATH", "TMPDIR", "LANG", "LC_CTYPE",
                                                 "LC_ALL", "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING", "COMMAND_MODE"])
    }

    /// The spawn of before when the job cannot run: the chats work, unprotected.
    @Test func aFailedBootstrapFallsBackToTheSpawn() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(bootstrapStatus: 5)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .foregroundCheck, .print, .bootout, .bootstrap, .startServer])
        #expect(launchd.recorded.last?.arguments
            == WorkdeckTmux.startServerArguments(tmux, configuration: support.appending(path: "tmux.conf")))
    }

    /// A tmux older than 3.2 has no `-D`: no job, the spawn of before.
    @Test func aTmuxWithoutForegroundModeFallsBackToTheSpawn() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(foregroundStatus: 1)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .foregroundCheck, .startServer])
    }

    /// A job whose server never answers is left as it is (the next start boots it out once it no longer runs), and the
    /// server starts as before.
    @Test func aJobThatNeverAnswersFallsBackToTheSpawn() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(jobServes: false)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .foregroundCheck, .print, .bootout, .bootstrap, .answers, .startServer])
    }

    /// A job whose server runs but does not answer (a tmux upgraded under it, its socket file removed) is never booted
    /// out: its chats keep running, and the server starts as before.
    @Test func aRunningJobIsNeverBootedOut() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(jobRuns: true)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .foregroundCheck, .print, .answers, .startServer])
        #expect(!launchd.endedARunningServer)
    }

    /// A job launchd does not describe might run: it is left alone too.
    @Test func aJobThatCannotBeReadIsNeverBootedOut() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(jobRuns: true, printFails: true)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .foregroundCheck, .print, .answers, .startServer])
        #expect(!launchd.endedARunningServer)
    }

    /// A job's server that is still coming up (started just before the app restarted) is waited for.
    @Test func aRunningJobsServerIsWaitedFor() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(jobRuns: true, answersFromCheck: 3)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .foregroundCheck, .print, .answers])
        #expect(!launchd.endedARunningServer)
    }

    /// Tests name a socket and a label of their own; every call uses them.
    @Test func aPrivateSocketAndLabel() throws {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd()
        let label = "com.appcreators.workdeck.tmux-test-7"
        #expect(starter(support, launchd, socketName: "workdeck-test-7", label: label).start() == nil)
        let calls = launchd.recorded.map(\.arguments)
        try #require(calls.count >= 4)
        #expect(calls[0] == WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listSessions, socketName: "workdeck-test-7"))
        #expect(calls[3] == ["/bin/launchctl", "bootout", "gui/\(getuid())/\(label)"])
        #expect(calls.allSatisfy { !$0.contains("workdeck") })
        let job = try readJob(support)
        #expect(job["Label"] as? String == label)
        #expect(job["ProgramArguments"] as? [String] == WorkdeckTmux.foregroundServerArguments(
            tmux, configuration: support.appending(path: "tmux.conf"), socketName: "workdeck-test-7"))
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
        // The job and the spawn both fail.
        let launchd = FakeLaunchd(bootstrapStatus: 5, spawnStatus: 1)
        #expect(starter(support, launchd).start() == "Couldn't start Workdeck's tmux.")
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
