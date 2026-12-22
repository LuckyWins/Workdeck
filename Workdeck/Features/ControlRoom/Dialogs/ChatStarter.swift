import Foundation
import OSLog

/// A new chat as the card asks for it (dialogs spec §4). The message, the branch and the folder are for the start only:
/// the descriptions leave them out.
nonisolated struct NewChatRequest: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    var folder: URL
    var agent: AgentKind
    /// The account's name, `main` when `nil`; not used with Codex, which has its own sign-in.
    var account: String?
    /// The agent's first prompt; nothing but whitespace is none.
    var message: String
    /// The branch a new worktree gets; `nil`: the chat works in `folder` itself.
    var worktreeBranch: String?
    var target: PaneTarget

    var accountName: String { account ?? ClaudeInstance.mainName }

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
    case accountMissing(String)
    case codexMissing
    case tmuxMissing
    /// No branch, no folder and no chat was made, or git's words say what is left.
    case noWorktree(GitError)
    /// tmux did not start the chat. A worktree made for it stays.
    case notStarted(worktree: URL?)

    var message: String {
        switch self {
        case .folderMissing: "This project's folder no longer exists."
        case let .accountMissing(name): "The account \(name) is turned off or removed."
        case .codexMissing: "Codex is not installed."
        case .tmuxMissing: TmuxSettingText.caption(tmuxAvailable: false)
        case let .noWorktree(error): error.message
        case .notStarted(nil): "The chat could not be started."
        case let .notStarted(worktree?): "The chat could not be started. Its worktree is ready in \(worktree.path)."
        }
    }

    var description: String {
        switch self {
        case .folderMissing: "folderMissing"
        case .accountMissing: "accountMissing"
        case .codexMissing: "codexMissing"
        case .tmuxMissing: "tmuxMissing"
        case .noWorktree: "noWorktree"
        case .notStarted: "notStarted"
        }
    }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .enum) }
}

/// Starts the chat the New chat card asks for. `ChatStarter`; tests use fakes.
@MainActor
protocol ChatStarting: AnyObject {
    /// The name of the tmux session the chat runs in.
    func start(_ request: NewChatRequest) async -> Result<String, ChatStartError>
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
    private let log: (String) -> Void

    init(
        tmux: any WorkdeckTmuxing,
        git: any GitCheckouts,
        panes: any PaneReserving,
        accounts: @escaping () -> [ClaudeInstance],
        codexBinary: @escaping () -> URL?,
        log: @escaping (String) -> Void = { WorkdeckLog.controlRoom.notice("\($0, privacy: .public)") }
    ) {
        self.tmux = tmux
        self.git = git
        self.panes = panes
        self.accounts = accounts
        self.codexBinary = codexBinary
        self.log = log
    }

    func start(_ request: NewChatRequest) async -> Result<String, ChatStartError> {
        do throws(ChatStartError) {
            let name = try await run(request)
            let project = URL(filePath: GitCheckout.repositoryPath(of: request.folder.path)).lastPathComponent
            log("new chat started in \(project) " + (request.agent == .codex ? "with Codex" : "on \(request.accountName)"))
            return .success(name)
        } catch {
            log("new chat failed to start")
            return .failure(error)
        }
    }

    private func run(_ request: NewChatRequest) async throws(ChatStartError) -> String {
        guard Self.isFolder(request.folder) else { throw .folderMissing }
        guard tmux.isAvailable else { throw .tmuxMissing }
        // A Claude Code chat's ID, given up front so it names the tmux session too. Codex gives its chats theirs: for it
        // the name is only a name, as a quick note's.
        let name = UUID().uuidString.lowercased()
        let command = try command(for: request, id: name)

        panes.reserve(request.target, for: name)
        defer { panes.release(name) }
        var worktree: URL?
        if let branch = request.worktreeBranch {
            switch await git.addWorktree(branch: branch, in: request.folder) {
            case let .success(folder): worktree = folder
            case let .failure(error): throw .noWorktree(error)
            }
        }
        let folder = worktree ?? request.folder
        guard let command = command(folder), let session = await tmux.run(command, baseName: name, in: folder) else {
            throw .notStarted(worktree: worktree)
        }
        return session
    }

    /// The command that starts the agent, once the folder is known; the account and Codex are looked up now.
    private func command(for request: NewChatRequest, id: String) throws(ChatStartError) -> (URL) -> String? {
        let message = request.message.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = message.isEmpty ? nil : message
        switch request.agent {
        case .claudeCode:
            guard let account = accounts().first(where: { $0.name == request.accountName }) else {
                throw .accountMissing(request.accountName)
            }
            return { ShellCommand.claude(account, in: $0, sessionID: id, prompt: prompt, trueColorInTmux: true) }
        case .codex:
            guard let binary = codexBinary() else { throw .codexMissing }
            return { ShellCommand.codex(binary, in: $0, prompt: prompt) }
        }
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
