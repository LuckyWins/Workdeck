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
/// and a job booted out while it runs ends its server. The job's file is read when it is bootstrapped, as launchd
/// reads it then.
private final class FakeLaunchd: ProgramRunning, @unchecked Sendable {
    enum Call: Equatable {
        case answers, serverPID, print, bootout, bootstrap, openInstance, signal, startServer, other
    }

    /// The process of a job that runs, as `launchctl print` gives it.
    static let jobPID: Int32 = 4242

    private let lock = NSLock()
    private var calls: [(arguments: [String], environment: [String: String])] = []
    private var timeouts: [Duration?] = []
    private var serverAnswers: Bool
    private var loaded: Bool
    private var jobRuns: Bool
    private var answerChecks = 0
    private var endedARunningJob = false
    private var jobFiles: [Data] = []
    private var signals: [(pid: pid_t, signal: Int32)] = []
    private var serverIsTheJobs: Bool
    /// The answer check from which a server that is still coming up answers (1 is the first).
    let answersFromCheck: Int?
    let bootstrapStatus: Int32?
    /// A bootstrapped job whose server comes up (else it never answers).
    let jobServes: Bool
    let spawnStatus: Int32?
    /// `launchctl print` does not end in time.
    let printFails: Bool
    /// `launchctl print`'s status for a job it holds, when not 0: an error that says nothing of the job.
    let printStatus: Int32
    /// A running job's server answers again once sent SIGUSR1 (tmux creates its socket again).
    let answersAfterSignal: Bool
    /// The answer check at which a running job's process ends (launchd still holds the job).
    let jobEndsAtCheck: Int?
    /// `open`'s status for the separate instance, and whether that instance bootstraps the job.
    let openStatus: Int32?
    let instanceBootstraps: Bool
    /// The instance bootstraps the job only after `open` ended, just before the starter's own bootstrap.
    let lateInstance: Bool

    init(serverRuns: Bool = false, serverIsTheJobs: Bool = false, loaded: Bool? = nil, jobRuns: Bool = false,
         answersFromCheck: Int? = nil, printFails: Bool = false, printStatus: Int32 = 0, answersAfterSignal: Bool = false,
         jobEndsAtCheck: Int? = nil, bootstrapStatus: Int32? = 0, jobServes: Bool = true, spawnStatus: Int32? = 0,
         openStatus: Int32? = 0, instanceBootstraps: Bool = true, lateInstance: Bool = false) {
        self.jobEndsAtCheck = jobEndsAtCheck
        self.openStatus = openStatus
        self.instanceBootstraps = instanceBootstraps
        self.lateInstance = lateInstance
        self.printFails = printFails
        self.printStatus = printStatus
        self.answersAfterSignal = answersAfterSignal
        serverAnswers = serverRuns
        self.serverIsTheJobs = serverIsTheJobs
        self.loaded = loaded ?? jobRuns
        self.jobRuns = jobRuns
        self.answersFromCheck = answersFromCheck
        self.bootstrapStatus = bootstrapStatus
        self.jobServes = jobServes
        self.spawnStatus = spawnStatus
    }

    var recorded: [(arguments: [String], environment: [String: String])] { lock.withLock { calls } }
    /// The timeout each `run` was given, in the order of `recorded` (`nil`: the runner's own; reads have none).
    var recordedTimeouts: [Duration?] { lock.withLock { timeouts } }
    /// A job was booted out while its server ran: its chats would have ended.
    var endedARunningServer: Bool { lock.withLock { endedARunningJob } }
    /// The job's file as each bootstrap found it.
    var bootstrappedJobs: [Data] { lock.withLock { jobFiles } }
    var sentSignals: [(pid: pid_t, signal: Int32)] { lock.withLock { signals } }
    /// The calls without the repeated answer checks while the starter waits.
    var sequence: [Call] {
        recorded.map { Self.kind(of: $0.arguments) }.reduce(into: []) { result, call in
            if call == .answers, result.last == .answers { return }
            result.append(call)
        }
    }

