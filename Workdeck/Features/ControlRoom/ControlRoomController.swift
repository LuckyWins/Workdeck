import Foundation
import Observation

/// Control Room's model (control room spec §4–§7a): the live and ended chats, the feed's items and the agents' words.
/// Live chats are the session stores' own, as the notch shows them; the feed's events come from the stores' tap and,
/// once when the window opens, from the kept days' event files and archive. Nothing is read while the window is
/// closed, and closing drops everything but the limit alerts. Titles and words are display-only: never stored, logged
/// or passed on.
@Observable
final class ControlRoomController {
    /// The feed opens on today and yesterday; `loadEarlierDays()` reaches back a day at a time.
    static let initialDays = 2
    static let maxDays = 7
    /// A "needs you" this recent may have its words not written yet: it is read once more if they are missing. An
    /// older one is a line read again (a relaunch, a recreated file).
    static let freshNeedsYou: TimeInterval = 30

    /// Set by the window as it appears and disappears.
    var isOpen = false {
        didSet {
            guard isOpen != oldValue else { return }
            if isOpen { startShowing() } else { stopShowing() }
            onOpenChange?(isOpen)
        }
    }
    @ObservationIgnored var onOpenChange: ((Bool) -> Void)?

    private(set) var live: [ControlRoomChat] = []
    private(set) var ended: [ControlRoomChat] = []
    var filter = FeedFilter(chat: nil, needsYouOnly: false) {
        didSet {
            guard filter != oldValue, isOpen, pendingTaps == nil else { return }
            rebuildItems()
            reader.request(rows: live + ended, items: items, held: held, chats: chats)
        }
    }
    private(set) var items: [FeedItem] = []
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

    // Kept while closed: limit alerts (in no file) and the interrupts the store adds (in no file either).
    @ObservationIgnored private var limits: [(Date, String)] = []
    @ObservationIgnored private var interrupts: [(AgentKind, HookEvent)] = []

