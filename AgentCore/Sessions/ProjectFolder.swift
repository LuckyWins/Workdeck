import Foundation

/// The project a chat's working folder belongs to.
nonisolated enum ProjectFolder {
    /// Where a repository's worktrees are, Workdeck's and Claude Code's own.
    static let worktrees = [".claude", "worktrees"]

    /// The repository a path belongs to, which is `path` itself unless it is in one of the worktrees under a repository's
    /// `.claude/worktrees`: a chat there is shown under its repository.
    static func repositoryPath(of path: String) -> String {
        let marker = "/" + worktrees.joined(separator: "/") + "/"
        // The first one: a worktree made from inside another is the same repository's.
        guard let found = path.range(of: marker), found.lowerBound > path.startIndex, found.upperBound < path.endIndex else {
            return path
        }
        return String(path[..<found.lowerBound])
    }

    /// What the project of a chat that works in `cwd` is called: its folder's name, the repository's for a worktree, whose
    /// own name is a branch's.
    static func name(of cwd: String) -> String {
        URL(filePath: repositoryPath(of: cwd)).lastPathComponent
    }
}
