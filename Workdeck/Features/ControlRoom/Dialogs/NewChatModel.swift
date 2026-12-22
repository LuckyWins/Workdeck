import Foundation
import Observation

/// Where a new chat works in a repository.
nonisolated enum BranchChoice: Equatable, Sendable {
    /// The checkout as it is.
    case current
    /// A new worktree, on the branch named beside it.
    case worktree
}

/// A row of the card's projects: a folder agents ran in, a repository for the chats in its worktrees.
nonisolated struct NewChatProject: Equatable, Sendable, Identifiable {
    var path: String

    var id: String { path }
    var name: String { URL(filePath: path).lastPathComponent }

    /// A row per project, newest first, for the folders that exist. Checks the disk: call it off the main actor.
    static func all(in folders: [FolderCandidate]) -> [NewChatProject] {
        let projects = folders.map { FolderCandidate(path: GitCheckout.repositoryPath(of: $0.path), lastUsed: $0.lastUsed) }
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
    var liveFolders: () -> [FolderCandidate]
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

/// The New chat card (dialogs spec §4): the project, the agent, the account, the branch and the first message, what is
/// picked at first, and the start. Everything typed is in memory only, while the card is open; the descriptions leave it
/// out. A start runs to its end even when the card goes away meanwhile, and until then nothing here can be changed: what
/// it says of its end is about what the card shows.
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
        pickedBranch = nil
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

    // MARK: The branch

    /// The project's checkout, once git told; a change of the project forgets it.
    private var checkout: Checkout?

    /// Outside git there is nothing to choose.
    var hasBranchRow: Bool { checkout?.state != nil }
    /// Git told about the project just picked: until then `hasBranchRow` says nothing of it.
    var isCheckoutKnown: Bool { checkout != nil }
    /// `nil` on a detached `HEAD`.
    var currentBranch: String? { checkout?.state?.branch }

    /// The one picked; else the checkout as it is, or a worktree when another live chat works in it.
    var branch: BranchChoice {
        get { pickedBranch ?? (checkout?.isShared == true ? .worktree : .current) }
        set {
            guard !isStarting else { return }
            pickedBranch = newValue
            error = nil
        }
    }

    /// The new worktree's branch: from the first message, with a number when it exists, until one is typed.
    var branchName: String {
        get {
            if let typedBranch { return typedBranch }
            return nameAnswer.flatMap { $0.question == nameQuestion ? $0.freeName : nil } ?? suggestedBranch
        }
        set {
            guard !isStarting, newValue != branchName else { return }
            typedBranch = newValue
            error = nil
            askAboutName()
        }
    }

    /// Under the worktree choice: what the branch starts from.
    var branchNote: String? {
        guard hasBranchRow, branch == .worktree else { return nil }
        if typedBranch != nil, let nameAnswer, nameAnswer.question == nameQuestion, nameAnswer.exists {
            return ControlRoomText.newChatBranchExists(nameAnswer.question.name)
        }
        return ControlRoomText.newChatBranchStart(from: currentBranch)
    }

    private var pickedBranch: BranchChoice?
    private var typedBranch: String?
    /// What git last said about the name in the field.
    private var nameAnswer: NameAnswer?
    @ObservationIgnored private var isAskingAboutName = false

    // MARK: The message and the start

    /// The agent's first prompt; optional.
    var message: String {
        get { typedMessage }
        set {
            guard !isStarting else { return }
            typedMessage = newValue
            askAboutName()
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
        if hasBranchRow, branch == .worktree, wantedBranch.isEmpty { return false }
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
        guard let place else { return ControlRoomText.newChatFooter(sources.pane(target)) }
        return isCheckoutLong ? ControlRoomText.newChatCheckout(place.pane) : ControlRoomText.newChatFooter(place.pane)
    }

    private let isTmuxAvailable: Bool
    /// While the chat starts its pane is kept for it, so asking for one would name another.
    private var place: Place?

    private struct Place {
        /// `nil`: it opens in Terminal.
        var pane: NewChatPane?
    }

    /// Git has been checking out the new worktree for a while.
    private var isCheckoutLong = false
    /// The checkout whose wait counts, while it runs.
    @ObservationIgnored private var checkoutWait: UUID?
    private var hasStarted = false
    @ObservationIgnored private var starting: Task<Bool, Never>?
    /// A worktree made for a chat that did not start: the next try uses it.
    @ObservationIgnored private var keptWorktree: (project: String, branch: String, folder: URL)?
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
            let project = NewChatProject(path: GitCheckout.repositoryPath(of: project))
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
        let branch = hasBranchRow && branch == .worktree ? wantedBranch : nil
        let kept = keptWorktree.flatMap { $0.project == project.path && $0.branch == branch ? $0.folder : nil }
        let request = NewChatRequest(folder: URL(filePath: project.path), agent: agent, account: account, message: message,
                                     worktreeBranch: branch, madeWorktree: kept, target: target)
        let isSuggested = typedBranch == nil
        place = Place(pane: sources.pane(target))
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
        place = nil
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
        if isSuggested, let name = request.worktreeBranch {
            // Git cannot read a folder that is gone either.
            guard ChatStarter.isFolder(request.folder) else { return ChatStartError.folderMissing.message }
            // Looked up once more: the name may have been taken since.
            guard let free = await sources.git.freeBranch(for: name, in: request.folder) else {
                return ControlRoomText.newChatBranchesUnread
            }
            request.worktreeBranch = free
        }
        guard case let .failure(error) = await sources.starter.start(request, onStep: { reached($0) }) else { return nil }
        if let made = error.madeWorktree, let branch = request.worktreeBranch {
            keptWorktree = (request.folder.path, branch, made)
            // The worktree is on this branch: a new suggestion would not find it.
            typedBranch = branch
            askAboutName()
        }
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
        let live = sources.liveFolders()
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
            let checkout = await Self.checkout(of: folder, live: sources.liveFolders().map(\.path), git: sources.git)
            guard let self, self.project == project else { return }
            self.checkout = checkout
            askAboutName()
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
        /// A live chat works in it.
        var isShared: Bool
    }

    /// The checkout of `folder` and whether one of the `live` folders is in it: at its root, or inside it and not in a
    /// checkout of its own there (a worktree, a submodule).
    @concurrent
    private nonisolated static func checkout(of folder: URL, live: [String], git: any GitCheckouts) async -> Checkout {
        guard let state = await git.state(of: folder) else { return Checkout(state: nil, isShared: false) }
        let resolved = { (url: URL) in url.resolvingSymlinksInPath().path }
        let root = resolved(state.root)
        for path in Set(live) {
            let chat = URL(filePath: path)
            let place = resolved(chat)
            if place == root { return Checkout(state: state, isShared: true) }
            if place.hasPrefix(root + "/"), let own = await git.state(of: chat), resolved(own.root) == root {
                return Checkout(state: state, isShared: true)
            }
        }
        return Checkout(state: state, isShared: false)
    }

    // MARK: The branch's name

    private struct NameQuestion: Equatable {
        var project: String
        var name: String
        var isTyped: Bool
    }

    private struct NameAnswer {
        var question: NameQuestion
        /// For a suggested name: itself, or with a number when it exists.
        var freeName: String?
        /// For a typed one.
        var exists = false
    }

    private var suggestedBranch: String {
        let name = GitCheckout.suggestedBranch(from: message)
        return name.isEmpty ? "new-chat" : name
    }

    /// What is typed without the spaces around it, else the suggestion before git numbers it.
    private var wantedBranch: String {
        typedBranch?.trimmingCharacters(in: .whitespaces) ?? suggestedBranch
    }

    private var nameQuestion: NameQuestion {
        NameQuestion(project: project?.path ?? "", name: wantedBranch, isTyped: typedBranch != nil)
    }

    /// One git call at a time: typing goes on meanwhile, and the newest name is asked about next.
    private func askAboutName() {
        let question = nameQuestion
        guard hasBranchRow, !isAskingAboutName, !question.name.isEmpty, nameAnswer?.question != question else { return }
        isAskingAboutName = true
        run { [weak self, git = sources.git] in
            let folder = URL(filePath: question.project)
            var answer = NameAnswer(question: question)
            if question.isTyped {
                answer.exists = await git.branchExists(question.name, in: folder) == true
            } else {
                answer.freeName = await git.freeBranch(for: question.name, in: folder)
            }
            guard let self else { return }
            nameAnswer = answer
            isAskingAboutName = false
            askAboutName()
        }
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
