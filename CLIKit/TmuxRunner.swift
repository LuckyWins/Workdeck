import Darwin
import Foundation

/// The app's link as `TmuxRunner` and the view use it, behind a protocol so tests answer without a socket.
protocol AppLinking {
    /// Whether the app answers, starting it when it does not (`AppLinkClient.ensureApp(starting:)`); `starting` runs
    /// just before the app is started.
    func ensureApp(starting: () -> Void) -> Result<Void, AppLinkError>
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

/// Runs a short tmux call (`list-panes`, `new-session`) to its end: `arguments[0]` is the executable. `nil` when it
/// cannot start or does not end in time. `TmuxRunner.runProcess` runs a child process; tests answer in memory.
typealias TmuxCall = @Sendable (_ arguments: [String]) -> TmuxCallResult?

/// Why a chat could not be run in or attached from Workdeck's tmux; `message` is the view's message line and the
/// commands' stderr.
nonisolated enum TmuxRunError: Error, Equatable {
    /// The app could not be reached or started, or could not start its tmux server.
    case app(AppLinkError)
    /// The chat's own checks or its link refused it (`ChatLaunch`).
    case launch(ChatLaunchError)
    /// No session of Workdeck's tmux has this name or runs the chat with this ID.
    case noSession(String)
    /// The chat with this ID is live outside Workdeck's tmux: the Live note (`InteractiveModel.note(for:)`).
    case runsElsewhere(String)
    /// `new-session` failed, or the chat's ID makes no session name.
    case notStarted
    /// The tmux client could not be started or waited for.
    case clientNotStarted

    var message: String {
        switch self {
        case .app(let error): error.message
        case .launch(let error): error.message
        case .noSession(let id): "No chat \"\(CLIText.sanitized(id))\" is in Workdeck's tmux."
        case .runsElsewhere(let note): note
        case .notStarted: "Couldn't start the chat in Workdeck's tmux."
        case .clientNotStarted: "Couldn't start tmux."
        }
    }
}

/// Runs a chat in Workdeck's tmux server (spec §5.5) and attaches to it in this terminal. Everything that can fail
/// comes before `attach(name:)` (`openChat`, `openNewChat`, `checkSession`), so the view hands the terminal over only
/// to write the detach line and run the tmux client. The app starts the server (asked over its socket); every call
/// here passes `-N` (`WorkdeckTmux.clientArguments`), so a server is never started from this process, and a failed
/// app link runs no tmux and links nothing. Opening a chat always creates a session, named by the chat's ID or
/// `<id>-2`, `<id>-3`… when that name is taken (`WorkdeckTmux.newSessionName`), never by a title; it never attaches
/// to one that runs. Every folder and command stays a separate argument.
struct TmuxRunner {
    /// What a launch waits for, so the commands can say it on stderr: the app being started, then the chat.
    nonisolated enum Wait: Equatable, Sendable {
        case app
        case chat
    }

    /// Written before attaching (spec §5.5).
    nonisolated static let detachLine = " Detach with Ctrl-\\ : the chat keeps running and stays in Live."
    /// Why nothing runs in tmux, in the view and the commands.
    nonisolated static let notInstalled = "tmux is not installed on this Mac."
    /// Said while the app starts (`Wait.app`).
    nonisolated static let startingApp = "Starting Workdeck on this Mac…"
    /// Said while the chat's session starts (`Wait.chat`); the view's notice too.
    nonisolated static let startingChat = "Starting the chat in Workdeck's tmux…"
    /// How long a short tmux call may take.
    nonisolated static let callTimeout: Duration = .seconds(10)

    let tmux: URL
    let client: any AppLinking
    let launcher: ClaudeLaunching
    /// The new session's window size: this terminal's, so the chat is drawn for it from the start.
    let size: (columns: Int, rows: Int)
    /// This terminal's `COLORTERM`, which a chat started here gets in its pane (`WorkdeckTmux.paneCommand`).
    let colorTerm: String?
    let call: TmuxCall
    /// Told what a launch waits for: the commands write it on stderr; the view has said so already.
    let onWait: (Wait) -> Void
    /// Writes the detach line: through the view's terminal, or to stdout for the commands.
    let output: (String) -> Void

    init(tmux: URL, client: any AppLinking, launcher: ClaudeLaunching, size: (columns: Int, rows: Int),
         colorTerm: String?, call: @escaping TmuxCall = TmuxRunner.runProcess, onWait: @escaping (Wait) -> Void = { _ in },
         output: @escaping (String) -> Void) {
        self.tmux = tmux
        self.client = client
        self.launcher = launcher
        self.size = size
        self.colorTerm = colorTerm
        self.call = call
        self.onWait = onWait
        self.output = output
    }

