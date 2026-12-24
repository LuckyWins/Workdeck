import Foundation
import Observation

/// Control Room's model (control room spec §4–§7a, §12): the live and ended chats, the feed's items, the agents' words,
/// the prompts and the calls that wait. Live chats are the session stores' own, as the notch shows them; the feed's
/// events come from the stores' tap and, once when the window opens, from the kept days' event files and archive.
/// Nothing is read while the window is closed, and closing drops everything but the limit alerts, which accounts work on
/// past a full window and the tmux sessions of chats that just moved to another account. Titles, words, prompts and calls
/// are display-only: never stored, logged or passed on.
@Observable
final class ControlRoomController {
    /// The feed opens on today and yesterday; `loadEarlierDays()` reaches back a day at a time.
    static let initialDays = 2
    static let maxDays = 7
    /// A `Stop`, "needs you" or prompt this recent may have its words, call or prompt not written yet: they are read
    /// once more if missing. An older one is a line read again (a relaunch, a recreated file).
    static let freshTurnEnd: TimeInterval = 30
    /// Hook events come in bursts (a file per call); the feed is built again at most this often.
    static let refreshInterval: TimeInterval = 0.25
    /// After a tmux listing that failed, tmux is asked again no sooner than this, unless the live chats change: a
    /// server that keeps failing (an older tmux still running after an upgrade, a stale socket) is not asked on every
    /// refresh.
    static let tmuxRetryInterval: TimeInterval = 10

    /// Set by the window as it appears and disappears.
    var isOpen = false {
        didSet {
            guard isOpen != oldValue else { return }
            if isOpen { startShowing() } else { stopShowing() }
            onOpenChange?(isOpen)
        }
    }
    @ObservationIgnored var onOpenChange: ((Bool) -> Void)?
    /// Called each time a tmux refresh has been read and `tmuxChats` is current (the first one sets `hasReadTmux`).
    @ObservationIgnored var onTmuxRead: (() -> Void)?
    /// Called each time `tmuxChats` changes: a chat came or went, or one changed its state or title.
    @ObservationIgnored var onTmuxChatsChange: (() -> Void)?
    /// Called after `otherMacChanged`, once `tmuxChats` has that Mac's chats as they are now.
    @ObservationIgnored var onOtherMacChange: ((MacID) -> Void)?
    /// It was removed here; also while the window is closed.
    @ObservationIgnored var onOtherMacGone: ((MacID) -> Void)?

    /// This Mac's: the feed, the field and all that acts on a chat know no other (other Macs spec §6).
    private(set) var live: [ControlRoomChat] = []
    /// This Mac's live chats without a message yet, for the list only: the feed, the field, Everyone's line and the counts go by
    /// `live`. One that moved or was continued is in `live` (`listed`).
    private(set) var blank: [ControlRoomChat] = []
    /// The live chats of connected other Macs, blank ones too, by their `MacChatID`s. For the list only.
    private(set) var otherLive: [ControlRoomChat] = []
    /// The list's live chats, a part for each Mac.
    var listParts: [ControlRoomListPart] { ControlRoomListPart.parts(live: live + blank + otherLive, macs: otherMacs?.macs.map(\.id) ?? []) }
    /// Their rows, in the list's order.
    var listedLive: [ControlRoomChat] { listParts.flatMap(\.chats) }
    private(set) var ended: [ControlRoomChat] = []
    /// The list's pick while it is another Mac's chat: the feed, which knows none, shows Everyone meanwhile.
    private var pickedOther: String?
    /// A picked row the list is to scroll to; the list clears it.
    var pickToReveal: ControlRoomPick?
    var filter = FeedFilter(chat: nil, needsYouOnly: false) {
        didSet {
            if filter.chat != nil { pickedOther = nil }
            // The words after `No` belong to the feed they were asked for in.
            if filter.chat != oldValue.chat, composer.insteadChat != nil {
                composer.endInstead()
            }
            guard filter != oldValue, isOpen, pendingTaps == nil else { return }
            rebuildItems()
            requestReads()
        }
    }
    private(set) var items: [FeedItem] = []
    /// Each waiting live chat's newest "needs you" that nothing answered yet, whatever the feed shows: what its row says
    /// it asks (spec §12.7).
    private(set) var waitingRequests: [String: ControlRoomWaitingRequest] = [:]
    /// The chat that runs in each of Workdeck's tmux sessions now, by session name; blank chats included. Another Mac's are
    /// under their pane names (`MacChatID`), which no session here can have.
    private(set) var tmuxChats: [String: ControlRoomTmuxChat] = [:]
    /// A tmux refresh has listed the sessions (or found no server) since the window opened; stays `false` without tmux
    /// and while listings fail.
    private(set) var hasReadTmux = false
    /// Days the feed shows, today included.
    private(set) var shownDays = initialDays
    /// The start of today: the view names `.day` items relative to it. Moves at midnight.
    private(set) var today: Date
    /// The kept days are being read after the window opened: an empty feed is not known to be empty yet.
    private(set) var isLoading = false

    @ObservationIgnored private let claudeSessions: () -> [ClaudeSession]
    @ObservationIgnored private let codexSessions: () -> [ClaudeSession]
    @ObservationIgnored private let historyDirectories: [AgentKind: [URL]]
    @ObservationIgnored private let reader: ControlRoomReader
    @ObservationIgnored private let tmux: any WorkdeckTmuxing
    @ObservationIgnored private let activateClaude: (String) -> Void
    @ObservationIgnored private let activateCodex: (String) -> Void
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    /// Writes messages and answers into the chats in Workdeck's tmux (part 3 spec §6).
    @ObservationIgnored let writer: ControlRoomWriter
    @ObservationIgnored private let liveness: any ProcessLiveness
    /// An account's usage as last read, by its instance's name (`nil`: the main one).
    @ObservationIgnored private let usage: (String?) -> UsageSnapshot?
    @ObservationIgnored private let limitPause: @Sendable () async -> Void
    /// The added Macs' chats; `nil` in tests that need none.
    @ObservationIgnored let otherMacs: OtherMacs?
    /// The chats here that started before the session hooks, for the list's line; `nil` in tests that need none.
    @ObservationIgnored var unseenChats: UnseenChats?

    // Kept while closed, as they are in no file: limit alerts, the interrupts the store adds, and each account's full
    // windows by its instance's name, since working on past one counts until its reset.
    @ObservationIgnored private var limits: [(Date, String)] = []
    @ObservationIgnored private var interrupts: [(AgentKind, HookEvent)] = []
    @ObservationIgnored private var fullWindows: [String?: FullWindows] = [:]

