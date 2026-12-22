import Foundation
import Testing
@testable import Workdeck

/// What the New chat card's model reads, made up: folders of its own, no git, no agent, no tmux.
@MainActor
final class NewChatFixture {
    let root = makeTemporaryDirectory()
    let git = FakeGitCheckouts()
    let starter = FakeChatStarter()
    var live: [FolderCandidate] = []
    /// The live chats' titles, by their folder.
    var names: [String: String] = [:]
    var chats: [FolderCandidate] = []
    /// Holds the read of the chats on disk until the test lets it go on.
    var chatsGate: (() async -> Void)?
    var defaultAccounts: [String: String] = [:]
    var accounts = [AccountUsage(name: "main", windows: []), AccountUsage(name: "work", windows: [])]
    /// Holds the answer about a folder's Default Account until the test lets it go on.
    var defaultAccountGate: ((_ folder: String) async -> Void)?
    var codex = CodexOffer.offered
    var isTmuxAvailable = true
    var pane: NewChatPane? = NewChatPane(number: 3, replaces: nil)
    private(set) var panesAsked: [PaneTarget] = []
    /// The wait before the footer says that the project is being read: over when the test says so.
    var readingPause: () async -> Void = { await endlessPause() }
    /// The wait before it says that a checkout is still running.
    var checkoutPause: () async -> Void = { await endlessPause() }

    /// An existing folder an agent ran in `minutesAgo`.
    @discardableResult
    func folder(_ name: String, minutesAgo: TimeInterval) throws -> FolderCandidate {
        let url = root.appending(path: name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return FolderCandidate(path: url.path, lastUsed: fixedNow.addingTimeInterval(-minutesAgo * 60))
    }

    /// `folder` is in the checkout of `root` (itself by default), on `branch`.
    func checkOut(_ folder: FolderCandidate, root: FolderCandidate? = nil, branch: String? = "main") {
        git.states[folder.path] = GitState(root: URL(filePath: (root ?? folder).path), branch: branch)
    }

    var sources: NewChatSources {
        NewChatSources(
            liveChats: { [unowned self] in live.map { LiveChatPlace(folder: $0, name: names[$0.path]) } },
            chatFolders: { [unowned self] in
                await chatsGate?()
                return chats
            },
            defaultAccount: { [unowned self] folder in
                await defaultAccountGate?(folder.path)
                return defaultAccounts[folder.path]
            },
            accounts: { [unowned self] in accounts },
            now: { fixedNow },
            codex: { [unowned self] in codex },
            version: { $0 == .codex ? nil : "2.1.354" },
            isTmuxAvailable: { [unowned self] in isTmuxAvailable },
            liveChatCount: { [unowned self] in live.count },
            pane: { [unowned self] in
                panesAsked.append($0)
                return pane
            },
            git: git,
            starter: starter,
            readingPause: { [unowned self] in await readingPause() },
            checkoutPause: { [unowned self] in await checkoutPause() }
        )
    }

    func model(project: String? = nil, target: PaneTarget = .free) async -> NewChatModel {
        let model = NewChatModel(sources: sources, project: project, target: target)
        await model.settle()
        return model
    }
}

private func usage(_ name: String, _ fiveHour: Double? = nil, _ weekly: Double? = nil,
                   resetsIn: TimeInterval = 3600, weeklyIn: TimeInterval = 86_400) -> AccountUsage {
    AccountUsage(name: name, windows: [
        fiveHour.map { UsageWindow(kind: .fiveHour, usedPercent: $0, resetsAt: fixedNow.addingTimeInterval(resetsIn)) },
        weekly.map { UsageWindow(kind: .sevenDay, usedPercent: $0, resetsAt: fixedNow.addingTimeInterval(weeklyIn)) },
    ].compactMap(\.self))
}

/// The account cards of the New chat and the limit card (dialogs spec §4, §5).
struct AccountChoiceTests {
    @Test func mostLeftIsTheLowestFullerWindow() {
        let choices = AccountChoice.all(accounts: [usage("main", 10, 62), usage("work", 40, 30), usage("home", 79.6, 5)], now: fixedNow)
        #expect(choices.map(\.name) == ["main", "work", "home"])
        #expect(choices.map(\.usedPercent) == [62, 40, 79.6])
        #expect(choices.map(\.resetsAt) == [86_400, 3600, 3600].map { fixedNow.addingTimeInterval($0) })
        #expect(choices.map(\.isMostLeft) == [false, true, false])
        #expect(AccountChoice.firstPick(in: choices) == "work")
    }

    @Test func levelsStartAtEightyAndAHundred() {
        let choices = AccountChoice.all(accounts: [usage("a", 79.9), usage("b", 80), usage("c", 99.9), usage("d", 100), usage("e", 104)], now: fixedNow)
        #expect(choices.map(\.level) == [.normal, .high, .high, .full, .full])
    }

    /// The 5-hour window at 100 % reset: the weekly one is what counts.
    @Test func aResetWindowCountsNothing() {
        let choices = AccountChoice.all(accounts: [usage("main", 100, 20, resetsIn: -1), usage("work", 100, resetsIn: 0)], now: fixedNow)
        #expect(choices[0].usedPercent == 20 && choices[0].level == .normal && choices[0].isMostLeft)
        #expect(choices[1].usedPercent == nil && choices[1].resetsAt == nil)
    }

    @Test func noDataHasNoBar() {
        let choices = AccountChoice.all(accounts: [usage("main"), usage("work", 100)], now: fixedNow)
        #expect(choices[0].usedPercent == nil && choices[0].resetsAt == nil && choices[0].level == .normal)
        // Nothing is left on a full account, so none has the most; the unknown one is the better guess.
        #expect(choices.allSatisfy { !$0.isMostLeft })
        #expect(AccountChoice.firstPick(in: choices) == "main")
        #expect(AccountChoice.firstPick(in: AccountChoice.all(accounts: [usage("a", 100), usage("b")], now: fixedNow)) == "b")
        #expect(AccountChoice.firstPick(in: AccountChoice.all(accounts: [usage("a", 100), usage("b", 100)], now: fixedNow)) == "a")
        #expect(AccountChoice.firstPick(in: []) == nil)
    }

    /// Known to have no one signed in: whatever it was read to have used, it has nothing left to use, and none is compared
    /// with it.
    @Test func aSignedOutAccountIsNeverTheFirstPick() {
        var out = usage("out", 3)
        out.isSignedIn = false
        let choices = AccountChoice.all(accounts: [out, usage("main", 40), usage("work", 60)], now: fixedNow)
        #expect(choices.map(\.isSignedIn) == [false, true, true])
        #expect(choices[0].usedPercent == nil && choices[0].resetsAt == nil && choices[0].level == .normal)
        #expect(choices.map(\.isMostLeft) == [false, true, false])
        #expect(AccountChoice.firstPick(in: choices) == "main")
        #expect(AccountChoice.all(accounts: [out, usage("main", 40)], now: fixedNow).allSatisfy { !$0.isMostLeft })
        #expect(AccountChoice.firstPick(in: AccountChoice.all(accounts: [out, usage("main")], now: fixedNow)) == "main")
        #expect(AccountChoice.firstPick(in: AccountChoice.all(accounts: [out, usage("main", 100)], now: fixedNow)) == "main")
        #expect(AccountChoice.firstPick(in: AccountChoice.all(accounts: [out], now: fixedNow)) == nil)
    }

    /// One account has nothing to be compared with; of two alike the first is marked.
    @Test func oneAccountIsMarkedOfSeveral() {
        #expect(AccountChoice.all(accounts: [usage("main", 10)], now: fixedNow).map(\.isMostLeft) == [false])
        #expect(AccountChoice.all(accounts: [usage("a", 10), usage("b", 10)], now: fixedNow).map(\.isMostLeft) == [true, false])
    }
}

/// The New chat card's model (dialogs spec §4): the picks, their order and texts, and one start.
@MainActor
final class NewChatModelTests {
    private let fixture = NewChatFixture()

