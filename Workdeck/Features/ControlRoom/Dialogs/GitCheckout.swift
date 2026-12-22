import Darwin
import Foundation
import OSLog

/// What a new chat needs of a project's git repository (control room dialogs spec §4, "Worktree"). Real in
/// `SystemGitCheckouts`; tests use fakes.
nonisolated protocol GitCheckouts: Sendable {
    /// The checkout `folder` is in; `nil` when it is in none.
    func state(of folder: URL) async -> GitState?
    /// `suggested`, or its first free `-2`, `-3`… when the repository has such a branch: an old branch would not start
    /// from the commit the card promises. `nil` when git cannot list them.
    func freeBranch(for suggested: String, in folder: URL) async -> String?
    /// The repository's local branches, newest commit first; `nil` when git cannot list them, or not in time.
    func branches(in folder: URL) async -> [GitBranch]?
    /// Answers the folder of a checkout on the branch, never the one `folder` is in nor the main one. An existing branch's
    /// own is used while it is there, as it is; else a worktree is made in `.claude/worktrees/<folder>` under the
    /// repository's main checkout. After a failure the folder and the branch this call made are gone, or the error says
    /// they are not; whatever was there before is as it was.
    func addWorktree(_ worktree: ChatWorktree, in folder: URL) async -> Result<URL, GitError>
}

/// The branch a new chat's worktree is on. The names are for git and the card only; the descriptions leave them out.
nonisolated enum ChatWorktree: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Made at the last commit of the branch `from`; `nil`: of the project folder's checkout.
    case new(branch: String, from: String?)
    case existing(branch: String)

    var description: String {
        switch self {
        case .new: "new"
        case .existing: "existing"
        }
    }

    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .enum) }
}

/// A local branch. The name and the path are for display only; the descriptions leave them out.
nonisolated struct GitBranch: Equatable, Sendable, Identifiable, CustomStringConvertible, CustomReflectable {
    let name: String
    /// When its last commit was made.
    let committedAt: Date
    /// The checkout that has the branch, the main one too.
    let worktree: URL?
    /// The worktree's folder is gone, or something else is in it: git keeps the branch for it all the same.
    let isWorktreeMissing: Bool
    /// The main checkout has it: git refuses a second one, and a chat there would change the files of whoever works in the
    /// repository itself.
    var isInMainFolder = false

    var id: String { name }
    var description: String {
        worktree == nil ? "GitBranch" : isWorktreeMissing ? "GitBranch(worktree missing)" : "GitBranch(with a worktree)"
    }
    var customMirror: Mirror {
        Mirror(self, children: ["hasWorktree": worktree != nil, "isWorktreeMissing": isWorktreeMissing, "isInMainFolder": isInMainFolder],
               displayStyle: .struct)
    }
}

/// A checkout's facts. The branch and the path are for display only; the descriptions leave them out.
nonisolated struct GitState: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The top folder of the checkout: a worktree's own, not its main repository's.
    let root: URL
    /// `nil`: no branch is checked out (a detached HEAD).
    let branch: String?
    /// The folder asked about, from the root: "Sources/App"; empty at the root.
    var subfolder = ""

    var description: String { branch == nil ? "GitState(detached)" : "GitState(on a branch)" }
    var customMirror: Mirror { Mirror(self, children: ["hasBranch": branch != nil], displayStyle: .struct) }
}

/// Why git did not do it, in its own words, and what of the call's is left. It names branches and paths, so it is for the
/// card only, and the descriptions leave it out.
nonisolated struct GitError: Error, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let message: String

    var description: String { "GitError" }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// The names a new worktree gets and git's reasons. Pure.
