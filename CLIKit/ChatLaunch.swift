import Foundation
import OSLog

/// Why a chat cannot be continued, linked or started here; `message` is what the view (and the Chats window, for
/// the link errors) shows.
nonisolated enum ChatLaunchError: Error, Equatable, Sendable {
    /// The chat's project folder is gone, or the chat never recorded one.
    case chatFolderMissing
    /// The folder a new chat starts in is gone.
    case folderMissing
    /// The owner's transcript is gone.
    case chatMissing
    /// `ShellCommand.claude` refuses the session ID.
    case unsafeID
    /// The target instance has its own transcript with this ID.
    case conflict(target: String)
    /// Linking into the target failed otherwise.
    case linkFailed(target: String)
    /// The login shell that runs `claude` could not be started or waited for (`ClaudeLaunching.run` gave `nil`).
    case shellNotStarted

    var message: String {
        switch self {
        case .chatFolderMissing: "This chat's project folder no longer exists."
        case .folderMissing: "This project's folder no longer exists."
        case .chatMissing: "This chat no longer exists."
        case .unsafeID: "This chat can't be continued from here."
        case .conflict(let target): "\(target) already has its own chat with this ID."
        case .linkFailed(let target): "Could not link the chat into \(target)."
        case .shellNotStarted: "Could not start your login shell."
        }
    }
}

/// Continuing or starting a chat in this terminal, shared by the interactive view and `workdeck resume`/`new`: the
/// checks made just before, the link into another account exactly as the Chats window makes it (`ChatLinker`, then
/// the app's link list), and the arguments that run `claude` (`ShellCommand.loginShellArguments`). Nothing else is
/// written; the caller runs the arguments.
enum ChatLaunch {
    /// The arguments that continue `chat` with `target`, linking it in first when `target` is not its `owner`. The
    /// folder and the transcript are checked now, since either may have gone since the chats were listed. `inTmux`
    /// asks for true color in Workdeck's tmux (`ShellCommand.claude(…, trueColorInTmux:)`).
    static func prepare(chat: ChatSummary, target: ClaudeInstance, owner: ClaudeInstance,
                        linkStore: ChatLinkStore, inTmux: Bool = false) -> Result<[String], ChatLaunchError> {
        let folder: URL
        switch self.folder(of: chat) {
        case .success(let url): folder = url
        case .failure(let error): return .failure(error)
        }
        // Checked before the ID becomes part of any path.
        guard let command = ShellCommand.claude(target, in: folder, resuming: chat.id, trueColorInTmux: inTmux) else {
            return .failure(.unsafeID)
        }
        guard FileManager.default.fileExists(atPath: transcript(of: chat, in: owner).path) else {
            return .failure(.chatMissing)
        }
        if target.name != owner.name {
            do {
                try link(chat, from: owner, into: target, linkStore: linkStore)
            } catch {
                return .failure(error)
            }
        }
        return .success(ShellCommand.loginShellArguments(running: command))
    }

    /// The chat's project folder while it exists.
    static func folder(of chat: ChatSummary) -> Result<URL, ChatLaunchError> {
        guard let cwd = chat.cwd, isFolder(URL(filePath: cwd)) else { return .failure(.chatFolderMissing) }
        return .success(URL(filePath: cwd))
    }

    /// The arguments that start a new chat with `target` in `folder`, while the folder exists; with `sessionID`, the
    /// chat gets that ID (`claude --session-id`), so its tmux session can be named by it before `claude` starts.
    /// `inTmux` as in `prepare`.
    static func newChat(folder: URL, target: ClaudeInstance, sessionID: String? = nil,
                        inTmux: Bool = false) -> Result<[String], ChatLaunchError> {
        guard isFolder(folder) else { return .failure(.folderMissing) }
        guard let command = ShellCommand.claude(target, in: folder, sessionID: sessionID, trueColorInTmux: inTmux) else {
            return .failure(.unsafeID)
        }
        return .success(ShellCommand.loginShellArguments(running: command))
    }

    /// Links the owner's chat into `target` and records the link in the app's list, as the Chats window does.
    static func link(_ chat: ChatSummary, from owner: ClaudeInstance, into target: ClaudeInstance,
                     linkStore: ChatLinkStore) throws(ChatLaunchError) {
        do {
            try ChatLinker.link(chat, from: owner, into: target)
        } catch .conflict {
            throw .conflict(target: target.name)
        } catch {
            throw .linkFailed(target: target.name)
        }
        linkStore.add(target.name, chat.id)
        // Without the folder: a worktree's is named after its branch.
        WorkdeckLog.chats.notice("Linked chat \(chat.id.prefix(8), privacy: .public) into \(target.name, privacy: .public)")
    }

    /// Removes `target`'s name for the owner's chat and its entry in the app's list, as the Chats window does.
    static func unlink(_ chat: ChatSummary, from owner: ClaudeInstance, in target: ClaudeInstance, linkStore: ChatLinkStore) {
        ChatLinker.unlink(chat, from: owner, in: target)
        linkStore.remove(target.name, chat.id)
        WorkdeckLog.chats.notice("Unlinked chat \(chat.id.prefix(8), privacy: .public) (\(chat.projectName, privacy: .public)) from \(target.name, privacy: .public)")
    }

    private static func transcript(of chat: ChatSummary, in instance: ClaudeInstance) -> URL {
        instance.projectsDirectory.appending(path: chat.projectDirectoryName).appending(path: "\(chat.id).jsonl")
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