    deinit { try? FileManager.default.removeItem(at: fixture.root) }

    // MARK: Projects

    @Test func theProjectItWasOpenedFromIsPicked() async throws {
        let older = try fixture.folder("landing", minutesAgo: 60)
        fixture.live = [try fixture.folder("Workdeck", minutesAgo: 1), older]
        let model = await fixture.model(project: older.path)
        #expect(model.project?.path == older.path)
        #expect(model.projects.map(\.name) == ["Workdeck", "landing"])

        // One no agent is known to have run in is listed too, first.
        let other = try fixture.folder("other", minutesAgo: 0)
        let another = await fixture.model(project: other.path)
        #expect(another.project?.path == other.path)
        #expect(another.projects.map(\.name) == ["other", "Workdeck", "landing"])
    }

    /// The live chats' folders at once, the others once the chats on disk are read; without a project of its own the
    /// newest is picked, and it stays picked when the rest comes.
    @Test func projectsAreTheFoldersAgentsRanInNewestFirst() async throws {
        let gate = TestGate()
        fixture.live = [try fixture.folder("live", minutesAgo: 5)]
        fixture.chats = [try fixture.folder("old", minutesAgo: 900), try fixture.folder("newest", minutesAgo: 1),
                         FolderCandidate(path: fixture.root.appending(path: "gone").path, lastUsed: fixedNow),
                         try fixture.folder("live", minutesAgo: 30)]
        fixture.chatsGate = { await gate.wait() }
        let model = NewChatModel(sources: fixture.sources, project: nil, target: .free)
        while model.projects.isEmpty { await Task.yield() }
        #expect(model.projects.map(\.name) == ["live"] && model.isReadingProjects)
        #expect(model.project?.name == "live")
        gate.open()
        await model.settle()
        #expect(model.projects.map(\.name) == ["newest", "live", "old"])
        #expect(model.project?.name == "live" && !model.isReadingProjects)
    }

    /// The name on a repository's header, when none of its chats is live any more: known once the chats on disk are read,
    /// and a pick of the person's own stays.
    @Test func aProjectIsPickedByItsName() async throws {
        let gate = TestGate()
        fixture.live = [try fixture.folder("live", minutesAgo: 1)]
        fixture.chats = [try fixture.folder("web/landing", minutesAgo: 8), try fixture.folder("landing", minutesAgo: 60)]
        fixture.chatsGate = { await gate.wait() }
        let model = NewChatModel(sources: fixture.sources, projectNamed: "landing", target: .free)
        let picked = NewChatModel(sources: fixture.sources, projectNamed: "landing", target: .free)
        while model.projects.isEmpty || picked.projects.isEmpty { await Task.yield() }
        #expect(model.project == nil && !model.canStart)
        picked.pick(picked.projects[0])
        gate.open()
        await model.settle()
        await picked.settle()
        #expect(model.project?.path == fixture.chats[0].path)
        #expect(picked.project?.name == "live")
    }

    /// A chat in a worktree is its repository's: one row, with the repository's folder.
    @Test func aWorktreesProjectIsItsRepository() async throws {
        let repository = try fixture.folder("Workdeck", minutesAgo: 60)
        let worktree = try fixture.folder("Workdeck/.claude/worktrees/review", minutesAgo: 1)
        fixture.live = [worktree, try fixture.folder("landing", minutesAgo: 5)]
        fixture.chats = [repository]
        let model = await fixture.model(project: worktree.path)
        #expect(model.projects.map(\.path) == [repository.path, fixture.live[1].path])
        #expect(model.project?.path == repository.path)
    }

    @Test func searchNarrowsByNameAndPath() async throws {
        fixture.live = [try fixture.folder("web/landing", minutesAgo: 1), try fixture.folder("web/API-server", minutesAgo: 2),
                        try fixture.folder("Workdeck", minutesAgo: 3)]
        let model = await fixture.model()
        #expect(model.shownProjects.count == 3)
        model.query = "api"
        #expect(model.shownProjects.map(\.name) == ["API-server"])
        model.query = " web/ "
        #expect(model.shownProjects.map(\.name) == ["landing", "API-server"])
        model.query = "web land"
        #expect(model.shownProjects.map(\.name) == ["landing"])
        model.query = "nothing"
        #expect(model.shownProjects.isEmpty)
        // The search picks nothing by itself.
        #expect(model.project?.name == "landing")
    }

    /// "Choose a folder…": listed first and picked, a worktree as itself, since it was asked for by name.
    @Test func aChosenFolderIsListedAndPicked() async throws {
        fixture.live = [try fixture.folder("Workdeck", minutesAgo: 1)]
        let chosen = try fixture.folder("Workdeck/.claude/worktrees/review", minutesAgo: 0)
        fixture.checkOut(chosen, branch: "review")
        let model = await fixture.model()
        model.query = "nothing"
        model.pick(folder: URL(filePath: chosen.path))
        await model.settle()
        #expect(model.project?.path == chosen.path)
        #expect(model.shownProjects.map(\.name) == ["review", "Workdeck"])
        #expect(model.currentBranch == "review")
        model.pick(folder: URL(filePath: chosen.path))
        #expect(model.projects.count == 2)
    }

    // MARK: Accounts and agents

    @Test func theDefaultAccountElseMostLeftIsPicked() async throws {
        let first = try fixture.folder("Workdeck", minutesAgo: 1)
        let second = try fixture.folder("landing", minutesAgo: 2)
        fixture.live = [first, second]
        fixture.accounts = [usage("main", 10), usage("work", 90)]
        fixture.defaultAccounts = [first.path: "work", second.path: "gone"]
        let model = await fixture.model()
        #expect(model.account == "work")
        // The other project's Default Account is off or removed.
        model.pick(try #require(model.projects.last))
        #expect(model.account == nil && !model.canStart)
        await model.settle()
        #expect(model.account == "main" && model.canStart)

        // A pick stays, whatever the project, until its account is turned off.
        model.account = "main"
        model.pick(try #require(model.projects.first))
        #expect(model.account == "main")
        await model.settle()
        #expect(model.account == "main")
        fixture.accounts = [usage("work", 90)]
        #expect(model.account == "work")
    }

    @Test func codexHasNoAccountRow() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.live = [folder]
        let model = await fixture.model()
        #expect(model.accounts.map(\.name) == ["main", "work"] && model.accountNote == nil)
        model.agent = .codex
        #expect(model.accounts.isEmpty && model.account == nil)
        #expect(model.accountNote == "Codex uses its own sign-in")
        #expect(model.canStart)
        #expect(await model.start())
        #expect(fixture.starter.requests == [
            NewChatRequest(folder: URL(filePath: folder.path), agent: .codex, account: nil, message: "", worktree: nil, target: .free),
        ])
    }

    /// Offered as the quick notes offer it: installed, and with Workdeck's Codex tool on.
    @Test(arguments: [(CodexOffer.off, "off in Settings"), (.notInstalled, "not installed")])
    func codexThatIsNotOfferedIsNotStarted(offer: CodexOffer, note: String) async throws {
        fixture.live = [try fixture.folder("Workdeck", minutesAgo: 1)]
        fixture.codex = offer
        let model = await fixture.model()
        #expect(model.codex == offer && model.codexNote == note && model.versions == [.claudeCode: "2.1.354"])
        model.agent = .codex
        #expect(!model.canStart)
        #expect(await !model.start())
        #expect(fixture.starter.requests.isEmpty)
    }

