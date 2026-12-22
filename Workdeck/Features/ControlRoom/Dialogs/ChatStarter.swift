import Foundation
import OSLog

/// A new chat as the card asks for it (dialogs spec §4). The message, the branch and the folder are for the start only:
/// the descriptions leave them out.
nonisolated struct NewChatRequest: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    var folder: URL
    var agent: AgentKind
    /// The account's name; `nil` with Codex, which has its own sign-in, and refused with Claude Code.
    var account: String?
    /// The agent's first prompt; nothing but whitespace is none.
    var message: String
    /// The branch a new worktree gets; `nil`: the chat works in `folder` itself.
    var worktreeBranch: String?
    /// The worktree an earlier try made for that branch: used while it is there, instead of making another.
    var madeWorktree: URL?
    var target: PaneTarget

    var description: String { "NewChatRequest(\(agent.rawValue))" }
    var customMirror: Mirror {
        Mirror(self, children: ["agent": agent, "account": account as Any, "inWorktree": worktreeBranch != nil, "target": target],
               displayStyle: .struct)
    }
}

/// Why no chat started, in the card's words. They can name a branch and a folder, so they are for the card only, and the
/// descriptions leave them out.
nonisolated enum ChatStartError: Error, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    case folderMissing
    case noAccount
    case accountMissing(String)
    case codexMissing
    case tmuxMissing
    case messageTooLong
    /// No branch, no folder and no chat was made, or git's words say what is left.
    case noWorktree(GitError)
    /// tmux did not start the chat. A worktree made for it stays.
    case notStarted(worktree: URL?)
    /// tmux does not say whether the chat started. A worktree made for it stays.
    case startUnknown(AgentKind, worktree: URL?)

    var message: String {
        switch self {
        case .folderMissing: "This project's folder no longer exists."
        case .noAccount: "No account is picked."
        case let .accountMissing(name): "The account \(name) is turned off or removed."
        case .codexMissing: "Codex is off in Settings or not installed."
        case .tmuxMissing: TmuxSettingText.caption(tmuxAvailable: false)
        case .messageTooLong: "This message is too long to start a chat with. Start the chat, then paste it."
        case let .noWorktree(error): error.message
        case .notStarted(nil): "The chat could not be started."
        case let .notStarted(worktree?): "The chat could not be started. Its worktree is ready in \(worktree.path)."
        case let .startUnknown(agent, worktree):
            // The Chats window has Claude Code's chats only.
            "Workdeck does not know whether the chat started. Look \(agent == .codex ? "for it in the list" : "in the Chats window") "
                + "before you start it again." + (worktree.map { " Its worktree is in \($0.path)." } ?? "")
        }
    }

    /// The worktree a start that failed left for the next.
    var madeWorktree: URL? {
        switch self {
        case let .notStarted(worktree), let .startUnknown(_, worktree): worktree
        default: nil
        }
    }

    var description: String {
        switch self {
        case .folderMissing: "folderMissing"
        case .noAccount: "noAccount"
        case .accountMissing: "accountMissing"
        case .codexMissing: "codexMissing"
        case .tmuxMissing: "tmuxMissing"
        case .messageTooLong: "messageTooLong"
        case .noWorktree: "noWorktree"
        case .notStarted: "notStarted"
        case .startUnknown: "startUnknown"
        }
    }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .enum) }
}

/// What a start is at, for the card that waits for it.
nonisolated enum ChatStartStep: Equatable, Sendable {
    /// Its pane is kept for the chat, whose tmux session gets this name (`PaneReserving.reserve`).
    case paneKept(baseName: String)
    /// Git checks out the new worktree, which can take minutes, or is done with it.
    case checkout(isRunning: Bool)
}

/// Starts the chat the New chat card asks for. `ChatStarter`; tests use fakes.
@MainActor
protocol ChatStarting: AnyObject {
    /// The name of the tmux session the chat runs in. `onStep` hears what the start is at.
    func start(_ request: NewChatRequest, onStep: (ChatStartStep) -> Void) async -> Result<String, ChatStartError>
}

/// Starts a chat in a new session of Workdeck's tmux, whatever Run Terminal chats in tmux says, and has the grid keep its
/// pane meanwhile. Everything that can be known to be missing is checked before a worktree is made. The first message
/// goes into the command, which reaches tmux only as the path of a private script (`WorkdeckTmuxing.run`); neither it nor
/// a branch or a path is ever logged.
@MainActor
final class ChatStarter: ChatStarting {
    private let tmux: any WorkdeckTmuxing
    private let git: any GitCheckouts
    private let panes: any PaneReserving
    /// The accounts that are on.
    private let accounts: () -> [ClaudeInstance]
    private let codexBinary: () -> URL?
    private let sleep: (Duration) async -> Void
    private let log: (String) -> Void

