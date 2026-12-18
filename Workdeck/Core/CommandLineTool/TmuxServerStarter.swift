import Foundation
import OSLog
import Synchronization

/// Runs a program to its end. `arguments[0]` is the executable's path.
nonisolated protocol ProgramRunning: Sendable {
    /// The exit status, or `nil` when the program cannot start or does not end in time.
    func run(_ arguments: [String], environment: [String: String]) -> Int32?
    /// The same, waiting at most `timeout` instead of the runner's own.
    func run(_ arguments: [String], environment: [String: String], timeout: Duration) -> Int32?
}

nonisolated extension ProgramRunning {
    /// A runner with no timeout of its own (a test's) ignores it.
    func run(_ arguments: [String], environment: [String: String], timeout: Duration) -> Int32? {
        run(arguments, environment: environment)
    }
}

/// Runs a program with no input and no output, waiting at most `timeout` seconds.
///
/// It starts the program as `Process` would: standard input, output and error on `/dev/null`, no other descriptor,
/// every signal at its default action and none blocked, since a child inherits both (the app ignores SIGTERM for its
/// own handler). With `disclaimsResponsibility` the program is responsible for itself for macOS's privacy
/// permissions (TCC) instead of the app: its prompts name it, and it never uses the app's grants.
nonisolated struct SystemProgramRunner: ProgramRunning {
    var timeout: Duration
    var disclaimsResponsibility: Bool

    init(timeout: Duration = .seconds(10), disclaimsResponsibility: Bool = false) {
        self.timeout = timeout
        self.disclaimsResponsibility = disclaimsResponsibility
    }

    func run(_ arguments: [String], environment: [String: String]) -> Int32? {
        run(arguments, environment: environment, timeout: timeout)
    }

    func run(_ arguments: [String], environment: [String: String], timeout: Duration) -> Int32? {
        guard let child = Self.spawn(arguments, environment: environment,
                                     disclaimsResponsibility: disclaimsResponsibility) else { return nil }
        switch Self.wait(for: child, until: .now + timeout) {
        case .ended(let status): return status
        case .lost: return nil
        case .running: break
        }
        kill(child, SIGTERM)
        if case .running = Self.wait(for: child, until: .now + .seconds(1)) {
            kill(child, SIGKILL)
            // Reaped off this thread: the start returns at once, as it did before the kill.
            DispatchQueue.global().async {
                var status: Int32 = 0
                while waitpid(child, &status, 0) == -1, errno == EINTR {}
            }
        }
        return nil
    }

    /// The started program's process, or `nil` when it cannot start. Internal for tests.
    static func spawn(_ arguments: [String], environment: [String: String], disclaimsResponsibility: Bool) -> pid_t? {
        guard let path = arguments.first else { return nil }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigfillset(&defaults)
        sigdelset(&defaults, SIGKILL)
        sigdelset(&defaults, SIGSTOP)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &mask)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
        if disclaimsResponsibility {
            ResponsibilityDisclaim.apply(to: &attributes)
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

        let argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { envp.forEach { free($0) } }
        var child: pid_t = 0
        guard posix_spawn(&child, path, &actions, &attributes, argv, envp) == 0 else { return nil }
        return child
    }

    private enum Wait {
        /// `Process.terminationStatus`: the exit code, or the signal that ended it.
        case ended(Int32)
        case running
        /// It cannot be waited for (no longer this process's child).
        case lost
    }

    /// Polls the child every 10 ms until it ends or `deadline` passes.
    private static func wait(for child: pid_t, until deadline: ContinuousClock.Instant) -> Wait {
        var status: Int32 = 0
        while true {
            let result = waitpid(child, &status, WNOHANG)
            if result == child {
                // `WIFEXITED`, `WEXITSTATUS` and `WTERMSIG` are macros Swift cannot import.
                let signal = status & 0x7F
                return .ended(signal == 0 ? (status >> 8) & 0xFF : signal)
            }
            if result == -1, errno != EINTR { return .lost }
            if ContinuousClock.now >= deadline { return .running }
            usleep(10_000)
        }
    }
}

