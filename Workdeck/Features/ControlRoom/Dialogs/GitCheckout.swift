import Darwin
import Foundation
import OSLog

/// What a new chat needs of a project's git repository (control room dialogs spec §4, "Worktree"). Real in
/// `SystemGitCheckouts`; tests use fakes.
nonisolated protocol GitCheckouts: Sendable {
    /// The checkout `folder` is in; `nil` when it is in none.
    func state(of folder: URL) async -> GitState?
    /// Whether the repository has a local branch of exactly this name.
    func branchExists(_ branch: String, in folder: URL) async -> Bool
    /// `suggested`, or its first free `-2`, `-3`… when the repository has such a branch: an old branch would not start
    /// from the commit the card promises.
    func freeBranch(for suggested: String, in folder: URL) async -> String
    /// Makes a worktree on `branch` and answers its folder, `.claude/worktrees/<folder>` under the repository's main
    /// checkout. A branch that exists is checked out, a new one starts from the last commit of `folder`'s checkout. After
    /// a failure the folder and the branch this call made are gone; whatever was there before is as it was.
    func addWorktree(branch: String, in folder: URL) async -> Result<URL, GitError>
}

/// A checkout's facts. The branch and the path are for display only; the descriptions leave them out.
nonisolated struct GitState: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The top folder of the checkout: a worktree's own, not its main repository's.
    let root: URL
    /// `nil`: no branch is checked out (a detached HEAD).
    let branch: String?

    var description: String { branch == nil ? "GitState(detached)" : "GitState(on a branch)" }
    var customMirror: Mirror { Mirror(self, children: ["hasBranch": branch != nil], displayStyle: .struct) }
}

/// Why git did not do it, in its own words: the start of its standard error. It names branches and paths, so it is for
/// the card only, and the descriptions leave it out.
nonisolated struct GitError: Error, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    static let maxLength = 300

    let message: String

    init(message: String) { self.message = String(message.prefix(Self.maxLength)) }

    var description: String { "GitError" }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// The names a new worktree gets. Pure.
nonisolated enum GitCheckout {
    static let maxSuggestion = 40
    /// Where the worktrees are, under the main checkout.
    static let worktreesFolder = [".claude", "worktrees"]
    /// The rule that keeps them out of `git status`.
    static let excludeRule = ".claude/worktrees/"

    /// A branch name from the message's first words: lowercase ASCII letters and digits with dashes between, whole words
    /// up to 40 characters; `""` when the message has none.
    static func suggestedBranch(from message: String) -> String {
        // Asked on every key; a pasted log's end cannot matter.
        let plain = message.prefix(1_000).lowercased()
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0 != "'" && $0 != "’" }
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        guard let first = words.first else { return "" }
        var name = String(first.prefix(maxSuggestion))
        for word in words.dropFirst() {
            guard name.count + 1 + word.count <= maxSuggestion else { break }
            name += "-" + word
        }
        return name
    }

    /// The worktree's folder: the branch with `/` as `-`.
    static func folderName(for branch: String) -> String { branch.replacing("/", with: "-") }

    /// `name`, or its first `-2`, `-3`… that no branch in `branches` takes, within a suggestion's length. Case does not
    /// count (on a Mac's usual file system `Fix` and `fix` are one file), and neither can a branch be beside a folder of
    /// branches (`docs` and `docs/a`).
    static func freeName(for name: String, branches: [String]) -> String {
        guard !name.isEmpty else { return name }
        let taken = branches.map { $0.lowercased() }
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
}

