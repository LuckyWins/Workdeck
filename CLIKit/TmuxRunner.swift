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

/// A short tmux call's exit status and standard output.
nonisolated struct TmuxCallResult: Equatable, Sendable {
    var status: Int32
    var output: String
}

/// Runs a short tmux call (`list-sessions`, `new-session`) to its end: `arguments[0]` is the executable. `nil` when it
/// cannot start or does not end in time. `TmuxRunner.runProcess` runs a child process; tests answer in memory.
typealias TmuxCall = @Sendable (_ arguments: [String]) -> TmuxCallResult?

/// Why a chat could not be run in or attached from Workdeck's tmux; `message` is the view's message line and the
/// commands' stderr.
nonisolated enum TmuxRunError: Error, Equatable {
    /// The app could not be reached or started, or could not start its tmux server.
    case app(AppLinkError)
    /// The chat's own checks or its link refused it (`ChatLaunch`).
    case launch(ChatLaunchError)
    /// No session of Workdeck's tmux has this chat's ID.
    case noSession(String)
    /// `new-session` failed, or the name is not a chat's ID.
    case notStarted
    /// The tmux client could not be started or waited for.
    case clientNotStarted

    var message: String {
        switch self {
        case .app(let error): error.message
        case .launch(let error): error.message
        case .noSession(let id): "No chat \"\(CLIText.sanitized(id))\" is in Workdeck's tmux."
        case .notStarted: "Couldn't start the chat in Workdeck's tmux."
        case .clientNotStarted: "Couldn't start tmux."
        }
    }
}

/// Runs a chat in Workdeck's tmux server (spec §5.5) and attaches to it in this terminal. Everything that can fail
/// comes before `attach(name:)` (`openChat`, `openNewChat`, `checkSession`), so the view hands the terminal over only
/// to write the detach line and run the tmux client. The app starts the server (asked over its socket); every call
/// here passes `-N` (`WorkdeckTmux.clientArguments`), so a server is never started from this process, and a failed
/// app link runs no tmux and links nothing. Session names are chat IDs, never titles, and every folder and command
/// stays a separate argument.
struct TmuxRunner {
    /// Written before attaching (spec §5.5).
    nonisolated static let detachLine = " Detach with Ctrl-\\ : the chat keeps running and stays in Live."
    /// Why nothing runs in tmux, in the view and the commands.
    nonisolated static let notInstalled = "tmux is not installed on this Mac."
    /// How long a short tmux call may take.
    nonisolated static let callTimeout: Duration = .seconds(10)

    let tmux: URL
    let client: any AppLinking
    let launcher: ClaudeLaunching
    /// The new session's window size: this terminal's, so the chat is drawn for it from the start.
    let size: (columns: Int, rows: Int)
    let call: TmuxCall
    /// Writes the detach line: through the view's terminal, or to stdout for the commands.
    let output: (String) -> Void

    init(tmux: URL, client: any AppLinking, launcher: ClaudeLaunching, size: (columns: Int, rows: Int),
         call: @escaping TmuxCall = TmuxRunner.runProcess, output: @escaping (String) -> Void) {
        self.tmux = tmux
        self.client = client
        self.launcher = launcher
        self.size = size
        self.call = call
        self.output = output
    }

    /// Continues `chat` with `target`, up to the attach: its ID must name a session and its folder exist, the app's
    /// server must run, then the chat is linked into `target` when needed (`ChatLaunch.prepare`, so a refusal by the app
    /// leaves no link) and its session created unless it runs already. Returns the session's name.
    func openChat(_ chat: ChatSummary, target: ClaudeInstance, owner: ClaudeInstance,
                  linkStore: ChatLinkStore) -> Result<String, TmuxRunError> {
        guard let name = WorkdeckTmux.sessionName(forChat: chat.id) else { return .failure(.launch(.unsafeID)) }
        let folder: URL
        switch ChatLaunch.folder(of: chat) {
        case .success(let url): folder = url
        case .failure(let error): return .failure(.launch(error))
        }
        if case .failure(let error) = ensureServer() { return .failure(error) }
        switch ChatLaunch.prepare(chat: chat, target: target, owner: owner, linkStore: linkStore) {
        case .success(let command): return open(name: name, directory: folder, command: command).map { name }
        case .failure(let error): return .failure(.launch(error))
        }
    }

