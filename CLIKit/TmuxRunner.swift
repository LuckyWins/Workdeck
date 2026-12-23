import Darwin
import Foundation

/// The app's link as `TmuxRunner` and the view use it, behind a protocol so tests answer without a socket.
protocol AppLinking {
    /// Whether the app answers, starting it when it does not (`AppLinkClient.ensureApp(starting:)`); `starting` runs
    /// just before the app is started.
    func ensureApp(starting: () -> Void) -> Result<Void, AppLinkError>
    /// Sends one request with its fields and reads the app's answer; `timeout` bounds the whole exchange.
    func send(_ call: AppLinkCall, timeout: Duration) -> Result<AppLinkResponse, AppLinkError>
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
    /// The chat's own checks or its link refused it (`ChatLaunch`).
    case launch(ChatLaunchError)
    /// No session of Workdeck's tmux has this name or runs the chat with this ID.
    case noSession(String)
    /// The chat with this ID is live outside Workdeck's tmux: the Live note (`InteractiveModel.note(for:)`).
    case runsElsewhere(String)
    /// `new-session` failed, or the chat's ID makes no session name.
    case notStarted
    /// A sign-in's `new-session` failed.
    case signInNotStarted
    /// The tmux client could not be started or waited for.
    case clientNotStarted

    var message: String {
        switch self {
        case .app(let error): error.message
        case .launch(let error): error.message
        case .noSession(let id): "No chat \"\(CLIText.sanitized(id))\" is in Workdeck's tmux."
        case .runsElsewhere(let note): note
        case .notStarted: "Couldn't start the chat in Workdeck's tmux."
        case .signInNotStarted: "Couldn't start the sign-in in Workdeck's tmux."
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
/// to one that runs. A sign-in's session is named by a fresh UUID. Every folder and command stays a separate argument.
struct TmuxRunner {
    /// What a launch waits for, so the commands can say it on stderr: the app being started, then the chat.
    nonisolated enum Wait: Equatable, Sendable {
        case app
        case chat
    }

    /// Written before attaching (spec §5.5).
    nonisolated static let detachLine = " Detach with Ctrl-\\ : the chat keeps running and stays in Live."
    /// Written before attaching to a sign-in's session (settings spec §5.4).
    nonisolated static let signInDetachLine = " Detach with Ctrl-\\ : the sign-in keeps running in Workdeck's tmux."
    /// Why nothing runs in tmux, in the view and the commands.
    nonisolated static let notInstalled = "tmux is not installed on this Mac."
    /// Said while the app starts (`Wait.app`).
    nonisolated static let startingApp = "Starting Workdeck on this Mac…"
    /// Said while the chat's session starts (`Wait.chat`); the view's notice too.
    nonisolated static let startingChat = "Starting the chat in Workdeck's tmux…"

    let tmux: URL
    let client: any AppLinking
    let launcher: ClaudeLaunching
    /// The new session's window size: this terminal's, so the chat is drawn for it from the start.
    let size: (columns: Int, rows: Int)
    let call: TmuxCall
    /// Told what a launch waits for: the commands write it on stderr; the view has said so already.
    let onWait: (Wait) -> Void
    /// Writes the detach line: through the view's terminal, or to stdout for the commands.
    let output: (String) -> Void

    init(tmux: URL, client: any AppLinking, launcher: ClaudeLaunching, size: (columns: Int, rows: Int),
         call: @escaping TmuxCall = TmuxSessions.runProcess, onWait: @escaping (Wait) -> Void = { _ in },
         output: @escaping (String) -> Void) {
        self.tmux = tmux
        self.client = client
        self.launcher = launcher
        self.size = size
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
        switch ChatLaunch.prepare(chat: chat, target: target, owner: owner, linkStore: linkStore, inTmux: true) {
        case .success(let command): return open(chatID: chat.id, directory: folder, command: command)
        case .failure(let error): return .failure(.launch(error))
        }
    }

    /// Starts a new chat with `target` in `folder` with the ID `id` (`claude --session-id`, made by the caller), which
    /// names its session, up to the attach. Returns the session's name.
    func openNewChat(id: String, in folder: URL, target: ClaudeInstance) -> Result<String, TmuxRunError> {
        let command: [String]
        switch ChatLaunch.newChat(folder: folder, target: target, sessionID: id, inTmux: true) {
        case .success(let value): command = value
        case .failure(let error): return .failure(.launch(error))
        }
        if case .failure(let error) = ensureServer() { return .failure(error) }
        return open(chatID: id, directory: folder, command: command)
    }

    /// Runs `claude` for `instance` in the home folder, as the window's sign-in script does, so the user can log in
    /// (settings spec §5.4), in a session named by a fresh lowercased UUID, up to the attach. In true color, as every
    /// `claude` in Workdeck's tmux (CLI spec §5.5). Returns the session's name.
    func openSignIn(_ instance: ClaudeInstance, home: URL) -> Result<String, TmuxRunError> {
        guard let command = ShellCommand.claude(instance, in: home, trueColorInTmux: true) else {
            return .failure(.signInNotStarted)
        }
        if case .failure(let error) = ensureServer() { return .failure(error) }
        return open(chatID: UUID().uuidString.lowercased(), directory: home,
                    command: ShellCommand.loginShellArguments(running: command))
            .mapError { $0 == .notStarted ? .signInNotStarted : $0 }
    }

    /// Whether Workdeck's tmux has the session `name`: `noSession` when it has none or no server runs.
    func checkSession(_ name: String) -> Result<Void, TmuxRunError> {
        guard WorkdeckTmux.sessionName(forChat: name) == name,
              sessions()?.contains(where: { $0.name == name }) == true else {
            return .failure(.noSession(name))
        }
        return .success(())
    }

    /// Writes the detach line (a chat's, or `signInDetachLine`) and runs the tmux client attached to `name` in this
    /// terminal; its exit code (0 after a detach or the chat's end). The session was opened or checked just before.
    func attach(name: String, detachLine: String = Self.detachLine) -> Result<Int32, TmuxRunError> {
        guard WorkdeckTmux.sessionName(forChat: name) == name else { return .failure(.noSession(name)) }
        output(detachLine)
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
        return client.send(AppLinkCall(.startTmux), timeout: AppLinkClient.tmuxTimeout)
            .map { _ in () }
            .mapError { TmuxRunError.app($0) }
    }

    /// Creates a session for the chat `id` running `command` in `directory` in true color (`WorkdeckTmux.paneCommand`),
    /// named by its ID or the first free `<id>-N` among the sessions listed now, so it never joins one that runs; the
    /// server runs (`ensureServer`). Returns its name.
    func open(chatID id: String, directory: URL, command: [String]) -> Result<String, TmuxRunError> {
        guard let name = TmuxSessions.open(baseName: id, directory: directory, columns: size.columns, rows: size.rows,
                                           command: command, tmux: tmux, call: call) else { return .failure(.notStarted) }
        return .success(name)
    }

    /// The panes in Workdeck's tmux, by session; `nil` when no server runs or tmux fails.
    func sessions() -> [TmuxSession]? {
        TmuxSessions.panes(tmux: tmux, call: call)
    }

    /// The same, but empty when tmux answered that nothing runs there, with a server or without; `nil` only without an answer.
    func answeredSessions() -> [TmuxSession]? {
        guard let result = call(WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listPanes)) else { return nil }
        return result.status == 0 ? WorkdeckTmux.sessions(fromList: result.output) : []
    }

    /// Whether a server answers, with sessions or without. One that hangs can refuse the call as if none ran.
    func serverAnswers() -> Bool {
        call(WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listSessions))?.status == 0
    }

    /// What came of ending a chat.
    nonisolated enum EndResult: Equatable, Sendable {
        case ended(session: String)
        /// Its process had gone already.
        case hadEnded
        case askAgain(ChatEnd)
        /// Nothing was ended, and why.
        case notEnded(String)
    }

    /// Ends the tmux session of the chat `end` asks about, if what it says still holds on a listing made now
    /// (`ChatEnd.recheck`); every doubt ends nothing. The caller has the chat's lock. The calls wait off the main actor.
    func end(_ end: ChatEnd, live: () -> [ClaudeSession], parentPID: (Int32) -> Int32?) async -> EndResult {
        let (tmux, call) = (tmux, call)
        let panes = await Self.offThePool { TmuxSessions.panes(tmux: tmux, call: call) }
        switch end.recheck(live: live(), panes: panes, parentPID: parentPID) {
        case .go(let session):
            // A name tmux would read as another target is refused.
            guard WorkdeckTmux.sessionName(forChat: session) == session else { return .notEnded(ChatEnd.failed) }
            let kill = WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.killSession(name: session))
            let hasEnded = await Self.offThePool { call(kill)?.status == 0 }
            return hasEnded ? .ended(session: session) : .notEnded(ChatEnd.failed)
        case .askAgain(let now): return .askAgain(now)
        case .hasEnded: return .hadEnded
        case .movedOn: return .notEnded(ChatEnd.hasMovedOn)
        case .unknown: return .notEnded(ChatEnd.failed)
        }
    }

    /// A short call waits for its process, which must hold neither the main actor nor a thread of the cooperative pool.
    private nonisolated static func offThePool<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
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
}