/// Runs the Mac's git, without a shell and off the main actor.
///
/// It works in people's own repositories, so it changes only what it makes itself: a folder it claims with `mkdir`
/// (which fails on one that is there), a branch it creates with `git branch` (which refuses one that exists), and one
/// appended line of the repository's `info/exclude`. After a failure only that folder and that branch are removed.
nonisolated struct SystemGitCheckouts: GitCheckouts {
    private static let git = "/usr/bin/git"

    var environment: [String: String]
    var callTimeout: Duration
    /// A large repository's checkout, git-lfs downloads and the `post-checkout` hook take their time.
    var addTimeout: Duration

    init(environment: [String: String] = Self.environment(from: ProcessInfo.processInfo.environment),
         callTimeout: Duration = .seconds(10), addTimeout: Duration = .seconds(120)) {
        self.environment = environment
        self.callTimeout = callTimeout
        self.addTimeout = addTimeout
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
            let root = run(["rev-parse", "--show-toplevel"], in: folder.path)
            guard root.error == nil, !root.line.isEmpty else { return nil }
            // The full name: the short one of a branch with a tag's name is `heads/<name>`.
            let head = run(["symbolic-ref", "--quiet", "HEAD"], in: folder.path)
            return GitState(root: URL(filePath: root.line), branch: head.error == nil ? Self.branch(ofRef: head.line) : nil)
        }
    }

    func branchExists(_ branch: String, in folder: URL) async -> Bool {
        await Self.offThePool { (try? branches(in: folder.path))?.contains(branch) ?? false }
    }

    func freeBranch(for suggested: String, in folder: URL) async -> String {
        await Self.offThePool { GitCheckout.freeName(for: suggested, branches: (try? branches(in: folder.path)) ?? []) }
    }

    func addWorktree(branch: String, in folder: URL) async -> Result<URL, GitError> {
        await Self.offThePool {
            do throws(GitError) {
                return .success(URL(filePath: try add(branch, in: folder.path)))
            } catch {
                return .failure(error)
            }
        }
    }

    /// On a global queue: a call waits on a semaphore, which must hold neither the main actor nor a thread of the
    /// cooperative pool.
    private static func offThePool<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }

    // MARK: - Facts

    private func run(_ arguments: [String], in folder: String, timeout: Duration? = nil) -> GitCall {
        GitCall.run([Self.git, "-C", folder] + arguments, environment: environment, timeout: timeout ?? callTimeout)
    }

    private static func branch(ofRef ref: String) -> String? {
        let prefix = "refs/heads/"
        return ref.hasPrefix(prefix) ? String(ref.dropFirst(prefix.count)) : nil
    }

    private func branches(in folder: String) throws(GitError) -> [String] {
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

    /// The main checkout's root, so a worktree made from a worktree does not go into it. git does not name it: it is
    /// the folder around the shared git folder, or what that folder's configuration says (a submodule's). The checkout
    /// itself where there is no such one (a bare repository's worktrees).
    private func mainRoot(of place: Place) -> String {
        guard !place.isMain else { return place.root }
        let around = URL(filePath: place.commonFolder).deletingLastPathComponent().path
        let call = run(["--git-dir=" + place.commonFolder, "rev-parse", "--show-toplevel"], in: around)
        guard call.error == nil, let main = try? self.place(of: call.line),
              main.isMain, main.commonFolder == place.commonFolder else { return place.root }
        return main.root
    }

    // MARK: - Making a worktree

    /// What one call has made so far.
    private struct Made {
        /// With the commit it was made at.
        var branch: (name: String, commit: String)?
        /// Outermost first.
        var parents: [String] = []
        var worktree: (path: String, id: FolderID)?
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

    private func add(_ branch: String, in folder: String) throws(GitError) -> String {
        let place = try place(of: folder)
        let check = run(["check-ref-format", "--branch", branch], in: folder)
        if let error = check.error { throw error }
        // `--branch` also takes a way to name another branch (`@{-1}`) and answers that one.
        guard check.line == branch else { throw GitError(message: "'\(branch)' is not a valid branch name") }

        let known = try branches(in: folder)
        var made = Made()
        var wasStopped = false
        do throws(GitError) {
            if !known.contains(branch) {
                // git would take both as two branches and keep them in one file, or read one for the other.
                if let other = known.first(where: { $0.lowercased() == branch.lowercased() }) {
                    throw GitError(message: "A branch named '\(other)' already exists.")
                }
                guard let start = commit("HEAD", in: folder) else {
                    throw GitError(message: "This repository has no commits yet.")
                }
                // Apart from `worktree add`, whose `-b` does not say whether it or someone else made the branch.
                // Stopped, git does not say either: a branch that is there then stays.
                if let error = run(["branch", "--", branch, start], in: folder).error { throw error }
                made.branch = (branch, start)
            }
            let root = mainRoot(of: place)
            let worktree = try claimFolder(for: branch, under: root, made: &made)
            // Before the checkout, during which another agent's `git add -A` in the main one could take it.
            exclude(worktree, root: root, file: place.exclude)
            let add = run(["worktree", "add", "--quiet", "--", worktree, branch], in: folder, timeout: addTimeout)
            wasStopped = add.timedOut
            if let error = add.error { throw error }
            return worktree
        } catch {
            undo(made, in: folder, wasStopped: wasStopped)
            throw error
        }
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
        let list = run(["worktree", "list", "--porcelain", "-z"], in: root).output
        return Set(list.split(separator: "\0").compactMap { line in
            let line = line.lowercased()
            return line.hasPrefix("worktree " + prefix) ? String(line.dropFirst("worktree ".count + prefix.count)) : nil
        })
    }

    /// Removes what a failed call made, through git: the worktree, then the branch while it still points where it was
    /// made, then the folders around it if they are empty. The line in `info/exclude` stays: another worktree may rely
    /// on it by now.
    private func undo(_ made: Made, in folder: String, wasStopped: Bool) {
        // git often removes the folder itself, and then another one, not this call's, can be in its place by now.
        if let (path, id) = made.worktree, FolderID(path: path) == id {
            // Forced twice: git locks a worktree while it makes it.
            _ = run(["worktree", "remove", "--force", "--force", "--", path], in: folder, timeout: addTimeout)
            // git does not know the folder when it failed before it began, or was stopped halfway through its cleanup.
            if FolderID(path: path) == id, rmdir(path) != 0, wasStopped { try? FileManager.default.removeItem(atPath: path) }
        }
        if let branch = made.branch, commit("refs/heads/" + branch.name, in: folder) == branch.commit {
            _ = run(["branch", "--quiet", "-D", "--", branch.name], in: folder)
        }
        for parent in made.parents.reversed() { _ = rmdir(parent) }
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
        // Two chats started at once: the second finds the first one's line.
        _ = flock(descriptor, LOCK_EX)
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
}

/// One git call, run to its end.
private nonisolated struct GitCall: Sendable {
    /// Standard output, whole.
    var output = ""
    /// `nil` when git succeeded.
    var error: GitError?
    var timedOut = false

    /// The output without its last newline: a path can hold others.
    var line: String { output.hasSuffix("\n") ? String(output.dropLast()) : output }

    /// How long a stopped git may take to clean up after itself before it is killed.
    private static let grace: DispatchTimeInterval = .seconds(10)

    /// Runs `arguments` with no input. At its `timeout` git and everything it started (hooks, filters) are ended:
    /// `Process` gives each program a process group of its own, which its children share.
    static func run(_ arguments: [String], environment: [String: String], timeout: Duration) -> GitCall {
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
        if ended.wait(timeout: .now() + timeout / .seconds(1)) == .timedOut {
            let group = -process.processIdentifier
            // Asked first: git then removes its lock files, which would block the user's next command.
            kill(group, SIGTERM)
            let endedItself = ended.wait(timeout: .now() + grace) == .success
            // What ignored it, git's children too.
            kill(group, SIGKILL)
            if !endedItself { _ = ended.wait(timeout: .now() + 1) }
            return GitCall(error: GitError(message: "git took too long, so Workdeck stopped it."), timedOut: true)
        }
        // The end of the output comes with the exit, unless something a hook left running keeps the pipes open.
        let deadline = DispatchTime.now() + 1
        let text = String(decoding: output.data(by: deadline), as: UTF8.self)
        let message = String(decoding: errors.data(by: deadline), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus != 0 || process.terminationReason != .exit else { return GitCall(output: text) }
        return GitCall(output: text, error: GitError(
            message: message.isEmpty ? "git failed (\(process.terminationStatus))." : message))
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
