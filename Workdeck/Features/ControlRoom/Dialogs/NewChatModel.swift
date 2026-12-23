import Foundation
import Observation

/// Where a new chat works in a repository.
nonisolated enum ChatPlace: Equatable, Sendable {
    /// The project folder, its files as they are.
    case folder
    /// A worktree, on the branch picked under it.
    case worktree
}

/// The branch of a new chat's worktree. A name is for display and git only; the descriptions leave it out.
nonisolated enum BranchPick: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// One made for it, named in the card.
    case new
    case existing(String)

    /// `nil` for a new one.
    var name: String? {
        if case let .existing(name) = self { name } else { nil }
    }

    var description: String { self == .new ? "new" : "existing" }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .enum) }
}

/// Where a live chat works, and its title when it has one. Display-only: the descriptions leave them out.
nonisolated struct LiveChatPlace: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    var folder: FolderCandidate
    var name: String?

    var description: String { "LiveChatPlace" }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// A row of the card's projects: a folder agents ran in, a repository for the chats in its worktrees.
nonisolated struct NewChatProject: Equatable, Sendable, Identifiable {
    var path: String

    var id: String { path }
    var name: String { URL(filePath: path).lastPathComponent }

    /// A row per project, newest first, for the folders that exist. Checks the disk: call it off the main actor.
    static func all(in folders: [FolderCandidate]) -> [NewChatProject] {
        let projects = folders.map { FolderCandidate(path: ProjectFolder.repositoryPath(of: $0.path), lastUsed: $0.lastUsed) }
        var seen: Set<String> = []
        return projects.sorted { $0.lastUsed != $1.lastUsed ? $0.lastUsed > $1.lastUsed : $0.path < $1.path }
            .filter { !$0.path.isEmpty && seen.insert($0.path).inserted && ChatStarter.isFolder(URL(filePath: $0.path)) }
            .map { NewChatProject(path: $0.path) }
    }
}

/// Whether a new chat can be Codex's, as the quick notes offer it.
nonisolated enum CodexOffer: Equatable, Sendable {
    case offered
    /// Workdeck's Codex tool is off.
    case off
    case notInstalled

    init(isInstalled: Bool, isOn: Bool) {
        self = !isInstalled ? .notInstalled : isOn ? .offered : .off
    }
}

/// The pane a new chat goes to, as the card's footer says it. The replaced chat's title is display-only: the
/// descriptions leave it out.
nonisolated struct NewChatPane: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    var number: Int
    /// The running chat it shows now, "landing › Hero variants"; it leaves the pane and keeps running.
    var replaces: String?

    var description: String { "NewChatPane(\(number))" }
    var customMirror: Mirror { Mirror(self, children: ["number": number], displayStyle: .struct) }
}

/// What the New chat card reads and asks for; the app's own, or a test's.
@MainActor
struct NewChatSources {
    /// Where the live chats work, by their last activity.
    var liveChats: () -> [LiveChatPlace]
    /// Where the chats on disk ran, once they are read.
    var chatFolders: () async -> [FolderCandidate]
    /// The Default Account of the project in a folder, while it is on.
    var defaultAccount: (URL) async -> String?
    /// The accounts that are on, with their limits.
    var accounts: () -> [AccountUsage]
    var now: () -> Date
    var codex: () -> CodexOffer
    var version: (AgentKind) async -> String?
    var isTmuxAvailable: () -> Bool
    var liveChatCount: () -> Int
    /// The pane a chat started now would go to; `nil`: it opens in Terminal.
    var pane: (PaneTarget) -> NewChatPane?
    var git: any GitCheckouts
    var starter: any ChatStarting
    /// How long a project is read before the footer says so.
    var readingPause: () async -> Void = { try? await Task.sleep(for: .seconds(0.3)) }
    /// How long git checks out a new worktree before the footer says that it still does.
    var checkoutPause: () async -> Void = { try? await Task.sleep(for: .seconds(5)) }
}