    init(
        tmux: any WorkdeckTmuxing,
        git: any GitCheckouts,
        panes: any PaneReserving,
        accounts: @escaping () -> [ClaudeInstance],
        codexBinary: @escaping () -> URL?,
        sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        log: @escaping (String) -> Void = { WorkdeckLog.controlRoom.notice("\($0, privacy: .public)") }
    ) {
        self.tmux = tmux
        self.git = git
        self.panes = panes
        self.accounts = accounts
        self.codexBinary = codexBinary
        self.sleep = sleep
        self.log = log
    }

    func start(_ request: NewChatRequest, onStep: (ChatStartStep) -> Void) async -> Result<String, ChatStartError> {
        do throws(ChatStartError) {
            let name = try await run(request, onStep: onStep)
            let project = URL(filePath: GitCheckout.repositoryPath(of: request.folder.path)).lastPathComponent
            log("new chat started in \(project) " + (request.agent == .codex ? "with Codex" : "on \(request.account ?? "no account")"))
            return .success(name)
        } catch {
            log("new chat failed to start")
            return .failure(error)
        }
    }

    private func run(_ request: NewChatRequest, onStep: (ChatStartStep) -> Void) async throws(ChatStartError) -> String {
        guard Self.isFolder(request.folder) else { throw .folderMissing }
        guard tmux.isAvailable else { throw .tmuxMissing }
        // A Claude Code chat's ID, given up front so it names the tmux session too. Codex gives its chats theirs: for it
        // the name is only a name, as a quick note's.
        let name = UUID().uuidString.lowercased()
        let command = try command(for: request, id: name)

        panes.reserve(request.target, for: name)
        defer { panes.release(name) }
        onStep(.paneKept(baseName: name))
        var worktree: URL?
        var folder = request.folder
        if let branch = request.worktreeBranch {
            let subfolder = await git.state(of: request.folder)?.subfolder ?? ""
            let made = try await self.worktree(on: branch, for: request, onStep: onStep)
            // The project's own place in the repository; the branch may not have it.
            let place = made.appending(path: subfolder)
            folder = subfolder.isEmpty || !Self.isFolder(place) ? made : place
            worktree = made
        }
        // A worktree's folder has its branch's name, which tmux's arguments never hold: the command goes there itself.
        let directory = URL(filePath: GitCheckout.repositoryPath(of: folder.path))
        guard let command = command(folder) else { throw .notStarted(worktree: worktree) }
        switch await ChatTerminalStart(tmux: tmux, panes: panes, sleep: sleep).run(command, baseName: name, in: directory) {
        case let .started(session): return session
        case .notStarted: throw .notStarted(worktree: worktree)
        case .unknown: throw .startUnknown(request.agent, worktree: worktree)
        }
    }

    private func worktree(
        on branch: String, for request: NewChatRequest, onStep: (ChatStartStep) -> Void
    ) async throws(ChatStartError) -> URL {
        if let made = request.madeWorktree, Self.isFolder(made) { return made }
        onStep(.checkout(isRunning: true))
        defer { onStep(.checkout(isRunning: false)) }
        switch await git.addWorktree(branch: branch, in: request.folder) {
        case let .success(folder): return folder
        case let .failure(error): throw .noWorktree(error)
        }
    }

    /// Of a first message in the shell's quotes. The system refuses longer arguments (1 MB with the environment), and only
    /// after tmux said the chat runs.
    private static let maxPrompt = 200_000

    /// The command that starts the agent, once the folder is known; the account and Codex are looked up now.
    private func command(for request: NewChatRequest, id: String) throws(ChatStartError) -> (URL) -> String? {
        let message = ChatTerminalCommands.pasteable(request.message).trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = message.isEmpty ? nil : message
        guard ShellCommand.quoted(message).utf8.count <= Self.maxPrompt else { throw .messageTooLong }
        switch request.agent {
        case .claudeCode:
            guard let name = request.account else { throw .noAccount }
            guard let account = accounts().first(where: { $0.name == name }) else { throw .accountMissing(name) }
            return { ShellCommand.claude(account, in: $0, sessionID: id, prompt: prompt, trueColorInTmux: true) }
        case .codex:
            guard let binary = codexBinary() else { throw .codexMissing }
            return { ShellCommand.codex(binary, in: $0, prompt: prompt) }
        }
    }

    nonisolated static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
