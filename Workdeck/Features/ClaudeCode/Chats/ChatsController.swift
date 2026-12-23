import Foundation
import Observation
import OSLog

/// The Chats window: every instance's chats, filtered, with continue, resume and unlink (spec §3.2, §3.3).
@Observable
final class ChatsController {
    enum Period: String, CaseIterable, Identifiable {
        case lastMonth = "Last 30 days"
        case all = "All"

        var id: Self { self }
    }

    typealias Group = ChatGroup

    struct ProjectChip: Equatable, Identifiable {
        /// The project directory name.
        var id: String
        var title: String
        var count: Int
    }

    /// Where a continued chat opens.
    enum Destination: Equatable {
        case terminal
        /// The project in a VS Code window of the target's profile; the chat is picked in Claude's history there.
        case vscode
    }

    struct PendingContinue: Equatable {
        var chat: ChatSummary
        var target: ClaudeInstance
        var hostName: String
        var destination = Destination.terminal
        /// The chat runs in Workdeck's tmux on this Mac: the alert offers to attach to it.
        var inTmux = false
    }

    static let selectedProjectKey = "claudeChats.selectedProject"
    static let selectedAccountKey = "claudeChats.selectedAccount"
    static let defaultAccountsKey = ChatDefaultAccounts.key
    /// A second open of the same chat sooner than this is a double click, not a request: two `claude --resume` would write to one transcript.
    static let repeatOpenInterval: TimeInterval = 2
    /// How long a chat opened in Terminal is given to report before it may be opened again, here or by Control Room.
    static let reportWait: TimeInterval = 30

    var search = ""
    var period = Period.lastMonth
    /// The project directory name of the chip the user picked; `nil` is All. Remembered between launches.
    var selectedProject: String? {
        didSet { defaults.set(selectedProject, forKey: Self.selectedProjectKey) }
    }
    /// The account chip the user picked; `nil` shows every account. Remembered between launches.
    private(set) var selectedAccount: String? {
        didSet { defaults.set(selectedAccount, forKey: Self.selectedAccountKey) }
    }
    /// The account each project opens on without asking: project directory name → instance name (spec §15).
    private(set) var defaultAccounts: [String: String] {
        didSet { defaults.set(defaultAccounts, forKey: Self.defaultAccountsKey) }
    }
    private(set) var chats: [ChatSummary] = []
    private(set) var isLoading = false
    /// A chat that is open now; continuing it waits for the user's answer.
    var pendingContinue: PendingContinue?
    /// A command Terminal could not run, offered for copying.
    var failedCommand: String?
    var actionError: String?
    /// The question before a chat in Workdeck's tmux is ended (end chat spec).
    var pendingEnd: ChatEndQuestion?
    /// Why a chat was not ended.
    var endError: String?

    @ObservationIgnored let instances: ClaudeInstancesController
    @ObservationIgnored private let index: ChatIndex
    @ObservationIgnored private let launcher: any TerminalLaunching
    @ObservationIgnored private let vscode: any VSCodeLaunching
    /// Where the workspace files for other accounts' VS Code windows go.
    @ObservationIgnored private let vscodeWorkspaces: URL
    @ObservationIgnored private let liveSessions: () -> [ClaudeSession]
    /// Codex's, which the window does not list: one may run in the terminal of a chat that is ended.
    @ObservationIgnored private let codexSessions: () -> [ClaudeSession]
    /// Workdeck's tmux: which chats run there, attaching to them, and running chats there (CLI spec §6).
    @ObservationIgnored private let tmux: (any WorkdeckTmuxing)?
    /// Run Terminal chats in tmux is on and tmux is installed (CLI spec §6.2).
    @ObservationIgnored private let runsInTmux: () -> Bool
    @ObservationIgnored private let parentPID: (Int32) -> Int32?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let linkStore: ChatLinkStore
    @ObservationIgnored private let now: () -> Date
    /// What opened last (a chat ID, or "project:" and a project directory name) and when, to drop a double click's
    /// second open.
    @ObservationIgnored private var lastOpen: (key: String, at: Date)?
    /// What is opening now (keys as in `lastOpen`): a click meanwhile is the same request, however long starting
    /// Workdeck's tmux takes.
    @ObservationIgnored private var opening: Set<String> = []
    /// When each chat was last opened in Terminal, in tmux or not, until its `claude` reports (`noteReports`, `awaitsReport`).
    @ObservationIgnored private var openedInTerminal: [String: Date] = [:]
    /// Chats Control Room moves to another account or continues now: nothing here opens them (`beginMoving`).
    @ObservationIgnored private var moving: Set<String> = []
    /// Chats whose tmux session is being ended: nothing opens or moves them meanwhile.
    @ObservationIgnored private var ending: Set<String> = []
    /// Returns once the window shows no alert, set by the window: SwiftUI can lose one raised while another closes.
    @ObservationIgnored var untilAlertsClose: () async -> Void = {}
    /// From End Chat… to its question, and from the answer to what came of it: one question at a time.
    @ObservationIgnored private var isAskingToEnd = false
    /// Counts the window's closings: what was asked for before one is not raised after it.
    @ObservationIgnored private var closings = 0
    /// Project directory names found by `knowsProject`'s own scans, by the instances scanned.
    @ObservationIgnored private var scannedProjects: (instances: Set<String>, projects: Set<String>) = ([], [])

