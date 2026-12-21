import Darwin
import Foundation
import Testing
@testable import Workdeck

/// Real git in temporary folders of its own, never with the user's git configuration.
struct GitCheckoutTests {
    // MARK: - The project's state

    @Test func stateReadsRootAndBranch() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let folder = try repository.makeFolder("Sources/App")
        #expect(await repository.checkouts.state(of: repository.root) == GitState(root: repository.root, branch: "main"))
        #expect(await repository.checkouts.state(of: folder) == GitState(root: repository.root, branch: "main"))

        // A tag of the branch's name must not turn it into `heads/main`.
        try repository.git("tag", "main")
        #expect(await repository.checkouts.state(of: folder)?.branch == "main")

        try repository.git("checkout", "--quiet", "--detach")
        #expect(await repository.checkouts.state(of: folder) == GitState(root: repository.root, branch: nil))

        let plain = try repository.makeFolder("../plain")
        #expect(await repository.checkouts.state(of: plain) == nil)
        #expect(await repository.checkouts.state(of: repository.sandbox.appending(path: "gone")) == nil)
    }

    @Test func aNewRepositoryHasItsBranch() async throws {
        let repository = try TestRepository(commits: false)
        defer { repository.remove() }
        #expect(await repository.checkouts.state(of: repository.root) == GitState(root: repository.root, branch: "main"))
    }

    @Test func branchExistsKnowsLocalBranchesOnly() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("branch", "feature/a")
        try repository.git("tag", "v1")
        try repository.git("update-ref", "refs/remotes/origin/far", "HEAD")
        for name in ["main", "feature/a"] { #expect(await repository.checkouts.branchExists(name, in: repository.root)) }
        for name in ["feature", "v1", "far", "origin/far", "Main", "", "-x", "ma*"] {
            #expect(await !repository.checkouts.branchExists(name, in: repository.root), "\(name)")
        }
        #expect(await !repository.checkouts.branchExists("main", in: repository.sandbox))
    }

    // MARK: - Making a worktree

    @Test func aNewBranchGetsAWorktree() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let folder = try repository.makeFolder("Sources")
        try repository.write("staged", to: "staged.txt")
        try repository.git("add", "staged.txt")
        try repository.write("changed", to: "file.txt")
        try repository.write("new", to: "untracked.txt")
        let head = try repository.git("rev-parse", "HEAD")

        let made = try await repository.checkouts.addWorktree(branch: "review-screen", in: folder).get()

        #expect(made == repository.worktree("review-screen"))
        #expect(await repository.checkouts.state(of: made) == GitState(root: made, branch: "review-screen"))
        #expect(try repository.git("rev-parse", "review-screen") == head)
        #expect(try repository.git("-C", made.path, "status", "--porcelain") == "")
        #expect(try String(contentsOf: made.appending(path: "file.txt"), encoding: .utf8) == "one")
        // The main checkout is as it was, and the worktree does not show in it.
        #expect(try repository.git("status", "--porcelain").split(separator: "\n") == [" M file.txt", "A  staged.txt", "?? untracked.txt"])
        #expect(try repository.git("rev-parse", "--abbrev-ref", "HEAD") == "main")
    }

    @Test func anExistingBranchIsCheckedOut() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("branch", "feature/a")
        try repository.commit("two", to: "file.txt")
        let tip = try repository.git("rev-parse", "feature/a")
        // The branch counts, not the tag of the same name.
        try repository.git("tag", "feature/a")

        let made = try await repository.checkouts.addWorktree(branch: "feature/a", in: repository.root).get()

        #expect(made == repository.worktree("feature-a"))
        #expect(await repository.checkouts.state(of: made)?.branch == "feature/a")
        #expect(try repository.git("rev-parse", "refs/heads/feature/a") == tip)
        #expect(try String(contentsOf: made.appending(path: "file.txt"), encoding: .utf8) == "one")
    }

    /// `main` is checked out in the repository itself; `Main` would be the same file as `main` on a Mac's file system,
    /// and `feature` cannot be a branch beside `feature/a`.
    @Test(arguments: ["a b", "a..b", "-x", "", "-", "@{-1}", "HEAD", "main", "Main", "feature"])
    func aBadBranchLeavesNothing(name: String) async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("branch", "feature/a")
        try repository.git("pack-refs", "--all")
        let before = try repository.branches()

        let result = await repository.checkouts.addWorktree(branch: name, in: repository.root)

        #expect(try #require(result.failure).message.isEmpty == false)
        #expect(!repository.exists(".claude"))
        #expect(try repository.branches() == before)
        #expect(try repository.worktrees() == [repository.root.path])
    }

    @Test func gitsOwnMessageIsShown() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let bad = await repository.checkouts.addWorktree(branch: "a b", in: repository.root)
        #expect(bad.failure?.message == "fatal: 'a b' is not a valid branch name")
        let plain = await repository.checkouts.addWorktree(branch: "x", in: repository.sandbox)
        #expect(plain.failure?.message.contains("not a git repository") == true)
        let gone = await repository.checkouts.addWorktree(branch: "x", in: repository.sandbox.appending(path: "gone"))
        #expect(gone.failure?.message.contains("No such file or directory") == true)
    }

    @Test func aRepositoryWithoutCommitsSaysSo() async throws {
        let repository = try TestRepository(commits: false)
        defer { repository.remove() }
        let result = await repository.checkouts.addWorktree(branch: "first", in: repository.root)
        #expect(result.failure?.message == "This repository has no commits yet.")
        #expect(!repository.exists(".claude"))
        #expect(try repository.branches() == [])
    }

    @Test func aTakenFolderGetsANumber() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.write("mine", to: ".claude/worktrees/a-b/notes.txt")
        try repository.write("a file", to: ".claude/worktrees/a-b-2")
        // Removed by hand: git still has it, and refuses its path.
        try repository.git("worktree", "add", "--quiet", "-b", "old", ".claude/worktrees/A-b-3")
        try FileManager.default.removeItem(at: repository.worktree("A-b-3"))

        let made = try await repository.checkouts.addWorktree(branch: "a/b", in: repository.root).get()

        #expect(made == repository.worktree("a-b-4"))
        #expect(try repository.read(".claude/worktrees/a-b/notes.txt") == "mine")
        #expect(try repository.read(".claude/worktrees/a-b-2") == "a file")
    }

    @Test func aWorktreeFromAWorktreeGoesUnderTheMainRepository() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let first = try await repository.checkouts.addWorktree(branch: "first", in: repository.root).get()
        try repository.commit("theirs", to: "file.txt", in: first)

        let second = try await repository.checkouts.addWorktree(branch: "second", in: first).get()

        #expect(second == repository.worktree("second"))
        // From the picked checkout's last commit, not the main one's.
        #expect(try repository.git("rev-parse", "second") == repository.git("rev-parse", "first"))
        #expect(try repository.git("rev-parse", "second") != repository.git("rev-parse", "main"))
    }

    @Test func aSubmoduleOrABareRepositoryHasItsOwnPlace() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let outer = repository.sandbox.appending(path: "outer")
        try repository.git("init", "--quiet", "-b", "main", outer.path)
        try repository.git("-C", outer.path, "-c", "protocol.file.allow=always", "submodule", "--quiet", "add", repository.root.path, "sub")
        let submodule = outer.appending(path: "sub")
        let first = try await repository.checkouts.addWorktree(branch: "first", in: submodule).get()
        #expect(first == submodule.appending(path: ".claude/worktrees/first"))
        let second = try await repository.checkouts.addWorktree(branch: "second", in: first).get()
        #expect(second == submodule.appending(path: ".claude/worktrees/second"))

        // Worktrees of a bare repository have no main checkout: the picked one is the place.
        let bare = repository.sandbox.appending(path: "bare/.bare")
        let checkout = repository.sandbox.appending(path: "bare/work")
        try repository.git("clone", "--quiet", "--bare", repository.root.path, bare.path)
        try repository.git("--git-dir=" + bare.path, "worktree", "add", "--quiet", "-b", "work", checkout.path)
        let third = try await repository.checkouts.addWorktree(branch: "third", in: checkout).get()
        #expect(third == checkout.appending(path: ".claude/worktrees/third"))
        #expect(try repository.git("-C", checkout.path, "status", "--porcelain") == "")
    }

    // MARK: - Keeping it out of `git status`

    @Test func theFolderIsExcludedOnce() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        // No newline at its end, and bytes that are no UTF-8.
        let before = Data("# mine\n*.log\n\u{FF}".unicodeScalars.map { UInt8($0.value) })
        try before.write(to: repository.exclude)

        let first = try await repository.checkouts.addWorktree(branch: "first", in: repository.root).get()
        _ = try await repository.checkouts.addWorktree(branch: "second", in: repository.root).get()
        _ = try await repository.checkouts.addWorktree(branch: "third", in: first).get()

        #expect(try Data(contentsOf: repository.exclude) == before + Data("\n.claude/worktrees/\n".utf8))
        #expect(try repository.git("status", "--porcelain") == "")
        #expect(try repository.git("-C", first.path, "status", "--porcelain") == "")
    }

    @Test func aMissingInfoFolderIsMade() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try FileManager.default.removeItem(at: repository.exclude.deletingLastPathComponent())
        _ = try await repository.checkouts.addWorktree(branch: "first", in: repository.root).get()
        #expect(try Data(contentsOf: repository.exclude) == Data(".claude/worktrees/\n".utf8))
    }

    @Test(arguments: [".claude/", "**/worktrees/", "/.claude/*\n!/.claude/settings.json"])
    func aRuleThatIgnoresItAddsNothing(rule: String) async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.commit(rule + "\n", to: ".gitignore")
        let before = try Data(contentsOf: repository.exclude)
        _ = try await repository.checkouts.addWorktree(branch: "first", in: repository.root).get()
        #expect(try Data(contentsOf: repository.exclude) == before)
    }

    /// A line that is there stays the only one, also when a rule after it takes it back.
    @Test func aLineAlreadyThereAddsNothing() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let lines = Data(".claude/worktrees/\r\n!.claude/worktrees/\n".utf8)
        try lines.write(to: repository.exclude)
        _ = try await repository.checkouts.addWorktree(branch: "first", in: repository.root).get()
        #expect(try Data(contentsOf: repository.exclude) == lines)
    }

    // MARK: - Failures and timeouts

    /// A failing hook fails git after the worktree is made.
    @Test func aFailureRemovesOnlyWhatItMade() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("branch", "old")
        try repository.write("mine", to: ".claude/worktrees/new/notes.txt")
        try repository.hook("echo the hook says no >&2; echo made > made.txt; exit 3")
        let before = try repository.branches()

        let new = await repository.checkouts.addWorktree(branch: "new", in: repository.root)
        let old = await repository.checkouts.addWorktree(branch: "old", in: repository.root)

        #expect(new.failure?.message == "the hook says no")
        #expect(old.failure?.message == "the hook says no")
        #expect(try repository.branches() == before)
        #expect(try repository.worktrees() == [repository.root.path])
        #expect(try repository.contents(".claude/worktrees") == ["new"])
        #expect(try repository.read(".claude/worktrees/new/notes.txt") == "mine")
    }

    @Test func aMovedBranchIsKept() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.hook("""
        git -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m work
        exit 1
        """)
        let result = await repository.checkouts.addWorktree(branch: "new", in: repository.root)
        #expect(result.failure != nil)
        #expect(!repository.exists(".claude"))
        #expect(try repository.git("log", "-1", "--format=%s", "new") == "work")
    }

    /// Between git's own cleanup and Workdeck's, someone else can take the name.
    @Test func aWorktreePutInItsPlaceIsKept() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let ran = repository.sandbox.appending(path: "ran")
        try repository.hook("""
        [ -e '\(ran.path)' ] && exit 0
        touch '\(ran.path)'
        folder=$PWD
        unset GIT_DIR GIT_WORK_TREE
        cd '\(repository.root.path)'
        git worktree remove --force --force "$folder"
        git worktree add --quiet --detach "$folder"
        echo theirs > "$folder/theirs.txt"
        exit 1
        """)
        let result = await repository.checkouts.addWorktree(branch: "new", in: repository.root)
        #expect(result.failure != nil)
        #expect(try repository.read(".claude/worktrees/new/theirs.txt") == "theirs\n")
        #expect(try repository.worktrees() == [repository.root.path, repository.worktree("new").path])
        #expect(try repository.branches().count == 1)
    }

    @Test func aLongMessageIsCut() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.hook("i=0; while [ $i -lt 100 ]; do echo 0123456789 >&2; i=$((i+1)); done; exit 1")
        let result = await repository.checkouts.addWorktree(branch: "new", in: repository.root)
        #expect(result.failure?.message.count == 300)
    }

    @Test(arguments: [false, true])
    func aTimeoutRemovesWhatItMade(branchExists: Bool) async throws {
        let repository = try TestRepository(addTimeout: .seconds(3))
        defer { repository.remove() }
        if branchExists { try repository.git("branch", "slow") }
        let before = try repository.branches()
        // The hook runs once the worktree is there, and neither it nor its child ends on SIGTERM.
        let pids = repository.sandbox.appending(path: "pids")
        try repository.hook("""
        trap '' TERM
        sleep 60 &
        echo $$ $! > '\(pids.path)'
        wait; sleep 60
        """)

        let started = ContinuousClock.now
        let result = await repository.checkouts.addWorktree(branch: "slow", in: repository.root)

        #expect(ContinuousClock.now - started < .seconds(40))
        #expect(result.failure?.message == "git took too long, so Workdeck stopped it.")
        #expect(!repository.exists(".claude"))
        #expect(try repository.branches() == before)
        #expect(try repository.worktrees() == [repository.root.path])
        let processes = try String(contentsOf: pids, encoding: .utf8).split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
        try #require(processes.count == 2)
        #expect(await ended(processes))
    }

    /// Stopped while it checks files out, git removes its folder itself but leaves the branch.
    @Test func aTimeoutDuringTheCheckoutRemovesWhatItMade() async throws {
        let repository = try TestRepository(addTimeout: .seconds(3))
        defer { repository.remove() }
        try repository.commit("*.txt filter=slow\n", to: ".gitattributes")
        try repository.git("config", "filter.slow.smudge", "sleep 60; cat")
        let before = try repository.branches()
        let result = await repository.checkouts.addWorktree(branch: "slow", in: repository.root)
        #expect(result.failure?.message == "git took too long, so Workdeck stopped it.")
        #expect(!repository.exists(".claude"))
        #expect(try repository.branches() == before)
        #expect(try repository.worktrees() == [repository.root.path])
    }

    /// As git leaves it when it is stopped halfway through its own cleanup: files in a folder it no longer knows.
    @Test func aTimeoutRemovesWhatGitForgot() async throws {
        let repository = try TestRepository(addTimeout: .seconds(3))
        defer { repository.remove() }
        try repository.hook("rm -rf \"$(git rev-parse --absolute-git-dir)\"; sleep 60")
        let before = try repository.branches()
        let result = await repository.checkouts.addWorktree(branch: "slow", in: repository.root)
        #expect(result.failure?.message == "git took too long, so Workdeck stopped it.")
        #expect(!repository.exists(".claude"))
        #expect(try repository.branches() == before)
    }

    @Test func aChattyHookCannotBlockIt() async throws {
        let repository = try TestRepository(addTimeout: .seconds(20))
        defer { repository.remove() }
        try repository.hook("head -c 2000000 /dev/zero | tr '\\0' x; head -c 2000000 /dev/zero | tr '\\0' y >&2")
        let made = try await repository.checkouts.addWorktree(branch: "new", in: repository.root).get()
        #expect(made == repository.worktree("new"))
    }

    /// A process a hook leaves running keeps the pipes open: it is not waited for, and goes on.
    @Test func whatAHookLeavesRunningIsNotWaitedFor() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let pid = repository.sandbox.appending(path: "pid")
        try repository.hook("sleep 30 & echo $! > '\(pid.path)'")
        let started = ContinuousClock.now
        _ = try await repository.checkouts.addWorktree(branch: "new", in: repository.root).get()
        #expect(ContinuousClock.now - started < .seconds(20))
        let left = try #require(pid_t(try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(left, 0) == 0)
        kill(left, SIGKILL)
    }

    // MARK: - git's environment

    @Test func gitsEnvironmentIsItsOwn() async throws {
        let base = ["HOME": "/Users/x", "PATH": "/usr/bin:/bin", "GIT_DIR": "/elsewhere/.git", "GIT_EDITOR": "true",
                    "GIT_TERMINAL_PROMPT": "1", "CLAUDECODE": "1", "SSH_AUTH_SOCK": "/tmp/agent"]
        #expect(SystemGitCheckouts.environment(from: base) == [
            "HOME": "/Users/x", "PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin", "SSH_AUTH_SOCK": "/tmp/agent",
            "LANG": "en_US.UTF-8", "GIT_TERMINAL_PROMPT": "0",
        ])
        #expect(SystemGitCheckouts.environment(from: ["PATH": "/opt/homebrew/bin:/usr/bin"])["PATH"]
            == "/opt/homebrew/bin:/usr/bin:/usr/local/bin")
        #expect(SystemGitCheckouts.environment(from: [:])["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin")
    }

    // MARK: - Names

    @Test(arguments: [
        ("Build the review screen for /settings", "build-the-review-screen-for-settings"),
        ("  Fix: don't crash!  ", "fix-dont-crash"),
        ("Réparer le café", "reparer-le-cafe"),
        ("Почини экран входа 🚀", ""),
        ("Почини login 2", "login-2"),
        ("", ""),
        ("---", ""),
        // Whole words, 40 characters at most.
        ("Add the settings review to the command line tool", "add-the-settings-review-to-the-command"),
        ("abcdefghij abcdefghij abcdefghij abcdefg and", "abcdefghij-abcdefghij-abcdefghij-abcdefg"),
        (String(repeating: "x", count: 60) + " y", String(repeating: "x", count: 40)),
        ("First line\nsecond line", "first-line-second-line"),
    ])
    func suggestedBranches(message: String, name: String) {
        #expect(GitCheckout.suggestedBranch(from: message) == name)
    }

    @Test(arguments: [("review-screen", "review-screen"), ("feature/a-b", "feature-a-b"), ("a/b/c", "a-b-c")])
    func folderNames(branch: String, folder: String) {
        #expect(GitCheckout.folderName(for: branch) == folder)
    }

    @Test func suggestedNamesAvoidExistingBranches() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let long = String(repeating: "x", count: 38) + "-y"
        for name in ["fix-login", "Fix-login-2", "docs/a", long] { try repository.git("branch", name) }
        let checkouts = repository.checkouts
        #expect(await checkouts.freeBranch(for: "review", in: repository.root) == "review")
        #expect(await checkouts.freeBranch(for: "fix-login", in: repository.root) == "fix-login-3")
        // A branch cannot be beside a folder of branches.
        #expect(await checkouts.freeBranch(for: "docs", in: repository.root) == "docs-2")
        // The number is within the 40 characters.
        #expect(await checkouts.freeBranch(for: long, in: repository.root) == String(repeating: "x", count: 38) + "-2")
        #expect(await checkouts.freeBranch(for: "", in: repository.root) == "")
        #expect(await checkouts.freeBranch(for: "main", in: repository.sandbox) == "main")
    }

    @Test func descriptionsLeaveNamesOut() {
        let state = GitState(root: URL(filePath: "/secret/root"), branch: "secret-branch")
        let error = GitError(message: "secret message")
        for text in ["\(state)", String(reflecting: state), "\(error)", String(reflecting: error)] {
            #expect(!text.contains("secret"))
        }
        for value in [state as Any, error as Any] {
            var dumped = ""
            dump(value, to: &dumped)
            #expect(!dumped.contains("secret"))
        }
    }

    /// Whether every process ends within a few seconds.
    private func ended(_ pids: [pid_t]) async -> Bool {
        for _ in 0..<50 {
            if pids.allSatisfy({ kill($0, 0) == -1 && errno == ESRCH }) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}

private extension Result {
    var failure: Failure? {
        guard case .failure(let error) = self else { return nil }
        return error
    }
}

/// A repository in a temporary folder with one commit (`file.txt`: "one") on `main`.
private struct TestRepository {
    /// What the test may write to: the repository is one folder of it.
    let sandbox: URL
    let root: URL
    let checkouts: SystemGitCheckouts
    /// Neither the user's nor the system's configuration, and a home folder of its own (git also reads
    /// `~/.config/git/ignore`).
    private let environment: [String: String]

    init(commits: Bool = true, addTimeout: Duration = .seconds(60)) throws {
        // git gives real paths; the temporary folder is behind a link.
        let temporary = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temporary) }
        sandbox = URL(filePath: String(cString: temporary)).appending(path: "git-checkout-\(UUID().uuidString)")
        root = sandbox.appending(path: "repo")
        let home = sandbox.appending(path: "home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8",
                       "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0"]
        checkouts = SystemGitCheckouts(environment: environment, addTimeout: addTimeout)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git("init", "--quiet", "-b", "main")
        if commits { try commit("one", to: "file.txt") }
    }

    func remove() { try? FileManager.default.removeItem(at: sandbox) }

    var exclude: URL { root.appending(path: ".git/info/exclude") }

    func worktree(_ name: String) -> URL { root.appending(path: ".claude/worktrees/" + name) }

    /// git's output without its last newline, run in the repository.
    @discardableResult
    func git(_ arguments: String...) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = ["-C", root.path, "-c", "user.name=Test", "-c", "user.email=test@example.com"] + arguments
        process.environment = environment
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "git \(arguments.joined(separator: " "))")
        let text = String(decoding: data, as: UTF8.self)
        return text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    func commit(_ text: String, to path: String, in checkout: URL? = nil) throws {
        let checkout = checkout ?? root
        try Data(text.utf8).write(to: checkout.appending(path: path))
        try git("-C", checkout.path, "add", path)
        try git("-C", checkout.path, "commit", "--quiet", "-m", "change")
    }

    func hook(_ script: String) throws {
        let url = root.appending(path: ".git/hooks/post-checkout")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func makeFolder(_ path: String) throws -> URL {
        let url = root.appending(path: path).standardizedFileURL
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func write(_ text: String, to path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func read(_ path: String) throws -> String { try String(contentsOf: root.appending(path: path), encoding: .utf8) }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appending(path: path).path) }
    func contents(_ path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.appending(path: path).path).sorted()
    }

    /// Every branch with its commit.
    func branches() throws -> [String] {
        try git("for-each-ref", "--format=%(refname) %(objectname)", "refs/heads").split(separator: "\n").map(String.init)
    }

    func worktrees() throws -> [String] {
        try git("worktree", "list", "--porcelain").split(separator: "\n")
            .filter { $0.hasPrefix("worktree ") }.map { String($0.dropFirst("worktree ".count)) }
    }
}
