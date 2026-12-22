import Foundation
@testable import Workdeck

/// `GitCheckouts` answering as told, from any thread, recording what it was asked. No process runs.
final class FakeGitCheckouts: GitCheckouts, @unchecked Sendable {
    private let lock = NSLock()
    private var storedStates: [String: GitState] = [:]
    private var storedBranchList: [GitBranch]? = []
    private var storedFailure: GitError?
    private var storedAdded: [String] = []
    private var storedAsked: [String] = []
    private var storedGate: (@Sendable () async -> Void)?
    private var storedStateGate: (@Sendable (_ folder: String) async -> Void)?
    private var storedBranchesGate: (@Sendable (_ folder: String) async -> Void)?

    /// The checkout of each folder, by path; a folder not listed is in none.
    var states: [String: GitState] {
        get { lock.withLock { storedStates } }
        set { lock.withLock { storedStates = newValue } }
    }

    /// The repository's branches; `nil` when git cannot list them.
    var branchList: [GitBranch]? {
        get { lock.withLock { storedBranchList } }
        set { lock.withLock { storedBranchList = newValue } }
    }

    /// What `addWorktree` fails with.
    var failure: GitError? {
        get { lock.withLock { storedFailure } }
        set { lock.withLock { storedFailure = newValue } }
    }

    /// Holds `addWorktree`, after it is recorded, until the test lets it go on.
    var addGate: (@Sendable () async -> Void)? {
        get { lock.withLock { storedGate } }
        set { lock.withLock { storedGate = newValue } }
    }

    /// Holds `state`, after it is recorded, until the test lets it go on.
    var stateGate: (@Sendable (_ folder: String) async -> Void)? {
        get { lock.withLock { storedStateGate } }
        set { lock.withLock { storedStateGate = newValue } }
    }

    /// Holds `branches` until the test lets it go on.
    var branchesGate: (@Sendable (_ folder: String) async -> Void)? {
        get { lock.withLock { storedBranchesGate } }
        set { lock.withLock { storedBranchesGate = newValue } }
    }

    /// The worktrees asked for, `<folder> new <branch> from <from or HEAD>` or `<folder> existing <branch>`, in order.
    var added: [String] { lock.withLock { storedAdded } }
    /// The folders whose state was asked for, in order.
    var asked: [String] { lock.withLock { storedAsked } }

    func state(of folder: URL) async -> GitState? {
        lock.withLock { storedAsked.append(folder.path) }
        await stateGate?(folder.path)
        return states[folder.path]
    }

    func freeBranch(for suggested: String, in folder: URL) async -> String? {
        branchList.map { GitCheckout.freeName(for: suggested, branches: $0.map(\.name)) }
    }

    func branches(in folder: URL) async -> [GitBranch]? {
        await branchesGate?(folder.path)
        return branchList
    }

    /// An existing branch's worktree is the one `branchList` has. Another one is where the real one is made, and the
    /// branch has it from then on. As git does, it refuses an existing branch that is gone or open where no chat can go, and
    /// a new one that exists.
    func addWorktree(_ worktree: ChatWorktree, in folder: URL) async -> Result<URL, GitError> {
        let (branch, request) = switch worktree {
        case let .new(branch, from): (branch, "new \(branch) from \(from ?? "HEAD")")
        case let .existing(branch): (branch, "existing \(branch)")
        }
        lock.withLock { storedAdded.append("\(folder.path) \(request)") }
        await addGate?()
        if let failure { return .failure(failure) }
        let branches = branchList ?? []
        switch worktree {
        case .new:
            if let other = branches.first(where: { $0.name.lowercased() == branch.lowercased() }) {
                return .failure(GitError(message: "A branch named '\(other.name)' already exists."))
            }
        case .existing:
            guard let found = branches.first(where: { $0.name == branch }) else {
                return .failure(GitError(message: "The branch '\(branch)' is gone."))
            }
            if found.worktree != nil, found.worktree?.path == states[folder.path]?.root.path {
                return .failure(GitError(message: "The branch '\(branch)' is open in the project folder."))
            }
            if found.isInMainFolder { return .failure(GitError(message: "The branch '\(branch)' is open in the repository's main folder.")) }
            if let checkout = found.worktree, !found.isWorktreeMissing { return .success(checkout) }
        }
        let made = folder.appending(path: ".claude/worktrees/" + GitCheckout.folderName(for: branch))
        lock.withLock {
            storedBranchList?.removeAll { $0.name == branch }
            storedBranchList?.append(GitBranch(name: branch, worktree: made))
        }
        return .success(made)
    }
}

extension GitBranch {
    /// A branch whose age does not matter.
    init(name: String, worktree: URL? = nil) {
        self.init(name: name, committedAt: fixedNow, worktree: worktree, isWorktreeMissing: false)
    }
}