    init(
        instances: ClaudeInstancesController,
        index: ChatIndex,
        launcher: any TerminalLaunching,
        liveSessions: @escaping () -> [ClaudeSession],
        codexSessions: @escaping () -> [ClaudeSession] = { [] },
        vscode: any VSCodeLaunching = SystemVSCodeLauncher(appURL: nil, runner: SystemProcessRunner()),
        vscodeWorkspaces: URL = WorkdeckPaths.standard().supportDirectory.appending(path: "vscode"),
        tmux: (any WorkdeckTmuxing)? = nil,
        runsInTmux: @escaping () -> Bool = { false },
        parentPID: @escaping (Int32) -> Int32? = CodexProcess.parentPID,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = { Date() }
    ) {
        self.instances = instances
        self.index = index
        self.launcher = launcher
        self.liveSessions = liveSessions
        self.codexSessions = codexSessions
        self.vscode = vscode
        self.vscodeWorkspaces = vscodeWorkspaces
        self.tmux = tmux
        self.runsInTmux = runsInTmux
        self.parentPID = parentPID
        self.defaults = defaults
        linkStore = ChatLinkStore(defaults: defaults)
        self.now = now
        selectedProject = defaults.string(forKey: Self.selectedProjectKey)
        selectedAccount = defaults.string(forKey: Self.selectedAccountKey)
        defaultAccounts = ChatDefaultAccounts.all(in: defaults)
    }

    /// Opens on a chat's project, e.g. the latest session of an account at its limit; All without one.
    func focus(onChat id: String?) async {
        await reload()
        let chat = id.flatMap { id in chats.first { $0.id == id } }
        // A remembered account filter must not hide the chat the user was sent to.
        if let chat, let account = selectedAccount, chat.owner != account, !chat.linkedInto.contains(account) {
            selectedAccount = nil
        }
        selectedProject = chat?.projectDirectoryName
    }

    func reload() async {
        isLoading = true
        chats = await scan()
        isLoading = false
        migrateLinks()
    }

    /// Older symbolic links become hard links, and links made outside Workdeck are recorded, so the owner stays put.
    private func migrateLinks() {
        for chat in chats {
            guard let owner = owner(of: chat) else { continue }
            for target in linkedInstances(of: chat) {
                try? ChatLinker.link(chat, from: owner, into: target)
                linkStore.add(target.name, chat.id)
            }
        }
    }

    /// Projects with chats in the period, newest first, with how many chats each has there.
    var projectChips: [ProjectChip] {
        let titles = ChatGroups.titles(chats)
        var chips: [ProjectChip] = []
        for chat in periodChats {
            if let index = chips.firstIndex(where: { $0.id == chat.projectDirectoryName }) {
                chips[index].count += 1
            } else {
                chips.append(ProjectChip(id: chat.projectDirectoryName, title: titles[chat.projectDirectoryName] ?? chat.projectName, count: 1))
            }
        }
        return chips
    }

    /// The selected project while it has chats in the period; otherwise All (`nil`).
    var visibleProject: String? {
        guard let selectedProject, projectChips.contains(where: { $0.id == selectedProject }) else { return nil }
        return selectedProject
    }