/// The New chat card (dialogs spec §4, past chats spec §5): the project, the agent, the account, where the chat works and
/// the first message, what is picked at first, and the start. Everything typed is in memory only, while the card is open;
/// the descriptions leave it out. A start runs to its end even when the card goes away meanwhile, and until then nothing
/// here can be changed: what it says of its end is about what the card shows.
@MainActor @Observable
final class NewChatModel: CustomStringConvertible, CustomReflectable {
    // MARK: The project

    /// Narrows `shownProjects`.
    var query = ""
    private(set) var project: NewChatProject?
    /// The chats on disk are being read: more projects may come.
    private(set) var isReadingProjects = true
    private var readProjects: [NewChatProject] = []
    /// Picked without being known as an agent's: the one the card was opened from, and chosen folders.
    private var addedProjects: [NewChatProject] = []

    /// The folders agents ran in, newest first, after those added by hand.
    var projects: [NewChatProject] {
        addedProjects.filter { !readProjects.contains($0) } + readProjects
    }

    /// `projects` with every word of `query` in the name or the path, the home folder's `~` included.
    var shownProjects: [NewChatProject] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return projects.filter { project in
            words.allSatisfy {
                project.path.localizedStandardContains($0) || PathText.abbreviated(project.path).localizedStandardContains($0)
            }
        }
    }

    func pick(_ project: NewChatProject) {
        guard !isStarting, project != self.project else { return }
        // Picked before the last one was read, it goes on with that one's wait.
        let wasReading = isReadingProject
        self.project = project
        error = nil
        // The checkout is another one: what was picked for the last says nothing about it.
        (pickedPlace, pickedBranch, pickedBase) = (.folder, .new, nil)
        (branches, areBranchesRead, worktreeChats) = ([], nil, [:])
        readProject()
        if !wasReading { countReading() }
    }

    /// "Choose a folder…": as chosen, a worktree too.
    func pick(folder: URL) {
        guard !isStarting else { return }
        let project = NewChatProject(path: folder.standardizedFileURL.path)
        query = ""
        if !projects.contains(project) { addedProjects.insert(project, at: 0) }
        pick(project)
    }

    // MARK: The agent and the account

    var agent: AgentKind {
        get { pickedAgent }
        set {
            guard !isStarting, newValue != pickedAgent else { return }
            pickedAgent = newValue
            error = nil
        }
    }
    private var pickedAgent = AgentKind.claudeCode
    let codex: CodexOffer
    /// Why Codex's card is dimmed.
    var codexNote: String? {
        switch codex {
        case .offered: nil
        case .off: ControlRoomText.newChatCodexOff
        case .notInstalled: ControlRoomText.newChatCodexNotInstalled
        }
    }
    /// Each agent's version once read.
    private(set) var versions: [AgentKind: String] = [:]
    /// The live chats on this Mac.
    var liveChatCount: Int { sources.liveChatCount() }

    /// The accounts that are on; none with Codex.
    var accounts: [AccountChoice] {
        agent == .claudeCode ? AccountChoice.all(accounts: sources.accounts(), now: sources.now()) : []
    }

    /// What the accounts' resets count from.
    var now: Date { sources.now() }

    /// In place of the accounts.
    var accountNote: String? { agent == .codex ? ControlRoomText.newChatCodexAccount : nil }

    /// The one picked, while it is on; else the project's Default Account, else the one with the most left, neither while
    /// nobody is signed in to it. `nil` until the project's is known, so the pick does not jump, when there is none, and
    /// with Codex.
    var account: String? {
        get {
            let accounts = accounts
            if let pickedAccount, accounts.contains(where: { $0.name == pickedAccount }) { return pickedAccount }
            guard let projectAccount else { return nil }
            if let name = projectAccount.name, accounts.contains(where: { $0.name == name && $0.isSignedIn }) { return name }
            return AccountChoice.firstPick(in: accounts)
        }
        set {
            guard !isStarting else { return }
            pickedAccount = newValue
            error = nil
        }
    }

    private var pickedAccount: String?
    /// The project's Default Account, once asked for.
    private var projectAccount: ProjectAccount?

    private struct ProjectAccount {
        var name: String?
    }

    // MARK: Where it works

    /// The project's checkout, once git told; a change of the project forgets it.
    private var checkout: Checkout?

    /// Outside git there is nothing to choose.
    var isInGit: Bool { checkout?.state != nil }
    /// Git told about the project just picked: until then `isInGit` says nothing of it.
    var isCheckoutKnown: Bool { checkout != nil }
    /// The branch that is open in the project folder, as git lists it once the branches are read: `HEAD` can have its name
    /// in other letters on a Mac. `nil` on a detached `HEAD`.
    var currentBranch: String? {
        guard let state = checkout?.state else { return nil }
        return branches.first { $0.worktree?.path == state.root.path }?.name ?? state.branch
    }

    /// The project folder at first, whoever else works there: `folderWarning` says so.
    var place: ChatPlace {
        get { pickedPlace }
        set {
            guard !isStarting, newValue != pickedPlace else { return }
            pickedPlace = newValue
            error = nil
            if newValue == .worktree { readBranches() }
        }
    }

    /// Under the picked project folder: other live chats work there too.
    var folderWarning: String? {
        guard isInGit, place == .folder, let checkout else { return nil }
        return ControlRoomText.newChatShared(checkout.chats.map(\.name), in: "folder")
    }

    /// The worktree's branch: a new one at first.
    var branchPick: BranchPick {
        get { pickedBranch }
        set {
            guard !isStarting, newValue != pickedBranch else { return }
            pickedBranch = newValue
            error = nil
        }
    }

    /// The new branch's name: from the first message, with a number when it exists, until one is typed.
    var branchName: String {
        get { typedBranch ?? GitCheckout.freeName(for: suggestedBranch, branches: branches.map(\.name)) }
        set {
            guard !isStarting, newValue != branchName else { return }
            typedBranch = newValue
            error = nil
        }
    }

    /// The branch whose last commit the new one starts at; `nil`: the current one.
    var baseBranch: String? {
        get { pickedBase }
        set {
            guard !isStarting, newValue != pickedBase else { return }
            pickedBase = newValue
            error = nil
        }
    }

    /// The local branches, newest commit first, as last read.
    private(set) var branches: [GitBranch] = []
    /// Whether git could list them the last time; `nil` until it answers.
    private(set) var areBranchesRead: Bool?

    /// Under the branch: where a new one starts or why its name cannot be used, or where the chat works on one that exists.
    var branchNote: (text: String, isWarning: Bool)? {
        guard isInGit, place == .worktree else { return nil }
        switch branchPick {
        case .new:
            if let takenBranch { return (ControlRoomText.newChatBranchExists(takenBranch), true) }
            let start = ControlRoomText.newChatBranchStart(
                from: baseBranch ?? currentBranch, isCurrent: baseBranch == nil || baseBranch == currentBranch
            )
            return (start, false)
        case let .existing(name):
            let branch = branches.first { $0.name == name }
            // No longer to be picked, since a folder has it, its worktree is gone or it is: the list says which, and Start
            // why not.
            if branch == nil, areBranchesRead != nil { return nil }
            if let branch, name == currentBranch || branch.isInMainFolder || branch.isWorktreeMissing { return nil }
            if let warning = ControlRoomText.newChatShared(worktreeChats[name, default: []].map(\.name), in: "worktree") { return (warning, true) }
            return (branch?.worktree != nil ? ControlRoomText.newChatOpensWorktree : ControlRoomText.newChatMakesWorktree, false)
        }
    }

    private var pickedPlace = ChatPlace.folder
    private var pickedBranch = BranchPick.new
    private var pickedBase: String?
    private var typedBranch: String?
    /// The live chats that work in the worktree of a branch that can be picked, by the branch.
    private var worktreeChats: [String: [LiveChatPlace]] = [:]
    /// The readings of the branches, counted: one asked for before what is shown was known comes too late.
    @ObservationIgnored private var lastReading = 0
    @ObservationIgnored private var shownReading = 0

    private var suggestedBranch: String {
        let name = GitCheckout.suggestedBranch(from: message)
        return name.isEmpty ? "new-chat" : name
    }

    /// What is typed without the spaces around it, else the suggestion before git numbers it.
    private var wantedBranch: String {
        typedBranch?.trimmingCharacters(in: .whitespaces) ?? suggestedBranch
    }

    /// The branch that has the typed name already, in any letter case, as git's files have it.
    private var takenBranch: String? {
        guard typedBranch != nil else { return nil }
        let name = wantedBranch.lowercased()
        return branches.first { $0.name.lowercased() == name }?.name
    }

    /// The branch a new one starts at, by name: the folder can be on another one, or in the middle of a rebase, when git's
    /// turn comes. `nil` where the card names none that is there: on a detached `HEAD`, and on a branch without a commit once
    /// the branches are read (before that git says so).
    private var startBranch: String? {
        let hasNoCommit = areBranchesRead == true && !branches.contains { $0.name == currentBranch }
        return baseBranch ?? (hasNoCommit ? nil : currentBranch)
    }

    /// What is asked of git; `nil`: the chat works in the project folder.
    private var worktree: ChatWorktree? {
        guard isInGit, place == .worktree else { return nil }
        return switch branchPick {
        case .new: .new(branch: wantedBranch, from: startBranch)
        case let .existing(name): .existing(branch: name)
        }
    }

    // MARK: The message and the start

    /// The agent's first prompt; optional.
    var message: String {
        get { typedMessage }
        set {
            guard !isStarting else { return }
            typedMessage = newValue
        }
    }
    private var typedMessage = ""
    let target: PaneTarget
    /// Why the last start came to nothing, until another one or another pick.
    private(set) var error: String?
    private(set) var isStarting = false
    /// The base name of the tmux session of the chat that starts, once its pane is kept: the grid knows the chat's own card
    /// by it.
    private(set) var startingChat: String?

    var canStart: Bool {
        guard project != nil, isTmuxAvailable, checkout != nil, !isStarting, !hasStarted else { return false }
        if case .new? = worktree, wantedBranch.isEmpty || takenBranch != nil { return false }
        return agent == .codex ? codex == .offered : account != nil
    }

    /// Start waits for git or for the Default Account of the project just picked. A press of it meanwhile is not kept: a
    /// chat that starts by itself later would surprise.
    var isReadingProject: Bool {
        guard isTmuxAvailable, project != nil, !isStarting, !hasStarted else { return false }
        return checkout == nil || (agent == .claudeCode && account == nil && projectAccount == nil)
    }

    /// The footer says that the project is being read: once that takes a moment, so it does not flash with every ↑↓, or at
    /// once when Start was pressed meanwhile.
    var saysReadingProject: Bool { isReadingProject && isReadingLong }

    /// Start was pressed before it can: the footer says why now.
    func sayReading() {
        if isReadingProject { isReadingLong = true }
    }

    private var isReadingLong = false
    /// The wait that counts: the end of an earlier one, whose project was read meanwhile, says nothing of the next.
    @ObservationIgnored private var readingWait: UUID?

    /// Counts the wait from here.
    private func countReading() {
        let wait = UUID()
        (readingWait, isReadingLong) = (wait, false)
        Task { [weak self, pause = sources.readingPause] in
            await pause()
            guard let self, readingWait == wait else { return }
            isReadingLong = true
        }
    }

    /// Where the chat opens, or what is missing; while a long checkout runs, that the window can go meanwhile.
    var footer: String {
        guard isTmuxAvailable else { return TmuxSettingText.caption(tmuxAvailable: false) }
        guard let keptPane else { return ControlRoomText.newChatFooter(sources.pane(target)) }
        return isCheckoutLong ? ControlRoomText.newChatCheckout(keptPane.pane) : ControlRoomText.newChatFooter(keptPane.pane)
    }

    private let isTmuxAvailable: Bool
    /// While the chat starts its pane is kept for it, so asking for one would name another.
    private var keptPane: KeptPane?

    private struct KeptPane {
        /// `nil`: it opens in Terminal.
        var pane: NewChatPane?
    }

    /// Git has been checking out the new worktree for a while.
    private var isCheckoutLong = false
    /// The checkout whose wait counts, while it runs.
    @ObservationIgnored private var checkoutWait: UUID?
    private var hasStarted = false
    @ObservationIgnored private var starting: Task<Bool, Never>?
    /// The project the card was opened from, by name, until it is found among those read.
    @ObservationIgnored private let openedName: String?

    @ObservationIgnored private let sources: NewChatSources
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    /// `project`: the folder of the project the card was opened from, picked at first. When only its name is known
    /// (`projectNamed`), the newest of that name is, once the chats on disk are read. Else the newest project.
    init(sources: NewChatSources, project: String? = nil, projectNamed name: String? = nil, target: PaneTarget) {
        self.sources = sources
        self.target = target
        openedName = name
        codex = sources.codex()
        isTmuxAvailable = sources.isTmuxAvailable()
        if let project {
            let project = NewChatProject(path: ProjectFolder.repositoryPath(of: project))
            addedProjects = [project]
            self.project = project
            readProject()
            countReading()
        }
        run { [weak self] in await self?.readFolders() }
        for agent in [AgentKind.claudeCode, .codex] where agent != .codex || codex == .offered {
            run { [weak self] in
                let version = await sources.version(agent)
                self?.versions[agent] = version
            }
        }
    }

    /// Starts the chat and answers whether it runs. One start at a time and one chat from a card: pressed again, it is
    /// the same start. An error stays in `error`, and nothing typed is lost.
    @discardableResult
    func start() async -> Bool {
        if let starting { return await starting.value }
        guard canStart, let project else { return false }
        // As the card shows it now, whatever comes before the task below runs.
        let request = NewChatRequest(folder: URL(filePath: project.path), agent: agent, account: account, message: message,
                                     worktree: worktree, target: target)
        let isSuggested = typedBranch == nil
        keptPane = KeptPane(pane: sources.pane(target))
        isStarting = true
        error = nil
        // Holds the model: the window may close and drop its card meanwhile.
        let task = Task { await startChat(request, isSuggested: isSuggested) }
        starting = task
        return await task.value
    }

    private func startChat(_ request: NewChatRequest, isSuggested: Bool) async -> Bool {
        let failure = await failure(of: request, isSuggested: isSuggested)
        isStarting = false
        keptPane = nil
        startingChat = nil
        guard let failure else {
            hasStarted = true
            return true
        }
        error = failure
        starting = nil
        return false
    }

    /// Asks for the chat; what kept it from starting, in the card's words.
    private func failure(of request: NewChatRequest, isSuggested: Bool) async -> String? {
        var request = request
        if isSuggested, case let .new(name, from)? = request.worktree {
            // Git cannot read a folder that is gone either.
            guard ChatStarter.isFolder(request.folder) else { return ChatStartError.folderMissing.message }
            // Looked up once more: the name may have been taken since.
            guard let free = await sources.git.freeBranch(for: name, in: request.folder) else {
                return ControlRoomText.newChatBranchesUnread
            }
            request.worktree = .new(branch: free, from: from)
        }
        guard case let .failure(error) = await sources.starter.start(request, onStep: { reached($0) }) else { return nil }
        if let made = error.madeWorktree, case let .new(name, _)? = request.worktree {
            // Its worktree is there: another try opens the chat in it.
            branches = [GitBranch(name: name, committedAt: now, worktree: made, isWorktreeMissing: false)] + branches.filter { $0.name != name }
            shownReading = lastReading
            pickedBranch = .existing(name)
        }
        // The branches are others by now: the one just made, or the one that has the typed name. The error does not wait for
        // them.
        if request.worktree != nil { readBranches() }
        return error.message
    }

    /// What the start of the card's chat is at.
    private func reached(_ step: ChatStartStep) {
        switch step {
        case let .paneKept(baseName):
            startingChat = baseName
        case let .checkout(isRunning):
            isCheckoutLong = false
            guard isRunning else { return checkoutWait = nil }
            let wait = UUID()
            checkoutWait = wait
            Task { [weak self, pause = sources.checkoutPause] in
                await pause()
                guard let self, checkoutWait == wait else { return }
                isCheckoutLong = true
            }
        }
    }

    // MARK: Reading

    /// The live chats' folders at once, then those of the chats on disk, which take a moment the first time.
    private func readFolders() async {
        let live = sources.liveChats().map(\.folder)
        await list(live)
        let onDisk = await sources.chatFolders()
        await list(live + onDisk)
        isReadingProjects = false
        if project == nil, let newest = projects.first { pick(newest) }
    }

    private func list(_ folders: [FolderCandidate]) async {
        readProjects = await Self.projects(in: folders)
        guard project == nil else { return }
        if let first = projects.first(where: { openedName == nil || $0.name == openedName }) { pick(first) }
    }

    @concurrent
    private nonisolated static func projects(in folders: [FolderCandidate]) async -> [NewChatProject] {
        NewChatProject.all(in: folders)
    }

    /// Asks git and the Chats window's settings about the project just picked.
    private func readProject() {
        checkout = nil
        projectAccount = nil
        guard let project else { return }
        let (sources, folder) = (sources, URL(filePath: project.path))
        run { [weak self] in
            let checkout = await Self.checkout(of: folder, live: sources.liveChats(), git: sources.git)
            guard let self, self.project == project else { return }
            self.checkout = checkout
        }
        run { [weak self] in
            let name = await sources.defaultAccount(folder)
            guard let self, self.project == project else { return }
            projectAccount = ProjectAccount(name: name)
        }
    }

    private struct Checkout: Sendable {
        /// `nil` outside git.
        var state: GitState?
        /// The live chats that work in it.
        var chats: [LiveChatPlace] = []
    }

    @concurrent
    private nonisolated static func checkout(of folder: URL, live: [LiveChatPlace], git: any GitCheckouts) async -> Checkout {
        guard let state = await git.state(of: folder) else { return Checkout() }
        return Checkout(state: state, chats: await chats(live, in: state.root, git: git))
    }

    /// Those of the `live` chats that are in the checkout at `root`: at its root, or inside it and not in a checkout of
    /// its own there (a worktree, a submodule).
    @concurrent
    private nonisolated static func chats(_ live: [LiveChatPlace], in root: URL, git: any GitCheckouts) async -> [LiveChatPlace] {
        let resolved = { (url: URL) in url.resolvingSymlinksInPath().path }
        let root = resolved(root)
        var inside: Set<String> = []
        for path in Set(live.map(\.folder.path)) {
            let chat = URL(filePath: path)
            let place = resolved(chat)
            if place == root {
                inside.insert(path)
            } else if place.hasPrefix(root + "/"), let own = await git.state(of: chat), resolved(own.root) == root {
                inside.insert(path)
            }
        }
        return live.filter { inside.contains($0.folder.path) }
    }

    /// Asks git for the project's branches, which one the folder is on, and who works in their worktrees: as a worktree is
    /// picked, as their list opens, and after a worktree's start failed. The ones read before stay when git cannot list them.
    func readBranches() {
        run { [weak self] in await self?.loadBranches() }
    }

    private func loadBranches() async {
        guard let project else { return }
        lastReading += 1
        let reading = lastReading
        let read = await Self.branches(in: URL(filePath: project.path), live: sources.liveChats(), git: sources.git)
        guard self.project == project, reading > shownReading else { return }
        areBranchesRead = read != nil
        guard let read else { return }
        shownReading = reading
        (branches, worktreeChats) = (read.branches, read.chats)
        // The folder can have left its branch since it was picked.
        if let state = read.state { checkout?.state = state }
    }

    @concurrent
    private nonisolated static func branches(
        in folder: URL, live: [LiveChatPlace], git: any GitCheckouts
    ) async -> (branches: [GitBranch], state: GitState?, chats: [String: [LiveChatPlace]])? {
        guard let branches = await git.branches(in: folder) else { return nil }
        let state = await git.state(of: folder)
        var found: [String: [LiveChatPlace]] = [:]
        for branch in branches where !branch.isWorktreeMissing && !branch.isInMainFolder {
            guard let worktree = branch.worktree, worktree.path != state?.root.path else { continue }
            found[branch.name] = await chats(live, in: worktree, git: git)
        }
        return (branches, state, found)
    }

    // MARK: Tasks

    private func run(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        tasks[id] = Task { [weak self] in
            await work()
            self?.tasks[id] = nil
        }
    }

    /// Waits for everything being read, the start left out; for tests.
    func settle() async {
        while let task = tasks.values.first {
            await task.value
        }
    }

    nonisolated var description: String { "NewChatModel" }
    nonisolated var customMirror: Mirror { Mirror(self, children: []) }
}