    // Held while open.
    @ObservationIgnored private var held = HeldEvents()
    @ObservationIgnored private var chats: [String: FeedChat] = [:]
    @ObservationIgnored private var liveSessions: [ClaudeSession] = []
    @ObservationIgnored private var liveIDs: Set<String> = []
    /// Tapped while the history loads, taken after it; `nil` otherwise.
    @ObservationIgnored private var pendingTaps: [(AgentKind, [HookEvent])]?
    @ObservationIgnored private var historyLoad: Task<Void, Never>?
    @ObservationIgnored private var itemsAreStale = true
    @ObservationIgnored private var refreshIsScheduled = false
    @ObservationIgnored private var isObservingSessions = false
    /// Changes on every open and close, so work started while shown never lands after the window closed.
    @ObservationIgnored private var showing = 0
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    /// `historyDirectories`: each agent's live event folder and its archive. `dayChanges` calls its handler when the
    /// calendar day changes.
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
        dayChanges: (@escaping @MainActor @Sendable () -> Void) -> Void = { ControlRoomController.observeDayChanges($0) }
    ) {
        self.claudeSessions = claudeSessions
        self.codexSessions = codexSessions
        self.historyDirectories = historyDirectories
        reader = ControlRoomReader(source: words, sleep: sleep, clock: clock)
        self.tmux = tmux
        self.activateClaude = activateClaude
        self.activateCodex = activateCodex
        self.clock = clock
        self.calendar = calendar
        today = calendar.startOfDay(for: clock())
        reader.onRead = { [weak self] in self?.rebuildRows() }
        dayChanges { [weak self] in self?.dayChanged() }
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

    /// Brings the chat's terminal forward as a click on it in the notch does.
    func open(_ sessionID: String) {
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
        reader.request(rows: live + ended, items: items, held: held, chats: chats)
    }

    // MARK: Inputs

    /// A store's tap: the raw events it read, in file order.
    func receive(_ batch: [HookEvent], from agent: AgentKind) {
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

    // MARK: Opening and closing

    private func startShowing() {
        showing += 1
        let showing = showing
        pendingTaps = []
        isLoading = true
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
        pendingTaps = nil
        isLoading = false
        held = HeldEvents()
        chats = [:]
        liveSessions = []
        liveIDs = []
        reader.reset()
        refreshIsScheduled = false
        isObservingSessions = false
        items = []
        live = []
        ended = []
        shownDays = Self.initialDays
        itemsAreStale = true
    }

    @concurrent
    private nonisolated static func loadHistory(_ directories: [AgentKind: [URL]], since: Date) async -> [AgentKind: [String: [HookEvent]]] {
        directories.mapValues { ControlRoomHistory.load(directories: $0, since: since) }
    }

    // MARK: Events

    /// Holds the events not held yet, from the history or the tap; a "needs you" that just came is marked fresh.
    @discardableResult
    private func take(_ batch: [HookEvent], from agent: AgentKind) -> [HookEvent] {
        let now = clock()
        let taken = held.take(batch, from: agent, cutoff: now.addingTimeInterval(-FeedBuilder.history))
        guard !taken.isEmpty else { return [] }
        itemsAreStale = true
        let recent = now.addingTimeInterval(-Self.freshNeedsYou)
        for event in taken where ControlRoomHistory.isNeedsYou(event) && event.time >= recent {
            reader.noteFresh(TurnKey(sessionID: event.sessionID, end: event.time))
        }
        return taken
    }

    private func keepInterrupts(_ batch: [HookEvent], from agent: AgentKind) {
        let added = batch.filter { event in event.name == .interrupt && !interrupts.contains { $0.1 == event } }
        guard !added.isEmpty else { return }
        let cutoff = clock().addingTimeInterval(-FeedBuilder.history)
        interrupts = interrupts.filter { $0.1.time >= cutoff } + added.map { (agent, $0) }
    }

    /// Lets go of what is past the kept days: events, their chats and words, limits and interrupts.
    private func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-FeedBuilder.history)
        limits = limits.filter { $0.0 >= cutoff }
        interrupts = interrupts.filter { $0.1.time >= cutoff }
        if held.prune(before: cutoff, live: liveIDs) {
            itemsAreStale = true
        }
        // Also a chat that was live with nothing held, once it ends.
        let kept = Set(held.events.keys).union(liveIDs)
        if chats.keys.contains(where: { !kept.contains($0) }) {
            chats = chats.filter { kept.contains($0.key) }
        }
        reader.prune(before: cutoff, keeping: kept)
    }

    // MARK: Refreshing

    /// Runs after the current main-actor work, so a store's reload has stored its sessions by then; several taps and
    /// changes in a row make one refresh.
    private func scheduleRefresh() {
        guard !refreshIsScheduled else { return }
        refreshIsScheduled = true
        let showing = showing
        track { [weak self] in
            guard let self, self.showing == showing else { return }
            refreshIsScheduled = false
            refresh()
        }
    }

    private func dayChanged() {
        today = calendar.startOfDay(for: clock())
        guard isOpen, pendingTaps == nil else { return }
        itemsAreStale = true
        refresh()
    }

    private func refresh() {
        guard isOpen, pendingTaps == nil else { return }
        let now = clock()
        let sessions = currentSessions()
        for session in sessions {
            let chat = ControlRoomHistory.chat(session)
            if chats[session.id] != chat {
                chats[session.id] = chat
                itemsAreStale = true
            }
        }
        liveSessions = sessions.filter { !$0.isBlank }
        let ids = Set(sessions.map(\.id))
        if ids != liveIDs {
            liveIDs = ids
            itemsAreStale = true
            refreshTmux()
        }
        prune(now: now)
        if itemsAreStale {
            rebuildItems()
        }
        rebuildRows()
        reader.request(rows: live + ended, items: items, held: held, chats: chats)
    }

    /// Both stores' sessions, blank ones included (live, but not listed); a change refreshes once.
    private func currentSessions() -> [ClaudeSession] {
        guard !isObservingSessions else { return claudeSessions() + codexSessions() }
        isObservingSessions = true
        let showing = showing
        return withObservationTracking {
            claudeSessions() + codexSessions()
        } onChange: { [weak self] in
            // Called as a store changes its sessions, on the main actor where stores live; before the change is stored.
            MainActor.assumeIsolated {
                guard let self, self.showing == showing else { return }
                self.isObservingSessions = false
                self.scheduleRefresh()
            }
        }
    }

    private func refreshTmux() {
        guard tmux.isAvailable else { return }
        let showing = showing
        track { [weak self] in
            guard let self else { return }
            await tmux.refresh()
            guard self.showing == showing else { return }
            rebuildRows()
        }
    }

    private func rebuildItems() {
        itemsAreStale = false
        let now = clock()
        let startOfToday = calendar.startOfDay(for: now)
        if startOfToday != today {
            today = startOfToday
        }
        var shown: [String: [HookEvent]] = [:]
        for (id, sessionEvents) in held.events where held.summaries[id]?.hasActivity == true {
            shown[id] = sessionEvents
            if chats[id] == nil {
                chats[id] = ControlRoomHistory.chat(id, agent: held.agents[id] ?? .claudeCode, events: sessionEvents)
            }
        }
        let all = FeedBuilder.items(events: shown, chats: chats, live: liveIDs, limits: limits, filter: filter, now: now, calendar: calendar)
        // "Needs you" lists every waiting request, whatever its day.
        let shownItems = filter.needsYouOnly ? all : ControlRoomHistory.inRange(all, days: shownDays, now: now, calendar: calendar)
        if shownItems != items {
            items = shownItems
        }
        // A range that reached back to the newest message shows more days; earlier days continue from there.
        if !filter.needsYouOnly, case let .day(first)? = shownItems.first,
           let days = calendar.dateComponents([.day], from: first, to: startOfToday).day, days + 1 > shownDays {
            shownDays = min(days + 1, Self.maxDays)
        }
    }

    private func rebuildRows() {
        let titles = reader.titles
        let previews = ControlRoomChat.previews(reader.words.keys)
        let liveRows = ControlRoomChat.live(liveSessions, chats: chats, titles: titles, previews: previews) { [tmux] in
            tmux.sessionName(for: $0) != nil
        }
        let endedRows = ControlRoomChat.ended(
            held.summaries,
            live: liveIDs,
            chats: chats,
            titles: titles,
            previews: previews,
            since: clock().addingTimeInterval(-FeedBuilder.history)
        )
        if liveRows != live {
            live = liveRows
        }
        if endedRows != ended {
            ended = endedRows
        }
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