    static func kind(of arguments: [String]) -> Call {
        if arguments.contains("list-sessions") { return .answers }
        if arguments.contains("display-message") { return .serverPID }
        if arguments.first == "kill" { return .signal }
        if arguments.first == "/usr/bin/open", arguments.last == TmuxJobInstance.argument { return .openInstance }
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
        run(arguments, environment: environment, given: nil)
    }

    func run(_ arguments: [String], environment: [String: String], timeout: Duration) -> Int32? {
        run(arguments, environment: environment, given: timeout)
    }

    private func run(_ arguments: [String], environment: [String: String], given timeout: Duration?) -> Int32? {
        lock.withLock {
            calls.append((arguments, environment))
            timeouts.append(timeout)
            switch Self.kind(of: arguments) {
            case .answers:
                answerChecks += 1
                if let answersFromCheck, answerChecks >= answersFromCheck { serverAnswers = true }
                if let jobEndsAtCheck, answerChecks >= jobEndsAtCheck { jobRuns = false }
                return serverAnswers ? 0 : 1
            case .bootout:
                guard loaded else { return 3 }
                if jobRuns { endedARunningJob = true }
                loaded = false
                jobRuns = false
                return 0
            case .bootstrap:
                if let file = arguments.last, let data = FileManager.default.contents(atPath: file) { jobFiles.append(data) }
                if lateInstance, !loaded { load() }
                guard bootstrapStatus == 0, !loaded else { return bootstrapStatus == 0 ? 5 : bootstrapStatus }
                load()
                return 0
            case .openInstance:
                // The instance reads the job's file from the support folder, as the starter wrote it.
                guard openStatus == 0, instanceBootstraps, !lateInstance, !loaded else { return openStatus }
                if let file = instanceJobFile, let data = FileManager.default.contents(atPath: file.path) { jobFiles.append(data) }
                load()
                return 0
            case .startServer:
                if spawnStatus == 0 {
                    serverAnswers = true
                    serverIsTheJobs = false
                }
                return spawnStatus
            case .serverPID, .print, .signal, .other: return 0
            }
        }
    }

    /// The job's file the separate instance reads (the starter's support folder's).
    var instanceJobFile: URL?

    /// A bootstrapped job: launchd holds it, and its server comes up when `jobServes`.
    private func load() {
        loaded = true
        if jobServes {
            jobRuns = true
            serverAnswers = true
            serverIsTheJobs = true
        }
    }

    /// `launchctl print`: 113 for a job launchd does not hold, its `pid = …` line while it runs. `display-message`: the
    /// server's process while one answers, the job's when it is the job's.
    func read(_ arguments: [String]) -> TmuxCallResult? {
        lock.withLock {
            calls.append((arguments, [:]))
            timeouts.append(nil)
            if Self.kind(of: arguments) == .serverPID {
                guard serverAnswers else { return TmuxCallResult(status: 1, output: "") }
                return TmuxCallResult(status: 0, output: "\(serverIsTheJobs ? Self.jobPID : 777)\n")
            }
            if printFails { return nil }
            guard loaded else { return TmuxCallResult(status: 113, output: "") }
            if printStatus != 0 { return TmuxCallResult(status: printStatus, output: "") }
            let state = jobRuns ? "\tstate = running\n\tpid = \(Self.jobPID)\n" : "\tstate = not running\n"
            return TmuxCallResult(status: 0, output: "gui/501/x = {\n\tactive count = 1\n\(state)}\n")
        }
    }

    /// `kill`: SIGUSR1 to the job's process makes its server answer again when `answersAfterSignal`.
    func send(_ pid: pid_t, _ signal: Int32) -> Int32 {
        lock.withLock {
            calls.append((["kill", "\(signal)", "\(pid)"], [:]))
            timeouts.append(nil)
            signals.append((pid, signal))
            if pid == Self.jobPID, jobRuns, answersAfterSignal { serverAnswers = true }
            return 0
        }
    }
}