    /// Chats matching the period, project and search, grouped by project; groups and chats newest first.
    var groups: [Group] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let project = visibleProject
        let shown = periodChats.filter { project == nil || $0.projectDirectoryName == project }
        return ChatGroups.grouped(shown, query: query, titles: ChatGroups.titles(chats))
    }

    /// Account chips are shown once there is more than one account to tell apart.
    var showsAccountFilter: Bool {
        enabledInstances.count > 1
    }

    /// The accounts that are on, in the list's order: the only ones a chooser, the filter or a new chat offers.
    var enabledInstances: [ClaudeInstance] {
        instances.enabledInstances
    }

    /// Where a chat opens without asking: its owner while on, else the first account it is linked into that is on.
    func openAccount(for chat: ChatSummary) -> ClaudeInstance? {
        ChatAccounts.openAccount(owner: chat.owner, linkedInto: chat.linkedInto, enabled: enabledInstances)
    }

    /// What Terminal and VS Code open a chat on at once: the project's default account while it is on, else, when the
    /// chat's owner is off, `openAccount(for:)`; `nil` asks which account, as without a default.
    func accountToOpen(for chat: ChatSummary) -> ClaudeInstance? {
        if let account = defaultAccount(for: chat) { return account }
        let ownerIsOff = !enabledInstances.contains { $0.name == chat.owner }
        return ownerIsOff ? openAccount(for: chat) : nil
    }

    /// The note under the list when there is no other account to continue a chat with.
    var noOtherAccountNotice: String {
        instances.instances.count < 2 ? ChatsText.addAnInstance : ChatsText.otherAccountsOff
    }

    /// Selects an account's chips, or clears the filter when it is already selected.
    func toggleAccount(_ name: String) {
        selectedAccount = selectedAccount == name ? nil : name
    }

    var showsDefaultAccountMenu: Bool {
        enabledInstances.count > 1
    }

    /// The account a project opens on without asking; `nil` without one, or when that instance is gone or off.
    func defaultAccount(forProject id: String) -> ClaudeInstance? {
        ChatDefaultAccounts.instance(forProject: id, in: defaultAccounts, instances: enabledInstances)
    }

    func defaultAccount(for chat: ChatSummary) -> ClaudeInstance? {
        defaultAccount(forProject: chat.projectDirectoryName)
    }

    /// Sets a project's default account; `nil` asks each time again.
    func setDefaultAccount(_ name: String?, forProject id: String) {
        defaultAccounts[id] = name
    }

    /// Whether one of the instances named `names` has a chat in the project, of any age (CLI settings spec §6.2): the
    /// window's last list or an earlier answer for the same instances, else a scan of their chats, whose transcripts
    /// `ChatIndex` reads only once they changed and whose symbolic links it passes over. The window's list is left as
    /// it is.
    func knowsProject(_ directoryName: String, in names: Set<String>) async -> Bool {
        let isListed = chats.contains { chat in
            chat.projectDirectoryName == directoryName && ([chat.owner] + chat.linkedInto).contains { names.contains($0) }
        }
        if isListed || (scannedProjects.instances == names && scannedProjects.projects.contains(directoryName)) {
            return true
        }
        let scanned = await index.scan(instances.instances.filter { names.contains($0.name) }, links: linkStore.links, resolvesLinks: false)
        scannedProjects = (names, Set(scanned.map(\.projectDirectoryName)))
        return scannedProjects.projects.contains(directoryName)
    }

    /// Where a new chat in the project starts: the working directory of its newest chat with one, while it exists.
    func projectFolder(of group: Group) -> URL? {
        ChatGroups.folder(of: group)
    }

    /// Starts a new chat in the project on `target`'s account: Terminal running `claude`, or its VS Code window.
    /// Nothing is linked (spec §16).
    func newChat(in group: Group, on target: ClaudeInstance, destination: Destination = .terminal) async {
        actionError = nil
        let key = "project:\(group.id)"
        guard !isRepeatOpen(key), let folder = projectFolder(of: group) else { return }
        lastOpen = (key, now())
        opening.insert(key)
        defer { opening.remove(key) }
        await launch(in: folder, on: target, destination: destination, resuming: nil, subject: "new chat")
    }

    private func isRepeatOpen(_ key: String) -> Bool {
        if opening.contains(key) || ending.contains(key) { return true }
        guard let lastOpen, lastOpen.key == key else { return false }
        return now().timeIntervalSince(lastOpen.at) < Self.repeatOpenInterval
    }

    /// Chats in the period that the selected account can open: its own and those linked into it. An account that
    /// no longer exists or is off filters nothing. A chat living only in accounts that are off is left out.
    private var periodChats: [ChatSummary] {
        let cutoff = now().addingTimeInterval(-ChatIndex.recentPeriod)
        let enabled = enabledInstances
        let account = selectedAccount.flatMap { name in enabled.contains { $0.name == name } ? name : nil }
        return chats.filter { chat in
            ChatAccounts.isListed(owner: chat.owner, linkedInto: chat.linkedInto, enabled: enabled)
                && (period == .all || chat.modifiedAt >= cutoff)
                && (account.map { chat.owner == $0 || chat.linkedInto.contains($0) } ?? true)
        }
    }

    /// As the list shows it: a chat resumed and not written to since is not live there.
    func liveSession(of chat: ChatSummary) -> ClaudeSession? {
        openSession(of: chat).flatMap { $0.isBlank ? nil : $0 }
    }

    /// The session that has the chat open, one without a prompt yet included: continuing it beside that one would be a
    /// second writer.
    private func openSession(of chat: ChatSummary) -> ClaudeSession? {
        liveSessions().first { $0.id == chat.id }
    }

    /// The processes of the live sessions; the window lists tmux's panes again when one starts or ends.
    var livePIDs: Set<Int32> {
        Set(liveSessions().compactMap(\.pid))
    }

    /// The tmux session the chat's live session runs in, by its process in the panes `refreshTmux()` listed; `nil`
    /// when it is not open or open elsewhere.
    func tmuxName(of chat: ChatSummary) -> String? {
        liveSession(of: chat).flatMap { tmux?.sessionName(for: $0) }
    }

    private func openTmuxName(of chat: ChatSummary) -> String? {
        openSession(of: chat).flatMap { tmux?.sessionName(for: $0) }
    }

    /// Lists Workdeck's tmux panes again, off the main actor.
    func refreshTmux() async {
        guard let tmux, tmux.isAvailable else { return }
        await tmux.refresh()
    }

    /// Brings the chat in Workdeck's tmux forward: the Terminal tab attached to it, else a new Terminal window
    /// attaching to it. A session that has just ended is dropped from the list, so the row offers Terminal again, and
    /// a click there right away is not taken for a double click. `false` when nothing was attached.
    @discardableResult
    func attach(_ chat: ChatSummary) async -> Bool {
        guard let tmux, let name = openTmuxName(of: chat), !isRepeatOpen(chat.id) else { return false }
        lastOpen = (chat.id, now())
        opening.insert(chat.id)
        defer { opening.remove(chat.id) }
        guard await tmux.attach(name: name) else {
            lastOpen = nil
            await tmux.refresh()
            return false
        }
        WorkdeckLog.chats.notice("Attached to chat \(chat.id.prefix(8), privacy: .public) in Workdeck's tmux")
        return true
    }

    /// Attach to It in the open-chat alert. A chat tmux no longer lists, as its session has ended since the alert opened,
    /// continues; one still running is never continued beside. While its `claude` still reads as open the alert asks
    /// again, for a chat open elsewhere: a listing can leave out one that runs (its socket's file is gone, or another
    /// server has its place).
    func attachOrContinue(_ pending: PendingContinue) async {
        pendingContinue = nil
        await refreshTmux()
        if openTmuxName(of: pending.chat) != nil {
            if await attach(pending.chat) { return }
            // Still listed: it runs, though Terminal did not open; continuing beside it would add a second writer.
            if openTmuxName(of: pending.chat) != nil { return }
        }
        await continueChat(pending.chat, in: pending.target, destination: pending.destination)
    }

    /// A chat in Workdeck's tmux offers Attach in place of Terminal; continuing it with an account goes through its
    /// menu and asks first (CLI spec §6.1).
    func canContinueWithAnotherAccount(_ chat: ChatSummary) -> Bool {
        !targets(for: chat).isEmpty && tmuxName(of: chat) != nil
    }

    // MARK: Ending a chat (end chat spec)

    /// Also a chat resumed and not written to since: its agent runs there all the same.
    func canEnd(_ chat: ChatSummary) -> Bool {
        openTmuxName(of: chat) != nil
    }

    /// Asks before the chat is ended, on a listing of tmux made now. Nothing is said of one that ended meanwhile, and nothing
    /// is done while another question is under way.
    func askToEnd(_ chat: ChatSummary) async {
        guard let tmux, pendingEnd == nil, !isAskingToEnd, !ending.contains(chat.id) else { return }
        await asking {
            guard !isStarting(chat.id) else { return .error(ChatEnd.isStarting) }
            guard await tmux.refresh() else { return .error(ChatEnd.failed) }
            guard !isStarting(chat.id) else { return .error(ChatEnd.isStarting) }
            if let end = ChatEnd.of(chat.id, live: liveSessions() + codexSessions(), panes: tmux.panes, parentPID: parentPID) {
                return .question(ChatEndQuestion(chat: chat, end: end))
            }
            return openSession(of: chat) == nil ? nil : .error(ChatEnd.hasMovedOn)
        }
    }

    /// Ends the chat the user confirmed, if what the question said still holds on a listing made now; every doubt ends
    /// nothing. It takes the question its alert showed, as `confirm(_:)` does, and leaves another one alone.
    func confirmEnd(_ question: ChatEndQuestion) async {
        if pendingEnd == question { pendingEnd = nil }
        guard let tmux, !isAskingToEnd, !ending.contains(question.end.chat) else { return }
        await asking { await end(question, in: tmux) }
    }

    /// The window went away: its question goes with it. A chat whose end was confirmed is still ended.
    func windowClosed() {
        closings += 1
        isAskingToEnd = false
        pendingEnd = nil
        endError = nil
    }

    /// What asking or an answer comes to; `nil` when there is nothing to say.
    private enum EndOutcome {
        case question(ChatEndQuestion)
        case error(String)
    }

    /// Runs one step of ending a chat, then raises what came of it once the alert before is gone.
    private func asking(_ step: () async -> EndOutcome?) async {
        let closings = closings
        isAskingToEnd = true
        defer { if closings == self.closings { isAskingToEnd = false } }
        guard let outcome = await step() else { return }
        await untilAlertsClose()
        guard closings == self.closings else { return }
        switch outcome {
        case let .question(question): pendingEnd = question
        case let .error(message): endError = message
        }
    }

    private func end(_ question: ChatEndQuestion, in tmux: any WorkdeckTmuxing) async -> EndOutcome? {
        let id = question.end.chat
        guard !isStarting(id) else { return .error(ChatEnd.isStarting) }
        ending.insert(id)
        defer { ending.remove(id) }
        let panes = await tmux.refresh() ? tmux.panes : nil
        switch question.end.recheck(live: liveSessions() + codexSessions(), panes: panes, parentPID: parentPID) {
        case let .go(session):
            guard await tmux.endSession(name: session) else {
                WorkdeckLog.chats.error("Could not end chat \(id.prefix(8), privacy: .public) in Workdeck's tmux")
                return .error(ChatEnd.failed)
            }
            // The next click is a new request, not the second half of a double click.
            lastOpen = nil
            WorkdeckLog.chats.notice("Ended chat \(id.prefix(8), privacy: .public) in Workdeck's tmux")
            return nil
        case let .askAgain(end): return .question(ChatEndQuestion(chat: question.chat, end: end))
        case .hasEnded: return nil
        case .movedOn: return .error(ChatEnd.hasMovedOn)
        case .unknown: return .error(ChatEnd.failed)
        }
    }

    /// Whether the chat is being opened, here or by Control Room, or has not told of itself since.
    private func isStarting(_ id: String) -> Bool {
        moving.contains(id) || opening.contains(id) || awaitsReport(id)
    }

    func owner(of chat: ChatSummary) -> ClaudeInstance? {
        instances.instances.first { $0.name == chat.owner }
    }

    /// Every account that is on but the owner.
    func targets(for chat: ChatSummary) -> [ClaudeInstance] {
        enabledInstances.filter { $0.name != chat.owner }
    }

    func linkedInstances(of chat: ChatSummary) -> [ClaudeInstance] {
        instances.instances.filter { chat.linkedInto.contains($0.name) }
    }

    func projectExists(_ chat: ChatSummary) -> Bool {
        chat.projectExists
    }

    /// Continues the chat in `target`: links it when `target` is not the owner, then opens Terminal. A chat that is
    /// open now waits for `confirm(_:)`.
    func continueChat(_ chat: ChatSummary, in target: ClaudeInstance, destination: Destination = .terminal) async {
        guard !isRepeatOpen(chat.id) else { return }
        if let session = openSession(of: chat) {
            pendingContinue = PendingContinue(chat: chat, target: target, hostName: session.hostName, destination: destination,
                                              inTmux: tmux?.sessionName(for: session) != nil)
            return
        }
        await perform(chat, in: target, destination: destination)
    }

    /// Opens the chat's project in VS Code on `target`'s account, linking the chat there first.
    func openInVSCode(_ chat: ChatSummary, in target: ClaudeInstance) async {
        await continueChat(chat, in: target, destination: .vscode)
    }

    var canOpenVSCode: Bool {
        vscode.isInstalled
    }

    /// Continues a chat the user confirmed. It takes the alert's presented value: dismissing the alert has already
    /// cleared `pendingContinue` by the time the button's action runs.
    func confirm(_ pending: PendingContinue) async {
        pendingContinue = nil
        await perform(pending.chat, in: pending.target, destination: pending.destination)
    }

    /// Accounts the chat can be linked into without opening it: every account that is on but its owner and existing links.
    func linkTargets(for chat: ChatSummary) -> [ClaudeInstance] {
        targets(for: chat).filter { !chat.linkedInto.contains($0.name) }
    }

    /// Links the chat into `target` so its account lists it (e.g. in VS Code's history), without opening anything.
    func link(_ chat: ChatSummary, into target: ClaudeInstance) async {
        actionError = nil
        guard let owner = owner(of: chat) else { return }
        do {
            try ChatLaunch.link(chat, from: owner, into: target, linkStore: linkStore)
        } catch {
            actionError = error.message
        }
        await reload()
    }

    func unlink(_ chat: ChatSummary, from target: ClaudeInstance) async {
        guard let owner = owner(of: chat) else { return }
        ChatLaunch.unlink(chat, from: owner, in: target, linkStore: linkStore)
        await reload()
    }

    // MARK: Control Room's starts of a chat (dialogs spec §5, past chats spec §3)

    /// The chat `id` as the account `account` has it, its own or linked there; scanned now, and the window's list is left
    /// as it is.
    func chat(_ id: String, on account: String) async -> ChatSummary? {
        await scan().first { $0.id == id && $0.isOn(account) }
    }

    /// Checks the chat's folder and transcript and links it into `target` unless `target` owns it, as `workdeck resume`
    /// does; a link that is there already is left alone.
    func prepare(_ chat: ChatSummary, toContinueOn target: ClaudeInstance) -> ChatLaunchError? {
        guard let owner = owner(of: chat) else { return .chatMissing }
        switch ChatLaunch.prepare(chat: chat, target: target, owner: owner, linkStore: linkStore) {
        case .success: return nil
        case let .failure(error): return error
        }
    }

    /// Until the first word of its new process a chat that moves or is continued reads as not open: the window must not
    /// continue it then too, nor Control Room one the window has just opened.
    func beginMoving(_ id: String) -> Bool {
        guard !opening.contains(id), !ending.contains(id), !awaitsReport(id) else { return false }
        moving.insert(id)
        return true
    }

    /// Whether the chat was opened in Terminal and its `claude` has not told of itself. One that never does (no login, no
    /// hooks) is not waited for longer than `reportWait`.
    private func awaitsReport(_ id: String) -> Bool {
        guard let openedAt = openedInTerminal[id] else { return false }
        if now().timeIntervalSince(openedAt) < Self.reportWait, !liveSessions().contains(where: { $0.id == id }) { return true }
        openedInTerminal[id] = nil
        return false
    }

    /// The sessions' events as they come: a chat whose new process told of itself is awaited no more, also when it was quit
    /// again at once. Only a start tells so: the last events of the process before it can come late.
    func noteReports(_ events: [HookEvent]) {
        for event in events where event.name == .sessionStart { openedInTerminal[event.sessionID] = nil }
    }

    func finishMoving(_ id: String) {
        moving.remove(id)
    }

    /// Sets the Default Account of the project of the chat `id`, which `account` has: for one in a worktree the
    /// repository's, where new chats open. The worktree's own name is a branch's and is not kept.
    func setDefaultAccount(_ name: String, forProjectOfChat id: String, on account: String) async {
        let chats = await scan()
        guard let cwd = chats.first(where: { $0.id == id && $0.isOn(account) })?.cwd else { return }
        let repository = URL(filePath: ProjectFolder.repositoryPath(of: cwd))
        setDefaultAccount(name, forProject: ChatDefaultAccounts.projectDirectoryName(of: repository, in: chats))
    }

    /// Every account's chats as they are on disk now, newest first. The window's list stays as it is.
    func scan() async -> [ChatSummary] {
        await index.scan(instances.instances, links: linkStore.links)
    }

    private func perform(_ chat: ChatSummary, in target: ClaudeInstance, destination: Destination) async {
        guard !moving.contains(chat.id) else {
            actionError = ChatsText.isMoving
            return
        }
        // It reads as not open until its `claude` tells of itself, and another one would write it too.
        guard !awaitsReport(chat.id) else {
            actionError = ChatsText.justOpened
            return
        }
        actionError = nil
        guard let owner = owner(of: chat), let cwd = chat.cwd else { return }
        lastOpen = (chat.id, now())
        opening.insert(chat.id)
        defer { opening.remove(chat.id) }
        if target != owner {
            do {
                try ChatLaunch.link(chat, from: owner, into: target, linkStore: linkStore)
            } catch {
                actionError = error.message
                return
            }
        }
        await launch(in: URL(filePath: cwd), on: target, destination: destination, resuming: chat.id, subject: "chat \(chat.id.prefix(8))")
        await reload()
    }

    /// Opens Terminal running `claude` (resuming `sessionID` when given) or VS Code on `target`'s account in `folder`.
    /// With Run Terminal chats in tmux on, Terminal attaches to a new session of Workdeck's tmux running it.
    /// `subject` names what opens in the log, e.g. "chat 1a2b3c4d" or "new chat".
    private func launch(in folder: URL, on target: ClaudeInstance, destination: Destination, resuming sessionID: String?, subject: String) async {
        switch destination {
        case .terminal:
            if await runInTmux(in: folder, on: target, resuming: sessionID, subject: subject) {
                noteOpened(sessionID)
                return
            }
            guard let command = ShellCommand.claude(target, in: folder, resuming: sessionID) else { return }
            if await launcher.open(command) {
                noteOpened(sessionID)
                WorkdeckLog.chats.notice("Opened Terminal for \(subject, privacy: .public) in \(target.name, privacy: .public)")
            } else {
                failedCommand = command
                WorkdeckLog.chats.error("Could not open Terminal for \(subject, privacy: .public)")
            }
        case .vscode:
            let vscode = self.vscode
            let profile = target.vscodeProfile
            do {
                // Another account opens a workspace file: the folder may already be open in a main window, and
                // VS Code would only bring that window forward, whatever `--profile` says.
                let opened = profile == nil
                    ? folder
                    : try VSCodeSetup.workspaceFile(for: folder, instance: target, in: vscodeWorkspaces)
                try await Task.detached { try vscode.open(folder: opened, profile: profile) }.value
                WorkdeckLog.chats.notice("Opened VS Code for \(subject, privacy: .public) in \(target.name, privacy: .public)")
            } catch {
                actionError = "Couldn’t open VS Code."
                WorkdeckLog.chats.error("Could not open VS Code for \(subject, privacy: .public)")
            }
        }
    }

    /// A new chat has no ID here, and nothing else could start it.
    private func noteOpened(_ sessionID: String?) {
        if let sessionID { openedInTerminal[sessionID] = now() }
    }

    /// Runs `claude` in a new session of Workdeck's tmux and attaches Terminal to it, when Run Terminal chats in tmux
    /// is on (CLI spec §6.2). The session is named by the chat's ID (`<id>-2`… while one of that name runs); a new
    /// chat starts with a fresh ID that names its session too. `false` when the setting is off, tmux is missing or the
    /// session did not start: the caller opens plain Terminal as before.
    private func runInTmux(in folder: URL, on target: ClaudeInstance, resuming sessionID: String?, subject: String) async -> Bool {
        guard let tmux, runsInTmux() else { return false }
        let name = sessionID ?? UUID().uuidString.lowercased()
        let command = sessionID == nil
            ? ShellCommand.claude(target, in: folder, sessionID: name, trueColorInTmux: true)
            : ShellCommand.claude(target, in: folder, resuming: name, trueColorInTmux: true)
        guard let command else { return false }
        guard await tmux.run(command, baseName: name, in: folder) != nil else {
            WorkdeckLog.chats.error("Could not start \(subject, privacy: .public) in Workdeck's tmux; opening Terminal")
            return false
        }
        WorkdeckLog.chats.notice("Opened \(subject, privacy: .public) in Workdeck's tmux in \(target.name, privacy: .public)")
        return true
    }
}

extension ChatsController: ChatMoving {}

nonisolated extension ChatSummary {
    /// Whether the account has the chat, its own or linked there.
    func isOn(_ account: String) -> Bool { owner == account || linkedInto.contains(account) }
}
