import Foundation

/// The account each project opens on without asking, as the Chats window stores it. Read-only here.
nonisolated enum ChatDefaultAccounts {
    static let key = "claudeChats.defaultAccounts"

    /// Project directory name → instance name.
    static func all(in defaults: UserDefaults) -> [String: String] {
        defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    /// The project's Default Account in `accounts` (`all(in:)`) while one of `instances` has its name; `nil` without
    /// one or when that instance is gone. The Chats window and the command both ask here.
    static func instance(forProject directoryName: String, in accounts: [String: String],
                         instances: [ClaudeInstance]) -> ClaudeInstance? {
        accounts[directoryName].flatMap { name in instances.first { $0.name == name } }
    }

    /// The name the Default Account of `folder` is kept by: the project directory name of the newest chat that ran there,
    /// else the one Claude Code will give its first. Both sides are compared with symbolic links resolved, so a folder
    /// reached through a link finds its chats. A chat that began in the repository can be kept with a worktree's, whose name
    /// has its branch's in it: that one does not count.
    static func projectDirectoryName(of folder: URL, in chats: [ChatSummary]) -> String {
        let path = folder.resolvingSymlinksInPath().path
        let ran = chats.filter { chat in
            !chat.projectDirectoryName.contains("--claude-worktrees-")
                && chat.cwd.map { URL(filePath: $0).resolvingSymlinksInPath().path } == path
        }
        return ran.max { $0.modifiedAt < $1.modifiedAt }?.projectDirectoryName ?? directoryName(of: folder)
    }

    /// As Claude Code names the folder it keeps a project's chats in: the real path, with a `-` for each character but an
    /// ASCII letter or digit. (One over 200 characters it cuts in a way of its own, which is not followed here.)
    private static func directoryName(of folder: URL) -> String {
        var path = folder.standardizedFileURL.path
        if let real = realpath(path, nil) {
            path = String(cString: real)
            free(real)
        }
        return String(path.utf16.map { unit in
            let character = Unicode.Scalar(unit).map(Character.init) ?? "-"
            return character.isASCII && (character.isLetter || character.isNumber) ? character : "-"
        })
    }
}
