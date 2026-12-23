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
        #expect(await repository.checkouts.state(of: folder) == GitState(root: repository.root, branch: "main", subfolder: "Sources/App"))

        // A tag of the branch's name must not turn it into `heads/main`.
        try repository.git("tag", "main")
        #expect(await repository.checkouts.state(of: folder)?.branch == "main")

        try repository.git("checkout", "--quiet", "--detach")
        #expect(await repository.checkouts.state(of: folder) == GitState(root: repository.root, branch: nil, subfolder: "Sources/App"))

        let plain = try repository.makeFolder("../plain")
        #expect(await repository.checkouts.state(of: plain) == nil)
        #expect(await repository.checkouts.state(of: repository.sandbox.appending(path: "gone")) == nil)
    }

    @Test func aNewRepositoryHasItsBranch() async throws {
        let repository = try TestRepository(commits: false)
        defer { repository.remove() }
        #expect(await repository.checkouts.state(of: repository.root) == GitState(root: repository.root, branch: "main"))
    }

    /// A branch git could not list is neither free nor missing: the card would promise a new one and get an old one.
    @Test func branchesGitCannotListAreUnknown() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        #expect(await repository.checkouts.freeBranch(for: "review", in: repository.sandbox) == nil)
        #expect(await repository.checkouts.branches(in: repository.sandbox) == nil)

        try repository.write("no refs\n", to: ".git/packed-refs")
        #expect(await repository.checkouts.freeBranch(for: "review", in: repository.root) == nil)
        #expect(await repository.checkouts.branches(in: repository.root) == nil)
        let result = await repository.checkouts.addWorktree(.new(branch: "review", from: nil), in: repository.root)
        #expect(result.failure?.message.contains("packed-refs") == true)
        #expect(!repository.exists(".claude"))
        #expect(!repository.exists(".git/refs/heads/review"))
    }

    @Test func branchesComeNewestFirstWithTheirWorktrees() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        // Out of the names' order; a tag has a branch's name, and a remote has a branch of its own.
        let linked = repository.sandbox.appending(path: "linked")
        try repository.git("worktree", "add", "--quiet", "-b", "feature/b", linked.path)
        try repository.commit("theirs", to: "file.txt", in: linked, at: 1_800_000_300)
        try repository.commit("two", to: "file.txt", at: 1_800_000_200)
        let old = try repository.git("commit-tree", "HEAD^{tree}", "-m", "old", at: 1_800_000_100)
        try repository.git("branch", "--", "a", old)
        try repository.git("tag", "a")
        try repository.git("update-ref", "refs/remotes/origin/far", "HEAD")

        let expected = [
            GitBranch(name: "feature/b", committedAt: Date(timeIntervalSince1970: 1_800_000_300), worktree: linked, isWorktreeMissing: false),
            GitBranch(name: "main", committedAt: Date(timeIntervalSince1970: 1_800_000_200), worktree: repository.root, isWorktreeMissing: false,
                      isInMainFolder: true),
            GitBranch(name: "a", committedAt: Date(timeIntervalSince1970: 1_800_000_100), worktree: nil, isWorktreeMissing: false),
        ]
        for folder in [repository.root, linked, try repository.makeFolder("Sources")] {
            #expect(await repository.checkouts.branches(in: folder) == expected)
        }
    }

    /// git keeps the branch for it, whatever is in its place by now, and Workdeck prunes nothing.
    @Test(arguments: [false, true])
    func aWorktreeRemovedByHandIsMissing(isReplaced: Bool) async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let gone = try await repository.checkouts.addWorktree(.new(branch: "gone", from: nil), in: repository.root).get()
        try FileManager.default.removeItem(at: gone)
        if isReplaced { try repository.write("mine", to: ".claude/worktrees/gone/notes.txt") }
        let (branches, worktrees) = try (repository.branches(), repository.worktrees())

        let found = await repository.checkouts.branches(in: repository.root)?.first { $0.name == "gone" }
        #expect(found?.worktree?.path == gone.path && found?.isWorktreeMissing == true)
        let result = await repository.checkouts.addWorktree(.existing(branch: "gone"), in: repository.root)

        #expect(result.failure?.message == "'gone' is already used by worktree at '\(gone.path)'")
        #expect(try repository.branches() == branches && repository.worktrees() == worktrees)
        #expect(try repository.contents(".claude/worktrees") == (isReplaced ? ["gone"] : []))
    }

    /// The copy of a project names the original's worktrees: a chat there would work in the other repository.
    @Test func aCopiedProjectHasNoneOfTheOriginalsWorktrees() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let theirs = try await repository.checkouts.addWorktree(.new(branch: "review", from: nil), in: repository.root).get()
        let copy = repository.sandbox.appending(path: "copy")
        try FileManager.default.copyItem(at: repository.root, to: copy)

        let found = try #require(await repository.checkouts.branches(in: copy))
        #expect(found.first { $0.name == "main" }?.worktree == copy)
        #expect(found.first { $0.name == "review" }?.isWorktreeMissing == true)
        let result = await repository.checkouts.addWorktree(.existing(branch: "review"), in: copy)
        #expect(result.failure?.message == "'review' is already used by worktree at '\(theirs.path)'")
    }

    /// On a Mac's usual file system `git checkout Main` opens `main`, and git, which compares the names as written, says
    /// that no checkout has it.
    @Test func aBranchOpenInAnotherCaseIsFound() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let checkouts = repository.checkouts
        try repository.git("checkout", "--quiet", "Main")
        try #require(try repository.git("symbolic-ref", "HEAD") == "refs/heads/Main")

        let found = await checkouts.branches(in: repository.root)
        #expect(found?.map(\.name) == ["main"] && found?.first?.worktree == repository.root && found?.first?.isWorktreeMissing == false)
        let asked = await checkouts.addWorktree(.existing(branch: "main"), in: repository.root)
        #expect(asked.failure?.message == "The branch 'main' is open in the project folder.")
        #expect(try repository.worktrees() == [repository.root.path])
        #expect(!repository.exists(".claude"))

        // Where both are branches, the checkout is the one's it names.
        let commit = try repository.git("rev-parse", "HEAD")
        try repository.git("pack-refs", "--all")
        try repository.git("update-ref", "refs/heads/Main", commit)
        let both = try #require(await checkouts.branches(in: repository.root))
        #expect(both.count == 2 && both.first { $0.name == "Main" }?.worktree == repository.root)
        #expect(both.contains { $0.name == "main" && $0.worktree == nil })
    }

    /// git does not refuse a second checkout of such a branch, and each would show the other's commits as changes.
    @Test func aBranchOpenInAnotherCaseGetsNoSecondCheckout() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let made = try await repository.checkouts.addWorktree(.new(branch: "review", from: nil), in: repository.root).get()
        try repository.git("-C", made.path, "checkout", "--quiet", "Review")
        #expect(try await repository.checkouts.addWorktree(.existing(branch: "review"), in: repository.root).get() == made)

        // As `git gc` does by itself: git no longer finds the branch by that name, and says the worktree has none.
        try repository.git("pack-refs", "--all")
        let result = await repository.checkouts.addWorktree(.existing(branch: "review"), in: repository.root)
        #expect(result.failure?.message == "'review' is already used by worktree at '\(made.path)'")
        #expect(try repository.contents(".claude/worktrees") == ["review"])
    }

    /// git keeps `a` as the checkout of its branch when the folders were swapped by hand, though the other one is in it.
    @Test func swappedFoldersAreNotAnswered() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let checkouts = repository.checkouts
        let a = try await checkouts.addWorktree(.new(branch: "a", from: nil), in: repository.root).get()
        let b = try await checkouts.addWorktree(.new(branch: "b", from: nil), in: repository.root).get()
        let aside = repository.sandbox.appending(path: "aside")
        for (from, to) in [(a, aside), (b, a), (aside, b)] { try FileManager.default.moveItem(at: from, to: to) }

        for (name, folder) in [("a", a), ("b", b)] {
            #expect(await checkouts.branches(in: repository.root)?.first { $0.name == name }?.isWorktreeMissing == true)
            let result = await checkouts.addWorktree(.existing(branch: name), in: repository.root)
            #expect(result.failure?.message == "'\(name)' is already used by worktree at '\(folder.path)'")
        }
        #expect(try repository.contents(".claude/worktrees") == ["a", "b"])
    }

    @Test func aNewlineInAPathIsPartOfIt() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let (a, b) = (repository.sandbox.appending(path: "a"), repository.sandbox.appending(path: "a\nb"))
        try repository.git("worktree", "add", "--quiet", "-b", "a", a.path)
        try repository.git("worktree", "add", "--quiet", "-b", "b", b.path)
        #expect(try await repository.checkouts.addWorktree(.existing(branch: "b"), in: repository.root).get() == b)
        #expect(try await repository.checkouts.addWorktree(.existing(branch: "a"), in: repository.root).get() == a)
        #expect(!repository.exists(".claude"))
    }

    /// Without developer tools `/usr/bin/git` is Apple's stub, which raises the window that offers to install them: it is
    /// never run then. Asked before the first call only, and again while there are none: they can be installed meanwhile.
    @Test func withoutDeveloperToolsGitIsNeverRun() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let isInstalled = LockedValue(false)
        let asked = LockedValue(0)
        let checkouts = repository.checkouts(hasDeveloperTools: {
            asked.value += 1
            return isInstalled.value
        })
        #expect(await checkouts.state(of: repository.root) == nil)
        #expect(await checkouts.freeBranch(for: "review", in: repository.root) == nil)
        #expect(await checkouts.branches(in: repository.root) == nil)
        let refused = await checkouts.addWorktree(.new(branch: "review", from: nil), in: repository.root)
        #expect(refused.failure?.message == "git is not installed on this Mac.")
        #expect(!repository.exists(".claude"))

        isInstalled.value = true
        asked.value = 0
        #expect(await checkouts.state(of: repository.root)?.branch == "main")
        #expect(await checkouts.branches(in: repository.root)?.map(\.name) == ["main"])
        #expect(asked.value == 1)
    }

    /// As on a network volume that went away: git waits in the worktree's folder. Nobody knows what is there, so there is no
    /// list, "its worktree is missing" would be untrue, and nothing is made. The limit is one for all of the listing.
    @Test func aWorktreeThatDoesNotAnswerIsNotMissing() async throws {
        let repository = try TestRepository(callTimeout: .seconds(3))
        defer { repository.remove() }
        try repository.git("worktree", "add", "--quiet", "-b", "review", repository.sandbox.appending(path: "linked").path)
        #expect(await repository.checkouts.branches(in: repository.root)?.count == 2)
        // Read there only, and nobody ever writes to it.
        try repository.git("config", "extensions.worktreeConfig", "true")
        try #require(mkfifo(repository.root.appending(path: ".git/worktrees/linked/config.worktree").path, 0o600) == 0)
        let (branches, worktrees) = try (repository.branches(), repository.worktrees())

        let slow = repository.checkouts(callTimeout: .seconds(3), hasDeveloperTools: {
            sleep(2)
            return true
        })
        let time = await ContinuousClock().measure { #expect(await slow.branches(in: repository.root) == nil) }
        #expect(time < .seconds(5), "each call had its own limit")

        let result = await repository.checkouts.addWorktree(.existing(branch: "review"), in: repository.root)
        #expect(result.failure?.message == "git took too long, so Workdeck stopped it.")
        #expect(try repository.branches() == branches && repository.worktrees() == worktrees)
        #expect(!repository.exists(".claude"))
    }

    /// Nothing ends a thread that hangs, here before git runs at all. Whoever asked gets an answer in time, asking again
    /// starts no second one beside it, and once it goes on the branches are read as before.
    @Test func aStuckListingHoldsNobodyAndStaysTheOnlyOne() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let (asked, isInstalled) = (LockedValue(0), LockedValue(false))
        let gate = DispatchSemaphore(value: 0)
        let checkouts = repository.checkouts(callTimeout: .seconds(3), hasDeveloperTools: {
            asked.value += 1
            if asked.value == 1 { _ = gate.wait(timeout: .now() + 30) }
            return isInstalled.value
        })
        let time = await ContinuousClock().measure {
            async let first = checkouts.branches(in: repository.root)
            async let second = checkouts.branches(in: repository.root)
            async let third = checkouts.branches(in: repository.root)
            #expect(await [first, second, third] == [nil, nil, nil])
        }
        #expect(time < .seconds(15), "it was waited for")

        gate.signal()
        #expect(await checkouts.branches(in: repository.root) == nil)
        #expect(asked.value == 2, "those nobody waits for any more ran too")
        isInstalled.value = true
        #expect(await checkouts.branches(in: repository.root)?.map(\.name) == ["main"])
    }

    /// The fake stands for git in the tests of the card and of a chat's start.
    @Test(arguments: [
        ChatWorktree.existing(branch: "gone"), .existing(branch: "Old"), .existing(branch: "main"), .existing(branch: "linked"),
        .new(branch: "old", from: nil), .new(branch: "Old", from: nil),
    ])
    func theFakeRefusesWhatGitDoes(worktree: ChatWorktree) async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("branch", "old")
        let folder = repository.sandbox.appending(path: "linked")
        try repository.git("worktree", "add", "--quiet", "-b", "linked", folder.path)
        let fake = FakeGitCheckouts()
        fake.branchList = await repository.checkouts.branches(in: folder)
        fake.states[folder.path] = await repository.checkouts.state(of: folder)
        let real = await repository.checkouts.addWorktree(worktree, in: folder)
        let faked = await fake.addWorktree(worktree, in: folder)
        #expect(real.failure != nil && faked == real)
        #expect(await fake.branches(in: folder) == repository.checkouts.branches(in: folder))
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

        let made = try await repository.checkouts.addWorktree(.new(branch: "review-screen", from: nil), in: folder).get()

        #expect(made == repository.worktree("review-screen"))
        #expect(await repository.checkouts.state(of: made) == GitState(root: made, branch: "review-screen"))
        #expect(try repository.git("rev-parse", "review-screen") == head)
        #expect(try repository.git("-C", made.path, "status", "--porcelain") == "")
        #expect(try String(contentsOf: made.appending(path: "file.txt"), encoding: .utf8) == "one")
        // The main checkout is as it was, and the worktree does not show in it.
        #expect(try repository.git("status", "--porcelain").split(separator: "\n") == [" M file.txt", "A  staged.txt", "?? untracked.txt"])
        #expect(try repository.git("rev-parse", "--abbrev-ref", "HEAD") == "main")
    }

    /// By its full name: git would take `-x` for an option, and the tag for the branch.
    @Test(arguments: ["other", "-x"])
    func aNewBranchStartsFromTheOneNamed(from: String) async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("update-ref", "refs/heads/" + from, "HEAD")
        try repository.commit("two", to: "file.txt")
        try repository.git("update-ref", "refs/tags/" + from, "HEAD")
        let start = try repository.git("rev-parse", "refs/heads/" + from)

        let made = try await repository.checkouts.addWorktree(.new(branch: "new", from: from), in: repository.root).get()

        #expect(made == repository.worktree("new"))
        #expect(await repository.checkouts.state(of: made)?.branch == "new")
        #expect(try repository.git("rev-parse", "refs/heads/new") == start)
        #expect(try repository.git("rev-parse", "HEAD") != start)
        #expect(try repository.git("rev-parse", "refs/heads/" + from) == start)
    }

    /// The project folder goes to another branch, or stops in the middle of a rebase, while the start waits for its turn: the
    /// new branch starts where the card said.
    @Test(arguments: [["switch", "--quiet", "develop"], ["switch", "--quiet", "--detach", "develop"]])
    @MainActor
    func aNewBranchStartsWhereTheCardSaid(switching: [String]) async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("switch", "--quiet", "-c", "develop")
        try repository.commit("two", to: "file.txt")
        try repository.git("switch", "--quiet", "main")
        let fixture = NewChatFixture()
        var sources = fixture.sources
        sources.git = repository.checkouts
        let model = NewChatModel(sources: sources, project: repository.root.path, target: .free)
        await model.settle()
        model.place = .worktree
        await model.settle()
        #expect(model.branchNote?.text == "Starts from main's last commit. Uncommitted changes stay in the project folder.")

        _ = try repository.git(switching)
        #expect(await model.start())
        let worktree = try #require(fixture.starter.requests.first?.worktree)
        _ = try await repository.checkouts.addWorktree(worktree, in: repository.root).get()

        #expect(try repository.git("rev-parse", "new-chat") == repository.git("rev-parse", "main"))
        #expect(try repository.git("rev-parse", "new-chat") != repository.git("rev-parse", "HEAD"))
    }

    @Test func aStartThatIsGoneMakesNothing() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("tag", "gone")
        let before = try repository.branches()
        let result = await repository.checkouts.addWorktree(.new(branch: "new", from: "gone"), in: repository.root)
        #expect(result.failure?.message == "The branch 'gone' is gone.")
        #expect(try repository.branches() == before)
        #expect(!repository.exists(".claude"))
    }

    /// A name typed as new never opens an old branch, nor one that shares its file on a Mac's file system.
    @Test(arguments: ["old", "Old"])
    func aNewBranchThatExistsIsRefused(name: String) async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("branch", "old")
        let before = try repository.branches()
        let result = await repository.checkouts.addWorktree(.new(branch: name, from: nil), in: repository.root)
        #expect(result.failure?.message == "A branch named 'old' already exists.")
        #expect(try repository.branches() == before)
        #expect(try repository.worktrees() == [repository.root.path])
        #expect(!repository.exists(".claude"))
    }

    /// git would keep it as `feature/cli`, in the folder that is there, and know it by no other name.
    @Test(arguments: [("Feature/cli", "feature/", "Feature/"), ("team/UI/Lists/new", "team/ui/lists/", "team/UI/Lists/")])
    func aFolderOfBranchesKeepsItsSpelling(name: String, there: String, typed: String) async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        for branch in ["feature/x", "team/ui/lists/old"] { try repository.git("branch", branch) }
        let before = try repository.branches()
        let result = await repository.checkouts.addWorktree(.new(branch: name, from: nil), in: repository.root)
        #expect(result.failure?.message == "Branch names here start with '\(there)', not '\(typed)'.")
        #expect(try repository.branches() == before)
        #expect(!repository.exists(".claude"))
        let right = await repository.checkouts.addWorktree(.new(branch: name.lowercased(), from: nil), in: repository.root)
        #expect(right.failure == nil)
    }

    @Test func anExistingBranchGetsAWorktree() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("branch", "feature/a")
        try repository.commit("two", to: "file.txt")
        let tip = try repository.git("rev-parse", "feature/a")
        // The branch counts, not the tag of the same name.
        try repository.git("tag", "feature/a")

        let made = try await repository.checkouts.addWorktree(.existing(branch: "feature/a"), in: repository.root).get()

        #expect(made == repository.worktree("feature-a"))
        #expect(await repository.checkouts.state(of: made)?.branch == "feature/a")
        #expect(try repository.git("rev-parse", "refs/heads/feature/a") == tip)
        #expect(try String(contentsOf: made.appending(path: "file.txt"), encoding: .utf8) == "one")
    }

    @Test func anExistingBranchsWorktreeIsUsed() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let checkouts = repository.checkouts
        let made = try await checkouts.addWorktree(.new(branch: "review", from: nil), in: repository.root).get()
        try repository.write("a chat's work", to: ".claude/worktrees/review/file.txt")
        let (branches, worktrees) = try (repository.branches(), repository.worktrees())

        #expect(try await checkouts.addWorktree(.existing(branch: "review"), in: repository.root).get() == made)
        #expect(try repository.branches() == branches && repository.worktrees() == worktrees)
        #expect(try repository.contents(".claude/worktrees") == ["review"])
        #expect(try repository.read(".claude/worktrees/review/file.txt") == "a chat's work")
    }

    /// Switched to in the project folder since the card listed it, a linked worktree and a folder of one too: a chat that
    /// asked for files of its own would change the folder's.
    @Test func theProjectFoldersOwnBranchIsRefused() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let linked = repository.sandbox.appending(path: "linked")
        try repository.git("worktree", "add", "--quiet", "-b", "review", linked.path)
        let (branches, worktrees) = try (repository.branches(), repository.worktrees())
        for (folder, branch) in [(repository.root, "main"), (try repository.makeFolder("Sources"), "main"), (linked, "review")] {
            let result = await repository.checkouts.addWorktree(.existing(branch: branch), in: folder)
            #expect(result.failure?.message == "The branch '\(branch)' is open in the project folder.")
        }
        #expect(try repository.branches() == branches && repository.worktrees() == worktrees)
        #expect(!repository.exists(".claude"))
    }

    /// The project is a worktree, and the branch is open in the repository's main folder: no chat asked for that one, nor
    /// for a second checkout, which git refuses.
    @Test func theMainFoldersBranchIsRefused() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let linked = repository.sandbox.appending(path: "linked")
        try repository.git("worktree", "add", "--quiet", "-b", "review", linked.path)
        // git does not name the main folder of a git folder kept elsewhere.
        let separate = try repository.separateGitFolder()
        let other = repository.sandbox.appending(path: "other")
        try repository.git("-C", separate.path, "worktree", "add", "--quiet", "-b", "review", other.path)
        for folder in [linked, other] {
            #expect(await repository.checkouts.branches(in: folder)?.filter(\.isInMainFolder).map(\.name) == ["main"])
            let result = await repository.checkouts.addWorktree(.existing(branch: "main"), in: folder)
            #expect(result.failure?.message == "The branch 'main' is open in the repository's main folder.")
        }
        #expect(try repository.worktrees() == [repository.root.path, linked.path] && !repository.exists(".claude"))
    }

    /// Removed since the card listed it. A pattern or a way to name another branch is none either.
    @Test(arguments: ["gone", "Main", "ma*", "@{-1}", ""])
    func anExistingBranchThatIsGoneMakesNothing(name: String) async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        // git would make the branch again from this one.
        try repository.git("config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*")
        try repository.git("update-ref", "refs/remotes/origin/gone", "HEAD")
        let before = try repository.branches()
        let result = await repository.checkouts.addWorktree(.existing(branch: name), in: repository.root)
        #expect(result.failure?.message == "The branch '\(name)' is gone.")
        #expect(try repository.branches() == before)
        #expect(try repository.worktrees() == [repository.root.path])
        #expect(!repository.exists(".claude"))
    }

    /// `git worktree add` reads such a name as a commit's, and its worktree would be on no branch.
    @Test(arguments: ["-x", "HEAD"])
    func aBranchGitCannotCheckOutIsRefused(name: String) async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("update-ref", "refs/heads/" + name, "HEAD")
        let before = try repository.branches()
        let result = await repository.checkouts.addWorktree(.existing(branch: name), in: repository.root)
        #expect(result.failure?.message == "fatal: '\(name)' is not a valid branch name")
        #expect(try repository.branches() == before)
        #expect(!repository.exists(".claude"))
    }

    /// `main` is checked out in the repository itself; `Main` would be the same file as `main` on a Mac's file system,
    /// and `feature` cannot be a branch beside `feature/a`.
    @Test(arguments: ["a b", "a..b", "-x", "", "-", "@{-1}", "HEAD", "head", "main", "Main", "feature"])
    func aBadBranchLeavesNothing(name: String) async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("branch", "feature/a")
        try repository.git("pack-refs", "--all")
        let before = try repository.branches()

        let result = await repository.checkouts.addWorktree(.new(branch: name, from: nil), in: repository.root)

        #expect(try #require(result.failure).message.isEmpty == false)
        #expect(!repository.exists(".claude"))
        #expect(try repository.branches() == before)
        #expect(try repository.worktrees() == [repository.root.path])
    }

    /// git reads `@{-1}` as the branch checked out before, here one that is gone, and would make that one again.
    @Test func aNameThatStandsForAnotherIsRefused() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("checkout", "--quiet", "-b", "old")
        try repository.git("checkout", "--quiet", "main")
        try repository.git("branch", "--quiet", "-D", "old")
        let before = try repository.branches()
        let result = await repository.checkouts.addWorktree(.new(branch: "@{-1}", from: nil), in: repository.root)
        #expect(result.failure?.message == "'@{-1}' is not a valid branch name")
        #expect(try repository.branches() == before)
        #expect(!repository.exists(".claude"))
    }

    /// git takes a commit's full ID as a branch's name, with a long warning, and then cannot find the branch by it.
    @Test func gitsReasonComesBeforeItsWarnings() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let name = String(repeating: "0123456789abcdef", count: 3).prefix(40)
        let result = await repository.checkouts.addWorktree(.new(branch: String(name), from: nil), in: repository.root)
        #expect(result.failure?.message == "fatal: invalid reference: \(name)")
        #expect(try repository.branches().count == 1)
        #expect(!repository.exists(".claude"))
    }

    @Test func gitsOwnMessageIsShown() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let bad = await repository.checkouts.addWorktree(.new(branch: "a b", from: nil), in: repository.root)
        #expect(bad.failure?.message == "fatal: 'a b' is not a valid branch name")
        let plain = await repository.checkouts.addWorktree(.new(branch: "x", from: nil), in: repository.sandbox)
        #expect(plain.failure?.message.contains("not a git repository") == true)
        let gone = await repository.checkouts.addWorktree(.new(branch: "x", from: nil), in: repository.sandbox.appending(path: "gone"))
        #expect(gone.failure?.message.contains("No such file or directory") == true)
    }

    @Test func aRepositoryWithoutCommitsSaysSo() async throws {
        let repository = try TestRepository(commits: false)
        defer { repository.remove() }
        let result = await repository.checkouts.addWorktree(.new(branch: "first", from: nil), in: repository.root)
        #expect(result.failure?.message == "This repository has no commits yet.")
        // HEAD names a branch that is not there yet, and the card may send it before it has read the branches.
        let named = await repository.checkouts.addWorktree(.new(branch: "first", from: "main"), in: repository.root)
        #expect(named.failure?.message == "This repository has no commits yet.")
        #expect(await repository.checkouts.branches(in: repository.root) == [])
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

        let made = try await repository.checkouts.addWorktree(.new(branch: "a/b", from: nil), in: repository.root).get()

        #expect(made == repository.worktree("a-b-4"))
        #expect(try repository.read(".claude/worktrees/a-b/notes.txt") == "mine")
        #expect(try repository.read(".claude/worktrees/a-b-2") == "a file")
    }

    @Test func aWorktreeFromAWorktreeGoesUnderTheMainRepository() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let first = try await repository.checkouts.addWorktree(.new(branch: "first", from: nil), in: repository.root).get()
        try repository.commit("theirs", to: "file.txt", in: first)

        let second = try await repository.checkouts.addWorktree(.new(branch: "second", from: nil), in: first).get()

        #expect(second == repository.worktree("second"))
        // From the picked checkout's last commit, not the main one's.
        #expect(try repository.git("rev-parse", "second") == repository.git("rev-parse", "first"))
        #expect(try repository.git("rev-parse", "second") != repository.git("rev-parse", "main"))
    }

    /// Neither is in a `.git` folder of its own, and each is its repository's main checkout.
    @Test func aSubmoduleAndASeparateGitFolderAreMainCheckouts() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let outer = repository.sandbox.appending(path: "outer")
        try repository.git("init", "--quiet", "-b", "main", outer.path)
        try repository.git("-C", outer.path, "-c", "protocol.file.allow=always", "submodule", "--quiet", "add", repository.root.path, "sub")
        let submodule = outer.appending(path: "sub")
        let first = try await repository.checkouts.addWorktree(.new(branch: "first", from: nil), in: submodule).get()
        #expect(first == submodule.appending(path: ".claude/worktrees/first"))
        let second = try await repository.checkouts.addWorktree(.new(branch: "second", from: nil), in: first).get()
        #expect(second == submodule.appending(path: ".claude/worktrees/second"))
        // git names the submodule's git folder as the checkout of its branch.
        #expect(await repository.checkouts.branches(in: first)?.first { $0.name == "main" }?.worktree == submodule)
        let main = await repository.checkouts.addWorktree(.existing(branch: "main"), in: first)
        #expect(main.failure?.message == "The branch 'main' is open in the repository's main folder.")

        let separate = try repository.separateGitFolder()
        let third = try await repository.checkouts.addWorktree(.new(branch: "third", from: nil), in: separate).get()
        #expect(third == separate.appending(path: ".claude/worktrees/third"))
        #expect(await repository.checkouts.branches(in: separate)?.first { $0.name == "main" }?.worktree == separate)
    }

    /// Inside the picked worktree, which is not the main one, the new one would be hidden by `info/exclude`, and removing
    /// the picked one would delete it with a chat's work in it.
    @Test(arguments: [true, false])
    func aWorktreeNeverGoesInsideALinkedOne(isBare: Bool) async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let linked = repository.sandbox.appending(path: "layout/linked")
        let gitFolder: URL
        if isBare {
            gitFolder = repository.sandbox.appending(path: "layout/.bare")
            try repository.git("clone", "--quiet", "--bare", repository.root.path, gitFolder.path)
            try repository.git("--git-dir=" + gitFolder.path, "worktree", "add", "--quiet", "-b", "linked", linked.path)
        } else {
            // git does not name the main checkout of a separate git folder.
            let separate = try repository.separateGitFolder()
            gitFolder = URL(filePath: try repository.git("-C", separate.path, "rev-parse", "--absolute-git-dir"))
            try repository.git("-C", separate.path, "worktree", "add", "--quiet", "-b", "linked", linked.path)
        }
        let exclude = gitFolder.appending(path: "info/exclude")
        let excluded = try Data(contentsOf: exclude)
        let branches = try repository.git("--git-dir=" + gitFolder.path, "branch", "--list")

        let result = await repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: linked)

        #expect(result.failure?.message == "This repository has no main checkout, so Workdeck has no place for a worktree. "
            + "Pick Project folder to start the chat there.")
        #expect(!FileManager.default.fileExists(atPath: linked.appending(path: ".claude").path))
        #expect(try Data(contentsOf: exclude) == excluded)
        #expect(try repository.git("--git-dir=" + gitFolder.path, "branch", "--list") == branches)

        // git names the git folder for the main branch, where no chat can work.
        let main = await repository.checkouts.branches(in: linked)?.first { $0.name == "main" }
        #expect(main != nil && main?.worktree == nil && main?.isWorktreeMissing == false && main?.isInMainFolder == !isBare)
    }

    /// Side by side, the second finds the first one's branch without a worktree yet, and both check it out.
    @Test func twoCallsForOneBranchMakeOneWorktree() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        // The first call waits for the file after it has made the branch and the folder.
        let lock = try FileLock(repository.exclude)
        async let one = repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: repository.root)
        try await repository.waitForContents(".claude/worktrees")
        async let other = repository.checkouts.addWorktree(.existing(branch: "new"), in: repository.root)
        // Time enough for the second to get as far, were it not waiting, while other tests keep the Mac busy.
        try await Task.sleep(for: .seconds(3))
        #expect(try repository.contents(".claude/worktrees") == ["new"])
        lock.release()

        #expect(try await one.get() == repository.worktree("new"))
        #expect(try await other.get() == repository.worktree("new"))
        #expect(try repository.contents(".claude/worktrees") == ["new"])
        #expect(await repository.checkouts.state(of: repository.worktree("new"))?.branch == "new")
    }

    // MARK: - Keeping it out of `git status`

    @Test func theFolderIsExcludedOnce() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        // No newline at its end, and bytes that are no UTF-8.
        let before = Data("# mine\n*.log\n\u{FF}".unicodeScalars.map { UInt8($0.value) })
        try before.write(to: repository.exclude)

        let first = try await repository.checkouts.addWorktree(.new(branch: "first", from: nil), in: repository.root).get()
        _ = try await repository.checkouts.addWorktree(.new(branch: "second", from: nil), in: repository.root).get()
        _ = try await repository.checkouts.addWorktree(.new(branch: "third", from: nil), in: first).get()

        #expect(try Data(contentsOf: repository.exclude) == before + Data("\n.claude/worktrees/\n".utf8))
        #expect(try repository.git("status", "--porcelain") == "")
        #expect(try repository.git("-C", first.path, "status", "--porcelain") == "")
    }

    @Test func aMissingInfoFolderIsMade() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try FileManager.default.removeItem(at: repository.exclude.deletingLastPathComponent())
        _ = try await repository.checkouts.addWorktree(.new(branch: "first", from: nil), in: repository.root).get()
        #expect(try Data(contentsOf: repository.exclude) == Data(".claude/worktrees/\n".utf8))
    }

    @Test(arguments: [".claude/", "**/worktrees/", "/.claude/*\n!/.claude/settings.json"])
    func aRuleThatIgnoresItAddsNothing(rule: String) async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.commit(rule + "\n", to: ".gitignore")
        let before = try Data(contentsOf: repository.exclude)
        _ = try await repository.checkouts.addWorktree(.new(branch: "first", from: nil), in: repository.root).get()
        #expect(try Data(contentsOf: repository.exclude) == before)
    }

    /// A line that is there stays the only one, also when a rule after it takes it back.
    @Test func aLineAlreadyThereAddsNothing() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let lines = Data(".claude/worktrees/\r\n!.claude/worktrees/\n".utf8)
        try lines.write(to: repository.exclude)
        _ = try await repository.checkouts.addWorktree(.new(branch: "first", from: nil), in: repository.root).get()
        #expect(try Data(contentsOf: repository.exclude) == lines)
    }

    /// Another Workdeck (a build of one's own beside the installed one) writes the same line at the same moment.
    @Test func theLineOfAnotherWorkdeckIsWaitedFor() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let lock = try FileLock(repository.exclude)
        let before = try Data(contentsOf: repository.exclude)
        async let result = repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: repository.root)
        try await repository.waitForContents(".claude/worktrees")
        try await Task.sleep(for: .milliseconds(500))
        lock.append(".claude/worktrees/\n")
        lock.release()
        #expect(await result.failure == nil)
        #expect(try Data(contentsOf: repository.exclude) == before + Data(".claude/worktrees/\n".utf8))
    }

    /// Whoever holds the file longer than a moment is not waited for, as every other worktree waits behind this one:
    /// git shows the folder as untracked, no more.
    @Test func aLineThatCannotBeWrittenSoonIsLeftOut() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let lock = try FileLock(repository.exclude)
        let before = try Data(contentsOf: repository.exclude)
        let result = LockedValue<Result<URL, GitError>?>(nil)
        let adding = Task { result.value = await repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: repository.root) }
        try await repository.waitForContents(".claude/worktrees")
        try await Task.sleep(for: .seconds(8))
        #expect(result.value.map { $0.failure == nil } == true, "still waiting for the lock")
        lock.release()
        await adding.value
        #expect(try Data(contentsOf: repository.exclude) == before)
        #expect(repository.exists(".claude/worktrees/new/file.txt"))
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

        let new = await repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: repository.root)
        let old = await repository.checkouts.addWorktree(.existing(branch: "old"), in: repository.root)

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
        let result = await repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: repository.root)
        #expect(result.failure?.message == "git failed (1).\nWorkdeck left the branch 'new' in place.")
        #expect(!repository.exists(".claude"))
        #expect(try repository.git("log", "-1", "--format=%s", "new") == "work")
    }

    /// git gives up halfway on a folder it may not empty, and no longer knows the rest.
    @Test func aFolderThatCannotBeRemovedIsNamed() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let locked = repository.worktree("new").appending(path: "mod")
        defer { chmod(locked.path, 0o755) }
        try repository.hook("mkdir mod; echo x > mod/x; chmod 555 mod; echo the hook says no >&2; exit 1")
        let before = try repository.branches()
        let result = await repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: repository.root)
        #expect(result.failure?.message == "the hook says no\nWorkdeck left the folder \(repository.worktree("new").path) in place.")
        #expect(try repository.branches() == before)
        // The path is whole after a long message too.
        chmod(locked.path, 0o755)
        try FileManager.default.removeItem(at: repository.worktree("new"))
        try repository.hook("""
        mkdir mod; echo x > mod/x; chmod 555 mod
        git -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m work
        head -c 1000 /dev/zero | tr '\\0' x >&2; exit 1
        """)
        let long = await repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: repository.root)
        #expect(long.failure?.message == String(repeating: "x", count: 300)
            + "\nWorkdeck left the folder \(repository.worktree("new").path) and the branch 'new' in place.")
    }

    /// Deleting a branch deletes its section of the repository's configuration, which can be older than the branch.
    @Test func aBranchWithSettingsOfItsOwnIsKept() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.git("config", "branch.new.description", "mine")
        try repository.git("config", "branch.plain.x.description", "another branch's")
        try repository.hook("echo the hook says no >&2; exit 1")

        let new = await repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: repository.root)
        #expect(new.failure?.message == "the hook says no\nWorkdeck left the branch 'new' in place.")
        #expect(try repository.git("config", "branch.new.description") == "mine")
        #expect(await repository.checkouts.branches(in: repository.root)?.contains { $0.name == "new" } == true)
        #expect(!repository.exists(".claude"))

        let plain = await repository.checkouts.addWorktree(.new(branch: "plain", from: nil), in: repository.root)
        #expect(plain.failure?.message == "the hook says no")
        #expect(await repository.checkouts.branches(in: repository.root)?.contains { $0.name == "plain" } == false)
        #expect(try repository.git("config", "branch.plain.x.description") == "another branch's")
    }

    /// An empty folder of branches can be left behind, and git keeps the new branch in it, under the folder's spelling.
    @Test func aBranchLeftInAnotherCaseIsNamed() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        _ = try repository.makeFolder(".git/refs/heads/feature")
        try repository.git("config", "branch.Feature/cli.description", "mine")
        try repository.hook("echo the hook says no >&2; exit 1")
        let result = await repository.checkouts.addWorktree(.new(branch: "Feature/cli", from: nil), in: repository.root)
        #expect(result.failure?.message == "the hook says no\nWorkdeck left the branch 'Feature/cli' in place.")
        #expect(await repository.checkouts.branches(in: repository.root)?.contains { $0.name == "feature/cli" } == true)
    }

    /// Stopped while it makes the branch, git does not say whether it did: a branch that is there now is not deleted.
    @Test func aBranchOfAStoppedCallIsKeptAndNamed() async throws {
        let repository = try TestRepository(callTimeout: .seconds(3))
        defer { repository.remove() }
        try repository.hook("[ \"$1\" = committed ] && sleep 600; exit 0", name: "reference-transaction")
        let result = await repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: repository.root)
        #expect(result.failure?.message == "git took too long, so Workdeck stopped it.\nWorkdeck left the branch 'new' in place.")
        #expect(await repository.checkouts.branches(in: repository.root)?.contains { $0.name == "new" } == true)
        #expect(!repository.exists(".claude"))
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
        let result = await repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: repository.root)
        #expect(result.failure != nil)
        #expect(try repository.read(".claude/worktrees/new/theirs.txt") == "theirs\n")
        #expect(try repository.worktrees() == [repository.root.path, repository.worktree("new").path])
        #expect(try repository.branches().count == 1)
    }

    @Test func aLongMessageIsCut() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.hook("i=0; while [ $i -lt 100 ]; do echo 0123456789 >&2; i=$((i+1)); done; exit 1")
        let result = await repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: repository.root)
        #expect(result.failure?.message.count == 300)
    }

    @Test(arguments: [false, true])
    func aTimeoutRemovesWhatItMade(branchExists: Bool) async throws {
        let repository = try TestRepository(addTimeout: .seconds(3))
        defer { repository.remove() }
        if branchExists { try repository.git("branch", "slow") }
        let before = try repository.branches()
        // The hook runs once the worktree is there, and neither it nor its child ends on SIGTERM, nor by itself in time.
        let pids = repository.sandbox.appending(path: "pids")
        try repository.hook("""
        trap '' TERM
        sleep 600 &
        echo $$ $! > '\(pids.path)'
        wait; sleep 600
        """)

        let result = await repository.checkouts.addWorktree(
            branchExists ? .existing(branch: "slow") : .new(branch: "slow", from: nil), in: repository.root)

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
        let result = await repository.checkouts.addWorktree(.new(branch: "slow", from: nil), in: repository.root)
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
        let result = await repository.checkouts.addWorktree(.new(branch: "slow", from: nil), in: repository.root)
        #expect(result.failure?.message == "git took too long, so Workdeck stopped it.")
        #expect(!repository.exists(".claude"))
        #expect(try repository.branches() == before)
    }

    @Test func aChattyHookCannotBlockIt() async throws {
        let repository = try TestRepository(addTimeout: .seconds(20))
        defer { repository.remove() }
        try repository.hook("head -c 2000000 /dev/zero | tr '\\0' x; head -c 2000000 /dev/zero | tr '\\0' y >&2")
        let made = try await repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: repository.root).get()
        #expect(made == repository.worktree("new"))
    }

    /// A process a hook leaves running keeps the pipes open: it is not waited for, and goes on.
    @Test func whatAHookLeavesRunningIsNotWaitedFor() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let pid = repository.sandbox.appending(path: "pid")
        try repository.hook("sleep 30 & echo $! > '\(pid.path)'")
        _ = try await repository.checkouts.addWorktree(.new(branch: "new", from: nil), in: repository.root).get()
        let left = try #require(pid_t(try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(left, 0) == 0)
        kill(left, SIGKILL)
    }

    /// The queue of the worktrees goes from one call to the next without a pause, and what a call opened must not stay open
    /// until it has one: the app would run out of descriptors.
    @Test(.hangGuard) func aCallsPipesAreClosedWithIt() async throws {
        let repository = try TestRepository(addTimeout: .seconds(120))
        defer { repository.remove() }
        // Each says which pipe has git's errors, and waits to be let go.
        let held = repository.sandbox.appending(path: "held")
        try repository.hook("""
            name=$(git symbolic-ref --short HEAD); mkdir -p '\(held.path)'
            /usr/bin/stat -f %i <&2 > "\(held.path)/$name.new" && mv "\(held.path)/$name.new" "\(held.path)/$name"
            while [ -e "\(held.path)/$name" ]; do sleep 0.05; done
            """)
        func pipe(of name: String) async throws -> UInt64 {
            let file = held.appending(path: name)
            for _ in 0..<2_400 where !FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(for: .milliseconds(50)) }
            return try #require(UInt64(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .newlines)))
        }
        func letGo(_ name: String) throws { try FileManager.default.removeItem(at: held.appending(path: name)) }

        async let one = repository.checkouts.addWorktree(.new(branch: "one", from: nil), in: repository.root)
        let writing = try await pipe(of: "one")
        let reading = try #require(openPipes().first { $0.peer == writing }).id
        async let two = repository.checkouts.addWorktree(.new(branch: "two", from: nil), in: repository.root)
        try letGo("one")
        _ = try await one.get()
        _ = try await pipe(of: "two")
        // The second call may be given the same pipe again, with the same numbers: then git is at its other end. At one that
        // stayed open there is nobody any more.
        func isLeftOpen() -> Bool { openPipes().contains { $0.id == reading && $0.peer == 0 } }
        // A moment later than the call: the system closes it on a queue of its own.
        var time = OwnTime(.seconds(5))
        while isLeftOpen(), time.isLeft() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!isLeftOpen())
        try letGo("two")
        _ = try await two.get()
    }

    /// The ends of pipes this process has open, and what is at their other end: 0 once that is closed.
    private func openPipes() -> [(id: UInt64, peer: UInt64)] {
        (0..<getdtablesize()).compactMap { descriptor in
            var pipe = pipe_fdinfo()
            let size = Int32(MemoryLayout<pipe_fdinfo>.size)
            guard proc_pidfdinfo(getpid(), descriptor, PROC_PIDFDPIPEINFO, &pipe, size) == size else { return nil }
            return (pipe.pipeinfo.pipe_handle, pipe.pipeinfo.pipe_peerhandle)
        }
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

    /// A checkout with git-lfs downloads and hooks takes minutes; what git only looks up, no time.
    @Test func aCheckoutMayTakeTenMinutes() {
        let checkouts = SystemGitCheckouts(environment: [:], hasDeveloperTools: { false })
        #expect(checkouts.addTimeout == .seconds(600) && checkouts.callTimeout == .seconds(10))
    }

    // MARK: - Names

    @Test(arguments: [
        ("Build the review screen for /settings", "build-the-review-screen-for-settings"),
        ("  Fix: don't crash!  ", "fix-dont-crash"),
        ("Réparer le café", "reparer-le-cafe"),
        // Other scripts in Latin letters, without the marks that stand for a soft sign or a hamza.
        ("Исправь страницу входа", "isprav-stranicu-vhoda"),
        ("Почини login 2: объезд 🚀", "pocini-login-2-obezd"),
        ("Новый и\u{306}", "novyj-j"),
        ("Διόρθωσε τη σελίδα", "diorthose-te-selida"),
        ("修正登录页面", "xiu-zheng-deng-lu-ye-mian"),
        ("العربية", "alrbyt"),
        ("Tuzatish oʻzgarish", "tuzatish-ozgarish"),
        ("🚀 …", ""),
        ("Straße nach Łódź, Ærø", "strasse-nach-lodz-aero"),
        ("İstanbul ﬁle cafe\u{301}", "istanbul-file-cafe"),
        ("© 2026: “quotes” — dashes…", "2026-quotes-dashes"),
        // A commit's full ID would be a name git looks up as the commit.
        ("C930D8AAFC5C27AB63BCBCB1E7DD94411ADF81C7 breaks the login", "commit-c930d8a-breaks-the-login"),
        ("c930d8aafc5c27ab63bcbcb1e7dd94411adf81c7", "commit-c930d8a"),
        (String(repeating: "0123456789abcdef", count: 4), "commit-0123456"),
        ("Revert c930d8aafc5c27ab63bcbcb1e7dd94411adf81c7 now", "revert-c930d8a-now"),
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

    /// The outermost worktree counts: one made from inside another belongs to the same repository.
    @Test(arguments: [
        ("/p/Workdeck/.claude/worktrees/review", "/p/Workdeck"),
        ("/p/Workdeck/.claude/worktrees/review/Sources/App", "/p/Workdeck"),
        ("/p/Workdeck/.claude/worktrees/a/.claude/worktrees/b", "/p/Workdeck"),
        ("/p/Workdeck", "/p/Workdeck"),
        ("/p/Workdeck/.claude", "/p/Workdeck/.claude"),
        ("/p/Workdeck/.claude/worktrees", "/p/Workdeck/.claude/worktrees"),
        ("/p/Workdeck/.claude/worktrees/", "/p/Workdeck/.claude/worktrees/"),
        ("/p/Workdeck/.claude/worktrees-old/a", "/p/Workdeck/.claude/worktrees-old/a"),
        ("/p/my.claude/worktrees/a", "/p/my.claude/worktrees/a"),
        ("/.claude/worktrees/a", "/.claude/worktrees/a"),
        ("", ""),
    ])
    func aWorktreesRepository(path: String, repository: String) {
        #expect(ProjectFolder.repositoryPath(of: path) == repository)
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
        // On a Mac's usual file system `HEAD` would be ambiguous from then on.
        #expect(await checkouts.freeBranch(for: "head", in: repository.root) == "head-2")
    }

    @Test func descriptionsNameNoBranch() {
        let values: [Any] = [
            GitState(root: URL(filePath: "/secret/root"), branch: "secret-branch"),
            GitError(message: "secret message"),
            GitBranch(name: "secret-branch", committedAt: .now, worktree: URL(filePath: "/secret/root"), isWorktreeMissing: false),
            ChatWorktree.new(branch: "secret-branch", from: "secret-start"),
            ChatWorktree.existing(branch: "secret-branch"),
        ]
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            for text in ["\(value)", String(reflecting: value), dumped] { #expect(!text.contains("secret")) }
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

/// Holds a file's `flock`, as another process would.
private final class FileLock {
    private let descriptor: Int32

    init(_ url: URL) throws {
        descriptor = open(url.path, O_RDWR | O_APPEND | O_CLOEXEC)
        try #require(descriptor >= 0 && flock(descriptor, LOCK_EX | LOCK_NB) == 0)
    }

    func append(_ text: String) { _ = text.withCString { write(descriptor, $0, strlen($0)) } }
    func release() { flock(descriptor, LOCK_UN) }
    deinit { close(descriptor) }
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

    init(commits: Bool = true, callTimeout: Duration = .seconds(30), addTimeout: Duration = .seconds(60)) throws {
        // git gives real paths; the temporary folder is behind a link.
        let temporary = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temporary) }
        sandbox = URL(filePath: String(cString: temporary)).appending(path: "git-checkout-\(UUID().uuidString)")
        root = sandbox.appending(path: "repo")
        let home = sandbox.appending(path: "home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8",
                       "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0"]
        checkouts = SystemGitCheckouts(environment: environment, callTimeout: callTimeout, addTimeout: addTimeout)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git("init", "--quiet", "-b", "main")
        if commits { try commit("one", to: "file.txt") }
    }

    func remove() { try? FileManager.default.removeItem(at: sandbox) }

    func checkouts(callTimeout: Duration = .seconds(30), hasDeveloperTools: @escaping @Sendable () -> Bool) -> SystemGitCheckouts {
        SystemGitCheckouts(environment: environment, callTimeout: callTimeout, hasDeveloperTools: hasDeveloperTools)
    }

    var exclude: URL { root.appending(path: ".git/info/exclude") }

    func worktree(_ name: String) -> URL { root.appending(path: ".claude/worktrees/" + name) }

    /// git's output without its last newline, run in the repository, its commits made at `date`.
    @discardableResult
    func git(_ arguments: String..., at date: Int? = nil) throws -> String { try git(arguments, at: date) }

    func git(_ arguments: [String], at date: Int? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = ["-C", root.path, "-c", "user.name=Test", "-c", "user.email=test@example.com"] + arguments
        process.environment = environment
        if let date { process.environment?["GIT_COMMITTER_DATE"] = "\(date) +0000" }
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

    func commit(_ text: String, to path: String, in checkout: URL? = nil, at date: Int? = nil) throws {
        let checkout = checkout ?? root
        try Data(text.utf8).write(to: checkout.appending(path: path))
        try git("-C", checkout.path, "add", path)
        try git("-C", checkout.path, "commit", "--quiet", "-m", "change", at: date)
    }

    /// A repository whose git folder is elsewhere, with one commit.
    func separateGitFolder() throws -> URL {
        let checkout = sandbox.appending(path: "separate/checkout")
        try git("init", "--quiet", "-b", "main", "--separate-git-dir=" + sandbox.appending(path: "separate/git").path, checkout.path)
        try commit("one", to: "file.txt", in: checkout)
        return checkout
    }

    func hook(_ script: String, name: String = "post-checkout") throws {
        let url = root.appending(path: ".git/hooks/" + name)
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

    /// Waits until the folder has something in it. Long, as the suite's calls run one at a time.
    func waitForContents(_ path: String) async throws {
        for _ in 0..<2_400 {
            if (try? contents(path))?.isEmpty == false { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("nothing came")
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