nonisolated enum GitCheckout {
    static let maxSuggestion = 40
    /// Of git's standard error.
    static let maxReason = 300
    /// Where the worktrees are, under the main checkout.
    static let worktreesFolder = [".claude", "worktrees"]
    /// The rule that keeps them out of `git status`.
    static let excludeRule = ".claude/worktrees/"

    /// A branch name from the message's first words: lowercase ASCII letters and digits with dashes between, whole words
    /// up to 40 characters; `""` when the message has none. Latin letters become plain ones (`ß` is `ss`), those of other
    /// scripts Latin ones ("Исправь" is `isprav`); what has none is left out.
    static func suggestedBranch(from message: String) -> String {
        // Asked on every key; a pasted log's end cannot matter.
        let letters = String(message.prefix(1_000).filter { $0 != "'" && $0 != "’" }
            .map { $0.isLetter || $0.isNumber ? $0 : " " })
        let latin = letters.applyingTransform(StringTransform("Any-Latin; Latin-ASCII"), reverse: false) ?? letters
        // The marks it writes for a soft sign or a hamza (`'`, `"`, `ʿ`) are in the middle of words.
        let plain = String(String.UnicodeScalarView(latin.unicodeScalars.filter { !isMark($0) })).lowercased()
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        guard let first = words.first else { return "" }
        // A commit's full ID as a branch's name: git takes it and then reads it as the commit. Shortened as git does.
        func short(_ word: Substring) -> Substring { isCommitID(word) ? word.prefix(7) : word.prefix(maxSuggestion) }
        var name = (isCommitID(first) ? "commit-" : "") + short(first)
        for word in words.dropFirst().map(short) {
            guard name.count + 1 + word.count <= maxSuggestion else { break }
            name += "-" + word
        }
        return name
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "'" || scalar == "\"" || scalar.properties.generalCategory == .modifierLetter
    }

    /// Longer ones too: cut to a name's length, they look like one.
    private static func isCommitID(_ word: Substring) -> Bool { word.count >= 40 && word.allSatisfy(\.isHexDigit) }

    /// The repository a path belongs to, which is `path` itself unless it is in one of the worktrees under a repository's
    /// `.claude/worktrees`, Workdeck's or Claude Code's own: Control Room shows a chat there under its repository.
    static func repositoryPath(of path: String) -> String {
        let marker = "/" + worktreesFolder.joined(separator: "/") + "/"
        // The first one: a worktree made from inside another is the same repository's.
        guard let found = path.range(of: marker), found.lowerBound > path.startIndex, found.upperBound < path.endIndex else {
            return path
        }
        return String(path[..<found.lowerBound])
    }

    /// The worktree's folder: the branch with `/` as `-`.
    static func folderName(for branch: String) -> String { branch.replacing("/", with: "-") }

    /// `name`, or its first `-2`, `-3`… that no branch in `branches` takes, within a suggestion's length. Case does not
    /// count (on a Mac's usual file system `Fix` and `fix` are one file, and `head` is git's own `HEAD`), and neither can
    /// a branch be beside a folder of branches (`docs` and `docs/a`).
    static func freeName(for name: String, branches: [String]) -> String {
        guard !name.isEmpty else { return name }
        let taken = branches.map { $0.lowercased() } + ["head"]
        func isTaken(_ name: String) -> Bool {
            let name = name.lowercased()
            return taken.contains { $0 == name || $0.hasPrefix(name + "/") }
        }
        var candidate = name
        var number = 2
        while isTaken(candidate) {
            let suffix = "-\(number)"
            var base = name.prefix(max(1, maxSuggestion - suffix.count))
            while base.count > 1, base.last == "-" { base.removeLast() }
            candidate = base + suffix
            number += 1
        }
        return candidate
    }

    /// The start of what git said on standard error: its reasons when it gives any (`fatal:`, `error:`), else all of it (a
    /// hook's words). Warnings and hints come before them and can fill the card.
    static func reason(from errors: String) -> String {
        let reasons = errors.split(separator: "\n").filter { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") }
        let text = reasons.isEmpty ? errors : reasons.joined(separator: "\n")
        return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxReason))
    }
}

