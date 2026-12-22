import Foundation
@testable import Workdeck

/// `GitCheckouts` answering as told, from any thread, recording what it was asked. No process runs.
final class FakeGitCheckouts: GitCheckouts, @unchecked Sendable {
    private let lock = NSLock()
    private var storedStates: [String: GitState] = [:]
    private var storedBranches: [String]? = ["main"]
    private var storedBranchList: [GitBranch]? = []
    private var storedFailure: GitError?
    private var storedAdded: [String] = []
    private var storedAsked: [String] = []
    private var storedGate: (@Sendable () async -> Void)?
    private var storedStateGate: (@Sendable (_ folder: String) async -> Void)?

    /// The checkout of each folder, by path; a folder not listed is in none.
    var states: [String: GitState] {
        get { lock.withLock { storedStates } }
        set { lock.withLock { storedStates = newValue } }
    }

    /// The repository's branches; `nil` when git cannot list them.
    var branches: [String]? {
        get { lock.withLock { storedBranches } }
        set { lock.withLock { storedBranches = newValue } }
    }

    /// What `branches(in:)` answers, apart from `branches`; `nil` when git cannot list them.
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

    /// The worktrees asked for, `<folder> new <branch> from <from or HEAD>` or `<folder> existing <branch>`, in order.
    var added: [String] { lock.withLock { storedAdded } }
    /// The folders whose state was asked for, in order.
    var asked: [String] { lock.withLock { storedAsked } }

    func state(of folder: URL) async -> GitState? {
        lock.withLock { storedAsked.append(folder.path) }
        await stateGate?(folder.path)
        return states[folder.path]
    }

    func branchExists(_ branch: String, in folder: URL) async -> Bool? {
        branches?.contains(branch)
    }

    func freeBranch(for suggested: String, in folder: URL) async -> String? {
        branches.map { GitCheckout.freeName(for: suggested, branches: $0) }
    }

    func branches(in folder: URL) async -> [GitBranch]? { branchList }

    /// An existing branch's worktree is the one `branchList` has. Another one is where the real one is made, and the
    /// branch is the repository's from then on.
    func addWorktree(_ worktree: ChatWorktree, in folder: URL) async -> Result<URL, GitError> {
        let (branch, request) = switch worktree {
        case let .new(branch, from): (branch, "new \(branch) from \(from ?? "HEAD")")
        case let .existing(branch): (branch, "existing \(branch)")
        }
        lock.withLock { storedAdded.append("\(folder.path) \(request)") }
        await addGate?()
        if let failure { return .failure(failure) }
        if case .existing = worktree, let found = branchList?.first(where: { $0.name == branch }),
           let checkout = found.worktree, !found.isWorktreeMissing { return .success(checkout) }
        lock.withLock {
            if storedBranches?.contains(branch) == false { storedBranches?.append(branch) }
        }
        return .success(folder.appending(path: ".claude/worktrees/" + GitCheckout.folderName(for: branch)))
    }
}