    /// Continues `chat` with `target` in a session of its own, up to the attach: its ID must make a session name and
    /// its folder exist, the app's server must run, then the chat is linked into `target` when needed
    /// (`ChatLaunch.prepare`, so a refusal by the app leaves no link) and its session created, `<id>-2` and on while a
    /// session has its ID. Returns the session's name.
    func openChat(_ chat: ChatSummary, target: ClaudeInstance, owner: ClaudeInstance,
                  linkStore: ChatLinkStore) -> Result<String, TmuxRunError> {
        guard WorkdeckTmux.sessionName(forChat: chat.id) != nil else { return .failure(.launch(.unsafeID)) }
        let folder: URL
        switch ChatLaunch.folder(of: chat) {
        case .success(let url): folder = url
        case .failure(let error): return .failure(.launch(error))
        }
        if case .failure(let error) = ensureServer() { return .failure(error) }
        switch ChatLaunch.prepare(chat: chat, target: target, owner: owner, linkStore: linkStore) {
        case .success(let command): return open(chatID: chat.id, directory: folder, command: command)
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
        return open(chatID: id, directory: folder, command: command)
    }

    /// Whether Workdeck's tmux has the session `name`: `noSession` when it has none or no server runs.
    func checkSession(_ name: String) -> Result<Void, TmuxRunError> {
        guard WorkdeckTmux.sessionName(forChat: name) == name,
              sessions()?.contains(where: { $0.name == name }) == true else {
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

    /// Asks the app for its tmux server, starting the app when it is not running. The client turns an answer that
    /// carries an error into a failure.
    func ensureServer() -> Result<Void, TmuxRunError> {
        if case .failure(let error) = client.ensureApp(starting: { onWait(.app) }) { return .failure(.app(error)) }
        onWait(.chat)
        return client.send(.startTmux, timeout: AppLinkClient.tmuxTimeout)
            .map { _ in () }
            .mapError { TmuxRunError.app($0) }
    }

    /// Creates a session for the chat `id` running `command` in `directory` with this terminal's COLORTERM, named by
    /// its ID or the first free `<id>-N` among the sessions listed now, so it never joins one that runs; the server
    /// runs (`ensureServer`). Returns its name.
    func open(chatID id: String, directory: URL, command: [String]) -> Result<String, TmuxRunError> {
        guard WorkdeckTmux.sessionName(forChat: id) != nil else { return .failure(.notStarted) }
        let taken = Set((sessions() ?? []).map(\.name))
        guard let name = WorkdeckTmux.newSessionName(forChat: id, taken: taken) else { return .failure(.notStarted) }
        let create = WorkdeckTmux.newSession(name: name, directory: directory, columns: size.columns, rows: size.rows,
                                             command: WorkdeckTmux.paneCommand(command, colorTerm: colorTerm))
        return call(WorkdeckTmux.clientArguments(tmux, create))?.status == 0 ? .success(name) : .failure(.notStarted)
    }

    /// The panes in Workdeck's tmux, by session; `nil` when no server runs or tmux fails.
    func sessions() -> [TmuxSession]? {
        Self.sessions(tmux: tmux, call: call)
    }

    /// Every pane in Workdeck's tmux with its session's name; `nil` when no server runs or tmux fails. With the
    /// default `call` it waits for a short process, so callers that must not wait call it off the main actor.
    nonisolated static func sessions(tmux: URL, call: TmuxCall = TmuxRunner.runProcess) -> [TmuxSession]? {
        guard let result = call(WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listPanes)), result.status == 0 else {
            return nil
        }
        return WorkdeckTmux.sessions(fromList: result.output)
    }

    /// The session to attach for `target` (`workdeck attach`). While a live session has that chat ID, only the tmux
    /// session running it (`WorkdeckTmux.sessionName(runningProcess:parent:in:)`), else `runsElsewhere` with the Live
    /// note: after `/clear` in tmux the session named by the old ID runs another conversation, and the old one may be
    /// open in Terminal. The note also when no server runs. Without a live session, the session named `target`;
    /// `noSession` without one.
    func session(for target: String, live: [ClaudeSession], parentPID: (Int32) -> Int32?) -> Result<String, TmuxRunError> {
        let listed = sessions()
        if let first = live.first(where: { $0.id == target }) {
            if let listed, let name = WorkdeckTmux.sessionName(runningChat: target, live: live, parent: parentPID, in: listed) {
                return .success(name)
            }
            return .failure(.runsElsewhere(InteractiveModel.note(for: first)))
        }
        guard let listed, WorkdeckTmux.sessionName(forChat: target) == target,
              listed.contains(where: { $0.name == target }) else {
            return .failure(.noSession(target))
        }
        return .success(target)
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