/// Runs the Mac's git, without a shell and off the main actor.
///
/// It works in people's own repositories, so it changes only what it makes itself: a folder it claims with `mkdir`
/// (which fails on one that is there), a branch it creates with `git branch` (which refuses one that exists), and one
/// appended line of the repository's `info/exclude`. After a failure only that folder and that branch are removed, and
/// the error names what stays.
nonisolated struct SystemGitCheckouts: GitCheckouts {
    private static let git = "/usr/bin/git"
    /// Worktrees are made one at a time in the whole app: between making a branch and checking it out, a second call for
    /// the same name would find it free to check out too.
    private static let adding = DispatchQueue(label: "com.appcreators.workdeck.git-worktrees", qos: .userInitiated)

    var environment: [String: String]
    /// Of one call, and of the card's whole list of branches.
    var callTimeout: Duration
    /// A large repository's checkout, git-lfs downloads and the `post-checkout` hook take their time.
    var addTimeout: Duration
    private let developerTools: DeveloperTools
    /// A queue for each folder whose branches the card asked for: what is stuck in one keeps no thread but its own, however
    /// often the card asks, and holds no other project's list.
    private let listings = OSAllocatedUnfairLock(initialState: [String: DispatchQueue]())
    /// When the list being read has to be done; `nil` outside one.
    private var deadline: DispatchTime?

    init(environment: [String: String] = Self.environment(from: ProcessInfo.processInfo.environment),
         callTimeout: Duration = .seconds(10), addTimeout: Duration = .seconds(600),
         hasDeveloperTools: @escaping @Sendable () -> Bool = Self.askXcodeSelect) {
        self.environment = environment
        self.callTimeout = callTimeout
        self.addTimeout = addTimeout
        developerTools = DeveloperTools(ask: hasDeveloperTools)
    }

    /// Whether a developer folder is set, which `/usr/bin/git` runs its git from.
    static func askXcodeSelect() -> Bool {
        let call = GitCall.run(["/usr/bin/xcode-select", "-p"], environment: [:], by: .now() + 10)
        return call.error == nil && !call.line.isEmpty
    }

    /// git's environment: what of the app's a login shell needs, as Workdeck's tmux server gets. No `GIT_*` variable of
    /// whoever launched the app is in it (a `GIT_DIR` would point git at another repository), and git never asks for a
    /// password. An app's own `PATH` lacks Homebrew's folders, where `git-lfs` is.
    static func environment(from base: [String: String]) -> [String: String] {
        var environment = TmuxServerStarter.serverEnvironment(base)
        var path = (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        for folder in ["/opt/homebrew/bin", "/usr/local/bin"] where !path.contains(folder) { path.append(folder) }
        environment["PATH"] = path.joined(separator: ":")
        environment["GIT_TERMINAL_PROMPT"] = "0"
        return environment
    }

    func state(of folder: URL) async -> GitState? {
        await Self.offThePool {
            let place = run(["rev-parse", "--show-toplevel", "--show-prefix"], in: folder.path)
            let lines = place.output.split(separator: "\n", omittingEmptySubsequences: false)
            guard place.error == nil, lines.count > 1, !lines[0].isEmpty else { return nil }
            // The full name: the short one of a branch with a tag's name is `heads/<name>`.
            let head = run(["symbolic-ref", "--quiet", "HEAD"], in: folder.path)
            return GitState(root: URL(filePath: String(lines[0])), branch: head.error == nil ? Self.branch(ofRef: head.line) : nil,
                            subfolder: String(lines[1].hasSuffix("/") ? lines[1].dropLast() : lines[1]))
        }
    }

    func freeBranch(for suggested: String, in folder: URL) async -> String? {
        await Self.offThePool {
            (try? branchNames(in: folder.path)).map { GitCheckout.freeName(for: suggested, branches: $0) }
        }
    }

    /// Answers at the limit whatever is stuck: a worktree can be on a network volume that went away.
    func branches(in folder: URL) async -> [GitBranch]? {
        let deadline = DispatchTime.now() + callTimeout / .seconds(1)
        var listing = self
        listing.deadline = deadline
        let queue = listings.withLock { queues in
            let queue = queues[folder.path] ?? DispatchQueue(label: "com.appcreators.workdeck.git-branches", qos: .userInitiated)
            queues[folder.path] = queue
            return queue
        }
        let (answers, answer) = AsyncStream.makeStream(of: [GitBranch]?.self)
        queue.async { [listing] in
            let branches = (try? listing.place(of: folder.path)).flatMap { try? listing.branches(of: $0) }
            // Past the limit a call was cut short, and the list lacks what it was to tell.
            answer.yield(DispatchTime.now() < deadline ? branches : nil)
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: deadline) { answer.yield(nil) }
        return await answers.first { _ in true } ?? nil
    }

    func addWorktree(_ worktree: ChatWorktree, in folder: URL) async -> Result<URL, GitError> {
        await Self.offThePool(Self.adding) {
            do throws(GitError) {
                return .success(URL(filePath: try add(worktree, in: folder.path)))
            } catch {
                return .failure(error)
            }
        }
    }

    /// On a queue of its own or a global one: a call waits on a semaphore, which must hold neither the main actor nor a
    /// thread of the cooperative pool.
    private static func offThePool<Value: Sendable>(
        _ queue: DispatchQueue = .global(qos: .userInitiated), _ work: @escaping @Sendable () -> Value
    ) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    // MARK: - Facts

    private func run(_ arguments: [String], in folder: String, timeout: Duration? = nil) -> GitCall {
        // Over before its turn came: nobody waits for it any more.
        if let deadline, deadline <= .now() { return .tookTooLong }
        guard developerTools.areThere() else { return GitCall(error: GitError(message: "git is not installed on this Mac.")) }
        let end = DispatchTime.now() + (timeout ?? callTimeout) / .seconds(1)
        return GitCall.run([Self.git, "-C", folder] + arguments, environment: environment, by: min(end, deadline ?? end),
                           untilGone: deadline != nil)
    }

    private static func branch(ofRef ref: String) -> String? {
        let prefix = "refs/heads/"
        return ref.hasPrefix(prefix) ? String(ref.dropFirst(prefix.count)) : nil
    }

    private func branchNames(in folder: String) throws(GitError) -> [String] {
        let call = run(["for-each-ref", "--format=%(refname)", "refs/heads"], in: folder)
        if let error = call.error { throw error }
        return call.output.split(separator: "\n").compactMap { Self.branch(ofRef: String($0)) }
    }

    private func commit(_ revision: String, in folder: String) -> String? {
        let call = run(["rev-parse", "--verify", "--quiet", revision + "^{commit}"], in: folder)
        return call.error == nil && !call.line.isEmpty ? call.line : nil
    }

    /// Where a checkout's files and its repository's shared ones are. Real, absolute paths.
    private struct Place {
        let root: String
        let gitFolder: String
        let commonFolder: String
        let exclude: String

        var isMain: Bool { gitFolder == commonFolder }
    }

    private func place(of folder: String) throws(GitError) -> Place {
        let call = run(["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-dir", "--git-common-dir",
                        "--git-path", "info/exclude"], in: folder)
        if let error = call.error { throw error }
        let lines = call.output.split(separator: "\n").map(String.init)
        guard lines.count == 4 else { throw GitError(message: "Workdeck cannot read this repository's paths.") }
        return Place(root: lines[0], gitFolder: lines[1], commonFolder: lines[2], exclude: lines[3])
    }

    /// The main checkout's root. A new worktree never goes inside a linked one: the line in `info/exclude` hides it from
    /// git's check for changes there, so removing the outer one would delete it with a chat's work in it. git does not
    /// name the main checkout: it is the folder around the shared git folder, or what that folder's configuration says (a
    /// submodule's). `nil` when neither is it: a bare repository, or a git folder kept elsewhere.
    private func mainRoot(of place: Place) -> String? {
        guard !place.isMain else { return place.root }
        let around = URL(filePath: place.commonFolder).deletingLastPathComponent().path
        let call = run(["--git-dir=" + place.commonFolder, "rev-parse", "--show-toplevel"], in: around)
        guard call.error == nil, let main = try? self.place(of: call.line),
              main.isMain, main.commonFolder == place.commonFolder else { return nil }
        return main.root
    }

    /// The branches, newest commit first.
    private func branches(of place: Place) throws(GitError) -> [GitBranch] {
        let format = "--format=%(refname)%00%(committerdate:unix)"
        let call = run(["for-each-ref", "--sort=-committerdate", format, "refs/heads"], in: place.root)
        if let error = call.error { throw error }
        let branches: [(name: String, date: TimeInterval)] = call.output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\0").map(String.init)
            guard fields.count == 2, let name = Self.branch(ofRef: fields[0]), let date = TimeInterval(fields[1]) else { return nil }
            return (name, date)
        }
        let checkouts = try checkouts(in: place.root)
        let names = Set(branches.map(\.name))
        return try branches.map { name, date throws(GitError) in
            // On a Mac's usual file system `git checkout Main` opens `main`. git compares the two as written, and would say
            // that no checkout has the branch.
            let found = checkouts.first { $0.branch == name } ?? checkouts.first { checkout in
                checkout.branch.map { !names.contains($0) && $0.lowercased() == name.lowercased() } ?? false
            }
            let checkout = try found.flatMap { found throws(GitError) in try checkout(at: found.path, on: name, of: place) }
            return GitBranch(name: name, committedAt: Date(timeIntervalSince1970: date),
                             worktree: checkout.map { URL(filePath: $0.path) }, isWorktreeMissing: checkout?.isThere == false,
                             isInMainFolder: found.map { $0.path == checkouts.first?.path } ?? false)
        }
    }

    /// The checkouts git knows, the main one first (a bare repository, which has none, stands there without a branch), each
    /// with the branch its HEAD names, as it is written there.
    private func checkouts(in folder: String) throws(GitError) -> [(path: String, branch: String?)] {
        let list = run(["worktree", "list", "--porcelain", "-z"], in: folder)
        if let error = list.error { throw error }
        var checkouts: [(path: String, branch: String?)] = []
        for line in list.output.split(separator: "\0") {
            if line.hasPrefix("worktree ") {
                checkouts.append((String(line.dropFirst("worktree ".count)), nil))
            } else if line.hasPrefix("branch "), let last = checkouts.indices.last {
                checkouts[last].branch = Self.branch(ofRef: String(line.dropFirst("branch ".count)))
            }
        }
        return checkouts
    }

    /// The checkout git has at `path` for `branch`, and whether it is there; throws when its folder did not answer in time.
    private func checkout(at path: String, on branch: String, of place: Place) throws(GitError) -> (path: String, isThere: Bool)? {
        // git's guess at the main checkout, from the shared git folder: wrong for a submodule or a git folder kept
        // elsewhere.
        if path == place.commonFolder || path + "/.git" == place.commonFolder { return mainRoot(of: place).map { ($0, true) } }
        // An ordinary folder or another branch's worktree can have its place by now, and a copied project names the
        // original's worktrees. git looks, even whether the folder is there: it can be stopped where a look never ends.
        let look = run(["rev-parse", "--path-format=absolute", "--show-prefix", "--git-common-dir", "--symbolic-full-name", "HEAD"], in: path)
        if look.timedOut, let error = look.error { throw error }
        let facts = look.output.split(separator: "\n", omittingEmptySubsequences: false)
        // The first line is where the folder is in its checkout: empty at the root.
        return (path, facts.count == 4 && facts[0].isEmpty && facts[1] == place.commonFolder
            && facts[2].lowercased() == "refs/heads/\(branch)".lowercased())
    }

    // MARK: - Making a worktree

    /// What one call has made so far.
    private struct Made {
        var branch: Branch?
        /// Outermost first.
        var parents: [String] = []
        var worktree: (path: String, id: FolderID)?

        struct Branch {
            let name: String
            /// The commit it was made at.
            let commit: String
            /// Certainly this call's, with nothing of someone else's to go with it.
            let canGo: Bool
        }
    }

    /// Tells a folder from another one put in its place.
    private struct FolderID: Equatable {
        let device: dev_t
        let file: ino_t

        init?(path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            device = info.st_dev
            file = info.st_ino
        }
    }

    private func add(_ worktree: ChatWorktree, in folder: String) throws(GitError) -> String {
        let place = try place(of: folder)
        let branch: String
        switch worktree {
        case let .new(name, _): branch = name
        case let .existing(name):
            // As it is now: the card listed it a while ago.
            guard let found = try branches(of: place).first(where: { $0.name == name }) else {
                throw Self.goneError(name)
            }
            if found.isInMainFolder, !place.isMain {
                throw GitError(message: "The branch '\(name)' is open in the repository's main folder.")
            }
            if let checkout = found.worktree, !found.isWorktreeMissing {
                // The branch was switched to there meanwhile: the chat was not to work among the project folder's files.
                guard checkout.path != place.root, (try? self.place(of: checkout.path))?.gitFolder != place.gitFolder else {
                    throw GitError(message: "The branch '\(name)' is open in the project folder.")
                }
                return checkout.path
            }
            // git refuses a second checkout too, but not when the first one's HEAD has the branch in another case.
            if let path = found.worktree?.path { throw GitError(message: "'\(name)' is already used by worktree at '\(path)'") }
            branch = name
        }
        guard let root = mainRoot(of: place) else {
            throw GitError(message: "This repository has no main checkout, so Workdeck has no place for a worktree. "
                + "Pick Project folder to start the chat there.")
        }
        // An existing one too: `worktree add` takes `-x` or `HEAD` for a commit, and its worktree would be on no branch.
        let check = run(["check-ref-format", "--branch", branch], in: folder)
        if let error = check.error { throw error }
        // `--branch` also takes a way to name another branch (`@{-1}`) and answers that one.
        guard check.line == branch else { throw GitError(message: "'\(branch)' is not a valid branch name") }

        var made = Made()
        var wasStopped = false
        do throws(GitError) {
            if case let .new(_, from) = worktree { try create(branch, from: from, in: folder, made: &made) }
            let path = try claimFolder(for: branch, under: root, made: &made)
            // Before the checkout, during which another agent's `git add -A` in the main one could take it.
            exclude(path, root: root, file: place.exclude)
            let add = run(["worktree", "add", "--quiet", "--", path, branch], in: folder, timeout: addTimeout)
            wasStopped = add.timedOut
            if let error = add.error { throw error }
            return path
        } catch {
            guard let left = undo(made, in: folder, wasStopped: wasStopped) else { throw error }
            throw GitError(message: error.message + "\n" + left)
        }
    }

    private static func goneError(_ branch: String) -> GitError { GitError(message: "The branch '\(branch)' is gone.") }

    /// Makes the branch at the last commit of `from`, or of `folder`'s checkout.
    private func create(_ branch: String, from: String?, in folder: String, made: inout Made) throws(GitError) {
        let names = try branchNames(in: folder)
        // git would take two names that differ in case as two branches and keep them in one file, or read one for the other.
        if let other = names.first(where: { $0.lowercased() == branch.lowercased() }) {
            throw GitError(message: "A branch named '\(other)' already exists.")
        }
        // git would keep this one in the folder of branches that is there, and know it by that folder's spelling only.
        for other in names {
            let folders = zip(branch.split(separator: "/").dropLast(), other.split(separator: "/").dropLast())
                .prefix { $0.lowercased() == $1.lowercased() }
            guard folders.allSatisfy({ $0 == $1 }) else {
                let (typed, there) = (folders.map { $0.0 + "/" }.joined(), folders.map { $0.1 + "/" }.joined())
                throw GitError(message: "Branch names here start with '\(there)', not '\(typed)'.")
            }
        }
        // On the same file systems it would be git's own `HEAD`, which git then finds ambiguous everywhere.
        guard branch.lowercased() != "head" else { throw GitError(message: "'\(branch)' is not a valid branch name") }
        guard let start = commit(from.map { "refs/heads/" + $0 } ?? "HEAD", in: folder) else {
            // Without a commit no branch is there, though HEAD names one.
            throw from.flatMap { names.isEmpty ? nil : Self.goneError($0) } ?? GitError(message: "This repository has no commits yet.")
        }
        // Apart from `worktree add`, whose `-b` does not say whether it or someone else made the branch.
        let hasSettings = hasSettings(branch, in: folder)
        let create = run(["branch", "--", branch, start], in: folder)
        // Stopped, git does not say either: a branch that is there then stays.
        if create.error == nil || create.timedOut {
            made.branch = Made.Branch(name: branch, commit: start, canGo: !create.timedOut && !hasSettings)
        }
        if let error = create.error { throw error }
    }

    /// Whether the repository's configuration has a section for a branch of this name, which can be older than the
    /// branch: `git branch -D` deletes it too. Also `true` when git cannot tell.
    private func hasSettings(_ branch: String, in folder: String) -> Bool {
        let list = run(["config", "--local", "--null", "--name-only", "--list"], in: folder)
        guard list.error == nil else { return true }
        let section = "branch." + branch + "."
        // `branch.a.b.remote` is the branch `a.b`'s.
        return list.output.split(separator: "\0").contains { $0.hasPrefix(section) && !$0.dropFirst(section.count).contains(".") }
    }

    /// Makes the worktree's folder, empty, as git accepts it: `mkdir` fails on a name that is taken, whatever has it, so
    /// the folder is this call's own.
    private func claimFolder(for branch: String, under root: String, made: inout Made) throws(GitError) -> String {
        var parent = root
        for name in GitCheckout.worktreesFolder {
            parent += "/" + name
            if mkdir(parent, 0o777) == 0 {
                made.parents.append(parent)
            } else if errno != EEXIST {
                throw Self.folderError()
            }
        }
        // git refuses the path of a worktree whose folder was removed by hand.
        let registered = registeredFolders(in: parent, root: root)
        let name = GitCheckout.folderName(for: branch)
        for number in 1...999 {
            let candidate = number == 1 ? name : "\(name)-\(number)"
            guard !registered.contains(candidate.lowercased()) else { continue }
            let path = parent + "/" + candidate
            if mkdir(path, 0o777) == 0 {
                if let id = FolderID(path: path) { made.worktree = (path, id) }
                return path
            }
            guard errno == EEXIST else { throw Self.folderError() }
        }
        throw GitError(message: "Every folder name for this branch is taken.")
    }

    private static func folderError() -> GitError {
        GitError(message: "The worktree's folder could not be made: \(String(cString: strerror(errno))).")
    }

    /// The names, lowercase, of the worktrees git knows in `parent`.
    private func registeredFolders(in parent: String, root: String) -> Set<String> {
        // git lists real paths, and `.claude` can be a link.
        guard let real = realpath(parent, nil) else { return [] }
        defer { free(real) }
        let prefix = (String(cString: real) + "/").lowercased()
        let paths = ((try? checkouts(in: root)) ?? []).map { $0.path.lowercased() }
        return Set(paths.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
    }

    /// Removes what a failed call made, through git: the worktree, then the branch while it still points where it was
    /// made, then the folders around it if they are empty. Answers what is left of it, for the card: a folder in
    /// `.claude/worktrees` shows nowhere else. The line in `info/exclude` stays unsaid: another worktree may rely on it by
    /// now.
    private func undo(_ made: Made, in folder: String, wasStopped: Bool) -> String? {
        var left: [String] = []
        // git often removes the folder itself, and then another one, not this call's, can be in its place by now.
        if let (path, id) = made.worktree, FolderID(path: path) == id {
            // Forced twice: git locks a worktree while it makes it.
            _ = run(["worktree", "remove", "--force", "--force", "--", path], in: folder, timeout: addTimeout)
            // git does not know the folder when it failed before it began, or was stopped halfway through its cleanup.
            if FolderID(path: path) == id, rmdir(path) != 0, wasStopped { try? FileManager.default.removeItem(atPath: path) }
            if FolderID(path: path) == id { left.append("the folder \(path)") }
        }
        if let branch = made.branch {
            if branch.canGo, commit("refs/heads/" + branch.name, in: folder) == branch.commit {
                _ = run(["branch", "--quiet", "-D", "--", branch.name], in: folder)
            }
            // An empty folder of branches that was left behind gives the name its own spelling.
            let names = (try? branchNames(in: folder))?.map { $0.lowercased() }
            if names?.contains(branch.name.lowercased()) ?? true { left.append("the branch '\(branch.name)'") }
        }
        for parent in made.parents.reversed() { _ = rmdir(parent) }
        return left.isEmpty ? nil : "Workdeck left \(left.joined(separator: " and ")) in place."
    }

    // MARK: - info/exclude

    /// Adds the rule for the worktrees' folder unless one ignores `worktree` already. Without it the worktree still
    /// works and only shows as untracked, so a failure is no reason to stop.
    private func exclude(_ worktree: String, root: String, file: String) {
        guard run(["check-ignore", "--quiet", "--", worktree], in: root).error != nil else { return }
        if !Self.append(rule: GitCheckout.excludeRule, to: file) {
            WorkdeckLog.controlRoom.error("worktree: info/exclude could not be written")
        }
    }

    /// Appends the line, in place (the file can be a link), so every byte before it stays.
    private static func append(rule: String, to path: String) -> Bool {
        _ = mkdir(URL(filePath: path).deletingLastPathComponent().path, 0o777)
        let descriptor = open(path, O_RDWR | O_APPEND | O_CREAT | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else { return false }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        // Another Workdeck (a build of one's own beside the installed one) can add the line at the same moment.
        guard lock(descriptor) else { return false }
        do {
            let bytes = try file.readToEnd() ?? Data()
            let newline = UInt8(ascii: "\n")
            let isThere = bytes.split(separator: newline).contains { line in
                (line.last == UInt8(ascii: "\r") ? line.dropLast() : line).elementsEqual(rule.utf8)
            }
            guard !isThere else { return true }
            let start = bytes.isEmpty || bytes.last == newline ? "" : "\n"
            try file.write(contentsOf: Data((start + rule + "\n").utf8))
            return true
        } catch {
            return false
        }
    }

    /// Longer than adding a line takes. Every other worktree waits behind this one, and the line is not worth that.
    private static let lockTimeout: Duration = .seconds(2)

    /// `false` when someone else kept the lock for `lockTimeout`. A file system without locks gives none to wait for.
    private static func lock(_ descriptor: Int32) -> Bool {
        let deadline = ContinuousClock.now + lockTimeout
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { return true }
            guard ContinuousClock.now < deadline else { return false }
            usleep(50_000)
        }
        return true
    }
}

/// Whether this Mac has the tools `/usr/bin/git` needs. Without them that git is Apple's stub, and running it raises the
/// system's window that offers to install them: picking a project must not. Asked before the first call; once they are
/// there it is not asked again, and while they are not it is, as they can be installed meanwhile.
private nonisolated final class DeveloperTools: @unchecked Sendable {
    private let ask: @Sendable () -> Bool
    private let lock = NSLock()
    private var found = false

    init(ask: @escaping @Sendable () -> Bool) { self.ask = ask }

    func areThere() -> Bool {
        lock.withLock {
            if !found { found = ask() }
            return found
        }
    }
}

/// One git call, run to its end.
private nonisolated struct GitCall: Sendable {
    /// Standard output, whole.
    var output = ""
    /// `nil` when git succeeded.
    var error: GitError?
    var timedOut = false

    static let tookTooLong = GitCall(error: GitError(message: "git took too long, so Workdeck stopped it."), timedOut: true)

    /// The output without its last newline: a path can hold others.
    var line: String { output.hasSuffix("\n") ? String(output.dropLast()) : output }

    /// How long a stopped git may take to clean up after itself before it is killed.
    private static let grace: DispatchTimeInterval = .seconds(10)

    /// Runs `arguments` with no input. At `end` git and everything it started (hooks, filters) are ended: `Process` gives
    /// each program a process group of its own, which its children share. One stuck in the file system outlives even that;
    /// it is left behind, or with `untilGone` waited for, so that no other is started beside it.
    static func run(_ arguments: [String], environment: [String: String], by end: DispatchTime, untilGone: Bool = false) -> GitCall {
        let process = Process()
        process.executableURL = URL(filePath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        process.environment = environment
        let output = DrainedPipe(limit: .max)
        let errors = DrainedPipe(limit: 65_536)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output.pipe
        process.standardError = errors.pipe
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do {
            try process.run()
        } catch {
            return GitCall(error: GitError(message: "git could not be started."))
        }
        output.start()
        errors.start()
        if ended.wait(timeout: end) == .timedOut {
            let group = -process.processIdentifier
            // Asked first: git then removes its lock files, which would block the user's next command.
            kill(group, SIGTERM)
            let endedItself = ended.wait(timeout: .now() + grace) == .success
            // What ignored it, git's children too.
            kill(group, SIGKILL)
            if !endedItself { _ = ended.wait(timeout: untilGone ? .distantFuture : .now() + 1) }
            return .tookTooLong
        }
        // The end of the output comes with the exit, unless something a hook left running keeps the pipes open.
        let deadline = DispatchTime.now() + 1
        let text = String(decoding: output.data(by: deadline), as: UTF8.self)
        let reason = GitCheckout.reason(from: String(decoding: errors.data(by: deadline), as: UTF8.self))
        guard process.terminationStatus != 0 || process.terminationReason != .exit else { return GitCall(output: text) }
        return GitCall(output: text, error: GitError(
            message: reason.isEmpty ? "git failed (\(process.terminationStatus))." : reason))
    }
}

/// A pipe read until its last writer closes it, even past the program's end, so neither a chatty hook nor what a hook
/// leaves running ever blocks on it or loses it. Keeps the first `limit` bytes.
private nonisolated final class DrainedPipe: @unchecked Sendable {
    let pipe = Pipe()
    private let limit: Int
    private let lock = NSLock()
    private let ended = DispatchSemaphore(value: 0)
    private var kept = Data()

    init(limit: Int) { self.limit = limit }

    /// The handler holds this object, and so the pipe, until the end.
    func start() {
        pipe.fileHandleForReading.readabilityHandler = { [self] handle in
            var buffer = [UInt8](repeating: 0, count: 65_536)
            let count = read(handle.fileDescriptor, &buffer, buffer.count)
            if count > 0 {
                lock.withLock { kept.append(contentsOf: buffer.prefix(min(count, limit - kept.count))) }
            } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                handle.readabilityHandler = nil
                ended.signal()
            }
        }
    }

    /// What came, all of it when the end comes before `deadline`.
    func data(by deadline: DispatchTime) -> Data {
        _ = ended.wait(timeout: deadline)
        return lock.withLock { kept }
    }
}