/// Counts calls, from any thread: the first is 1.
private final class CallCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

/// Collects the lines a starter logs.
private final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var lines: [String] { lock.withLock { stored } }
    func append(_ line: String) { lock.withLock { stored.append(line) } }
}

/// launchd does not hold Workdeck's job: no starter in these tests reaches the real one.
private let noJob: TmuxCall = { _ in TmuxCallResult(status: 113, output: "") }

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
                         label: String = TmuxServerStarter.standardLabel, log: LogLines? = nil,
                         executable: String = "/opt/homebrew/bin/tmux", instance: TmuxJobInstance? = nil) -> TmuxServerStarter {
        launchd.instanceJobFile = jobFile(support)
        return TmuxServerStarter(supportDirectory: support, runner: launchd, environment: environment,
                          isExecutable: { $0 == "/opt/homebrew/bin/tmux" }, socketName: socketName, label: label,
                          instance: { instance }, answerTimeout: .milliseconds(300), call: { launchd.read($0) },
                          signal: { launchd.send($0, $1) }, executablePath: { _ in executable }, logged: { log?.append($0) })
    }

    private func jobFile(_ support: URL) -> URL { support.appending(path: "tmux-server.plist") }

    /// The job's file as `launchctl bootstrap` found it.
    private func bootstrappedJob(_ launchd: FakeLaunchd) throws -> [String: Any] {
        let data = try #require(launchd.bootstrappedJobs.last)
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    /// Reads the job's file: the environment tests' name for it.
    private func readJob(_ support: URL, _ launchd: FakeLaunchd) throws -> [String: Any] {
        try bootstrappedJob(launchd)
    }

    @Test func theStandardJobIsWorkdecksOwn() {
        #expect(TmuxServerStarter.standardLabel == "com.appcreators.workdeck.tmux")
        #expect(TmuxServerStarter.label(forSocket: "workdeck") == TmuxServerStarter.standardLabel)
        #expect(TmuxServerStarter.jobFileName(forSocket: "workdeck") == "tmux-server.plist")
        // A build under test has a server of its own, and never the standard one's job.
        #expect(TmuxServerStarter.label(forSocket: "workdeck-test-0a1b") == "com.appcreators.workdeck.tmux.workdeck-test-0a1b")
        #expect(TmuxServerStarter.jobFileName(forSocket: "workdeck-test-0a1b") == "tmux-server.workdeck-test-0a1b.plist")
        #expect(TmuxServerStarter(supportDirectory: URL(filePath: "/tmp"), socketName: "workdeck-test-0a1b", call: { _ in nil }).label
            == "com.appcreators.workdeck.tmux.workdeck-test-0a1b")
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

    /// Nothing answers and launchd holds no job: the configuration and the job (mode 0600) are written and the job is
    /// bootstrapped; launchd does not read the job's file again, so it is removed.
    @Test func startRunsTheServerAsALaunchdJob() throws {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd()
        let log = LogLines()
        #expect(starter(support, launchd, log: log).start() == nil)

        let conf = support.appending(path: "tmux.conf")
        #expect(try String(contentsOf: conf, encoding: .utf8) == WorkdeckTmux.configuration)
        let mode = try FileManager.default.attributesOfItem(atPath: conf.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(launchd.sequence == [.answers, .print, .bootstrap, .answers])
        let calls = launchd.recorded.map(\.arguments)
        try #require(calls.count >= 3)
        let service = "gui/\(getuid())"
        #expect(calls[0] == WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listSessions))
        #expect(calls[1] == ["/bin/launchctl", "print", "\(service)/com.appcreators.workdeck.tmux"])
        #expect(calls[2] == ["/bin/launchctl", "bootstrap", service, jobFile(support).path])
        let job = try bootstrappedJob(launchd)
        #expect(job["Label"] as? String == "com.appcreators.workdeck.tmux")
        #expect(job["ProgramArguments"] as? [String] == WorkdeckTmux.foregroundServerArguments(tmux, configuration: conf))
        #expect(!FileManager.default.fileExists(atPath: jobFile(support).path))
        // Nothing in Library/LaunchAgents: the server never starts at login.
        #expect(!jobFile(support).path.contains("LaunchAgents"))
        // Bootstrapped here, the job is counted as the app's.
        #expect(log.lines == ["tmux server: started as the launchd job com.appcreators.workdeck.tmux, bootstrapped by "
                              + "Workdeck itself; its chats end if Workdeck quits or crashes while in front"])
    }

    /// The app's starter has a separate instance of Workdeck bootstrap the job (`open -n -g -j -W`), so launchd does not
    /// count the job as the app's; the instance reads the job's file, then it is removed.
    @Test func aSeparateInstanceBootstrapsTheJob() throws {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd()
        let log = LogLines()
        let instance = TmuxJobInstance(bundle: URL(filePath: "/Applications/Workdeck.app"))
        #expect(starter(support, launchd, log: log, instance: instance).start() == nil)
        #expect(launchd.sequence == [.answers, .print, .openInstance, .print, .answers])
        let open = try #require(launchd.recorded.map(\.arguments).first { FakeLaunchd.kind(of: $0) == .openInstance })
        #expect(open == ["/usr/bin/open", "-n", "-g", "-j", "-W", "/Applications/Workdeck.app", "--args", "--bootstrap-tmux-job"])
        let index = try #require(launchd.recorded.firstIndex { FakeLaunchd.kind(of: $0.arguments) == .openInstance })
        #expect(launchd.recordedTimeouts[index] == TmuxServerStarter.instanceTimeout)
        #expect(try bootstrappedJob(launchd)["Label"] as? String == "com.appcreators.workdeck.tmux")
        #expect(!FileManager.default.fileExists(atPath: jobFile(support).path))
        #expect(log.lines == ["tmux server: started as the launchd job com.appcreators.workdeck.tmux"])
        #expect(starter(support, launchd, instance: instance).serverState() == .job)
    }

    /// Bootstrapped here, the job is the unprotected one Copy Diagnostics names.
    @Test func aJobBootstrappedHereIsUnprotected() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd()
        let starter = starter(support, launchd)
        #expect(starter.start() == nil)
        #expect(starter.serverState() == .unprotectedJob)
    }

    /// A job launchd holds whose process ended is booted out before the instance bootstraps it again.
    @Test func aLoadedJobIsBootedOutBeforeTheInstance() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(loaded: true, jobRuns: false)
        let instance = TmuxJobInstance(bundle: URL(filePath: "/Applications/Workdeck.app"))
        #expect(starter(support, launchd, instance: instance).start() == nil)
        #expect(launchd.sequence == [.answers, .print, .bootout, .openInstance, .print, .answers])
        #expect(!launchd.endedARunningServer)
    }

    /// An instance that bootstraps the job only after `open` ended at its timeout: the bootstrap here finds the job and
    /// fails, and the job counts as the instance's; nothing is started as the app's child.
    @Test func aLateInstanceIsTheJobsBootstrap() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(openStatus: nil, instanceBootstraps: true, lateInstance: true)
        let log = LogLines()
        let instance = TmuxJobInstance(bundle: URL(filePath: "/Applications/Workdeck.app"))
        let starter = starter(support, launchd, log: log, instance: instance)
        #expect(starter.start() == nil)
        #expect(launchd.sequence == [.answers, .print, .openInstance, .print, .bootstrap, .print, .answers])
        #expect(!launchd.sequence.contains(.startServer))
        #expect(!FileManager.default.fileExists(atPath: jobFile(support).path))
        #expect(log.lines == ["tmux server: the separate Workdeck did not bootstrap the job",
                              "tmux server: started as the launchd job com.appcreators.workdeck.tmux"])
        #expect(starter.serverState() == .job)
    }

    /// An instance that did not bootstrap the job (it did not start, or refused the file): the starter bootstraps it
    /// itself, and says the chats are not protected.
    @Test(arguments: [(Int32?(0), false), (Int32?(1), true), (nil, true)])
    func anInstanceThatDidNotBootstrapIsReplacedByLaunchctl(open: Int32?, bootstraps: Bool) throws {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(openStatus: open, instanceBootstraps: bootstraps)
        let log = LogLines()
        let instance = TmuxJobInstance(bundle: URL(filePath: "/Applications/Workdeck.app"))
        #expect(starter(support, launchd, log: log, instance: instance).start() == nil)
        #expect(launchd.sequence == [.answers, .print, .openInstance, .print, .bootstrap, .answers])
        #expect(!FileManager.default.fileExists(atPath: jobFile(support).path))
        #expect(log.lines == ["tmux server: the separate Workdeck did not bootstrap the job",
                              "tmux server: started as the launchd job com.appcreators.workdeck.tmux, bootstrapped by "
                              + "Workdeck itself; its chats end if Workdeck quits or crashes while in front"])
    }

    /// launchd does not say whether the instance bootstrapped the job: the job's server answering decides, and nothing is
    /// bootstrapped twice.
    @Test func anInstanceLaunchdSaysNothingOfIsWaitedFor() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd()
        let printed = CallCount()
        let instance = TmuxJobInstance(bundle: URL(filePath: "/Applications/Workdeck.app"))
        launchd.instanceJobFile = jobFile(support)
        // The first print (before) says there is no job, the one after the instance does not answer.
        let starter = TmuxServerStarter(supportDirectory: support, runner: launchd, environment: ["PATH": "/usr/bin"],
                                        isExecutable: { $0 == "/opt/homebrew/bin/tmux" }, instance: { instance },
                                        answerTimeout: .milliseconds(300),
                                        call: { printed.next() == 1 ? launchd.read($0) : nil })
        #expect(starter.start() == nil)
        #expect(launchd.sequence == [.answers, .print, .openInstance, .answers])
    }

    /// A job's file left from an earlier start is written fresh, with mode 0600 from the start.
    @Test func theJobsFileIsWrittenFreshEachTime() throws {
        let support = makeSupport()
        defer { cleanUp(support) }
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("stale".utf8).write(to: jobFile(support))
        let launchd = FakeLaunchd()
        #expect(starter(support, launchd).start() == nil)
        #expect(try bootstrappedJob(launchd)["Label"] as? String == "com.appcreators.workdeck.tmux")
        #expect(!FileManager.default.fileExists(atPath: jobFile(support).path))
    }

    /// A job launchd still holds whose process ended (its server was killed, or quit) is booted out, which ends
    /// nothing, then bootstrapped again.
    @Test func aLoadedJobThatEndedIsBootedOutAndStartedAgain() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(loaded: true, jobRuns: false)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .print, .bootout, .bootstrap, .answers])
        #expect(!launchd.endedARunningServer)
    }

    /// A server that answers, however it was started, keeps running: no job is booted out or bootstrapped. Whether it is
    /// the job's is looked at once; the job's is not logged.
    @Test func aServerThatAnswersIsLeftAlone() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(serverRuns: true, serverIsTheJobs: true, jobRuns: true)
        let log = LogLines()
        let starter = starter(support, launchd, log: log)
        #expect(starter.start() == nil)
        #expect(starter.start() == nil)
        #expect(launchd.sequence == [.answers, .serverPID, .print, .answers])
        #expect(!FileManager.default.fileExists(atPath: jobFile(support).path))
        #expect(log.lines.isEmpty)
    }

    /// A server that answers but is not the job's (started by an older Workdeck, or as the app's child) is left alone,
    /// and logged once: its chats end if Workdeck quits or crashes while in front.
    @Test func aServerThatIsNotTheJobsIsLoggedOnce() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(serverRuns: true)
        let log = LogLines()
        let starter = starter(support, launchd, log: log)
        #expect(starter.start() == nil)
        #expect(starter.start() == nil)
        #expect(launchd.sequence == [.answers, .serverPID, .print, .answers])
        #expect(log.lines == [
            "tmux server: the server that answers is not the launchd job com.appcreators.workdeck.tmux; "
                + "its chats end if Workdeck quits or crashes while in front",
        ])
    }

    /// Copy Diagnostics' line: whether the server runs as the job.
    @Test func whetherTheServerRunsAsTheJob() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let cases: [(FakeLaunchd, TmuxServerStarter.ServerState?)] = [
            (FakeLaunchd(serverRuns: true, serverIsTheJobs: true, jobRuns: true), .job),
            (FakeLaunchd(serverRuns: true, jobRuns: true), .notJob),
            (FakeLaunchd(serverRuns: true), .notJob),
            (FakeLaunchd(), .noServer),
            (FakeLaunchd(serverRuns: true, printFails: true), nil),
        ]
        for (launchd, state) in cases {
            #expect(starter(support, launchd).serverState() == state)
            // Only reads: nothing is started, booted out or signalled.
            #expect(Set(launchd.sequence).isSubset(of: [.serverPID, .print]))
        }
        #expect(TmuxServerStarter.diagnosticsLine(.job) == "Workdeck's tmux server runs as its launchd job: yes")
        #expect(TmuxServerStarter.diagnosticsLine(.unprotectedJob) == "Workdeck's tmux server runs as its launchd job: yes, "
                + "bootstrapped by Workdeck itself (its chats end if Workdeck quits or crashes while in front)")
        #expect(TmuxServerStarter.diagnosticsLine(.notJob) == "Workdeck's tmux server runs as its launchd job: no")
        #expect(TmuxServerStarter.diagnosticsLine(.noServer) == "Workdeck's tmux server runs as its launchd job: no server")
        #expect(TmuxServerStarter.diagnosticsLine(nil) == "Workdeck's tmux server runs as its launchd job: unknown")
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
        // launchd gives the job the login session's own agent socket; one an SSH session forwarded ends with it.
        var job = expected
        job["SSH_AUTH_SOCK"] = nil
        #expect(try readJob(support, launchd)["EnvironmentVariables"] as? [String: String] == job)
        for call in launchd.recorded where ![.print, .serverPID, .signal].contains(FakeLaunchd.kind(of: call.arguments)) {
            #expect(call.environment == expected)
        }

        let missing = FakeLaunchd()
        _ = starter(support, missing, environment: ["PATH": "/usr/bin"]).start()
        #expect(try readJob(support, missing)["EnvironmentVariables"] as? [String: String]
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

    /// The spawn of before when the job cannot run, logged after it happened: the chats work, unprotected.
    @Test func aFailedBootstrapFallsBackToTheSpawn() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(bootstrapStatus: 5)
        let log = LogLines()
        #expect(starter(support, launchd, log: log).start() == nil)
        #expect(launchd.sequence == [.answers, .print, .bootstrap, .startServer])
        #expect(launchd.recorded.last?.arguments
            == WorkdeckTmux.startServerArguments(tmux, configuration: support.appending(path: "tmux.conf")))
        // The job's file is removed whatever came of it.
        #expect(!FileManager.default.fileExists(atPath: jobFile(support).path))
        #expect(log.lines == [
            "tmux server: launchctl bootstrap failed",
            "tmux server: started as Workdeck's child, not as the launchd job com.appcreators.workdeck.tmux; "
                + "its chats end if Workdeck quits or crashes while in front",
        ])
    }

    /// A job whose server never answers is left as it is (the next start boots it out once it no longer runs), and the
    /// server starts as before.
    @Test func aJobThatNeverAnswersFallsBackToTheSpawn() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(jobServes: false)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .print, .bootstrap, .answers, .startServer])
    }

    /// A job whose server runs but does not answer (its socket file removed under it) is sent SIGUSR1, on which tmux
    /// creates its socket again; it is never booted out.
    @Test func aRunningJobThatLostItsSocketIsSignalled() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(jobRuns: true, answersAfterSignal: true)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .print, .answers, .print, .signal, .answers])
        #expect(launchd.sentSignals.map(\.pid) == [FakeLaunchd.jobPID])
        #expect(launchd.sentSignals.map(\.signal) == [SIGUSR1])
        #expect(!launchd.endedARunningServer)
    }

    /// A job whose server runs but does not answer even then (a tmux upgraded under it) is never booted out: its chats
    /// keep running, and the server starts as before.
    @Test func aRunningJobIsNeverBootedOut() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(jobRuns: true)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .print, .answers, .print, .signal, .answers, .startServer])
        #expect(!launchd.endedARunningServer)
    }

    /// The job's process is read again before the signal and gets it only while it is the same process running the
    /// job's tmux: a process that took its number meanwhile is never signalled.
    @Test func aJobsProcessThatIsNotItsTmuxIsNeverSignalled() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(jobRuns: true, answersAfterSignal: true)
        #expect(starter(support, launchd, executable: "/usr/bin/somethingelse").start() == nil)
        #expect(launchd.sequence == [.answers, .print, .answers, .print, .startServer])
        #expect(launchd.sentSignals.isEmpty)
        #expect(!launchd.endedARunningServer)
    }

    /// A job whose process ended while its server was waited for is booted out and bootstrapped again, not replaced by
    /// a server started as the app's child.
    @Test func aJobThatEndsWhileWaitedForIsStartedAgain() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(jobRuns: true, jobEndsAtCheck: 2)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .print, .answers, .print, .bootout, .bootstrap, .answers])
        #expect(launchd.sentSignals.isEmpty)
        #expect(!launchd.endedARunningServer)
    }

    /// Whether a server answers is asked with a short timeout of its own: a tmux that hangs holds a start for seconds,
    /// not for the runner's ten.
    @Test func theServerIsAskedWithAShortTimeout() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(jobServes: false)
        _ = starter(support, launchd).start()
        let asked = zip(launchd.recorded, launchd.recordedTimeouts)
        for (call, timeout) in asked {
            let isProbe = FakeLaunchd.kind(of: call.arguments) == .answers
            #expect(timeout == (isProbe ? TmuxServerStarter.probeTimeout : nil), "\(call.arguments)")
        }
        #expect(TmuxServerStarter.probeTimeout == .seconds(2))
    }

    /// A job launchd does not describe might run: it is left alone too, and nothing is signalled.
    @Test func aJobThatCannotBeReadIsNeverBootedOut() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(jobRuns: true, printFails: true)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .print, .answers, .startServer])
        #expect(!launchd.endedARunningServer)
    }

    /// Only 113 means launchd holds no such job: any other error says nothing of it, so it might run.
    @Test func aJobLaunchdAnswersWithAnotherErrorIsNeverBootedOut() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(jobRuns: true, printStatus: 5)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .print, .answers, .startServer])
        #expect(!launchd.endedARunningServer)
    }

    /// A job's server that is still coming up (started just before the app restarted) is waited for.
    @Test func aRunningJobsServerIsWaitedFor() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(jobRuns: true, answersFromCheck: 3)
        #expect(starter(support, launchd).start() == nil)
        #expect(launchd.sequence == [.answers, .print, .answers])
        #expect(!launchd.endedARunningServer)
    }

    /// Tests name a socket and a label of their own; every call uses them.
    @Test func aPrivateSocketAndLabel() throws {
        let support = makeSupport()
        defer { cleanUp(support) }
        let launchd = FakeLaunchd(loaded: true)
        let label = "com.appcreators.workdeck.tmux-test-7"
        #expect(starter(support, launchd, socketName: "workdeck-test-7", label: label).start() == nil)
        let calls = launchd.recorded.map(\.arguments)
        try #require(calls.count >= 4)
        #expect(calls[0] == WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listSessions, socketName: "workdeck-test-7"))
        #expect(calls[1] == ["/bin/launchctl", "print", "gui/\(getuid())/\(label)"])
        #expect(calls[2] == ["/bin/launchctl", "bootout", "gui/\(getuid())/\(label)"])
        #expect(calls.allSatisfy { !$0.contains("workdeck") })
        let job = try bootstrappedJob(launchd)
        #expect(job["Label"] as? String == label)
        #expect(job["ProgramArguments"] as? [String] == WorkdeckTmux.foregroundServerArguments(
            tmux, configuration: support.appending(path: "tmux.conf"), socketName: "workdeck-test-7"))
        let server = TmuxServerStarter(supportDirectory: support, runner: launchd, environment: ["PATH": "/usr/bin"],
                                       isExecutable: { $0 == "/opt/homebrew/bin/tmux" }, socketName: "workdeck-test-7",
                                       label: label, call: { launchd.read($0) }, signal: { launchd.send($0, $1) })
        _ = server.serverState()
        #expect(launchd.recorded.last?.arguments == ["/bin/launchctl", "print", "gui/\(getuid())/\(label)"])
        let pidCall = try #require(launchd.recorded.last { FakeLaunchd.kind(of: $0.arguments) == .serverPID })
        #expect(pidCall.arguments == WorkdeckTmux.clientArguments(tmux, ["display-message", "-p", "#{pid}"],
                                                                  socketName: "workdeck-test-7"))
    }

    @Test func withoutTmuxItSaysSo() {
        let support = makeSupport()
        defer { cleanUp(support) }
        let runner = RecordingRunner()
        let starter = TmuxServerStarter(supportDirectory: support, runner: runner,
                                        environment: ["PATH": "/usr/bin"], isExecutable: { _ in false }, call: noJob)
        #expect(starter.start() == "tmux is not installed on this Mac.")
        #expect(runner.recorded.isEmpty)
    }

    @Test func aFailedStartSaysSo() {
        let support = makeSupport()
        defer { cleanUp(support) }
        for status in [1, nil] as [Int32?] {
            let starter = TmuxServerStarter(supportDirectory: support, runner: RecordingRunner(status: status),
                                            environment: [:], isExecutable: { _ in true }, call: noJob)
            #expect(starter.start() == "Couldn't start Workdeck's tmux.")
        }
        // The job and the spawn both fail, each logged after it happened.
        let launchd = FakeLaunchd(bootstrapStatus: 5, spawnStatus: 1)
        let log = LogLines()
        #expect(starter(support, launchd, log: log).start() == "Couldn't start Workdeck's tmux.")
        #expect(log.lines == ["tmux server: launchctl bootstrap failed", "tmux server: did not start as Workdeck's child either"])
    }

    /// Off the main actor and the cooperative pool, one start at a time.
    @Test @MainActor func backgroundStartsRunOneAtATime() async {
        let support = makeSupport()
        defer { cleanUp(support) }
        let runner = SlowRunner()
        let starter = TmuxServerStarter(supportDirectory: support, runner: runner, environment: ["PATH": "/usr/bin"],
                                        isExecutable: { _ in true }, call: noJob)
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
                                        isExecutable: { _ in true }, call: noJob)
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

    /// A call's own timeout replaces the runner's.
    @Test func aCallsOwnTimeoutWins() {
        let started = ContinuousClock.now
        let runner = SystemProgramRunner(timeout: .seconds(60))
        #expect(runner.run(["/bin/sleep", "30"], environment: [:], timeout: .milliseconds(200)) == nil)
        #expect(ContinuousClock.now - started < .seconds(20))
        #expect(runner.run(["/usr/bin/true"], environment: [:], timeout: .seconds(5)) == 0)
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
        let starter = TmuxServerStarter(supportDirectory: FileManager.default.temporaryDirectory, call: noJob)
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