    /// Turning the tool on would not help without the command.
    @Test func codexIsOfferedInstalledAndOn() async {
        #expect(CodexOffer(isInstalled: true, isOn: true) == .offered)
        #expect(CodexOffer(isInstalled: true, isOn: false) == .off)
        #expect(CodexOffer(isInstalled: false, isOn: true) == .notInstalled)
        #expect(CodexOffer(isInstalled: false, isOn: false) == .notInstalled)
        #expect(await fixture.model().codexNote == nil)
    }

    // MARK: Where it works

    @Test func theProjectFolderIsPickedThoughAnotherChatWorksThere() async throws {
        let repository = try fixture.folder("Workdeck", minutesAgo: 1)
        let sources = try fixture.folder("Workdeck/Sources", minutesAgo: 1)
        let nested = try fixture.folder("Workdeck/Vendor/lib", minutesAgo: 1)
        let worktree = try fixture.folder("Workdeck/.claude/worktrees/review", minutesAgo: 1)
        let beside = try fixture.folder("Workdeck-old", minutesAgo: 1)
        for folder in [repository, nested, worktree, beside] { fixture.checkOut(folder) }
        fixture.checkOut(sources, root: repository)

        // Other checkouts, one inside it, a worktree and one whose path only starts alike.
        fixture.live = [nested, worktree, beside]
        let alone = await fixture.model(project: repository.path)
        #expect(alone.place == .folder && alone.folderWarning == nil)
        fixture.live = [nested, sources]
        fixture.names = [sources.path: "Docs pass\nfor the CLI", nested.path: "Another"]
        let named = await fixture.model(project: repository.path)
        #expect(named.place == .folder)
        #expect(named.folderWarning == "Docs pass for the CLI works in this folder too: both would change the same files.")
        fixture.live = [repository]
        let unnamed = await fixture.model(project: sources.path)
        #expect(unnamed.folderWarning == "A new chat works in this folder too: both would change the same files.")
        fixture.live = [sources, repository, repository, worktree]
        let model = await fixture.model(project: repository.path)
        #expect(model.folderWarning == "3 chats work in this folder too: they would change the same files.")

        // In a worktree of its own it changes none of theirs; the pick is this project's only.
        model.place = .worktree
        #expect(model.folderWarning == nil)
        model.pick(folder: URL(filePath: beside.path))
        #expect(!model.canStart, "the checkout is not known yet")
        await model.settle()
        #expect(model.place == .folder && model.canStart)
        #expect(await model.start())
        #expect(fixture.starter.requests.map(\.worktree) == [nil])
    }