/// `responsibility_spawnattrs_setdisclaim`, a libSystem function without a public header: a program started with it
/// is responsible for itself for macOS's privacy permissions, not the app that started it.
nonisolated enum ResponsibilityDisclaim {
    typealias Function = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32

    /// Looked up once (RTLD_DEFAULT is -2); `nil`, logged once, on a macOS without it.
    nonisolated(unsafe) static let function: Function? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else {
            WorkdeckLog.cli.error("responsibility_spawnattrs_setdisclaim is missing: programs start without disclaiming")
            return nil
        }
        return unsafeBitCast(symbol, to: Function.self)
    }()

    /// Sets the attribute. Without the function, or when it fails, the program starts as the app's.
    static func apply(to attributes: inout posix_spawnattr_t?) {
        guard let function else { return }
        if function(&attributes, 1) != 0 {
            WorkdeckLog.cli.error("responsibility_spawnattrs_setdisclaim failed: the program starts without disclaiming")
        }
    }
}

/// Starts Workdeck's tmux server in the app's login session, as a launchd job of its own in the user's GUI domain
/// (`com.appcreators.workdeck.tmux`), not as the app's child. A server the app starts belongs to the app's coalition:
/// when the app quits or crashes while it is in front, loginwindow ends the processes of that coalition, and with the
/// server every chat in it. It also removes the launchd jobs counted as the app's, which a job the app bootstraps
/// itself is: so the app's own starter has the job bootstrapped by a separate instance of Workdeck (`instance`,
/// `TmuxJobInstance`), and bootstraps it itself only when that instance cannot. The job's file lives in the support
/// folder, never in `~/Library/LaunchAgents`, so nothing starts it at login; launchd never starts it again by itself.
///
/// The server's environment, the job's and the fallback's, is an allowlist of the app's (`serverEnvironment`).
///
/// A server that answers on the socket is left alone, however it was started, and so is a job whose process runs
/// (or might: launchd did not say). When the job cannot run (`launchctl` fails, or its server never answers), the server
/// starts as before, as the app's child: the chats work, unprotected. What happened is logged after it happened, and a
/// server that answers but is not the job's is logged once.
nonisolated final class TmuxServerStarter: Sendable {
    static let standardLabel = "com.appcreators.workdeck.tmux"
    /// How long one check that a server answers (`list-sessions`) may take: a tmux that hangs holds a start for this,
    /// not for the runner's own timeout.
    static let probeTimeout: Duration = .seconds(2)
    /// The job's file in the support folder.
    static let jobFileName = "tmux-server.plist"
    /// The server's socket name (`-L`); only tests give another.
    let socketName: String
    /// The launchd job's label; only tests give another.
    let label: String
    /// The separate instance that bootstraps the job, so it is not counted as this app's, asked for at each bootstrap
    /// (the bundle may be replaced while the app runs): the app's own starter gives `TmuxJobInstance.current()`; tests
    /// give none, and their jobs are bootstrapped by `launchctl` here.
    private let instance: @Sendable () -> TmuxJobInstance?
    /// How long the job's server has to answer once bootstrapped, or while its process runs.
    private let answerTimeout: Duration
    private let supportDirectory: URL
    /// Internal for tests.
    let runner: ProgramRunning
    private let environment: [String: String]
    private let isExecutable: @Sendable (String) -> Bool
    private let userID: uid_t
    /// Runs `launchctl print` (whether the job's process runs) and `display-message` (the server's process) and gives
    /// their output. Tests always give their own: the app's is `TmuxSessions.runProcess`.
    private let call: TmuxCall
    /// Sends a signal to a process: SIGUSR1 to the job's server, on which tmux creates its socket again.
    private let signal: @Sendable (pid_t, Int32) -> Int32
    /// The executable a process runs (`proc_pidpath`): a process is signalled only while it runs the job's tmux.
    private let executablePath: @Sendable (pid_t) -> String?
    /// Each line the starter logs, for tests.
    private let logged: @Sendable (String) -> Void
    /// `start` waits for a process: it runs here, never on the main actor or the cooperative pool, one at a time.
    private let queue = DispatchQueue(label: "com.appcreators.workdeck.tmux-start")
    /// The reasons for a start without the job already logged, so each is logged once.
    private let loggedFallbacks = Mutex<Set<String>>([])
    /// Whether the server that answers is known to be the job's or not: looked at until it is, then never again.
    private let ownerIsKnown = Mutex(false)
    /// The job this starter last bootstrapped was bootstrapped here, not by the separate instance: launchd counts it
    /// as the app's, and loginwindow removes it when the app quits or crashes in front.
    private let bootstrappedHere = Mutex(false)
    /// The end of a log line for a server that is not the job's.
    private static let unprotected = "its chats end if Workdeck quits or crashes while in front"

    init(
        supportDirectory: URL,
        // tmux is its own process for macOS's privacy permissions: chats in it never use Workdeck's grants.
        runner: ProgramRunning = SystemProgramRunner(disclaimsResponsibility: true),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        socketName: String = WorkdeckTmux.socketName,
        label: String = TmuxServerStarter.standardLabel,
        instance: @escaping @Sendable () -> TmuxJobInstance? = { nil },
        answerTimeout: Duration = .seconds(5),
        userID: uid_t = getuid(),
        call: @escaping TmuxCall,
        signal: @escaping @Sendable (pid_t, Int32) -> Int32 = { kill($0, $1) },
        executablePath: @escaping @Sendable (pid_t) -> String? = TmuxServerStarter.executablePath(of:),
        logged: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.socketName = socketName
        self.label = label
        self.instance = instance
        self.answerTimeout = answerTimeout
        self.supportDirectory = supportDirectory
        self.runner = runner
        self.environment = environment
        self.isExecutable = isExecutable
        self.userID = userID
        self.call = call
        self.signal = signal
        self.executablePath = executablePath
        self.logged = logged
    }

    /// The path of the executable `pid` runs, as the kernel has it (`proc_pidpath`); `nil` when it cannot be read.
    static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Whether Workdeck's tmux server runs as its launchd job.
    enum ServerState: Equatable, Sendable {
        /// The job's, which this starter had bootstrapped here (`unprotectedJob`): its chats end when Workdeck quits or
        /// crashes in front.
        case job, unprotectedJob, notJob, noServer
    }

    /// The server's process (`display-message -p '#{pid}'`) is the job's (`launchctl print`): `.job`, or
    /// `.unprotectedJob` when this starter bootstrapped the job itself; a server that answers otherwise: `.notJob`;
    /// none: `.noServer`. `nil` when it cannot be told (tmux or launchd did not answer in time, or launchd answered with
    /// an error that says nothing of the job). Only reads; off the main actor.
    func serverState() -> ServerState? {
        guard let tmux = WorkdeckTmux.binary(path: environment["PATH"], isExecutable: isExecutable) else { return .noServer }
        guard let shown = call(WorkdeckTmux.clientArguments(tmux, ["display-message", "-p", "#{pid}"], socketName: socketName))
        else { return nil }
        guard shown.status == 0 else { return .noServer }
        guard let serverPID = Int32(shown.output.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        switch jobState("gui/\(userID)/\(label)") {
        case .running(let pid?):
            guard pid == serverPID else { return .notJob }
            return bootstrappedHere.withLock { $0 } ? .unprotectedJob : .job
        case .notLoaded, .loaded: return .notJob
        case .running(nil), .unknown: return nil
        }
    }

    /// Copy Diagnostics' line for `state`. No user data.
    static func diagnosticsLine(_ state: ServerState?) -> String {
        let answer = switch state {
        case .job: "yes"
        case .unprotectedJob: "yes, bootstrapped by Workdeck itself (\(unprotected))"
        case .notJob: "no"
        case .noServer: "no server"
        case nil: "unknown"
        }
        return "Workdeck's tmux server runs as its launchd job: \(answer)"
    }

    /// `nil` when the server runs, else the error line.
    func start() -> String? {
        guard let tmux = WorkdeckTmux.binary(path: environment["PATH"], isExecutable: isExecutable) else {
            return "tmux is not installed on this Mac."
        }
        let configuration = supportDirectory.appending(path: "tmux.conf")
        do {
            try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            try Self.writePrivately(Data(WorkdeckTmux.configuration.utf8), to: configuration)
        } catch {
            return "Couldn't start Workdeck's tmux."
        }
        let serverEnvironment = Self.serverEnvironment(environment)
        // A running server keeps running, whoever started it: its chats are never ended or replaced here.
        if answers(tmux, environment: serverEnvironment) {
            noteWhoseServer()
            return nil
        }
        if startJob(tmux, configuration: configuration, environment: serverEnvironment) { return nil }
        let arguments = WorkdeckTmux.startServerArguments(tmux, configuration: configuration, socketName: socketName)
        guard runner.run(arguments, environment: serverEnvironment) == 0 else {
            log("tmux server: did not start as Workdeck's child either", isError: true)
            return "Couldn't start Workdeck's tmux."
        }
        ownerIsKnown.withLock { $0 = true }
        log("tmux server: started as Workdeck's child, not as the launchd job \(label); \(Self.unprotected)", isError: true)
        return nil
    }

    /// What of the app's environment the server gets, and with it every chat in it: what a chat's login shell needs
    /// (`zsh -il`, which then sets the user's own exports), nothing else. An app opened from a terminal gets that
    /// terminal's variables, and from an agent's shell the agent's (`GIT_EDITOR=true` would change `git commit` in every
    /// chat); the app's launch context (bundle ID, XPC service) would make the server look like a part of the app, and
    /// `TMUX` would name another server. `LANG` is set when the app has none.
    static func serverEnvironment(_ base: [String: String]) -> [String: String] {
        var environment = base.filter { passedOn.contains($0.key) || ($0.key.hasPrefix("LC_") && $0.key.count > 3) }
        if environment["LANG"] == nil { environment["LANG"] = "en_US.UTF-8" }
        return environment
    }

    /// The variables the server gets, besides the locale's `LC_*`.
    static let passedOn: Set<String> = [
        "HOME", "USER", "LOGNAME", "SHELL", "PATH", "TMPDIR", "LANG", "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING", "COMMAND_MODE",
    ]

    /// `start()` on the starter's own serial queue; starts asked for together run one after another.
    func startInBackground() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.start()) }
        }
    }

    /// A server answers on the socket: `list-sessions` succeeds, with nothing while it runs no session.
    private func answers(_ tmux: URL, environment: [String: String]) -> Bool {
        runner.run(WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listSessions, socketName: socketName),
                   environment: environment, timeout: Self.probeTimeout) == 0
    }

    /// Starts the server as the launchd job. A job whose process runs, or might (launchd did not say), is never booted
    /// out, whether or not its server answers this tmux (an upgraded tmux, a removed socket file): its chats would end.
    /// It is waited for, as a server still coming up. Then launchd is asked again: the same process, still running the
    /// job's tmux, is sent SIGUSR1, on which tmux creates its socket again, and waited for once more; a job whose process
    /// ended meanwhile is started again as below. A job launchd holds whose process ended is booted out,
    /// since launchd refuses to bootstrap a label it holds; then the job is written fresh and bootstrapped, and its file
    /// removed, as launchd never reads it again. `true` once its server answers; `false` when the job cannot run, so the
    /// caller starts the server as the app's child.
    private func startJob(_ tmux: URL, configuration: URL, environment: [String: String]) -> Bool {
        let domain = "gui/\(userID)"
        let service = "\(domain)/\(label)"
        var state = jobState(service)
        switch state {
        case .running(let pid):
            if waitUntilAnswers(tmux, environment: environment) { return true }
            state = jobState(service)
            if case .running(let now?) = state, now == pid, isJobsServer(now, tmux: tmux) {
                if signal(now, SIGUSR1) == 0, waitUntilAnswers(tmux, environment: environment) {
                    log("tmux server: the launchd job's server answers again after SIGUSR1", isError: false)
                    return true
                }
            }
            guard state == .loaded || state == .notLoaded else {
                logOnce("the launchd job runs but its server does not answer")
                return false
            }
        case .unknown:
            if waitUntilAnswers(tmux, environment: environment) { return true }
            logOnce("launchd did not say whether the job runs, and no server answers")
            return false
        case .notLoaded, .loaded:
            break
        }
        // launchd gives the job the login session's own agent socket; one an SSH session forwarded ends with it.
        let job = TmuxServerJob(
            label: label,
            arguments: WorkdeckTmux.foregroundServerArguments(tmux, configuration: configuration, socketName: socketName),
            environment: environment.filter { $0.key != "SSH_AUTH_SOCK" })
        let file = supportDirectory.appending(path: Self.jobFileName)
        do {
            try Self.writePrivately(try job.propertyList(), to: file)
        } catch {
            logOnce("the job's file was not written")
            return false
        }
        if state == .loaded {
            _ = runner.run(["/bin/launchctl", "bootout", service], environment: environment)
        }
        let byInstance = bootstrap(file, by: instance(), domain: domain, service: service, environment: environment)
        unlink(file.path)
        guard let byInstance else {
            logOnce("launchctl bootstrap failed")
            return false
        }
        bootstrappedHere.withLock { $0 = !byInstance }
        guard waitUntilAnswers(tmux, environment: environment) else {
            logOnce("the job's server did not answer")
            return false
        }
        ownerIsKnown.withLock { $0 = true }
        if byInstance {
            log("tmux server: started as the launchd job \(label)", isError: false)
        } else {
            log("tmux server: started as the launchd job \(label), bootstrapped by Workdeck itself; \(Self.unprotected)",
                isError: true)
        }
        return true
    }

    /// How long the separate instance has to start, bootstrap the job and end (it takes well under a second), short
    /// enough that a start stays within the time the command waits for one (`AppLinkClient.tmuxTimeout`).
    static let instanceTimeout: Duration = .seconds(5)

    /// Bootstraps the job in `file`: by the separate instance when there is one, and here when there is none or launchd
    /// holds no job after the instance ended (it did not start, or refused the file). `true` when the instance did (or
    /// launchd did not say: then the job's server answering decides), `false` when it was done here, `nil` when neither
    /// did. A bootstrap here that fails because launchd holds the job by then is the instance's, late (`open` ended at
    /// its timeout).
    private func bootstrap(_ file: URL, by instance: TmuxJobInstance?, domain: String, service: String,
                           environment: [String: String]) -> Bool? {
        if let instance {
            _ = runner.run(instance.openArguments, environment: environment, timeout: Self.instanceTimeout)
            guard jobState(service) == .notLoaded else { return true }
            logOnce("the separate Workdeck did not bootstrap the job")
        }
        if runner.run(["/bin/launchctl", "bootstrap", domain, file.path], environment: environment) == 0 { return false }
        guard instance != nil else { return nil }
        switch jobState(service) {
        case .loaded, .running: return true
        case .notLoaded, .unknown: return nil
        }
    }

    /// `pid` may be signalled as the job's server: never 0 or 1, nor a negative number (`kill` would signal a process
    /// group, launchd or every process), and only while it runs the job's tmux (a process that took its number does not).
    private func isJobsServer(_ pid: pid_t, tmux: URL) -> Bool {
        guard pid > 1, let path = executablePath(pid) else { return false }
        return URL(filePath: path).resolvingSymlinksInPath().path == tmux.resolvingSymlinksInPath().path
    }

    /// The job as `launchctl print` describes it.
    private enum JobState: Equatable {
        /// launchd holds no such job: `launchctl print` ends with 113, and only then.
        case notLoaded
        /// launchd holds it, and its process does not run.
        case loaded
        /// Its process runs: the `pid = …` line, with the process when it reads as one.
        case running(pid_t?)
        /// launchd did not answer in time, or answered with another error: the job might run.
        case unknown
    }

    private func jobState(_ service: String) -> JobState {
        guard let result = call(["/bin/launchctl", "print", service]) else { return .unknown }
        if result.status == 113 { return .notLoaded }
        guard result.status == 0 else { return .unknown }
        for line in result.output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("pid = ") { return .running(Int32(trimmed.dropFirst("pid = ".count))) }
        }
        return .loaded
    }

    /// At a start that finds a server answering: whether it is the job's, looked at until that is known. One that is not
    /// (started by a Workdeck before the job, or as the app's child) is logged once: its chats are not protected.
    private func noteWhoseServer() {
        guard !ownerIsKnown.withLock({ $0 }) else { return }
        switch serverState() {
        case .job, .unprotectedJob:
            ownerIsKnown.withLock { $0 = true }
        case .notJob:
            ownerIsKnown.withLock { $0 = true }
            log("tmux server: the server that answers is not the launchd job \(label); \(Self.unprotected)", isError: true)
        case .noServer, nil:
            break
        }
    }

    /// Asks every 50 ms, for at most `answerTimeout`.
    private func waitUntilAnswers(_ tmux: URL, environment: [String: String]) -> Bool {
        let deadline = ContinuousClock.now + answerTimeout
        repeat {
            if answers(tmux, environment: environment) { return true }
            usleep(50_000)
        } while ContinuousClock.now < deadline
        return false
    }

    /// Why the job could not run, logged once per reason; what came of it is logged after it happened (`start`).
    private func logOnce(_ reason: String) {
        guard loggedFallbacks.withLock({ $0.insert(reason).inserted }) else { return }
        log("tmux server: \(reason)", isError: true)
    }

    /// Logs `line`, fixed words and the job's label only, and hands it to `logged`.
    private func log(_ line: String, isError: Bool) {
        if isError {
            WorkdeckLog.cli.error("\(line, privacy: .public)")
        } else {
            WorkdeckLog.cli.notice("\(line, privacy: .public)")
        }
        logged(line)
    }

    /// Writes a temporary file created with mode 0600, then renames it over `url`: no moment with a wider mode.
    private static func writePrivately(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
            guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }
}