    // Held while open.
    @ObservationIgnored private var held = HeldEvents()
    @ObservationIgnored private var chats: [String: FeedChat] = [:]
    @ObservationIgnored private var liveSessions: [ClaudeSession] = []
    @ObservationIgnored private var blankSessions: [ClaudeSession] = []
    /// Both stores' sessions as the last refresh read them, blank ones included.
    @ObservationIgnored private var currentSessionList: [ClaudeSession] = []
    /// A tmux refresh was started since the window opened.
    @ObservationIgnored private var tmuxIsRequested = false
    /// After a listing that failed, when tmux may be asked again (`tmuxRetryInterval`).
    @ObservationIgnored private var tmuxRetryAt: Date?
    @ObservationIgnored private var liveIDs: Set<String> = []
    /// Tapped while the history loads, taken after it; `nil` otherwise.
    @ObservationIgnored private var pendingTaps: [(AgentKind, [HookEvent])]?
    @ObservationIgnored private var historyLoad: Task<Void, Never>?
    @ObservationIgnored private var itemsAreStale = true
    @ObservationIgnored private var refreshIsScheduled = false
    @ObservationIgnored private var lastRefreshAt: Date?
    /// The live set changed since the last prune: a chat that was live with nothing held may go.
    @ObservationIgnored private var liveChangedSincePrune = false
    @ObservationIgnored private var isObservingSessions = false
    /// Each live chat's waiting request as last worked out, with the summary and count of the events it came from: a
    /// chat whose events did not change is not walked again.
    @ObservationIgnored private var waitingMemo: [String: (summary: HeldEvents.Summary, count: Int, request: ControlRoomWaitingRequest?)] = [:]
    /// What said each chat reached its plan limit, beside its account's usage.
    @ObservationIgnored private var limitMarks: [String: LimitMark] = [:]
    @ObservationIgnored private var limitChecks: Task<Void, Never>?
    /// The new tmux session of each chat that moved to another account or was continued, by the chat's ID, until it says
    /// something there (`listed`). Kept while the window is closed; no title is.
    @ObservationIgnored private var movedChats: [String: String] = [:]
    /// When each chat left the live ones, for `hasJustEnded`.
    @ObservationIgnored private var leftAt: [String: Date] = [:]
    /// Changes on every open and close, so work started while shown never lands after the window closed.
    @ObservationIgnored private var showing = 0
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    /// `historyDirectories`: each agent's live event folder and its archive. `terminal`: Workdeck's tmux for the writer,
    /// `nil` without tmux. `liveness` tells a chat's own process from a later one that took its PID. `usage`: an
    /// account's usage by its instance's name, `nil` for the main one; `limitPause` ends when the plan limits are to be
    /// looked at again. `dayChanges` calls its handler when the calendar day changes.
    init(
        claudeSessions: @escaping () -> [ClaudeSession],
        codexSessions: @escaping () -> [ClaudeSession],
        historyDirectories: [AgentKind: [URL]],
        words: any AgentWordsSource,
        tmux: any WorkdeckTmuxing,
        activateClaude: @escaping (String) -> Void,
        activateCodex: @escaping (String) -> Void,
        clock: @escaping () -> Date = { Date() },
        calendar: Calendar = .current,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        terminal: @escaping () -> (any ChatTerminal)? = { nil },
        liveness: any ProcessLiveness = SystemProcessLiveness(),
        usage: @escaping (String?) -> UsageSnapshot? = { _ in nil },
        limitPause: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: limitCheckInterval) },
        otherMacs: OtherMacs? = nil,
        dayChanges: (@escaping @MainActor @Sendable () -> Void) -> Void = { ControlRoomController.observeDayChanges($0) }
    ) {
        self.claudeSessions = claudeSessions
        self.codexSessions = codexSessions
        self.historyDirectories = historyDirectories
        reader = ControlRoomReader(source: words, sleep: sleep, clock: clock)
        self.tmux = tmux
        hasTmux = tmux.isAvailable
        self.activateClaude = activateClaude
        self.activateCodex = activateCodex
        self.clock = clock
        self.calendar = calendar
        self.sleep = sleep
        writer = ControlRoomWriter(terminal: terminal, sleep: sleep)
        self.liveness = liveness
        self.usage = usage
        self.limitPause = limitPause
        self.otherMacs = otherMacs
        today = calendar.startOfDay(for: clock())
        reader.onRead = { [weak self] in self?.rebuildRows() }
        reader.heldEvents = { [weak self] in self?.held.events[$0] ?? [] }
        dayChanges { [weak self] in self?.dayChanged() }
        writer.chat = { [weak self] in self?.writableChat($0) }
    }

    /// `NSCalendarDayChanged`: midnight, or a change of the clock or the time zone. Observed for the app's life.
    static func observeDayChanges(_ handler: @escaping @MainActor @Sendable () -> Void) {
        _ = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }

    // MARK: For the window

    func words(for key: TurnKey) -> AgentWords? {
        reader.words[key]
    }

    /// The blocks to draw of an agent's words, parsed once, as they were read; `nil` for a text shown as plain text. Kept
    /// with the words while the window is open and dropped with them: a view that asks as it closes leaves nothing.
    func markdown(for text: String) -> [FeedMarkdownBlock]? {
        markdownLookups += 1
        return isOpen ? reader.markdown(for: text) : FeedMarkdown.parse(text)
    }

    /// What the user typed to start the turn; `nil` until read or when not found ("You" alone).
    func prompt(for key: PromptKey) -> AgentWords? {
        reader.prompts[key]
    }

    /// Whether the turn was started by something other than the user's typing (a subagent's hand-back, a task
    /// notification): it shows no "You".
    func isNotYours(_ key: PromptKey) -> Bool {
        reader.notYours.contains(key)
    }

    /// The call a "needs you" waits on, by the item's key; `nil` until read, when not found or for a tool that shows
    /// only the hook's summary.
    func call(for key: TurnKey) -> PendingCall? {
        reader.calls[key]
    }

    /// The call a chat's "needs you" waits on, once read; `nil` when it does not wait, or for a tool that shows only the
    /// hook's summary.
    func waitingCall(for sessionID: String) -> PendingCall? {
        waitingRequests[sessionID].flatMap { reader.calls[$0.key] }
    }

    /// What a waiting chat asks, on one line (spec §12.7): the first question of its newest unanswered "needs you"
    /// once its call is read, else that request's summary; `nil` while the chat does not wait. Display-only.
    func waitingLine(for sessionID: String) -> String? {
        guard live.contains(where: { $0.id == sessionID && $0.status == .waiting }), let waiting = waitingRequests[sessionID] else { return nil }
        if case let .questions(questions)? = reader.calls[waiting.key],
           let question = questions.lazy.map({ ControlRoomText.oneLine($0.question) }).first(where: { !$0.isEmpty }) {
            return question
        }
        let request = ControlRoomText.oneLine(waiting.request)
        return request.isEmpty ? nil : request
    }

    /// Everyone's line in the list (spec §12.7): the newest waiting chat's `project: <what it asks>`, else the newest
    /// words' preview, else `nil`. Display-only.
    var everyoneLine: String? {
        let asking = live.compactMap { chat -> (at: Date, id: String, line: String)? in
            guard let waiting = waitingRequests[chat.id], let line = waitingLine(for: chat.id) else { return nil }
            return (waiting.key.end, chat.id, "\(chat.chat.project): \(line)")
        }
        if let newest = asking.max(by: { ($0.at, $1.id) < ($1.at, $0.id) }) {
            return newest.line
        }
        let newestWords = (live + ended).compactMap(\.preview).max { ($0.end, $1.sessionID) < ($1.end, $0.sessionID) }
        let preview = newestWords.flatMap(words(for:)).map { ControlRoomText.previewLine($0.text) }
        return preview?.isEmpty == false ? preview : nil
    }

    /// tmux is installed: the grid shows panes only then (terminals spec §10). Looked up on every read, so not observed.
    var tmuxIsAvailable: Bool {
        tmux.isAvailable
    }

    /// The same as it was last looked up: for the message field and Open, which are drawn too often to look on disk.
    private(set) var hasTmux: Bool

    /// Looks whether tmux is there now: with each refresh, and as a window becomes key. One that came is asked for its sessions.
    func lookForTmux() {
        let isThere = tmux.isAvailable
        guard isThere != hasTmux else { return }
        hasTmux = isThere
        if isThere, isOpen { refreshTmux() }
    }

    /// The controller's now: what the list's times count from.
    func now() -> Date {
        clock()
    }

    /// Whether the chat ended within the last half second: a Return pressed twice on End Chat finds it in the list, picked,
    /// and must not start it again.
    func hasJustEnded(_ sessionID: String) -> Bool {
        leftAt[sessionID].map { (0..<0.5).contains(clock().timeIntervalSince($0)) } ?? false
    }

    /// A live chat as the writer needs it (part 3 spec §6), read from the stores and tmux's last listing at each call,
    /// whether the window is open or not; `nil` once it ended, and when its process is gone or another process took its
    /// PID since (the store's own rule, `ClaudeSessionStore.isOwnProcess`; the store drops it at its next check). A chat
    /// is in tmux when its tmux session shows it now, as `tmuxChats` has it: a session's newest chat (Codex's app-server
    /// runs several), so an older one there is not. The other chats' processes come with it, for the writer to refuse a
    /// pane another chat runs in too (a nested `claude -p` or `codex exec`).
    func writableChat(_ sessionID: String) -> WritableChat? {
        guard Self.isHere(sessionID) else { return nil }
        let sessions = claudeSessions() + codexSessions()
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return nil }
        if session.pid != nil, ownProcess(of: session) == nil { return nil }
        var isInTmux = false
        if tmux.isAvailable, let name = tmux.sessionName(for: session) {
            let shown = ControlRoomTmuxChat.bySession(sessions, titles: [:]) { [tmux] in tmux.sessionName(for: $0) }
            isInTmux = shown[name]?.chat.sessionID == sessionID
        }
        // Its own process may run other chats too (Codex): only another process in its pane is another chat there.
        let others = Set(sessions.compactMap { $0.id == sessionID ? nil : $0.pid }).subtracting(session.pid.map { [$0] } ?? [])
        return WritableChat(agent: session.agent, pid: session.pid, isWaiting: session.status == .waiting, isInTmux: isInTmux,
                            otherProcesses: others.sorted())
    }

    /// Where the live chats work and their titles, newest activity first: each chat's own folder, a worktree's too, and one
    /// that has not said anything yet counts. For the New chat card (dialogs spec §4).
    var liveChatPlaces: [LiveChatPlace] {
        newestSessions.compactMap { session in
            session.cwd.map {
                LiveChatPlace(folder: FolderCandidate(path: $0, lastUsed: session.lastEventAt), name: reader.titles[session.id])
            }
        }
    }

    /// The project folder of a live chat, a worktree's repository.
    func projectFolder(ofChat sessionID: String) -> String? {
        guard Self.isHere(sessionID) else { return nil }
        return newestSessions.first { $0.id == sessionID }?.cwd.map(ProjectFolder.repositoryPath(of:))
    }

    /// The folder of a project of the list, whose header knows only its name: its newest live chat's.
    func projectFolder(named project: String) -> String? {
        newestSessions.first { $0.cwd != nil && ControlRoomHistory.chat($0).project == project }?
            .cwd.map(ProjectFolder.repositoryPath(of:))
    }

    private var newestSessions: [ClaudeSession] {
        (claudeSessions() + codexSessions()).sorted { ($0.lastEventAt, $1.id) > ($1.lastEventAt, $0.id) }
    }

    /// Brings the chat's terminal forward as a click on it in the notch does.
    func open(_ sessionID: String) {
        guard Self.isHere(sessionID) else { return }
        if claudeSessions().contains(where: { $0.id == sessionID }) {
            activateClaude(sessionID)
        } else if codexSessions().contains(where: { $0.id == sessionID }) {
            activateCodex(sessionID)
        }
    }

    func loadEarlierDays() {
        guard isOpen, shownDays < Self.maxDays else { return }
        shownDays += 1
        guard pendingTaps == nil else { return }
        rebuildItems()
        requestReads()
    }

    // MARK: The composer (part 3 spec §3, §4)

    /// The field at the foot of the chat panel: the drafts per feed, Everyone's chips, the picker, the words after
    /// `3 · No`. In memory while the window is open; closing drops it.
    var composer = ComposerModel()
    /// The messages sent from the field while the window is open, oldest first, each chat's result filling in as it
    /// comes: the feed draws them (spec §4). Their text lives here only; closing drops them.
    private(set) var sentMessages: [SentMessage] = []
    @ObservationIgnored private var lastSentID = 0

    /// The feed the field writes from: Everyone, or the chat the feed shows.
    var composerFeed: ComposerFeed {
        ComposerFeed(filter)
    }

    /// The live chats as the field and its picker see them: in Workdeck's tmux when one of its sessions shows the chat
    /// now (`tmuxChats`, the writer's rule); named by their title on one line, or `new chat`. Display-only.
    var composerChats: [ComposerChat] {
        let inTmux = Set(tmuxChats.values.map(\.chat.sessionID))
        return live.compactMap { row in
            guard let status = row.status else { return nil }
            return ComposerChat(
                sessionID: row.id, project: row.chat.project, name: ControlRoomText.chatName(row.title),
                status: status, isInTmux: inTmux.contains(row.id), lastActivity: row.lastActivity, stop: row.stop
            )
        }
    }

    /// The added Macs as the picker lists them, each with its chats that have a message, newest first; one that is not connected
    /// has none.
    var composerOthers: [ComposerOtherMac] {
        guard let macs = otherMacs?.macs, !macs.isEmpty else { return [] }
        let rows = Dictionary(grouping: otherLive.filter { !$0.isBlank }) { MacChatID.split($0.id)?.mac }
        return macs.map { mac in
            let newestFirst = (rows[mac.id] ?? []).sorted { ($0.lastActivity, $1.id) > ($1.lastActivity, $0.id) }
            return ComposerOtherMac(id: mac.id, name: mac.name, fullName: mac.fullName, icon: mac.icon, chats: newestFirst.map {
                ComposerOtherChat(id: $0.id, project: $0.chat.project, name: ControlRoomText.chatName($0.title), canOpen: canOpenThere($0))
            })
        }
    }

    /// Whether a pane can show another Mac's chat, as it is drawn: only one in Workdeck's tmux there.
    func canOpenThere(_ chat: ControlRoomChat) -> Bool {
        chat.inTmux && hasTmux
    }

    /// The chats whose newest waiting request is a permission answered `No` from here: Claude Code sends no hook on
    /// No, so they still read as waiting, and their own feed's field takes what to do instead (`ComposerModel.field`).
    var composerAnsweredNo: Set<String> {
        Set(waitingRequests.compactMap { id, waiting in answeredPermissions[waiting.key]?.choice == .no ? id : nil })
    }

    /// Where the chats are is known (C28): the kept days loaded since the window opened, and Workdeck's tmux was read
    /// (or tmux is not installed). Before that the live list and `tmuxChats` are empty, which would read as every chat
    /// ended or outside Workdeck's tmux.
    var composerKnowsChats: Bool {
        !isLoading && (hasReadTmux || !hasTmux)
    }

    /// The field in `feed` as the window draws it. Until `composerKnowsChats` (C28), a chat's field shows its usual
    /// placeholder, off and with no help, and Everyone takes typing but sends nothing and says nothing about tmux.
    /// `composing`: what an input method composes in the field, not confirmed yet, which counts as typed (`↑` confirms
    /// it before sending).
    func composerField(in feed: ComposerFeed, composing: String = "") -> ComposerField {
        var model = composer
        if !composing.isEmpty {
            model.edit(model.text(in: feed) + composing, caret: 0, in: feed)
        }
        let field = model.field(in: feed, chats: composerChats, answeredNo: composerAnsweredNo)
        // Its first message, or the next once it was resumed, is typed in its terminal.
        if case let .chat(id) = feed, let chat = blank.first(where: { $0.id == id }) {
            let resumed = chat.inTmux ? ControlRoomText.composerChat : ControlRoomText.composerNotInTmux
            return ComposerField(isEnabled: false, placeholder: chat.isNew ? ControlRoomText.noMessageYet : resumed, canSend: false, help: nil)
        }
        guard !composerKnowsChats else { return field }
        switch feed {
        case .chat:
            return ComposerField(isEnabled: false, placeholder: ControlRoomText.composerChat, canSend: false, help: nil)
        case .everyone:
            let help = field.help == ControlRoomText.composerNoChatsInTmux ? nil : field.help
            return ComposerField(isEnabled: field.isEnabled, placeholder: field.placeholder, canSend: false, help: help)
        }
    }

    /// The `@` picker for the mention at `caret` in `feed`, once where the chats are is known and while the field takes
    /// typing; `nil` otherwise.
    func composerPicker(in feed: ComposerFeed, caret: Int) -> ComposerPicker? {
        guard composerKnowsChats, composerField(in: feed).isEnabled else { return nil }
        return composer.picker(in: feed, caret: caret, chats: composerChats, others: composerOthers)
    }

    /// Enter or `↑`: sends what the field holds in the feed shown, as the chats stand now, and clears that feed's draft
    /// (or ends the "instead" state, whose draft comes back). Nothing happens while `↑` is off.
    func submitComposer() {
        let feed = composerFeed
        guard composerField(in: feed).canSend,
              let submission = composer.submission(in: feed, chats: composerChats, answeredNo: composerAnsweredNo) else { return }
        composer.sent(in: feed)
        switch submission {
        case let .send(text, ids, address):
            sendMessage(text, to: ids, address: address, feed: feed)
        case let .instead(text, sessionID):
            answerInstead(text, sessionID: sessionID, feed: feed)
        }
    }

    /// After `3 · No` was sent to `sessionID` (C1, C27): the field in the feed shown takes the keyboard and the words
    /// for what to do instead, although the chat still reads as waiting (Claude Code sends no hook on No). It ends after
    /// sending, on Esc, or when the feed shows another chat.
    func composeInstead(sessionID: String) {
        composer.beginInstead(sessionID: sessionID, in: composerFeed)
    }

    /// Sends `text` to `sessionIDs`, in that order, through the writer, and keeps it for the feed's bubble at once; each
    /// chat's result fills in as it is done. Returns the message's ID in `sentMessages`. A result that comes after the
    /// window closed is dropped with the message.
    @discardableResult
    func sendMessage(_ text: String, to sessionIDs: [String], address: SentAddress, feed: ComposerFeed) -> Int {
        let id = keepSent(text, to: sessionIDs, address: address, feed: feed)
        let showing = showing
        track { [weak self] in
            guard let self else { return }
            let result = await writer.send(text, to: sessionIDs) { [weak self] sessionID, reason in
                guard let self, self.showing == showing else { return }
                updateSent(id) { message in
                    if let reason {
                        message.result.notSent.append((sessionID, reason))
                    } else {
                        message.result.sent.append(sessionID)
                    }
                }
            }
            guard self.showing == showing else { return }
            updateSent(id) { message in
                message.result = result
                message.isDone = true
            }
        }
        return id
    }

    /// The words after `No` (C22): pasted into the chat's empty prompt box through `answer`, not `send`, which skips a
    /// chat that reads as waiting. Kept as a message to that chat; an answer that fails lists it `could not be reached`.
    private func answerInstead(_ text: String, sessionID: String, feed: ComposerFeed) {
        let address: SentAddress = feed == .chat(sessionID) ? .chat : .chats([sessionID])
        let id = keepSent(text, to: [sessionID], address: address, feed: feed)
        let showing = showing
        track { [weak self] in
            guard let self else { return }
            let answered = await writer.answer([.expect(.promptEmpty), .paste(text, into: .promptBox)], sessionID: sessionID)
            guard self.showing == showing else { return }
            updateSent(id) { message in
                message.result = answered ? SendResult(sent: [sessionID]) : SendResult(notSent: [(sessionID, .couldNotBeReached)])
                message.isDone = true
            }
        }
    }

    /// What the feed's rows leave out for the sent bubbles among `items` (spec §4, C31), as the prompts read so far
    /// tell: Everyone's "You"s a bubble folds, and the bubbles a chat's own "You" replaced. Read as the view draws, as
    /// prompts are: the items are not built again when a prompt is read.
    func sentFold(in items: [FeedItem]) -> SentFold.Hidden {
        guard !sentMessages.isEmpty else { return SentFold.Hidden() }
        return SentFold.hidden(
            items, now: clock(), prompt: { reader.prompts[$0]?.text }, isNotYours: { reader.notYours.contains($0) },
            isAwaited: { reader.isAwaitingPrompt($0) }
        )
    }

    /// Keeps a message just sent; the feed shows its bubble at once (a send is the user's, and rare).
    private func keepSent(_ text: String, to sessionIDs: [String], address: SentAddress, feed: ComposerFeed) -> Int {
        lastSentID += 1
        sentMessages.append(SentMessage(id: lastSentID, text: text, to: address, feed: feed, sessionIDs: sessionIDs, at: clock()))
        itemsAreStale = true
        if isOpen, pendingTaps == nil {
            rebuildItems()
        }
        return lastSentID
    }

    /// Changes a kept message, and its bubble in the feed in place: a chat's result does not build the feed again.
    private func updateSent(_ id: Int, _ change: (inout SentMessage) -> Void) {
        guard let index = sentMessages.firstIndex(where: { $0.id == id }) else { return }
        change(&sentMessages[index])
        let message = sentMessages[index]
        if let shown = items.lastIndex(where: { if case let .sent(old) = $0 { old.id == id } else { false } }) {
            items[shown] = .sent(message)
        }
    }

    // MARK: Quick answers (part 3 spec §5)

    /// After the keys of a question's answer went out, how long its options stay dimmed waiting for the transcript to
    /// show the answer (spec §5); then they come back.
    static let answerWait: Duration = .seconds(10)
    /// A permission menu is read this many times, `permissionReadGap` apart, while it is not recognized (C39): the hook
    /// can come before the menu is drawn.
    static let permissionReadAttempts = 4
    static let permissionReadGap: Duration = .seconds(1)
    /// The tools whose permission menus Workdeck recognizes and answers (`PermissionMenu.shows`).
    static let answerableTools: Set<String> = ["Bash", "Edit", "Write"]

    /// Each needs-you message's marks, by its key: in memory while the window is open, dropped once it is answered.
    private(set) var quickAnswers: [TurnKey: QuickAnswer] = [:]
    /// The permission menu of each needs-you message of a Claude Code chat in Workdeck's tmux, read once the feed shows
    /// it (C39); kept until it is answered or the window closes.
    private(set) var permissionReads: [TurnKey: PermissionRead] = [:]
    /// The tool each needs-you message shown waits on (C21), from its `PreToolUse`.
    private(set) var waitingTools: [TurnKey: String] = [:]
    /// Permissions answered from here: the message shows them answered at once (0K panel 5).
    private(set) var answeredPermissions: [TurnKey: AnsweredPermission] = [:]
    /// The "Other" line a click just opened: it takes the keyboard once, as it shows, and never again as it re-appears
    /// (a lazy feed makes it again on scrolling or on coming back to the feed).
    private(set) var otherLineFocus: OtherLineFocus?

    /// What a needs-you message offers to answer it here (spec §5, C38–C40): nothing once it is answered (here or in
    /// the terminal) or while where the chats run is not known (C28); a Codex chat only the link, in Workdeck's tmux; a
    /// Claude Code chat outside it its options for reading only; in it, the question's options or the permission menu
    /// its screen shows, else the link.
    func quickAnswerOffer(for item: FeedItem) -> QuickAnswerOffer {
        guard case let .needsYou(chat, _, key, call, false) = item, answeredPermissions[key] == nil, composerKnowsChats else {
            return .none
        }
        let inTmux = tmuxChats.values.contains { $0.chat.sessionID == chat.sessionID }
        guard chat.agent == .claudeCode else { return inTmux ? .terminal : .none }
        let questions: [AskedQuestion]? = if case let .questions(questions)? = reader.calls[key], !questions.isEmpty { questions } else { nil }
        guard inTmux else {
            // Its options for reading only: a question's own, or the choices of a menu Workdeck knows; nothing else.
            if questions != nil || waitingTools[key] == Self.questionTool { return .readOnly(isPermission: false) }
            return waitingTools[key].map(Self.answerableTools.contains) == true ? .readOnly(isPermission: true) : .none
        }
        guard call != nil else { return .terminal }
        if let questions {
            // A digit is one key: a question with more options than nine digits reach is answered in the terminal.
            return questions.allSatisfy({ $0.options.count + 1 <= 9 }) ? .questions(questions) : .terminal
        }
        // A call never found (a question's included): nothing to match or mark.
        if reader.missedCalls.contains(key) { return .terminal }
        switch permissionReads[key] {
        case let .menu(menu)?: return .permission(menu)
        case .unknown?: return .terminal
        case .reading?, nil: return .reading
        }
    }

    /// A needs-you message's marks; none until a click.
    func quickAnswer(for key: TurnKey) -> QuickAnswer {
        quickAnswers[key] ?? QuickAnswer()
    }

    /// A permission answered from here, by the message's key.
    func answeredPermission(for key: TurnKey) -> AnsweredPermission? {
        answeredPermissions[key]
    }

    /// A click on a capsule of the message `item`: marks or clears (spec §5); nothing while its answer is on its way.
    /// Marking "Other" asks for its line to take the keyboard (C41).
    func toggleQuickAnswer(_ mark: QuickAnswerMark, for item: FeedItem) {
        guard case let .needsYou(_, _, key, _, false) = item else { return }
        let offer = quickAnswerOffer(for: item)
        var answer = quickAnswer(for: key)
        answer.toggle(mark, in: offer)
        guard answer != quickAnswer(for: key) else { return }
        quickAnswers[key] = answer
        if case let .option(question, number) = mark, case let .questions(questions) = offer,
           number == questions[question].options.count + 1, answer.marks.chosen[question].contains(number) {
            otherLineFocus = OtherLineFocus(key: key, question: question)
        }
    }

    /// The "Other" line asked for took the keyboard.
    func otherLineFocused() {
        otherLineFocus = nil
    }

    /// What "Other" of the question at `question` holds in the message `key` names.
    func setOtherText(_ text: String, question: Int, for key: TurnKey) {
        var answer = quickAnswer(for: key)
        answer.setOther(text, question: question)
        if answer != quickAnswer(for: key) {
            quickAnswers[key] = answer
        }
    }

    /// Submit: the marks go into the chat's terminal through the writer, which checks its screen first (spec §5, §6a).
    /// Meanwhile the options are dimmed. A permission answered is shown so at once, and after `No` the field takes what
    /// to do instead (C26); a question's options stay dimmed until the transcript shows the answer (the message turns
    /// answered and its marks go) or for `answerWait`. An answer that could not go keeps its marks and says so.
    func submitQuickAnswer(for item: FeedItem) {
        guard case let .needsYou(_, _, key, _, false) = item else { return }
        let offer = quickAnswerOffer(for: item)
        var answer = quickAnswer(for: key)
        let steps = answer.steps(for: offer)
        guard answer.canSubmit(offer), !steps.isEmpty else { return }
        answer.isSending = true
        answer.failed = false
        quickAnswers[key] = answer
        let choice = answer.permission
        let feed = composerFeed
        let showing = showing
        track { [weak self] in
            guard let self else { return }
            let isAnswered = await writer.answer(steps, sessionID: key.sessionID)
            guard self.showing == showing else { return }
            guard isAnswered else {
                quickAnswers[key]?.isSending = false
                quickAnswers[key]?.failed = true
                return
            }
            if case let .permission(menu) = offer, let choice {
                // Claude Code writes nothing for it until the call ends, and nothing at all after No.
                answeredPermissions[key] = AnsweredPermission(menu: menu, choice: choice)
                quickAnswers[key] = nil
                // Its screen lines are not kept while the call runs (spec §7); it is not read again.
                permissionReads[key] = nil
                // The field takes the words in the feed it was answered from, when that is still shown and is
                // Everyone or the chat's own.
                if choice == .no, composerFeed == feed, feed == .everyone || feed == .chat(key.sessionID) {
                    composeInstead(sessionID: key.sessionID)
                }
                return
            }
            await sleep(Self.answerWait)
            guard self.showing == showing else { return }
            quickAnswers[key]?.isSending = false
        }
    }

    /// The tool of the chat's call `call`, from its `PreToolUse` (C21); `nil` when none is held.
    func waitingTool(sessionID: String, call: String) -> String? {
        held.events[sessionID]?.last { $0.name == .preToolUse && $0.toolUseID == call }?.tool
    }

    /// The tool whose call asks questions.
    private static let questionTool = "AskUserQuestion"

    /// For each needs-you message the feed shows unanswered with a call: its tool, once (C21); for a Claude Code chat
    /// in Workdeck's tmux whose call's menu Workdeck answers, its permission menu read, once the call's command or
    /// file name is read (C39). A tool whose menu Workdeck does not answer, or a call not found, is the link.
    private func noteWaitingCalls() {
        guard isOpen, pendingTaps == nil else { return }
        let inTmux: Set<String> = composerKnowsChats ? Set(tmuxChats.values.map(\.chat.sessionID)) : []
        for item in items {
            guard case let .needsYou(chat, _, key, call?, false) = item else { continue }
            if waitingTools[key] == nil, let tool = waitingTool(sessionID: chat.sessionID, call: call) {
                waitingTools[key] = tool
            }
            guard chat.agent == .claudeCode, inTmux.contains(chat.sessionID), permissionReads[key] == nil, answeredPermissions[key] == nil,
                  let tool = waitingTools[key], tool != Self.questionTool else { continue }
            guard Self.answerableTools.contains(tool) else {
                permissionReads[key] = .unknown
                continue
            }
            let command: String? = if case let .command(text)? = reader.calls[key], tool == "Bash" { text } else { nil }
            let fileName: String? = if case let .file(name)? = reader.calls[key], tool != "Bash" { name } else { nil }
            guard command != nil || fileName != nil else {
                // Read as something else, or not found: no menu can be matched with it.
                if reader.calls[key] != nil || reader.missedCalls.contains(key) {
                    permissionReads[key] = .unknown
                }
                continue
            }
            permissionReads[key] = .reading
            readPermission(key, tool: tool, command: command, fileName: fileName)
        }
    }

    /// Reads the permission menu the chat shows for its call, up to `permissionReadAttempts` times while it is not
    /// recognized (C39); stops once the message is answered or the window closes.
    private func readPermission(_ key: TurnKey, tool: String, command: String?, fileName: String?) {
        let showing = showing
        let sleep = sleep
        track { [weak self] in
            for attempt in 0..<Self.permissionReadAttempts {
                if attempt > 0 {
                    await sleep(Self.permissionReadGap)
                }
                guard let self, self.showing == showing, permissionReads[key] == .reading else { return }
                let menu = await writer.readPermission(sessionID: key.sessionID, tool: tool, command: command, fileName: fileName)
                guard self.showing == showing, permissionReads[key] == .reading else { return }
                if let menu {
                    permissionReads[key] = .menu(menu)
                    return
                }
            }
            guard let self, self.showing == showing, permissionReads[key] == .reading else { return }
            permissionReads[key] = .unknown
        }
    }

    /// A message answered (in the terminal, or from here once the transcript shows it) lets go of its marks, its
    /// menu and its tool (spec §8). A permission answered from here stays shown so.
    private func dropAnswered(_ items: [FeedItem]) {
        for item in items {
            guard case let .needsYou(_, _, key, _, true) = item else { continue }
            if quickAnswers[key] != nil {
                quickAnswers[key] = nil
            }
            if permissionReads[key] != nil {
                permissionReads[key] = nil
            }
            if waitingTools[key] != nil {
                waitingTools[key] = nil
            }
            if otherLineFocus?.key == key {
                otherLineFocus = nil
            }
        }
    }

    // MARK: Plan limits (dialogs spec §5)

    /// The usage is looked at again this often while the window is open, since a window fills and resets with no event of
    /// a chat, and so are the screens that may show a reached limit: a chat's own at most once in that time.
    nonisolated static let limitCheckInterval: Duration = .seconds(30)

    /// The live Claude Code chats in Workdeck's tmux that are at their limit, by session ID.
    private(set) var chatLimits: [String: ChatLimit] = [:]
    /// Since when, as far as is known: the mark, or the usage that showed the window full.
    @ObservationIgnored private var chatLimitsSince: [String: Date] = [:]
    /// The chats their limit stopped, by session ID: their rows say so.
    @ObservationIgnored private var stops: [String: ControlRoomChatState.Stop] = [:]
    /// The last event of each chat a limit stopped, by session ID: nothing sets the chat going as the limit ends, so it
    /// stays stopped until the next. Kept while the window is closed, which may be until the reset.
    @ObservationIgnored private var stoppedAt: [String: Date] = [:]

    /// The plan limit a chat is at; `nil` when it is at none, for a Codex chat or one outside Workdeck's tmux, and while
    /// the window is closed.
    func limit(of sessionID: String) -> ChatLimit? {
        chatLimits[sessionID]
    }

    /// Whether a limit cut the chat's turn short, as the chat itself said: it may read as idle, and stays so once the limit
    /// is over, until it works on or gets a prompt.
    func wasCutShort(_ sessionID: String) -> Bool {
        limitMarks[sessionID] != nil
    }

    /// Looks at the accounts' usage again, then at the screen of each chat that may wait at its limit, one after another.
    func checkLimits() async {
        guard isOpen else { return }
        lookAtLimits()
        let showing = showing
        for session in currentSessionList where mayWaitAtLimit(session.id) {
            // A prompt that comes while the screen is read is after the mark, and ends it.
            let at = clock()
            let isShown = await writer.showsUsageLimit(sessionID: session.id) { self.showing == showing }
            guard self.showing == showing else { return }
            if isShown {
                limitMarks[session.id] = LimitMark(at: at, sign: .screen)
                lookAtLimits()
            }
        }
    }

    /// Between two refreshes: a chat's limit comes and goes, and stops the chat, with no event of it.
    private func lookAtLimits() {
        rebuildChatLimits(in: tmuxChats)
        let (tmuxRows, liveRows) = (marked(tmuxChats), marked(live))
        if tmuxRows != tmuxChats {
            tmuxChats = tmuxRows
        }
        if liveRows != live {
            live = liveRows
        }
    }

    private func marked(_ rows: [ControlRoomChat]) -> [ControlRoomChat] {
        rows.map { row in
            var row = row
            row.stop = stops[row.id]
            return row
        }
    }

    private func marked(_ rows: [String: ControlRoomTmuxChat]) -> [String: ControlRoomTmuxChat] {
        rows.mapValues { row in
            var row = row
            row.stop = stops[row.chat.sessionID]
            return row
        }
    }

    /// Whether a chat's screen is worth reading for the line of a reached limit: nothing else said so yet, it reads as
    /// working but has been silent, and its account is nearly out. Asked right before each, as the ones before took time.
    private func mayWaitAtLimit(_ sessionID: String) -> Bool {
        guard let session = claudeSessions(in: tmuxChats).first(where: { $0.id == sessionID }), session.status == .working,
              limitMarks[sessionID]?.hasEnded != false else { return false }
        let now = clock()
        return now.timeIntervalSince(session.lastEventAt) >= ControlRoomChatState.silence && ChatLimit.isNear(usage(session.instance), now: now)
    }

    /// Works out the limit of each chat in `rows` from its account's usage and its mark, and whether one stopped the chat.
    /// A mark goes once the chat moved or left, and one that ended is kept until then, so that later usage does not bring
    /// it back.
    private func rebuildChatLimits(in rows: [String: ControlRoomTmuxChat]) {
        let now = clock()
        // Any chat tells that its account works on, also one outside Workdeck's tmux.
        for (instance, sessions) in Dictionary(grouping: currentSessionList.filter { $0.agent == .claudeCode }, by: \.instance) {
            fullWindows[instance, default: FullWindows()]
                .update(usage: usage(instance), lastWorkAt: sessions.compactMap(\.lastWorkAt).max(), now: now)
        }
        var marks: [String: LimitMark] = [:]
        var atLimit: [String: ChatLimit] = [:]
        var since: [String: Date] = [:]
        var stops: [String: ControlRoomChatState.Stop] = [:]
        for session in claudeSessions(in: rows) {
            var mark = limitMarks[session.id].flatMap { session.hasMoved(since: $0.at) ? nil : $0 }
            if let failed = session.rateLimitedAt, failed > mark?.at ?? .distantPast {
                mark = LimitMark(at: failed, sign: .failure)
            }
            mark?.update(usage: usage(session.instance), now: now)
            marks[session.id] = mark
            let full = fullWindows[session.instance]
            atLimit[session.id] = ChatLimit.of(session, full: full?.stopping, mark: mark)
            since[session.id] = atLimit[session.id].map { _ in mark?.at ?? full?.stoppingSince ?? now }
            stops[session.id] = ControlRoomChatState.stop(of: session, at: atLimit[session.id], stoppedAt: stoppedAt[session.id], now: now)
            if stops[session.id] == .atLimit {
                stoppedAt[session.id] = session.lastEventAt
            }
        }
        let lastEvents = Dictionary(currentSessionList.map { ($0.id, $0.lastEventAt) }) { $1 }
        stoppedAt = stoppedAt.filter { lastEvents[$0.key] == $0.value }
        limitMarks = marks
        self.stops = stops
        let feedChanged = filter.chat.map { atLimit[$0] != chatLimits[$0] || since[$0] != chatLimitsSince[$0] } ?? false
        chatLimitsSince = since
        if atLimit != chatLimits {
            chatLimits = atLimit
        }
        // The chat's own feed says it with no event of the chat.
        guard feedChanged else { return }
        itemsAreStale = true
        if isOpen, pendingTaps == nil {
            rebuildItems()
        }
    }

    /// The Claude Code chats Workdeck's tmux sessions show now, blank ones included.
    private func claudeSessions(in rows: [String: ControlRoomTmuxChat]) -> [ClaudeSession] {
        let shown = Set(rows.values.map(\.chat.sessionID))
        return currentSessionList.filter { $0.agent == .claudeCode && shown.contains($0.id) }
    }

    /// Checks the limits after each pause until the window closes: never two looks at once, and a chat's screen is not read
    /// sooner than a whole pause after its last time, whatever the look took.
    private func startLimitChecks() {
        let showing = showing
        let pause = limitPause
        limitChecks = Task { [weak self] in
            while !Task.isCancelled {
                await pause()
                guard let self, self.showing == showing else { return }
                await track { [weak self] in await self?.checkLimits() }.value
            }
        }
    }

    /// Whether a chat of this Mac is in the list as a new one, without a message yet.
    func isNew(_ sessionID: String) -> Bool { blank.contains { $0.id == sessionID && $0.isNew } }

    // MARK: Other Macs (other Macs spec §6)

    /// What the list has picked.
    var picked: ControlRoomPick { pickedOther.map(ControlRoomPick.chat) ?? ControlRoomSidebar.pick(for: filter) }

    /// One of another Mac that the list does not have changes nothing.
    func pick(_ pick: ControlRoomPick) {
        switch pick {
        case .everyone:
            (filter.chat, pickedOther) = (nil, nil)
        case let .chat(id) where Self.isHere(id):
            filter.chat = id
        case let .chat(id):
            guard otherLive.contains(where: { $0.id == id }) else { return }
            (filter.chat, pickedOther) = (nil, id)
        }
    }

    /// Whether a chat or a tmux session is this Mac's, by its ID or name: with another's nothing here is looked up, and nothing
    /// here is done.
    private static func isHere(_ id: String) -> Bool { MacChatID.split(id) == nil }

    /// Something of an added Mac changed, or it is gone.
    func otherMacChanged(_ mac: MacID) {
        if otherMacs?.name(of: mac) == nil { onOtherMacGone?(mac) }
        guard isOpen else { return }
        rebuildOtherMacs()
        onOtherMacChange?(mac)
    }

    private func rebuildOtherMacs() {
        let rows = otherMacs.map { others -> [ControlRoomChat] in
            let steps = Dictionary(others.sessions.map { ($0.id, $0.action) }) { first, _ in first }
            return ControlRoomChat.live(others.sessions, chats: [:], titles: others.titles, previews: [:]) { others.paneNames[$0.id] }
                .map { row in
                    var row = row
                    let mac = MacChatID.split(row.id).flatMap { others.names(of: $0.mac) }
                    (row.macName, row.macFullName, row.macIcon) = (mac?.name, mac?.fullName, mac?.icon ?? .display)
                    row.step = steps[row.id] ?? nil
                    return row
                }
        } ?? []
        if rows != otherLive { otherLive = rows }
        if let pickedOther, !rows.contains(where: { $0.id == pickedOther }) { self.pickedOther = nil }
        show(tmuxRows: tmuxChats.filter { Self.isHere($0.key) })
    }

    /// Takes this Mac's rows, with the other Macs' beside them.
    private func show(tmuxRows: [String: ControlRoomTmuxChat]) {
        var rows = tmuxRows
        if let otherMacs, !otherMacs.paneNames.isEmpty {
            let others = ControlRoomTmuxChat.bySession(otherMacs.sessions, titles: otherMacs.titles) { otherMacs.paneNames[$0.id] }
            rows.merge(others) { here, _ in here }
        }
        guard rows != tmuxChats else { return }
        tmuxChats = rows
        onTmuxChatsChange?()
    }

    // MARK: Inputs

    /// A store's tap: the raw events it read, in file order.
    func receive(_ batch: [HookEvent], from agent: AgentKind) {
        for process in Set(batch.compactMap(\.pid)) { tmux.noteReport(from: process) }
        keepInterrupts(batch, from: agent)
        guard isOpen else { return }
        guard pendingTaps == nil else {
            pendingTaps?.append((agent, batch))
            return
        }
        guard !take(batch, from: agent).isEmpty else { return }
        scheduleRefresh()
    }

    /// An alert the notch showed; limit alerts stay for Everyone while Workdeck runs (spec §5, §7a).
    func noteAlert(_ alert: LimitsAlert, at date: Date) {
        guard let label = ControlRoomHistory.limitLabel(alert) else { return }
        let cutoff = clock().addingTimeInterval(-FeedBuilder.history)
        limits = limits.filter { $0.0 >= cutoff } + [(date, label)]
        itemsAreStale = true
        guard isOpen, pendingTaps == nil else { return }
        scheduleRefresh()
    }

    // MARK: For tests only

    /// Waits for the history load, the reads and a scheduled refresh to finish.
    func settle() async {
        repeat {
            while let task = tasks.values.first {
                await task.value
            }
            await reader.settle()
        } while !tasks.isEmpty || !reader.isIdle
    }

    /// Events held now, across sessions.
    var heldEventCount: Int {
        held.count
    }

    /// Chats known now, live and held.
    var heldChatCount: Int {
        chats.count
    }

    /// How many times the feed's items were built.
    @ObservationIgnored private(set) var itemRebuilds = 0

    /// Texts whose Markdown blocks are held now.
    var heldMarkdownCount: Int {
        reader.markdownCount
    }

    /// How many times a view asked for a text's blocks.
    @ObservationIgnored private(set) var markdownLookups = 0

    // MARK: Opening and closing

    private func startShowing() {
        showing += 1
        let showing = showing
        pendingTaps = []
        isLoading = true
        // The grid's restored panes wait for a tmux read (terminals spec §10): it does not wait for the history.
        currentSessionList = currentSessions()
        tmuxIsRequested = true
        hasTmux = tmux.isAvailable
        refreshTmux()
        startLimitChecks()
        if otherMacs != nil { rebuildOtherMacs() }
        let directories = historyDirectories
        let since = clock().addingTimeInterval(-FeedBuilder.history)
        historyLoad = track { [weak self] in
            let history = await Self.loadHistory(directories, since: since)
            guard let self, self.showing == showing else { return }
            historyLoad = nil
            for agent in AgentKind.allCases {
                for sessionEvents in history[agent, default: [:]].values {
                    take(sessionEvents, from: agent)
                }
            }
            for (agent, interrupt) in interrupts {
                take([interrupt], from: agent)
            }
            let taps = pendingTaps ?? []
            pendingTaps = nil
            for (agent, batch) in taps {
                take(batch, from: agent)
            }
            itemsAreStale = true
            refresh()
            isLoading = false
        }
    }

    private func stopShowing() {
        showing += 1
        historyLoad?.cancel()
        historyLoad = nil
        limitChecks?.cancel()
        limitChecks = nil
        limitMarks = [:]
        chatLimits = [:]
        chatLimitsSince = [:]
        stops = [:]
        pendingTaps = nil
        isLoading = false
        held = HeldEvents()
        chats = [:]
        liveSessions = []
        blankSessions = []
        liveIDs = []
        reader.reset()
        refreshIsScheduled = false
        lastRefreshAt = nil
        liveChangedSincePrune = false
        isObservingSessions = false
        items = []
        live = []
        blank = []
        otherLive = []
        pickedOther = nil
        pickToReveal = nil
        ended = []
        waitingRequests = [:]
        tmuxChats = [:]
        hasReadTmux = false
        tmuxIsRequested = false
        tmuxRetryAt = nil
        currentSessionList = []
        waitingMemo = [:]
        leftAt = [:]
        shownDays = Self.initialDays
        itemsAreStale = true
        composer = ComposerModel()
        sentMessages = []
        quickAnswers = [:]
        permissionReads = [:]
        waitingTools = [:]
        answeredPermissions = [:]
        otherLineFocus = nil
    }

    @concurrent
    private nonisolated static func loadHistory(_ directories: [AgentKind: [URL]], since: Date) async -> [AgentKind: [String: [HookEvent]]] {
        directories.mapValues { ControlRoomHistory.load(directories: $0, since: since) }
    }

    // MARK: Events

    /// Holds the events not held yet, from the history or the tap; a `Stop`, "needs you" or prompt that just came is
    /// marked fresh, and any other event of a main agent that just came reads its chat's awaited prompts once more. A
    /// subagent's events share its chat's session ID but never move it: a prompt sent while a subagent works is written
    /// only once the main agent's running call ends, after all of them, and they would spend its reads before that.
    @discardableResult
    private func take(_ batch: [HookEvent], from agent: AgentKind) -> [HookEvent] {
        let now = clock()
        let taken = held.take(batch, from: agent, cutoff: now.addingTimeInterval(-FeedBuilder.history))
        guard !taken.isEmpty else { return [] }
        itemsAreStale = true
        let recent = now.addingTimeInterval(-Self.freshTurnEnd)
        var moved: Set<String> = []
        for event in taken where event.time >= recent {
            if ControlRoomHistory.hasWords(event) {
                reader.noteFresh(TurnKey(sessionID: event.sessionID, end: event.time))
            }
            if event.name == .userPromptSubmit {
                reader.noteFreshPrompt(PromptKey(sessionID: event.sessionID, at: event.time))
            } else if event.agentID == nil {
                moved.insert(event.sessionID)
            }
        }
        for sessionID in moved.sorted() {
            reader.noteMoved(sessionID)
        }
        return taken
    }

    private func keepInterrupts(_ batch: [HookEvent], from agent: AgentKind) {
        let added = batch.filter { event in event.name == .interrupt && !interrupts.contains { $0.1 == event } }
        guard !added.isEmpty else { return }
        let cutoff = clock().addingTimeInterval(-FeedBuilder.history)
        interrupts = interrupts.filter { $0.1.time >= cutoff } + added.map { (agent, $0) }
    }

    /// Lets go of what is past the kept days: events, their chats, words, prompts and calls, limits and interrupts.
    /// Cheap when nothing aged out and the live set is as it was.
    private func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-FeedBuilder.history)
        if limits.contains(where: { $0.0 < cutoff }) {
            limits = limits.filter { $0.0 >= cutoff }
        }
        if interrupts.contains(where: { $0.1.time < cutoff }) {
            interrupts = interrupts.filter { $0.1.time >= cutoff }
        }
        let dropped = held.prune(before: cutoff, live: liveIDs)
        guard dropped || liveChangedSincePrune else { return }
        itemsAreStale = itemsAreStale || dropped
        liveChangedSincePrune = false
        // Also a chat that was live with nothing held, once it ends.
        let kept = Set(held.events.keys).union(liveIDs)
        if chats.keys.contains(where: { !kept.contains($0) }) {
            chats = chats.filter { kept.contains($0.key) }
        }
        reader.prune(before: cutoff, keeping: kept)
    }

    // MARK: Refreshing

    /// Runs after the current main-actor work, so a store's reload has stored its sessions by then; several taps and
    /// changes in a row make one refresh. At most one refresh runs per `refreshInterval`: the first after a quiet
    /// spell at once, a later one when the interval is up, with every change that came meanwhile.
    private func scheduleRefresh() {
        guard !refreshIsScheduled else { return }
        refreshIsScheduled = true
        let showing = showing
        // No longer than the interval, also when the clock was set back since.
        let wait = lastRefreshAt.map { min(Self.refreshInterval, Self.refreshInterval - clock().timeIntervalSince($0)) } ?? 0
        let sleep = sleep
        track { [weak self] in
            if wait > 0 {
                await sleep(.seconds(wait))
            }
            guard let self, self.showing == showing else { return }
            refreshIsScheduled = false
            refresh()
        }
    }

    /// A new day: the headers move, and the days shown grow by one so the oldest of them stays in view.
    private func dayChanged() {
        today = calendar.startOfDay(for: clock())
        guard isOpen, pendingTaps == nil else { return }
        shownDays = min(shownDays + 1, Self.maxDays)
        itemsAreStale = true
        refresh()
    }

    private func refresh() {
        guard isOpen, pendingTaps == nil else { return }
        let now = clock()
        lastRefreshAt = now
        lookForTmux()
        let sessions = currentSessions()
        currentSessionList = sessions
        for session in sessions {
            let chat = ControlRoomHistory.chat(session)
            if chats[session.id] != chat {
                chats[session.id] = chat
                itemsAreStale = true
            }
        }
        liveSessions = sessions.filter { !$0.isBlank }
        blankSessions = sessions.filter(\.isBlank)
        let ids = Set(sessions.map(\.id))
        let liveChanged = ids != liveIDs
        if liveChanged {
            liveIDs = ids
            liveChangedSincePrune = true
            itemsAreStale = true
        }
        if liveChanged || (!tmuxIsRequested && tmuxRetryAt.map { now >= $0 } ?? true) {
            tmuxIsRequested = true
            refreshTmux()
        }
        prune(now: now)
        if itemsAreStale {
            rebuildItems()
        }
        rebuildWaitingRequests(now: now)
        rebuildRows()
        requestReads()
        if liveChanged { unseenChats?.chatsChanged() }
    }

    /// Asks the reader for what the window shows: the rows' titles and previews, the feed's words, prompts and calls,
    /// and the call each waiting chat waits on, which its row shows even when the feed does not (one read per chat, as
    /// the feed's calls are read).
    private func requestReads() {
        let waiting = live.filter { $0.status == .waiting }.compactMap { waitingRequests[$0.id]?.item }
        reader.request(rows: live + ended, items: items + waiting, held: held, chats: chats)
        // A resumed chat has a title; its row shows no words.
        for row in blank {
            reader.readTitle(of: row.chat, turn: held.summaries[row.id]?.newestStop, activeAt: row.lastActivity)
        }
        noteWaitingCalls()
    }

    /// Both stores' sessions, blank ones included; a change refreshes once.
    private func currentSessions() -> [ClaudeSession] {
        guard !isObservingSessions else { return listed(claudeSessions() + codexSessions()) }
        isObservingSessions = true
        let showing = showing
        let sessions = withObservationTracking {
            claudeSessions() + codexSessions()
        } onChange: { [weak self] in
            // Called as a store changes its sessions, on the main actor where stores live; before the change is stored.
            MainActor.assumeIsolated {
                guard let self, self.showing == showing else { return }
                self.isObservingSessions = false
                self.scheduleRefresh()
            }
        }
        return listed(sessions)
    }

    /// `sessions` as the window lists them. A resumed chat is blank until its first prompt, with its title in the list; one
    /// that moved to another account or was continued is the chat it was, so it is not blank in its new session.
    private func listed(_ sessions: [ClaudeSession]) -> [ClaudeSession] {
        guard !movedChats.isEmpty else { return sessions }
        return sessions.map { session in
            guard let moved = movedChats[session.id], tmux.sessionName(for: session) == moved else { return session }
            guard session.isBlank else {
                movedChats[session.id] = nil
                return session
            }
            var session = session
            session.isBlank = false
            return session
        }
    }

    private func refreshTmux() {
        guard hasTmux else { return }
        let showing = showing
        track { [weak self] in
            await self?.readTmux(showing: showing)
        }
    }

    /// Lists Workdeck's tmux again for the opening `showing`, and takes the list while it is still that opening.
    /// `true` when it took it (the rows were built from it).
    @discardableResult
    private func readTmux(showing: Int) async -> Bool {
        let isKnown = await tmux.refresh()
        guard self.showing == showing else { return false }
        guard isKnown else {
            // A listing that failed says nothing of the sessions: the grid is left as it is, and tmux is asked
            // again at a refresh after `tmuxRetryInterval`.
            tmuxIsRequested = false
            tmuxRetryAt = clock().addingTimeInterval(Self.tmuxRetryInterval)
            return false
        }
        tmuxRetryAt = nil
        hasReadTmux = true
        if !movedChats.isEmpty {
            // The list may be the first with a moved chat's new session.
            scheduleRefresh()
        }
        rebuildRows()
        onTmuxRead?()
        return true
    }

    /// Lists Workdeck's tmux again now, as a refresh does (a pane's ×, pane close spec, which must not decide from a
    /// listing made before a split or a new window): `true` when the list was taken, `false` while the window is
    /// closed, when the listing failed, or when an end superseded it with no listing since.
    func readTmuxNow() async -> Bool {
        guard isOpen else { return false }
        return await readTmux(showing: showing)
    }

    /// Ends the tmux session `name` (a pane's ×, pane close spec): `true` when tmux ended it. tmux is then read again,
    /// as a refresh does, so `tmuxChats` no longer holds the session once this returns and the fill never puts it back.
    func endTmuxSession(_ name: String) async -> Bool {
        let showing = showing
        guard Self.isHere(name), await tmux.endSession(name: name) else { return false }
        movedChats = movedChats.filter { $0.value != name }
        guard isOpen, self.showing == showing else { return true }
        let tookList = await readTmux(showing: showing)
        // After a listing that failed too: tmux's own list dropped the session it ended.
        if !tookList, self.showing == showing {
            rebuildRows()
        }
        return true
    }

    /// Whether ending the tmux session `name` would end more than its chat (pane close spec): tmux's last listing has
    /// another pane in it (a split window, another window), or another live chat of either agent runs there (a nested
    /// agent, Codex's app-server running several). `nil` when the listing has no pane in it, so it cannot tell. The
    /// listing is the last one taken: `readTmuxNow` first for one made now.
    func tmuxSessionIsShared(_ name: String) -> Bool? {
        guard Self.isHere(name) else { return nil }
        let chats = (claudeSessions() + codexSessions()).count { tmux.sessionName(for: $0) == name }
        if chats > 1 { return true }
        switch tmux.paneCount(inSession: name) {
        case 0: return nil
        case 1: return false
        default: return true
        }
    }

    /// A session of tmux's last listing with one of the chat's names (`WorkdeckTmux.isSessionName`) in which no live chat of
    /// either agent is known to run: the chat may, with no hooks or before it reports. After `/clear` such a session runs
    /// another chat, which is known.
    func unknownTmuxSession(ofChat sessionID: String) -> String? {
        guard Self.isHere(sessionID) else { return nil }
        let known = Set((claudeSessions() + codexSessions()).compactMap(tmux.sessionName(for:)))
        return tmux.panes.first { WorkdeckTmux.isSessionName($0.name, forChat: sessionID) && !known.contains($0.name) }?.name
    }

    /// Whether tmux's last listing has the session `name`, whatever runs in it.
    func tmuxLists(_ name: String) -> Bool {
        Self.isHere(name) && tmux.isListed(name)
    }

    /// After tmux refused to end the session `name`: reads tmux again, and `true` only when that listing succeeded
    /// and no longer has the session, which is then gone already (pane close spec). A listing that failed, one that
    /// still has it, or a window that closed meanwhile says nothing is gone.
    func tmuxSessionIsGone(_ name: String) async -> Bool {
        guard isOpen, Self.isHere(name) else { return false }
        guard await readTmux(showing: showing) else { return false }
        return !tmux.isListed(name)
    }

    // MARK: Moving a chat to another account (dialogs spec §5)

    /// The process of a Claude Code chat that runs in the tmux session `name`, read from the store and tmux's last listing
    /// at each call, whether the window is open or not; `nil` when it runs elsewhere, and when its process is not known, is
    /// gone or was another's.
    func process(ofChat sessionID: String, inTmuxSession name: String) -> ChatProcess? {
        guard Self.isHere(sessionID), Self.isHere(name), let session = claudeSessions().first(where: { $0.id == sessionID }),
              tmux.sessionName(for: session) == name else { return nil }
        return ownProcess(of: session)
    }

    /// Whether `process` still runs. Another that has its PID by now started at another time.
    func isRunning(_ process: ChatProcess) -> Bool {
        liveness.startTime(of: process.pid) == process.startedAt
    }

    /// The process that sent the last of a chat's events, while it runs; also of a chat that ended, which the store has let
    /// go of. `nil` when no event is held, as with the window closed.
    func lastProcess(ofChat sessionID: String) -> ChatProcess? {
        guard Self.isHere(sessionID),
              let last = held.events[sessionID]?.filter({ $0.pid != nil }).max(by: { $0.time < $1.time }), let pid = last.pid,
              let started = liveness.startTime(of: pid), ClaudeSessionStore.isOwnProcess(startedAt: started, reportedAt: last.time)
        else { return nil }
        return ChatProcess(pid: pid, startedAt: started)
    }

    /// Whether the process of a chat that ended still runs, and no other chat since (`/clear`).
    func isLeaving(_ process: ChatProcess) -> Bool {
        isRunning(process) && !claudeSessions().contains { $0.pid == process.pid }
    }

    /// Every Claude Code chat that runs, as far as the store knows; one without a prompt yet too, as a resumed chat is.
    var liveClaudeIDs: Set<String> { Set(claudeSessions().map(\.id)) }

    /// The processes of those chats; one that took such a PID since is none.
    var claudeProcesses: Set<Int32> { Set(claudeSessions().compactMap { ownProcess(of: $0)?.pid }) }

    /// Those, and the panes of chats Workdeck started that have not told of themselves yet: a `claude` under none of them is a
    /// chat nobody knows. `nil` while a chat's process is not known: it may be any.
    var knownClaudeProcesses: Set<Int32>? {
        guard !claudeSessions().contains(where: { $0.pid == nil }) else { return nil }
        return claudeProcesses.union(tmux.unreportedPanes.compactMap(\.panePID))
    }

    /// The live chats of both agents by their process, one without a prompt yet too: whose the load is (load bar spec §3).
    var loadChats: [Int32: [String]] {
        (claudeSessions() + codexSessions()).reduce(into: [:]) { chats, session in
            if let process = ownProcess(of: session) { chats[process.pid, default: []].append(session.id) }
        }
    }

    /// What a live chat of `loadChats` is called; `nil` once it ended. One without a prompt yet has a title only when it was resumed.
    func loadName(of sessionID: String) -> (project: String, title: String?)? {
        if let row = live.first(where: { $0.id == sessionID }) { return (row.chat.project, row.title) }
        return (claudeSessions() + codexSessions()).first { $0.id == sessionID }.map { (ControlRoomHistory.chat($0).project, reader.titles[$0.id]) }
    }

    /// Whether any process runs the chat, as far as the store knows; one it knows no process of counts as running.
    func isRunning(chat sessionID: String) -> Bool {
        guard Self.isHere(sessionID), let session = claudeSessions().first(where: { $0.id == sessionID }) else { return false }
        return session.pid == nil || ownProcess(of: session) != nil
    }

    /// Whether the store has the chat and was never told its process.
    func isWithoutProcess(chat sessionID: String) -> Bool {
        claudeSessions().contains { $0.id == sessionID && $0.pid == nil }
    }

    private func ownProcess(of session: ClaudeSession) -> ChatProcess? {
        guard let pid = session.pid, let started = liveness.startTime(of: pid),
              ClaudeSessionStore.isOwnProcess(startedAt: started, of: session) else { return nil }
        return ChatProcess(pid: pid, startedAt: started)
    }

    /// The chat goes on in `tmuxSession`, moved to another account or continued after it ended: it is listed there under
    /// its title, though it has not said anything yet.
    func chatMoved(_ sessionID: String, to tmuxSession: String) async {
        guard Self.isHere(sessionID) else { return }
        movedChats[sessionID] = tmuxSession
        _ = await readTmuxNow()
    }

    /// Builds the feed from the chats active in the days shown; "Needs you" and a range with no message in it (which
    /// reaches back to the newest message) from every chat held.
    private func rebuildItems() {
        itemsAreStale = false
        itemRebuilds += 1
        let now = clock()
        let startOfToday = calendar.startOfDay(for: now)
        if startOfToday != today {
            today = startOfToday
        }
        // Every chat with activity gets its `FeedChat`, once: Ended lists all the kept days.
        for (id, summary) in held.summaries where summary.hasActivity && chats[id] == nil {
            chats[id] = ControlRoomHistory.chat(id, agent: held.agents[id] ?? .claudeCode, events: held.events[id] ?? [])
        }
        let rangeStart = ControlRoomHistory.rangeStart(days: shownDays, now: now, calendar: calendar)
        let reached = filter.chat.flatMap { id in chatLimits[id].map { (limit: $0, at: chatLimitsSince[id] ?? now) } }
        /// The items of the chats whose last event is at or after `since`: a chat that ended before it has no item there.
        func build(since: Date?) -> [FeedItem] {
            var shown: [String: [HookEvent]] = [:]
            for (id, summary) in held.summaries where summary.hasActivity && summary.last >= (since ?? .distantPast) {
                shown[id] = held.events[id]
            }
            return FeedBuilder.items(
                events: shown, chats: chats, live: liveIDs, limits: limits, reached: reached, sent: sentMessages, filter: filter, now: now,
                calendar: calendar
            )
        }
        let shownItems: [FeedItem]
        if filter.needsYouOnly {
            // "Needs you" lists every waiting request, whatever its day.
            shownItems = build(since: nil)
        } else {
            let recent = ControlRoomHistory.inRange(build(since: rangeStart), days: shownDays, now: now, calendar: calendar)
            shownItems = ControlRoomHistory.hasMessage(recent, since: rangeStart)
                ? recent
                : ControlRoomHistory.inRange(build(since: nil), days: shownDays, now: now, calendar: calendar)
        }
        if shownItems != items {
            items = shownItems
        }
        dropAnswered(shownItems)
        // A range that reached back to the newest message shows more days; earlier days continue from there.
        if !filter.needsYouOnly, case let .day(first)? = shownItems.first,
           let days = calendar.dateComponents([.day], from: first, to: startOfToday).day, days + 1 > shownDays {
            shownDays = min(days + 1, Self.maxDays)
        }
    }

    /// Works out the waiting request of each live chat that waits, again where its events changed: a chat at work or
    /// idle shows none, and one that never asked is skipped. Runs on each refresh, as a chat comes to wait without an
    /// event of its own (its store's status moved); unchanged chats cost a comparison.
    private func rebuildWaitingRequests(now: Date) {
        var requests: [String: ControlRoomWaitingRequest] = [:]
        var memo: [String: (summary: HeldEvents.Summary, count: Int, request: ControlRoomWaitingRequest?)] = [:]
        for session in liveSessions where session.status == .waiting {
            let id = session.id
            guard let summary = held.summaries[id], summary.newestNeedsYou != nil, let chat = chats[id], let events = held.events[id] else { continue }
            let request: ControlRoomWaitingRequest?
            if let known = waitingMemo[id], known.summary == summary, known.count == events.count {
                request = known.request
            } else {
                request = ControlRoomWaitingRequest.newest(in: events, of: chat, now: now, calendar: calendar)
            }
            memo[id] = (summary, events.count, request)
            requests[id] = request
        }
        waitingMemo = memo
        if requests != waitingRequests {
            waitingRequests = requests
        }
    }

    private func rebuildRows() {
        let titles = reader.titles
        let previews = ControlRoomChat.previews(reader.words.keys)
        let liveRows = ControlRoomChat.live(liveSessions, chats: chats, titles: titles, previews: previews) { [tmux] in
            tmux.sessionName(for: $0)
        }
        let blankRows = ControlRoomChat.live(blankSessions, chats: chats, titles: titles, previews: [:]) { [tmux] in
            tmux.sessionName(for: $0)
        }
        let tmuxRows = ControlRoomTmuxChat.bySession(currentSessionList, titles: titles) { [tmux] in
            tmux.sessionName(for: $0)
        }
        rebuildChatLimits(in: tmuxRows)
        let (markedTmuxRows, markedLiveRows) = (marked(tmuxRows), marked(liveRows))
        show(tmuxRows: markedTmuxRows)
        let endedRows = ControlRoomChat.ended(
            held.summaries,
            live: liveIDs,
            chats: chats,
            titles: titles,
            previews: previews,
            since: clock().addingTimeInterval(-FeedBuilder.history)
        )
        let left = Set((live + blank).map(\.id)).subtracting((markedLiveRows + blankRows).map(\.id))
        for id in left {
            leftAt[id] = clock()
        }
        if markedLiveRows != live {
            live = markedLiveRows
        }
        if blankRows != blank {
            blank = blankRows
        }
        if endedRows != ended {
            ended = endedRows
        }
        // One that ended without a message, as `/clear` ends it, has no row under Ended, and its feed nothing to show.
        if let id = filter.chat, left.contains(id), !endedRows.contains(where: { $0.id == id }) {
            filter.chat = nil
        }
        noteWaitingCalls()
    }

    /// Runs `work` on the main actor and keeps it until it ends, for `settle()`.
    @discardableResult
    private func track(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task { [weak self] in
            await work()
            self?.tasks[id] = nil
        }
        tasks[id] = task
        return task
    }
}