    /// The first message names the branch until a name is typed; "from" is the current branch, whose uncommitted changes
    /// the new one does not get.
    @Test func aNewBranchStartsFromTheCurrentOneOrAnother() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.checkOut(folder, branch: "feature/cli")
        fixture.git.branchList = ["feature/cli", "main"].map { GitBranch(name: $0) }
        let model = await fixture.model(project: folder.path, target: .slot(1))
        #expect(model.isInGit && model.currentBranch == "feature/cli" && model.branchNote == nil && model.branches.isEmpty)
        model.place = .worktree
        await model.settle()
        #expect(model.branches.map(\.name) == ["feature/cli", "main"] && model.branchPick == .new && model.branchName == "new-chat")
        model.message = "Review the feed"
        #expect(model.branchName == "review-the-feed")
        let current = "Starts from feature/cli's last commit. Uncommitted changes stay in the project folder."
        #expect(model.branchNote?.text == current && model.branchNote?.isWarning == false)
        fixture.starter.results = [.failure(.tmuxMissing)]
        #expect(await !model.start())
        #expect(fixture.starter.requests == [
            NewChatRequest(folder: URL(filePath: folder.path), agent: .claudeCode, account: "main", message: "Review the feed",
                           worktree: .new(branch: "review-the-feed", from: "feature/cli"), target: .slot(1)),
        ])

        // Typed, it stays as typed, but for the spaces around it.
        model.baseBranch = "main"
        #expect(model.branchNote?.text == "Starts from main's last commit.")
        model.branchName = " feature/x "
        model.message = "Something else"
        #expect(model.branchName == " feature/x ")
        model.branchName = " "
        #expect(!model.canStart)
        model.branchName = " feature/x "
        #expect(await model.start())
        #expect(fixture.starter.requests.last?.worktree == .new(branch: "feature/x", from: "main"))
        // Picked by its name it is still the current one, though HEAD has the name in other letters.
        fixture.checkOut(folder, branch: "Feature/CLI")
        fixture.git.branchList = [GitBranch(name: "feature/cli", worktree: URL(filePath: folder.path)), GitBranch(name: "main")]
        let other = await fixture.model(project: folder.path)
        other.place = .worktree
        await other.settle()
        other.baseBranch = "feature/cli"
        #expect(other.currentBranch == "feature/cli" && other.branchNote?.text == current)

        fixture.checkOut(folder, branch: nil)
        fixture.git.branchList = [GitBranch(name: "main")]
        let detached = await fixture.model(project: folder.path)
        detached.place = .worktree
        await detached.settle()
        #expect(detached.currentBranch == nil)
        #expect(detached.branchNote?.text == "Starts from the last commit. Uncommitted changes stay in the project folder.")
    }

    /// The folder left its branch since the card opened, for a rebase or a commit of its own: the card does not name it any
    /// more. A start has a name whenever the card shows one, also of a branch that is gone by now, which git then says.
    @Test func whereANewBranchStartsIsReadAgain() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.checkOut(folder, branch: "feature/cli")
        fixture.git.branchList = [GitBranch(name: "feature/cli", worktree: URL(filePath: folder.path)), GitBranch(name: "old")]
        let model = await fixture.model(project: folder.path)
        model.place = .worktree
        await model.settle()
        #expect(model.currentBranch == "feature/cli")
        fixture.checkOut(folder, branch: nil)
        fixture.git.branchList = [GitBranch(name: "feature/cli")]
        model.readBranches()
        await model.settle()
        #expect(model.currentBranch == nil)
        #expect(model.branchNote?.text == "Starts from the last commit. Uncommitted changes stay in the project folder.")
        fixture.starter.results = [.failure(.tmuxMissing), .failure(.tmuxMissing)]
        #expect(await !model.start())
        model.baseBranch = "old"
        #expect(await !model.start())

        // Without a commit HEAD names a branch that is not there yet.
        fixture.checkOut(folder)
        fixture.git.branchList = []
        let empty = await fixture.model(project: folder.path)
        empty.place = .worktree
        await empty.settle()
        #expect(empty.currentBranch == "main")
        #expect(await empty.start())
        #expect(fixture.starter.requests.map(\.worktree)
            == [.new(branch: "new-chat", from: nil), .new(branch: "new-chat", from: "old"), .new(branch: "new-chat", from: nil)])
    }

    /// Start does not wait for the list, and the folder can leave its branch before git's turn comes: the new one starts at the
    /// branch the card shows. The list never comes when git cannot make it.
    @Test(arguments: [true, false]) func aStartBeforeTheBranchesAreReadNamesTheCurrentOne(listComes: Bool) async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        let gate = TestGate()
        fixture.checkOut(folder, branch: "feature/cli")
        fixture.git.branchesGate = { _ in await gate.wait() }
        let model = await fixture.model(project: folder.path)
        if !listComes {
            fixture.git.branchList = nil
            gate.open()
        }
        model.place = .worktree
        if !listComes { await model.settle() }
        model.branchName = "review"
        #expect(model.currentBranch == "feature/cli" && model.branches.isEmpty)
        fixture.starter.results = [.failure(.tmuxMissing)]
        #expect(await !model.start())
        #expect(fixture.starter.requests.map(\.worktree) == [.new(branch: "review", from: "feature/cli")])
        gate.open()
        await model.settle()

        // On no branch there is none to name.
        fixture.checkOut(folder, branch: nil)
        let detached = await fixture.model(project: folder.path)
        detached.place = .worktree
        detached.branchName = "review"
        #expect(await detached.start())
        #expect(fixture.starter.requests.last?.worktree == .new(branch: "review", from: nil))
    }

    /// Deleted in a terminal since it was picked: nothing is promised of it. Start says that it is gone.
    @Test func aBranchThatIsGoneHasNoNote() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.checkOut(folder)
        fixture.git.branchList = [GitBranch(name: "main", worktree: URL(filePath: folder.path)), GitBranch(name: "older")]
        let model = await fixture.model(project: folder.path)
        model.place = .worktree
        model.branchPick = .existing("older")
        #expect(model.branchNote?.text == "Workdeck makes a worktree for this branch.", "the list is not read yet")
        await model.settle()
        #expect(model.branchNote?.text == "Workdeck makes a worktree for this branch.")
        fixture.git.branchList = [GitBranch(name: "main", worktree: URL(filePath: folder.path))]
        model.readBranches()
        await model.settle()
        #expect(model.branchNote == nil && model.branchPick == .existing("older") && model.canStart)
    }

    @Test func anExistingBranchIsAskedFor() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        let (review, alerts, inside) = (try fixture.folder("elsewhere/review", minutesAgo: 1), try fixture.folder("elsewhere/alerts", minutesAgo: 1),
                                        try fixture.folder("elsewhere/alerts/Sources", minutesAgo: 1))
        fixture.checkOut(folder)
        fixture.checkOut(inside, root: alerts)
        fixture.live = [inside]
        fixture.names = [inside.path: "Limit alerts"]
        fixture.git.branchList = [
            GitBranch(name: "main", worktree: URL(filePath: folder.path)), GitBranch(name: "develop"),
            GitBranch(name: "review", worktree: URL(filePath: review.path)), GitBranch(name: "fix/alerts", worktree: URL(filePath: alerts.path)),
        ]
        let model = await fixture.model(project: folder.path)
        model.place = .worktree
        await model.settle()
        model.branchPick = .existing("develop")
        #expect(model.branchNote?.text == "Workdeck makes a worktree for this branch." && model.branchNote?.isWarning == false)
        model.branchPick = .existing("review")
        #expect(model.branchNote?.text == "This branch already has a worktree: the chat opens there." && model.branchNote?.isWarning == false)
        model.branchPick = .existing("fix/alerts")
        #expect(model.branchNote?.text == "Limit alerts works in this worktree too: both would change the same files.")
        #expect(model.branchNote?.isWarning == true && model.canStart)
        #expect(await model.start())
        #expect(fixture.starter.requests.map(\.worktree) == [.existing(branch: "fix/alerts")])

        // Taken by a folder since it was picked: the card promises nothing of it, and Start says why.
        fixture.git.branchList = [
            GitBranch(name: "develop", worktree: URL(filePath: folder.path)),
            GitBranch(name: "review", committedAt: fixedNow, worktree: URL(filePath: review.path), isWorktreeMissing: false, isInMainFolder: true),
            GitBranch(name: "fix/alerts", committedAt: fixedNow, worktree: URL(filePath: alerts.path), isWorktreeMissing: true),
        ]
        let taken = await fixture.model(project: folder.path)
        taken.place = .worktree
        await taken.settle()
        for name in ["develop", "review", "fix/alerts"] {
            taken.branchPick = .existing(name)
            #expect(taken.branchNote == nil, "\(name)")
        }

        // Another project has other branches.
        let next = await fixture.model(project: folder.path)
        next.place = .worktree
        next.branchPick = .existing("develop")
        next.baseBranch = "develop"
        await next.settle()
        next.pick(folder: URL(filePath: review.path))
        #expect(next.place == .folder && next.branchPick == .new && next.baseBranch == nil && next.branches.isEmpty)
        await next.settle()
    }

    /// Nothing is reused silently: a branch that exists is picked in the list. Typed in other letters it is the same file
    /// to git.
    @Test(arguments: ["review-screen", " Review-Screen "]) func aTypedNameThatExistsCannotStart(name: String) async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.checkOut(folder)
        fixture.git.branchList = [GitBranch(name: "main"), GitBranch(name: "review-screen")]
        let model = await fixture.model(project: folder.path)
        model.place = .worktree
        await model.settle()
        model.branchName = name
        #expect(model.branchNote?.text == "review-screen exists already. Pick it in the list to work on it.")
        #expect(model.branchNote?.isWarning == true && !model.canStart)
        #expect(await !model.start())
        model.branchName = "review-screen-2"
        #expect(model.branchNote?.isWarning == false && model.canStart)

        // Made since the card looked: the start's own refusal says so, and the card knows the branch from then on.
        fixture.git.branchList?.append(GitBranch(name: "review-screen-2"))
        fixture.starter.results = [.failure(.noWorktree(GitError(message: "A branch named 'review-screen-2' already exists.")))]
        #expect(await !model.start())
        #expect(model.error == "A branch named 'review-screen-2' already exists." && model.branchPick == .new)
        await model.settle()
        #expect(model.branchNote?.isWarning == true && !model.canStart)
    }

    /// Another chat took the name since the card looked.
    @Test func aSuggestedNameIsNumberedAtStart() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.checkOut(folder)
        fixture.git.branchList = [GitBranch(name: "main"), GitBranch(name: "fix-the-login")]
        let model = await fixture.model(project: folder.path)
        model.message = "Fix the login"
        model.place = .worktree
        await model.settle()
        #expect(model.branchName == "fix-the-login-2" && model.branchNote?.isWarning == false)
        model.baseBranch = "fix-the-login"
        fixture.git.branchList?.append(GitBranch(name: "fix-the-login-2"))
        #expect(await model.start())
        #expect(fixture.starter.requests.map(\.worktree) == [.new(branch: "fix-the-login-3", from: "fix-the-login")])
    }

    @Test func branchesThatCannotBeReadStartNothing() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.checkOut(folder)
        let model = await fixture.model(project: folder.path)
        model.place = .worktree
        fixture.git.branchList = nil
        #expect(await !model.start())
        #expect(model.error == "Git could not read this repository's branches.")
        #expect(fixture.starter.requests.isEmpty && !model.isStarting && model.canStart)
    }

    /// Git answers for the project picked before after the one picked now: its branch and its chats are not this one's.
    @Test func aLateCheckoutIsNotTheNextProjects() async throws {
        let first = try fixture.folder("Workdeck", minutesAgo: 1)
        let second = try fixture.folder("landing", minutesAgo: 2)
        fixture.checkOut(first, branch: "old")
        fixture.checkOut(second, branch: "new")
        fixture.live = [first]
        let gate = TestGate()
        fixture.git.stateGate = { if $0 == first.path { await gate.wait() } }
        let model = NewChatModel(sources: fixture.sources, project: first.path, target: .free)
        while !fixture.git.asked.contains(first.path) { await Task.yield() }
        model.pick(NewChatProject(path: second.path))
        while model.currentBranch == nil { await Task.yield() }
        gate.open()
        await model.settle()
        #expect(model.currentBranch == "new" && model.folderWarning == nil)
    }

    @Test func lateBranchesAreNotTheNextProjects() async throws {
        let first = try fixture.folder("Workdeck", minutesAgo: 1)
        let second = try fixture.folder("landing", minutesAgo: 2)
        for folder in [first, second] { fixture.checkOut(folder) }
        fixture.git.branchList = [GitBranch(name: "new-chat")]
        let gates = TestGates()
        fixture.git.branchesGate = { if $0 == first.path { await gates.wait() } }
        let model = await fixture.model(project: first.path)
        model.place = .worktree
        #expect(await yields { gates.count == 1 })
        model.pick(NewChatProject(path: second.path))
        gates[0].open()
        await model.settle()
        #expect(model.branches.isEmpty && model.areBranchesRead == nil)
        model.place = .worktree
        await model.settle()
        #expect(model.branchName == "new-chat-2" && model.areBranchesRead == true)
        // Read again, as their list opens.
        fixture.git.branchList?.append(GitBranch(name: "new-chat-2"))
        model.readBranches()
        await model.settle()
        #expect(model.branches.count == 2 && model.branchName == "new-chat-3")
        fixture.git.branchList = nil
        model.readBranches()
        await model.settle()
        #expect(model.branches.count == 2 && model.areBranchesRead == false)
    }

    /// Who works where no chat can go is not looked up again with every list.
    @Test func onlyChatsInOtherWorktreesAreLookedUp() async throws {
        let (folder, review) = (try fixture.folder("Workdeck", minutesAgo: 1), try fixture.folder("elsewhere/review", minutesAgo: 1))
        let main = try fixture.folder("elsewhere/main", minutesAgo: 1)
        let inside = try [folder, review, main].map { try fixture.folder("\($0.path.dropFirst(fixture.root.path.count + 1))/Sources", minutesAgo: 1) }
        for (chat, root) in zip(inside, [folder, review, main]) { fixture.checkOut(chat, root: root) }
        fixture.checkOut(folder)
        fixture.live = inside
        fixture.git.branchList = [
            GitBranch(name: "main", worktree: URL(filePath: folder.path)), GitBranch(name: "review", worktree: URL(filePath: review.path)),
            GitBranch(name: "develop", committedAt: fixedNow, worktree: URL(filePath: main.path), isWorktreeMissing: false, isInMainFolder: true),
        ]
        let model = await fixture.model(project: folder.path)
        let asked = fixture.git.asked.count
        model.place = .worktree
        await model.settle()
        #expect(fixture.git.asked.dropFirst(asked).sorted() == [folder.path, inside[1].path].sorted())
        model.branchPick = .existing("review")
        #expect(model.branchNote?.isWarning == true)
    }

    @Test func aLateDefaultAccountIsNotTheNextProjects() async throws {
        let first = try fixture.folder("Workdeck", minutesAgo: 1)
        let second = try fixture.folder("landing", minutesAgo: 2)
        fixture.defaultAccounts = [first.path: "work", second.path: "main"]
        let gate = TestGate()
        var asked: [String] = []
        fixture.defaultAccountGate = {
            asked.append($0)
            if $0 == first.path { await gate.wait() }
        }
        let model = NewChatModel(sources: fixture.sources, project: first.path, target: .free)
        while asked.isEmpty { await Task.yield() }
        model.pick(NewChatProject(path: second.path))
        while model.account == nil { await Task.yield() }
        gate.open()
        await model.settle()
        #expect(model.account == "main")
    }

    /// Git cannot read the branches of a folder that is gone either: the card says what happened.
    @Test func aProjectThatIsGoneIsSaidToBeGone() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.checkOut(folder)
        let model = await fixture.model(project: folder.path)
        model.place = .worktree
        try FileManager.default.removeItem(atPath: folder.path)
        fixture.git.branchList = nil
        #expect(await !model.start())
        #expect(model.error == "This project's folder no longer exists.")
    }

    /// Outside git, or without developer tools: nothing to choose, and the chat works in the folder.
    @Test func aFolderOutsideGitHasNoChoice() async throws {
        let folder = try fixture.folder("notes", minutesAgo: 1)
        fixture.live = [folder]
        let model = await fixture.model()
        #expect(!model.isInGit && model.currentBranch == nil && model.folderWarning == nil)
        model.place = .worktree
        #expect(model.branchNote == nil)
        #expect(await model.start())
        #expect(fixture.starter.requests.map(\.worktree) == [nil])
    }

    // MARK: The footer and what can start

    @Test func withoutTmuxItCannotStart() async throws {
        fixture.live = [try fixture.folder("Workdeck", minutesAgo: 1)]
        fixture.isTmuxAvailable = false
        let model = await fixture.model()
        #expect(!model.canStart)
        #expect(model.footer == "Needs tmux: brew install tmux")
        #expect(await !model.start())
        #expect(fixture.starter.requests.isEmpty)
    }

    @Test func withoutAProjectItCannotStart() async {
        let model = await fixture.model()
        #expect(model.projects.isEmpty && model.project == nil && !model.canStart)
        #expect(await !model.start())
    }

    @Test func footers() async throws {
        fixture.live = [try fixture.folder("Workdeck", minutesAgo: 1)]
        let model = await fixture.model(target: .slot(2))
        #expect(model.footer == "Opens in pane 3.")
        #expect(fixture.panesAsked.allSatisfy { $0 == .slot(2) })
        fixture.pane = NewChatPane(number: 3, replaces: "landing › Hero variants")
        #expect(model.footer == "Opens in pane 3 (replaces landing › Hero variants, which keeps running).")
        fixture.pane = nil
        #expect(model.footer == "Opens in Terminal.")
    }

    /// Start waits for git and for the project's Default Account, unless an account is picked by hand or none is needed.
    @Test func startWaitsForGitAndTheDefaultAccount() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        let (git, account) = (TestGate(), TestGate())
        fixture.git.stateGate = { _ in await git.wait() }
        fixture.defaultAccountGate = { _ in await account.wait() }
        let model = NewChatModel(sources: fixture.sources, project: folder.path, target: .free)
        #expect(model.isReadingProject && !model.canStart)
        model.agent = .codex
        #expect(model.isReadingProject, "git is still asked")
        git.open()
        #expect(await yields { model.isCheckoutKnown })
        #expect(!model.isReadingProject && model.canStart, "Codex needs no account")
        model.agent = .claudeCode
        #expect(model.isReadingProject && !model.canStart)
        model.account = "work"
        #expect(!model.isReadingProject && model.canStart)
        account.open()
        await model.settle()
        #expect(!model.isReadingProject)
        #expect(await model.start())
        #expect(!model.isReadingProject)

        // Nothing Start waits for: no tmux, no project, no account that is on.
        fixture.isTmuxAvailable = false
        #expect(!NewChatModel(sources: fixture.sources, project: folder.path, target: .free).isReadingProject)
        fixture.isTmuxAvailable = true
        #expect(!NewChatModel(sources: fixture.sources, target: .free).isReadingProject)
        fixture.accounts = []
        let without = await fixture.model(project: folder.path)
        #expect(!without.isReadingProject && !without.canStart)
    }

    /// Git mostly answers at once: the footer says that it is asked only once the wait is a long one, so it does not flash
    /// with every ↑↓. A wait that goes on over the next project is one wait; a press of Start does not wait for it.
    @Test func theFooterSaysReadingOnlyAfterAMoment() async throws {
        fixture.live = try ["one", "two", "three", "four"].enumerated().map { try fixture.folder($1, minutesAgo: Double($0)) }
        let model = await fixture.model()
        let projects = model.projects
        let (gits, pauses) = (TestGates(), TestGates())
        fixture.git.stateGate = { _ in await gits.wait() }
        fixture.readingPause = { await pauses.wait() }
        #expect(!model.saysReadingProject)

        // Git answers before the wait is over: nothing was said, and the end of that wait says nothing of the next project.
        model.pick(projects[1])
        #expect(await yields { gits.count == 1 && pauses.count == 1 })
        #expect(model.isReadingProject && !model.saysReadingProject)
        gits[0].open()
        #expect(await yields { !model.isReadingProject })
        model.pick(projects[2])
        #expect(await yields { gits.count == 2 && pauses.count == 2 })
        pauses[0].open()
        for _ in 0..<20 { await Task.yield() }
        #expect(model.isReadingProject && !model.saysReadingProject, "the last project's wait counted")

        // This one takes long: said, over the next project too while git is still asked, until it answered.
        pauses[1].open()
        #expect(await yields { model.saysReadingProject })
        model.pick(projects[3])
        #expect(model.saysReadingProject)
        #expect(await yields { gits.count == 3 })
        gits[2].open()
        #expect(await yields { !model.saysReadingProject })
        #expect(pauses.count == 2)

        // Start pressed meanwhile: said at once; pressed with nothing to wait for, never.
        model.sayReading()
        #expect(!model.saysReadingProject)
        model.pick(projects[1])
        #expect(!model.saysReadingProject)
        model.sayReading()
        #expect(model.saysReadingProject && !model.canStart)
        #expect(await yields { gits.count == 4 })
        gits.all.forEach { $0.open() }
        #expect(await yields { !model.saysReadingProject })
        model.pick(projects[2])
        #expect(model.isReadingProject && !model.saysReadingProject, "the last project's press counted")
        #expect(await yields { gits.count == 5 })
        gits[4].open()
        pauses.all.forEach { $0.open() }
    }

    /// The pane is kept for the chat from then on, so asking again would name another.
    @Test func theFooterStaysWhileTheChatStarts() async throws {
        fixture.live = [try fixture.folder("Workdeck", minutesAgo: 1)]
        let model = await fixture.model()
        var footer = ""
        fixture.starter.gate = { [fixture] in
            fixture.pane = nil
            footer = model.footer
        }
        fixture.starter.results = [.failure(.notStarted(worktree: nil))]
        #expect(await !model.start())
        #expect(footer == "Opens in pane 3.")
        #expect(model.footer == "Opens in Terminal.")
    }

    /// A large repository's checkout takes minutes: after a moment of it the footer says that it still runs and that the
    /// window can go. Only while git checks out: what comes before and after is over soon.
    @Test func theFooterSaysACheckoutStillRuns() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.checkOut(folder)
        let pauses = TestGates()
        fixture.checkoutPause = { await pauses.wait() }
        for (pane, place) in [(NewChatPane(number: 3, replaces: "api › Fix the limiter"), "pane 3"), (nil, "Terminal")] {
            fixture.pane = pane
            let model = await fixture.model(project: folder.path)
            let footer = model.footer
            let gate = TestGate()
            fixture.starter.steps = [.paneKept(baseName: "n"), .checkout(isRunning: true)]
            fixture.starter.gate = { await gate.wait() }
            let begun = pauses.count
            Task.immediate { await model.start() }
            try #require(await yields { pauses.count == begun + 1 })
            #expect(model.isStarting && model.startingChat == "n" && model.footer == footer)
            // Another chat's pane by now: the one said is the one kept.
            fixture.pane = NewChatPane(number: 1, replaces: nil)
            pauses[begun].open()
            #expect(await yields { model.footer != footer })
            #expect(model.footer == "Still checking out the worktree. Closing the window lets it finish; the chat then starts in \(place).")
            gate.open()
            #expect(await yields { !model.isStarting })
            #expect(model.startingChat == nil)
        }

        // Done before the moment was over: its end says nothing of what comes next.
        let model = await fixture.model(project: folder.path)
        let gate = TestGate()
        fixture.starter.steps = [.checkout(isRunning: true), .checkout(isRunning: false)]
        fixture.starter.gate = { await gate.wait() }
        Task.immediate { await model.start() }
        try #require(await yields { pauses.count == 3 })
        pauses[2].open()
        for _ in 0..<20 { await Task.yield() }
        #expect(model.isStarting && model.footer == "Opens in pane 1.")
        gate.open()
        #expect(await yields { !model.isStarting })
    }

    // MARK: The start

    @Test func twoStartsAreOne() async throws {
        fixture.live = [try fixture.folder("Workdeck", minutesAgo: 1)]
        let model = await fixture.model()
        let gate = TestGate()
        fixture.starter.gate = { await gate.wait() }
        let first = Task { await model.start() }
        let second = Task { await model.start() }
        while fixture.starter.requests.isEmpty { await Task.yield() }
        #expect(model.isStarting && !model.canStart)
        gate.open()
        #expect(await first.value)
        #expect(await second.value)
        // The card is on its way out: a third press is the same chat too.
        #expect(await model.start())
        #expect(fixture.starter.requests.count == 1)
        #expect(!model.isStarting && !model.canStart)
    }

    /// What the card said as Start was pressed is what starts, whatever comes right after it.
    @Test func theChatIsTheOneTheCardShowedAtStart() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.live = [try fixture.folder("landing", minutesAgo: 0)]
        fixture.checkOut(folder)
        let model = await fixture.model(project: folder.path)
        model.message = "Review"
        let other = try #require(model.projects.last)
        // Queued before the start's own task.
        Task {
            model.message = "Something else"
            model.agent = .codex
            model.pick(other)
        }
        #expect(await model.start())
        #expect(fixture.starter.requests == [
            NewChatRequest(folder: URL(filePath: folder.path), agent: .claudeCode, account: "main", message: "Review",
                           worktree: nil, target: .free),
        ])
    }

    /// Until the start is over the card stays as it was, so an error and a made worktree are about what it shows.
    @Test func nothingChangesWhileTheChatStarts() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.live = [try fixture.folder("landing", minutesAgo: 0)]
        fixture.checkOut(folder)
        let model = await fixture.model(project: folder.path)
        model.message = "Review"
        model.place = .worktree
        fixture.starter.results = [.failure(.noWorktree(GitError(message: "fatal: disk full")))]
        fixture.starter.gate = { [fixture] in
            model.message = "Something else"
            model.agent = .codex
            model.account = "work"
            model.place = .folder
            model.branchPick = .existing("main")
            model.baseBranch = "main"
            model.branchName = "other"
            model.pick(NewChatProject(path: fixture.live[0].path))
            model.pick(folder: fixture.root)
        }
        #expect(await !model.start())
        #expect(model.message == "Review" && model.agent == .claudeCode && model.account == "main")
        #expect(model.project?.path == folder.path && model.projects.map(\.name) == ["Workdeck", "landing"])
        #expect(model.place == .worktree && model.branchPick == .new && model.baseBranch == nil && model.branchName == "review")
        #expect(model.error == "fatal: disk full")
        // Over, it can be changed again.
        model.agent = .codex
        model.message = "Something else"
        #expect(model.agent == .codex && model.message == "Something else" && model.error == nil)
    }

    /// The window closed and dropped the card, whose task was cancelled with it: the start goes on.
    @Test func aStartOutlivesItsCard() async throws {
        fixture.live = [try fixture.folder("Workdeck", minutesAgo: 1)]
        let gate = TestGate()
        var ends: [Bool] = []
        fixture.starter.gate = {
            await gate.wait()
            ends.append(Task.isCancelled)
        }
        var model: NewChatModel? = await fixture.model()
        weak let dropped = model
        let card = Task { [model] in await model?.start() }
        while fixture.starter.requests.isEmpty { await Task.yield() }
        model = nil
        card.cancel()
        gate.open()
        #expect(await card.value == true)
        #expect(ends == [false])
        for _ in 0..<1000 where dropped != nil { await Task.yield() }
        #expect(dropped == nil)
    }

    @Test func aFailedStartLosesNothing() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.checkOut(folder)
        let model = await fixture.model(project: folder.path)
        model.message = "Review the feed"
        model.place = .worktree
        fixture.starter.results = [.failure(.noWorktree(GitError(message: "fatal: disk full")))]
        #expect(await !model.start())
        #expect(model.error == "fatal: disk full")
        #expect(model.message == "Review the feed" && model.place == .worktree && model.branchName == "review-the-feed")
        #expect(!model.isStarting && model.canStart)
        // The next try says nothing of the last one.
        fixture.starter.gate = { #expect(model.error == nil) }
        #expect(await model.start())
        #expect(fixture.starter.requests.count == 2)
    }

    /// The error is about what was picked then.
    @Test func anotherPickClearsTheError() async throws {
        fixture.live = [try fixture.folder("Workdeck", minutesAgo: 1), try fixture.folder("landing", minutesAgo: 2)]
        let model = await fixture.model()
        fixture.starter.results = [.failure(.folderMissing), .failure(.accountMissing("main"))]
        #expect(await !model.start())
        #expect(model.error == "This project's folder no longer exists.")
        model.message = "Hi"
        #expect(model.error != nil)
        model.pick(try #require(model.projects.last))
        #expect(model.error == nil)
        await model.settle()
        #expect(await !model.start())
        model.account = "work"
        #expect(model.error == nil)
    }

    /// Never by itself, not even as the project's Default Account; by hand it can be, and Claude Code asks for its sign-in.
    @Test func aSignedOutAccountIsPickedByHandOnly() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.live = [folder]
        fixture.accounts[0].isSignedIn = false
        fixture.defaultAccounts = [folder.path: "main"]
        let model = await fixture.model()
        #expect(model.account == "work")
        fixture.accounts[1].isSignedIn = false
        #expect(model.account == nil && !model.canStart && !model.isReadingProject)
        model.account = "main"
        #expect(model.account == "main" && model.canStart)
        #expect(await model.start())
        #expect(fixture.starter.requests.map(\.account) == ["main"])
    }

    /// The worktree is there already, on its branch: another try opens the chat in it, and neither fails on the name nor
    /// makes another.
    @Test(arguments: [true, false]) func aMadeWorktreesBranchIsPicked(isTyped: Bool) async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.checkOut(folder)
        let model = await fixture.model(project: folder.path)
        model.message = "Review"
        model.place = .worktree
        if isTyped { model.branchName = "mine" }
        let branch = isTyped ? "mine" : "review"
        let made = URL(filePath: try fixture.folder("Workdeck/.claude/worktrees/" + branch, minutesAgo: 0).path)
        let error = isTyped ? ChatStartError.notStarted(worktree: made) : .startUnknown(.claudeCode, worktree: made)
        fixture.starter.results = [.failure(error), .failure(error)]
        fixture.starter.gate = { [fixture] in fixture.git.branchList = [GitBranch(name: branch, worktree: made)] }
        #expect(await !model.start())
        #expect(model.error == error.message && model.error?.contains(made.path) == true)
        #expect(model.place == .worktree && model.branchPick == .existing(branch) && model.canStart)
        #expect(model.branchNote?.text == "This branch already has a worktree: the chat opens there.")
        model.message = "Review it"
        #expect(await !model.start())
        #expect(await model.start())
        #expect(fixture.starter.requests.map(\.worktree) == [.new(branch: branch, from: "main"), .existing(branch: branch), .existing(branch: branch)])
        #expect(fixture.starter.requests.allSatisfy { $0.folder.path == folder.path })
        #expect(fixture.starter.requests.last?.message == "Review it")
    }

    /// Git can take its time to list the branches again; the card says at once what went wrong, and that the worktree is
    /// there.
    @Test func theErrorDoesNotWaitForTheBranches() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.checkOut(folder)
        fixture.git.branchList = [GitBranch(name: "main")]
        let model = await fixture.model(project: folder.path)
        model.place = .worktree
        model.branchName = "mine"
        await model.settle()
        // The list was open: git is slow with that reading too.
        let gates = TestGates()
        fixture.git.branchesGate = { _ in await gates.wait() }
        model.readBranches()
        #expect(await yields { gates.count == 1 })
        fixture.starter.results = [.failure(.notStarted(worktree: URL(filePath: folder.path + "/.claude/worktrees/mine")))]
        let start = Task { await model.start() }
        #expect(await yields { model.error != nil && !model.isStarting })
        #expect(model.branchPick == .existing("mine") && model.canStart)
        #expect(model.branchNote?.text == "This branch already has a worktree: the chat opens there.")
        fixture.git.branchList?.append(GitBranch(name: "another"))
        #expect(await yields { gates.count == 2 })
        gates[1].open()
        #expect(await !start.value)
        #expect(await yields { model.branches.map(\.name) == ["main", "another"] }, "they were not read again")
        // What was asked for earlier and comes later is not what git says now.
        fixture.git.branchList = [GitBranch(name: "main")]
        gates[0].open()
        await model.settle()
        #expect(model.branches.map(\.name) == ["main", "another"])
    }

    @Test func descriptionsLeaveTextOut() async throws {
        let folder = try fixture.folder("secret-folder", minutesAgo: 1)
        fixture.checkOut(folder, branch: "secret-current")
        let model = await fixture.model(project: folder.path)
        model.message = "secret message"
        model.branchName = "secret-branch"
        let place = LiveChatPlace(folder: folder, name: "secret title")
        for value in [model, NewChatPane(number: 1, replaces: "secret › title"), BranchPick.existing("secret-branch"), place] as [Any] {
            var dumped = ""
            dump(value, to: &dumped)
            for text in ["\(value)", String(reflecting: value), dumped] { #expect(!text.contains("secret"), "\(text)") }
        }
    }

    // MARK: With Control Room

    private func session(_ id: String, _ folder: String, _ status: SessionStatus = .idle, minutesAgo: TimeInterval = 0) -> ClaudeSession {
        let time = fixedNow.addingTimeInterval(-minutesAgo * 60)
        return ClaudeSession(id: id, cwd: folder, status: status, since: time, lastEventAt: time)
    }

    /// The grid makes the card's model: the project of a repository's header is its newest live chat's folder, else the
    /// one of the chat in the pane with the keyboard; the pane is told as the card says it.
    @Test func theGridKnowsTheProjectAndThePane() async throws {
        let room = ControlRoomFixture()
        room.lists.claude = [
            session("a", "/p/old/Workdeck", minutesAgo: 9), session("b", "/p/Workdeck/.claude/worktrees/review", minutesAgo: 5),
            session("c", "/p/landing", .waiting), session("w", "/p/Workdeck", minutesAgo: 7),
        ]
        await room.source.setTitle("Hero variants", for: "c")
        room.tmux.names = ["a": "a", "c": "c"]
        let controller = room.makeController()
        let grid = room.makeGrid(for: controller)
        #expect(grid.newChat() == nil, "nothing to start with")
        grid.newChatSources = { [fixture] in fixture.sources }
        grid.setLayout(.twoByOne)
        controller.isOpen = true
        await controller.settle()

        #expect(controller.liveChatPlaces.map(\.folder.path)
            == ["/p/landing", "/p/Workdeck/.claude/worktrees/review", "/p/Workdeck", "/p/old/Workdeck"])
        #expect(controller.liveChatPlaces.map(\.name) == ["Hero variants", nil, nil, nil])
        #expect(grid.newChat(project: "Workdeck")?.project?.path == "/p/Workdeck")
        #expect(grid.newChat()?.project == nil)
        let shown = try #require(grid.grid.slot(of: "c"))
        grid.keyboardSlot = shown
        #expect(grid.newChat()?.project?.path == "/p/landing")
        // A header's last chat just ended: its name still says which project it was, not the pane with the keyboard.
        fixture.live = [try fixture.folder("landing", minutesAgo: 0)]
        fixture.chats = [try fixture.folder("older/gone", minutesAgo: 9), try fixture.folder("gone", minutesAgo: 5)]
        let named = try #require(grid.newChat(project: "gone"))
        #expect(named.project == nil)
        await named.settle()
        #expect(named.project?.path == fixture.chats[1].path)
        let unknown = try #require(grid.newChat(project: "never"))
        await unknown.settle()
        #expect(unknown.project?.name == "landing")
        #expect(grid.newChat(target: .slot(shown))?.target == .slot(shown))

        #expect(grid.newChatPane(for: .slot(shown)) == NewChatPane(number: shown + 1, replaces: "landing › Hero variants"))
        let other = try #require(grid.grid.slot(of: "a"))
        #expect(grid.newChatPane(for: .free) == NewChatPane(number: other + 1, replaces: "Workdeck › new chat"))
        grid.clear(other)
        #expect(grid.newChatPane(for: .slot(other)) == NewChatPane(number: other + 1, replaces: nil))
        controller.isOpen = false
    }

    /// The window closes while git still checks out: the checkout runs to its end, and the chat starts in the pane its card
    /// named, where the next opening shows it.
    @Test func aCheckoutOutlivesTheWindow() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        fixture.checkOut(folder)
        fixture.live = [folder]
        let room = ControlRoomFixture()
        room.lists.claude = [session("a", folder.path)]
        room.tmux.names = ["a": "a"]
        let controller = room.makeController()
        let grid = room.makeGrid(for: controller)
        grid.setLayout(.twoByOne)
        grid.isKeyWindow = { true }
        controller.isOpen = true
        await controller.settle()
        room.tmux.showsInControlRoom = { grid.show(session: $0, isNew: $1) }
        let starter = ChatStarter(tmux: room.tmux, git: fixture.git, panes: grid,
                                  accounts: { [.main(home: URL(filePath: "/Users/test"))] }, codexBinary: { nil }, log: { _ in })
        grid.newChatSources = { [fixture] in
            var sources = fixture.sources
            sources.starter = starter
            sources.pane = { grid.newChatPane(for: $0) }
            return sources
        }
        #expect(grid.openNewChat())
        var card: NewChatModel?
        if case let .newChat(model) = grid.dialogs.open { card = model }
        weak let model = card
        await model?.settle()
        model?.place = .worktree
        await model?.settle()
        #expect(model?.footer == "Opens in pane 2.")
        let gate = TestGate()
        fixture.git.addGate = { await gate.wait() }
        // As the card's button does it: the window drops the card, and only the start holds its model then.
        Task.immediate { [weak model] in await model?.start() }
        card = nil
        let git = fixture.git
        #expect(await yields { !git.added.isEmpty })
        controller.isOpen = false
        #expect(grid.dialogs.open == nil && room.tmux.runs.isEmpty)
        gate.open()
        #expect(await yields { !room.tmux.started.isEmpty && model == nil })
        #expect(room.tmux.runs.count == 1 && room.tmux.openedInTerminal.isEmpty)
        controller.isOpen = true
        await controller.settle()
        #expect(grid.grid.session(in: 1) == room.tmux.started.first && !grid.isPinned(1) && grid.focusRequest == nil)
        controller.isOpen = false
    }

    /// From the card to the pane: the model, the starter, the grid and a tmux that starts nothing.
    @Test func aStartedChatIsInItsPane() async throws {
        let folder = try fixture.folder("Workdeck", minutesAgo: 1)
        let room = ControlRoomFixture()
        room.lists.claude = [session("a", folder.path), session("b", folder.path)]
        room.tmux.names = ["a": "a", "b": "b"]
        let controller = room.makeController()
        let grid = room.makeGrid(for: controller)
        grid.setLayout(.twoByOne)
        controller.isOpen = true
        await controller.settle()
        room.tmux.showsInControlRoom = { grid.show(session: $0, isNew: $1) }
        let starter = ChatStarter(tmux: room.tmux, git: fixture.git, panes: grid,
                                  accounts: { [.main(home: URL(filePath: "/Users/test"))] }, codexBinary: { nil }, log: { _ in })
        var sources = fixture.sources
        sources.starter = starter
        sources.pane = { grid.newChatPane(for: $0) }
        let displaced = grid.grid.session(in: 1)
        let model = NewChatModel(sources: sources, project: folder.path, target: .slot(1))
        await model.settle()
        #expect(model.footer == "Opens in pane 2 (replaces Workdeck › new chat, which keeps running).")
        #expect(await model.start())
        let name = try #require(room.tmux.runs.first?.baseName)
        #expect(grid.grid.session(in: 1) == name)
        #expect(displaced != nil && room.tmux.openedInTerminal.isEmpty && room.tmux.endRequests.isEmpty)

        // With no pane for it the chat opens in Terminal, as the footer says.
        for slot in 0...1 where !grid.isPinned(slot) { grid.togglePin(slot) }
        let late = NewChatModel(sources: sources, project: folder.path, target: .free)
        await late.settle()
        #expect(late.footer == "Opens in Terminal.")
        #expect(await late.start())
        #expect(room.tmux.openedInTerminal.count == 1)
        controller.isOpen = false
    }
}