    /// Starts a new chat with `target` in `folder` with the ID `id` (`claude --session-id`, made by the caller), which
    /// names its session, up to the attach. Returns the session's name.
    func openNewChat(id: String, in folder: URL, target: ClaudeInstance) -> Result<String, TmuxRunError> {
        let command: [String]
        switch ChatLaunch.newChat(folder: folder, target: target, sessionID: id) {
        case .success(let value): command = value
        case .failure(let error): return .failure(.launch(error))
        }
        if case .failure(let error) = ensureServer() { return .failure(error) }
        return open(name: id, directory: folder, command: command).map { id }
    }

    /// Whether Workdeck's tmux has the session `name`: `noSession` when it has none or no server runs.
    func checkSession(_ name: String) -> Result<Void, TmuxRunError> {
        guard WorkdeckTmux.sessionName(forChat: name) == name, sessions()?.contains(name) == true else {
            return .failure(.noSession(name))
        }
        return .success(())
    }

    /// Writes the detach line and runs the tmux client attached to `name` in this terminal; its exit code (0 after a
    /// detach or the chat's end). The session was opened or checked just before.
    func attach(name: String) -> Result<Int32, TmuxRunError> {
        guard WorkdeckTmux.sessionName(forChat: name) == name else { return .failure(.noSession(name)) }
        output(Self.detachLine)
        guard let status = launcher.run(WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.attach(name: name))) else {
            return .failure(.clientNotStarted)
        }
        return .success(status)
    }

    /// Asks the app for its tmux server, starting the app when it is not running.
    func ensureServer() -> Result<Void, TmuxRunError> {
        if case .failure(let error) = client.ensureApp() { return .failure(.app(error)) }
        switch client.send(.startTmux, timeout: AppLinkClient.tmuxTimeout) {
        case .failure(let error): return .failure(.app(error))
        case .success(let response):
            if let error = response.error { return .failure(.app(.failed(CLIText.sanitized(error)))) }
            return .success(())
        }
    }

    /// Creates the session `name` running `command` in `directory` unless one with that name runs already; the server
    /// runs (`ensureServer`).
    func open(name: String, directory: URL, command: [String]) -> Result<Void, TmuxRunError> {
        guard WorkdeckTmux.sessionName(forChat: name) == name else { return .failure(.notStarted) }
        if sessions()?.contains(name) == true { return .success(()) }
        let create = WorkdeckTmux.newSession(name: name, directory: directory, columns: size.columns, rows: size.rows,
                                             command: command)
        return call(WorkdeckTmux.clientArguments(tmux, create))?.status == 0 ? .success(()) : .failure(.notStarted)
    }

    /// The names of the sessions in Workdeck's tmux; `nil` when no server runs or tmux fails.
    func sessions() -> Set<String>? {
        Self.sessions(tmux: tmux, call: call)
    }

    /// The names of the sessions in Workdeck's tmux; `nil` when no server runs or tmux fails. With the default `call`
    /// it waits for a short process, so callers that must not wait call it off the main actor.
    nonisolated static func sessions(tmux: URL, call: TmuxCall = TmuxRunner.runProcess) -> Set<String>? {
        guard let result = call(WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listSessions)), result.status == 0 else {
            return nil
        }
        return WorkdeckTmux.sessionNames(fromList: result.output)
    }

    // MARK: - Short calls

    /// Runs `arguments` as a child process to its end with no input and standard error dropped (tmux's own errors
    /// never land on the view or the commands' output); `nil` when it cannot start or does not end within
    /// `callTimeout`. Waits on a semaphore, so no run loop turns meanwhile.
    nonisolated static func runProcess(_ arguments: [String]) -> TmuxCallResult? {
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
        if ended.wait(timeout: .now() + seconds(callTimeout)) == .timedOut {
            process.terminate()
            if ended.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
            }
            return nil
        }
        // The end of the output comes with the exit, unless something it started keeps the pipe open.
        guard let output = captured.wait(seconds: 1) else { return nil }
        return TmuxCallResult(status: process.terminationStatus, output: String(decoding: output, as: UTF8.self))
    }

    private nonisolated static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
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

    func wait(seconds: Double) -> Data? {
        guard done.wait(timeout: .now() + seconds) == .success else { return nil }
        return lock.withLock { data }
    }
}
