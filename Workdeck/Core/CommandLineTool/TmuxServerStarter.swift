import Foundation
import OSLog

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

/// Starts Workdeck's tmux server in the app's login session. `start-server` changes nothing when the
/// server already runs: the configuration is read only when a server starts.
nonisolated final class TmuxServerStarter: Sendable {
    private let supportDirectory: URL
    /// Internal for tests.
    let runner: ProgramRunning
    private let environment: [String: String]
    private let isExecutable: @Sendable (String) -> Bool
    /// `start` waits for a process: it runs here, never on the main actor or the cooperative pool, one at a time.
    private let queue = DispatchQueue(label: "com.appcreators.workdeck.tmux-start")

    init(
        supportDirectory: URL,
        // tmux is its own process for macOS's privacy permissions: chats in it never use Workdeck's grants.
        runner: ProgramRunning = SystemProgramRunner(disclaimsResponsibility: true),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) {
        self.supportDirectory = supportDirectory
        self.runner = runner
        self.environment = environment
        self.isExecutable = isExecutable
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
        var serverEnvironment = WorkdeckTmux.environment(environment)
        // The app's launch context (bundle ID, XPC service) would make the server look like a part of the app.
        serverEnvironment["__CFBundleIdentifier"] = nil
        serverEnvironment["XPC_SERVICE_NAME"] = nil
        if serverEnvironment["LANG"] == nil { serverEnvironment["LANG"] = "en_US.UTF-8" }
        let arguments = WorkdeckTmux.startServerArguments(tmux, configuration: configuration)
        return runner.run(arguments, environment: serverEnvironment) == 0 ? nil : "Couldn't start Workdeck's tmux."
    }

    /// `start()` on the starter's own serial queue; starts asked for together run one after another.
    func startInBackground() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.start()) }
        }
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
