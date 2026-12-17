import Foundation
import OSLog
import Synchronization

/// Runs a program to its end. `arguments[0]` is the executable's path.
nonisolated protocol ProgramRunning: Sendable {
    /// The exit status, or `nil` when the program cannot start or does not end in time.
    func run(_ arguments: [String], environment: [String: String]) -> Int32?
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
/// server every chat in it. The job's file lives in the support folder, never in `~/Library/LaunchAgents`, so nothing
/// starts it at login; launchd never starts it again by itself.
///
/// The server's environment, the job's and the fallback's, is an allowlist of the app's (`serverEnvironment`).
///
/// A server that answers on the socket is left alone, however it was started, and so is a job whose process runs.
/// When the job cannot run (`launchctl` fails, or a tmux older than 3.2 has no `-D`), the server starts as before, as
/// the app's child, and that is logged once: the chats work, unprotected.
nonisolated final class TmuxServerStarter: Sendable {
    static let standardLabel = "com.appcreators.workdeck.tmux"
    /// The job's file in the support folder.
    static let jobFileName = "tmux-server.plist"
    /// The server's socket name (`-L`); only tests give another.
    let socketName: String
    /// The launchd job's label; only tests give another.
    let label: String
    /// How long the job's server has to answer once bootstrapped, or while its process runs.
    private let answerTimeout: Duration
    private let supportDirectory: URL
    /// Internal for tests.
    let runner: ProgramRunning
    private let environment: [String: String]
    private let isExecutable: @Sendable (String) -> Bool
    private let userID: uid_t
    /// Runs `launchctl print` and gives its output: whether the job's process runs.
    private let call: TmuxCall
    /// `start` waits for a process: it runs here, never on the main actor or the cooperative pool, one at a time.
    private let queue = DispatchQueue(label: "com.appcreators.workdeck.tmux-start")
    /// The reasons for a start without the job already logged, so each is logged once.
    private let loggedFallbacks = Mutex<Set<String>>([])

    init(
        supportDirectory: URL,
        // tmux is its own process for macOS's privacy permissions: chats in it never use Workdeck's grants.
        runner: ProgramRunning = SystemProgramRunner(disclaimsResponsibility: true),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        socketName: String = WorkdeckTmux.socketName,
        label: String = TmuxServerStarter.standardLabel,
        answerTimeout: Duration = .seconds(5),
        userID: uid_t = getuid(),
        call: @escaping TmuxCall = TmuxSessions.runProcess
    ) {
        self.socketName = socketName
        self.label = label
        self.answerTimeout = answerTimeout
        self.supportDirectory = supportDirectory
        self.runner = runner
        self.environment = environment
        self.isExecutable = isExecutable
        self.userID = userID
        self.call = call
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
        if answers(tmux, environment: serverEnvironment) { return nil }
        if startJob(tmux, configuration: configuration, environment: serverEnvironment) { return nil }
        let arguments = WorkdeckTmux.startServerArguments(tmux, configuration: configuration, socketName: socketName)
        return runner.run(arguments, environment: serverEnvironment) == 0 ? nil : "Couldn't start Workdeck's tmux."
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
                   environment: environment) == 0
    }

    /// Starts the server as the launchd job. A job whose process runs is never booted out, whether or not its server
    /// answers this tmux (an upgraded tmux, a removed socket file): its chats would end. It is waited for, as a server
    /// still coming up. One that no longer runs is booted out, since launchd refuses to bootstrap a label it holds;
    /// then the job is written and bootstrapped. `true` once its server answers; `false` when the job cannot run, so
    /// the caller starts the server as the app's child.
    private func startJob(_ tmux: URL, configuration: URL, environment: [String: String]) -> Bool {
        guard runner.run(WorkdeckTmux.foregroundCheckArguments(tmux), environment: environment) == 0 else {
            logFallback("this tmux has no -D (older than 3.2)")
            return false
        }
        let domain = "gui/\(userID)"
        let service = "\(domain)/\(label)"
        if jobRuns(service) {
            if waitUntilAnswers(tmux, environment: environment) { return true }
            logFallback("the job runs but its server does not answer")
            return false
        }
        let job = TmuxServerJob(
            label: label,
            arguments: WorkdeckTmux.foregroundServerArguments(tmux, configuration: configuration, socketName: socketName),
            environment: environment)
        let file = supportDirectory.appending(path: Self.jobFileName)
        do {
            try Self.writePrivately(try job.propertyList(), to: file)
        } catch {
            logFallback("the job's file was not written")
            return false
        }
        // Fails when the job is not loaded, which is fine.
        _ = runner.run(["/bin/launchctl", "bootout", service], environment: environment)
        guard runner.run(["/bin/launchctl", "bootstrap", domain, file.path], environment: environment) == 0 else {
            logFallback("launchctl bootstrap failed")
            return false
        }
        guard waitUntilAnswers(tmux, environment: environment) else {
            logFallback("the job's server did not answer")
            return false
        }
        WorkdeckLog.cli.notice("tmux server: started as the launchd job \(self.label, privacy: .public)")
        return true
    }

    /// The job's process runs: `launchctl print` has its `pid = …` line. When launchd cannot be asked, it might.
    private func jobRuns(_ service: String) -> Bool {
        guard let result = call(["/bin/launchctl", "print", service]) else { return true }
        guard result.status == 0 else { return false }
        return result.output.split(whereSeparator: \.isNewline).contains {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("pid = ")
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

    private func logFallback(_ reason: String) {
        guard loggedFallbacks.withLock({ $0.insert(reason).inserted }) else { return }
        let label = self.label
        WorkdeckLog.cli.error(
            "tmux server: \(reason, privacy: .public); started as Workdeck's child, not as \(label, privacy: .public)")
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