/// The launchd job that runs Workdeck's tmux server: started once when bootstrapped (`RunAtLoad`), never again by
/// launchd (`KeepAlive` off), with the server's environment and no input or output. `AbandonProcessGroup` leaves
/// anything of its process group running when the server ends; `Interactive` keeps launchd from throttling it.
nonisolated struct TmuxServerJob: Equatable, Sendable, Encodable {
    var label: String
    var arguments: [String]
    var environment: [String: String]

    private enum CodingKeys: String, CodingKey {
        case label = "Label", arguments = "ProgramArguments", environment = "EnvironmentVariables"
        case runAtLoad = "RunAtLoad", keepAlive = "KeepAlive", abandonProcessGroup = "AbandonProcessGroup"
        case processType = "ProcessType", standardIn = "StandardInPath", standardOut = "StandardOutPath"
        case standardError = "StandardErrorPath"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(label, forKey: .label)
        try container.encode(arguments, forKey: .arguments)
        try container.encode(environment, forKey: .environment)
        try container.encode(true, forKey: .runAtLoad)
        try container.encode(false, forKey: .keepAlive)
        try container.encode(true, forKey: .abandonProcessGroup)
        try container.encode("Interactive", forKey: .processType)
        try container.encode("/dev/null", forKey: .standardIn)
        try container.encode("/dev/null", forKey: .standardOut)
        try container.encode("/dev/null", forKey: .standardError)
    }

    /// The job as an XML property list, as `launchctl bootstrap` reads it.
    func propertyList() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        return try encoder.encode(self)
    }
}
