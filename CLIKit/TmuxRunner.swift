import Darwin
import Foundation

/// The app's link as `TmuxRunner` and the view use it, behind a protocol so tests answer without a socket.
protocol AppLinking {
    /// Whether the app answers, starting it when it does not (`AppLinkClient.ensureApp()`).
    func ensureApp() -> Result<Void, AppLinkError>
    func send(_ request: AppLinkRequest, timeout: Duration) -> Result<AppLinkResponse, AppLinkError>
}

extension AppLinkClient: AppLinking {
    /// The client for the app's socket in `environment`'s support folder.
    static func standard(_ environment: CLIEnvironment) -> AppLinkClient {
        AppLinkClient(socketURL: AppLink.socketURL(supportDirectory: environment.paths.supportDirectory), environment: environment)
    }
}

/// Why a chat could not be run in or attached from Workdeck's tmux; `message` is the view's message line and the
/// commands' stderr.
nonisolated enum TmuxRunError: Error, Equatable {
    /// The app could not be reached or started, or could not start its tmux server.
    case app(AppLinkError)
    /// No session of Workdeck's tmux has this chat's ID.
    case noSession(String)
    /// `new-session` failed, or the name is not a chat's ID.
    case notStarted
    /// The tmux client could not be started or waited for.
    case clientNotStarted

    var message: String {
        switch self {
        case .app(let error): error.message
        case .noSession(let id): "No chat \"\(CLIText.sanitized(id))\" is in Workdeck's tmux."
        case .notStarted: "Couldn't start the chat in Workdeck's tmux."
        case .clientNotStarted: "Couldn't start tmux."
        }
    }
}

/// Runs a chat in Workdeck's tmux server (spec §5.5) and attaches to it in this terminal. The app starts the server
/// (asked over its socket); every call here passes `-N` (`WorkdeckTmux.clientArguments`), so a server is never started
/// from this process, and a failed app link runs no tmux at all. Session names are chat IDs, never titles, and every
/// folder and command stays a separate argument.
struct TmuxRunner {
    /// Written before attaching (spec §5.5).
    nonisolated static let detachLine = " Detach with Ctrl-\\ : the chat keeps running and stays in Live."
    /// How long a short tmux call (`list-sessions`, `new-session`) may take.
    nonisolated static let callTimeout: Duration = .seconds(10)

    let tmux: URL
    let client: any AppLinking
    let launcher: ClaudeLaunching
    /// The new session's window size: this terminal's, so the chat is drawn for it from the start.
    let size: (columns: Int, rows: Int)
    /// Writes the detach line: through the view's terminal, or to stdout for the commands.
    let output: (String) -> Void

    init(tmux: URL, client: any AppLinking, launcher: ClaudeLaunching, size: (columns: Int, rows: Int),
         output: @escaping (String) -> Void) {
        self.tmux = tmux
        self.client = client
        self.launcher = launcher
        self.size = size
        self.output = output
    }

    /// Asks the app for its server (starting the app when needed), creates the session `name` running `command` in
    /// `directory` unless one with that name runs already, then attaches. `name` is a chat's ID
    /// (`WorkdeckTmux.sessionName(forChat:)`). Returns the tmux client's exit code (0 after a detach).
    func start(name: String, directory: URL, command: [String]) -> Result<Int32, TmuxRunError> {
        guard WorkdeckTmux.sessionName(forChat: name) == name else { return .failure(.notStarted) }
        if case .failure(let error) = client.ensureApp() { return .failure(.app(error)) }
        switch client.send(.startTmux, timeout: AppLinkClient.tmuxTimeout) {
        case .failure(let error): return .failure(.app(error))
        case .success(let response):
            if let error = response.error { return .failure(.app(.failed(CLIText.sanitized(error)))) }
        }
        if sessions()?.contains(name) != true {
            let create = WorkdeckTmux.newSession(name: name, directory: directory, columns: size.columns, rows: size.rows,
                                                 command: command)
            guard Self.call(WorkdeckTmux.clientArguments(tmux, create))?.status == 0 else { return .failure(.notStarted) }
        }
        return attachToRunning(name)
    }

    /// Attaches to the running session `name`; `noSession` when Workdeck's tmux has none (or no server runs).
    func attach(name: String) -> Result<Int32, TmuxRunError> {
        guard WorkdeckTmux.sessionName(forChat: name) == name, sessions()?.contains(name) == true else {
            return .failure(.noSession(name))
        }
        return attachToRunning(name)
    }

    /// The names of the sessions in Workdeck's tmux; `nil` when no server runs or tmux fails.
    func sessions() -> Set<String>? {
        Self.sessions(tmux: tmux)
    }

    /// The names of the sessions in Workdeck's tmux; `nil` when no server runs or tmux fails. Blocks on a short
    /// process, so callers that must not wait call it off the main actor.
    nonisolated static func sessions(tmux: URL) -> Set<String>? {
        guard let result = call(WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listSessions)), result.status == 0 else {
            return nil
        }
        return WorkdeckTmux.sessionNames(fromList: String(decoding: result.output, as: UTF8.self))
    }

    private func attachToRunning(_ name: String) -> Result<Int32, TmuxRunError> {
        output(Self.detachLine)
        guard let status = launcher.run(WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.attach(name: name))) else {
            return .failure(.clientNotStarted)
        }
        return .success(status)
    }

    // MARK: - Short calls

    /// Runs `arguments` to its end with no input and standard error dropped (tmux's own errors never land on the
    /// view or the commands' output); its status and standard output, or `nil` when it cannot start or does not end
    /// within `callTimeout`. Waits on a semaphore, so no run loop turns meanwhile.
    private nonisolated static func call(_ arguments: [String]) -> (status: Int32, output: Data)? {
        guard let path = arguments.first else { return nil }
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = Array(arguments.dropFirst())
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        // Read while it runs, so a long answer cannot fill the pipe and stall it.
        let captured = CapturedOutput()
        let reader = pipe.fileHandleForReading
        DispatchQueue.global().async {
            captured.finish(with: reader.readDataToEndOfFile())
        }
        let parts = callTimeout.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        if ended.wait(timeout: .now() + seconds) == .timedOut {
            process.terminate()
            if ended.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
            }
            return nil
        }
        // The end of the output comes with the exit, unless something it started keeps the pipe open.
        guard let output = captured.wait(timeout: .seconds(1)) else { return nil }
        return (process.terminationStatus, output)
    }
}

/// A short call's standard output, handed from the thread that reads it.
private nonisolated final class CapturedOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var data = Data()

    func finish(with data: Data) {
        lock.withLock { self.data = data }
        done.signal()
    }

    func wait(timeout: Duration) -> Data? {
        let parts = timeout.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        guard done.wait(timeout: .now() + seconds) == .success else { return nil }
        return lock.withLock { data }
    }
}