/// A live chat's newest "needs you" that nothing answered yet, as the feed builds it (spec §12.7): what its row says it
/// asks. The request is the hook's summary; the call is read by the reader as the feed's are.
nonisolated struct ControlRoomWaitingRequest: Equatable, Sendable {
    let chat: FeedChat
    let request: String
    let key: TurnKey
    /// The waiting call's ID; `nil` when no call is sure (a subagent's prompt) or none was made.
    let call: String?

    /// As the feed's item, for the reader.
    var item: FeedItem {
        .needsYou(chat, request: request, key: key, call: call, answered: false)
    }

    /// The newest unanswered request in a live chat's `events`; `nil` when every request was answered or none was made.
    static func newest(in events: [HookEvent], of chat: FeedChat, now: Date, calendar: Calendar) -> ControlRoomWaitingRequest? {
        let items = FeedBuilder.items(
            events: [chat.sessionID: events],
            chats: [chat.sessionID: chat],
            live: [chat.sessionID],
            limits: [],
            filter: FeedFilter(chat: chat.sessionID, needsYouOnly: true),
            now: now,
            calendar: calendar
        )
        for item in items.reversed() {
            if case let .needsYou(chat, request, key, call, false) = item {
                return ControlRoomWaitingRequest(chat: chat, request: request, key: key, call: call)
            }
        }
        return nil
    }
}