/// Holds whoever waits until it is opened.
@MainActor
final class TestGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

/// A gate of its own for each call, in their order.
@MainActor
final class TestGates {
    private(set) var all: [TestGate] = []

    var count: Int { all.count }

    subscript(index: Int) -> TestGate { all[index] }

    func wait() async {
        let gate = TestGate()
        all.append(gate)
        await gate.wait()
    }
}

/// Lets the main actor's tasks run until `condition` holds; `false` when it does not within 5 s of the test's own time
/// (`OwnTime`).
@MainActor
func yields(until condition: () -> Bool) async -> Bool {
    var time = OwnTime(.seconds(5))
    while !condition() {
        guard time.isLeft() else { return false }
        await Task.yield()
    }
    return true
}

/// The installed agents' versions, for the card's Agent row: made-up binaries, no process.
struct AgentVersionTests {
    private let binary = URL(filePath: "/opt/homebrew/bin/claude")

    @Test(arguments: [
        ("2.1.354 (Claude Code)\n", "2.1.354"), ("codex-cli 0.98.0\n", "0.98.0"), ("codex-cli 1.2.0-alpha.3", "1.2.0-alpha.3"),
        ("", nil), ("env: node: No such file or directory", nil), ("claude 2", nil),
    ] as [(String, String?)])
    func theVersionIsTheFirstDottedNumber(output: String, version: String?) async {
        let runner = FakeProcessRunner(ProcessResult(exitCode: 0, stdout: Data(output.utf8), timedOut: false))
        #expect(await AgentVersion.read(binary, runner: runner) == version)
        #expect(runner.lastCall?.0 == binary && runner.lastCall?.1 == ["--version"])
    }

    @Test func aFailureHasNoVersion() async {
        for result in [ProcessResult(exitCode: 1, stdout: Data("2.1.3".utf8), timedOut: false),
                       ProcessResult(exitCode: 0, stdout: Data("2.1.3".utf8), timedOut: true)] {
            #expect(await AgentVersion.read(binary, runner: FakeProcessRunner(result)) == nil)
        }
        #expect(await AgentVersion.read(nil, runner: FakeProcessRunner(ProcessResult(exitCode: 0, stdout: Data(), timedOut: false))) == nil)
    }

    @Test func claudeIsFoundWhereItsInstallersPutIt() {
        let home = URL(filePath: "/Users/test")
        #expect(AgentVersion.claude(home: home) { $0 == "/Users/test/.local/bin/claude" }?.path == "/Users/test/.local/bin/claude")
        #expect(AgentVersion.claude(home: home) { $0.hasSuffix("/claude") }?.path == "/Users/test/.local/bin/claude")
        #expect(AgentVersion.claude(home: home) { $0 == "/opt/homebrew/bin/claude" }?.path == "/opt/homebrew/bin/claude")
        #expect(AgentVersion.claude(home: home) { _ in false } == nil)
    }
}
