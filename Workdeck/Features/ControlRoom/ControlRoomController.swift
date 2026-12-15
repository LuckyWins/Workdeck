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
    /// A tapped "needs you" this recent may have its words not written yet: it is read once more if they are missing.
    /// An older one is a line read again (a relaunch, a recreated file).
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
            requestReads()
        }
    }
    private(set) var items: [FeedItem] = []
    /// Days the feed shows, today included.
    private(set) var shownDays = initialDays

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
    @ObservationIgnored private var events: [String: [HookEvent]] = [:]
    @ObservationIgnored private var seen: [String: Set<HookEventKey>] = [:]
    @ObservationIgnored private var summaries: [String: Summary] = [:]
    @ObservationIgnored private var agents: [String: AgentKind] = [:]
    @ObservationIgnored private var chats: [String: FeedChat] = [:]
    @ObservationIgnored private var liveSessions: [ClaudeSession] = []
    @ObservationIgnored private var liveIDs: Set<String> = []
    /// Tapped while the history loads, taken after it; `nil` otherwise.
    @ObservationIgnored private var pendingTaps: [(AgentKind, [HookEvent])]?
    @ObservationIgnored private var itemsAreStale = true
    @ObservationIgnored private var refreshIsScheduled = false
    @ObservationIgnored private var isObservingSessions = false
    /// Changes on every open and close, so work started while shown never lands after the window closed.
    @ObservationIgnored private var showing = 0
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    /// What the list needs of a session's events without walking them.
    private struct Summary {
        var last: Date
        var hasActivity = false
        /// The newest `Stop` or "needs you": the turn whose words preview the chat.
        var newestWords: Date?
    }

    /// `historyDirectories`: each agent's live event folder and its archive.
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
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.claudeSessions = claudeSessions
        self.codexSessions = codexSessions
        self.historyDirectories = historyDirectories
        reader = ControlRoomReader(source: words, sleep: sleep)
        self.tmux = tmux
        self.activateClaude = activateClaude
        self.activateCodex = activateCodex
        self.clock = clock
        self.calendar = calendar
        reader.onRead = { [weak self] in self?.rebuildRows() }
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
        guard shownDays < Self.maxDays else { return }
        shownDays += 1
        guard isOpen, pendingTaps == nil else { return }
        rebuildItems()
        requestReads()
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
        guard !takeTapped(batch, from: agent).isEmpty else { return }
        scheduleRefresh()
    }

    /// An alert the notch showed; limit alerts stay for Everyone while Workdeck runs (spec §5, §7a).
    func noteAlert(_ alert: LimitsAlert, at date: Date) {
        guard let label = Self.limitLabel(alert) else { return }
        let cutoff = clock().addingTimeInterval(-FeedBuilder.history)
        limits = limits.filter { $0.0 >= cutoff } + [(date, label)]
        itemsAreStale = true
        guard isOpen, pendingTaps == nil else { return }
        scheduleRefresh()
    }

    static func limitLabel(_ alert: LimitsAlert) -> String? {
        switch alert {
        case .threshold, .reset:
            let title = LimitsText.alertTitle(alert, showsAccount: true)
            return alert.agent == .codex ? "\(title) · \(AgentKind.codex.name)" : title
        case .sessionFinished, .sessionNeedsYou, .updateAvailable:
            return nil
        }
    }

    /// Waits for the history load, the reads and a scheduled refresh to finish (tests).
    func settle() async {
        repeat {
            while let task = tasks.values.first {
                await task.value
            }
            await reader.settle()
        } while !tasks.isEmpty || !reader.isIdle
    }

    // MARK: Opening and closing

    private func startShowing() {
        showing += 1
        let showing = showing
        pendingTaps = []
        let directories = historyDirectories
        let since = clock().addingTimeInterval(-FeedBuilder.history)
        track { [weak self] in
            let history = await Self.loadHistory(directories, since: since)
            guard let self, self.showing == showing else { return }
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
                takeTapped(batch, from: agent)
            }
            itemsAreStale = true
            refresh()
        }
    }

    private func stopShowing() {
        showing += 1
        pendingTaps = nil
        events = [:]
        seen = [:]
        summaries = [:]
        agents = [:]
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

    /// Adds the events not held yet; a line delivered twice (history and tap, or a file read again) is taken once.
    @discardableResult
    private func take(_ batch: [HookEvent], from agent: AgentKind) -> [HookEvent] {
        var taken: [HookEvent] = []
        for event in batch {
            guard seen[event.sessionID, default: []].insert(HookEventKey(event)).inserted else { continue }
            events[event.sessionID, default: []].append(event)
            var summary = summaries[event.sessionID] ?? Summary(last: event.time)
            summary.last = max(summary.last, event.time)
            summary.hasActivity = summary.hasActivity || ControlRoomHistory.isActivity(event)
            if ControlRoomHistory.hasWords(event) {
                summary.newestWords = max(summary.newestWords ?? event.time, event.time)
            }
            summaries[event.sessionID] = summary
            if agents[event.sessionID] == nil {
                agents[event.sessionID] = agent
            }
            taken.append(event)
        }
        if !taken.isEmpty {
            itemsAreStale = true
        }
        return taken
    }

    /// Also during the history load, which may take the line first.
    @discardableResult
    private func takeTapped(_ batch: [HookEvent], from agent: AgentKind) -> [HookEvent] {
        let recent = clock().addingTimeInterval(-Self.freshNeedsYou)
        for event in batch where ControlRoomHistory.isNeedsYou(event) && event.time >= recent {
            reader.noteFresh(TurnKey(sessionID: event.sessionID, end: event.time))
        }
        return take(batch, from: agent)
    }

    private func keepInterrupts(_ batch: [HookEvent], from agent: AgentKind) {
        let added = batch.filter { event in event.name == .interrupt && !interrupts.contains { $0.1 == event } }
        guard !added.isEmpty else { return }
        let cutoff = clock().addingTimeInterval(-FeedBuilder.history)
        interrupts = interrupts.filter { $0.1.time >= cutoff } + added.map { (agent, $0) }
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

    private func refresh() {
        guard isOpen, pendingTaps == nil else { return }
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
        if itemsAreStale {
            rebuildItems()
        }
        rebuildRows()
        requestReads()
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
        var shown: [String: [HookEvent]] = [:]
        for (id, sessionEvents) in events where summaries[id]?.hasActivity == true {
            shown[id] = sessionEvents
            if chats[id] == nil {
                chats[id] = ControlRoomHistory.chat(id, agent: agents[id] ?? .claudeCode, events: sessionEvents)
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
           let days = calendar.dateComponents([.day], from: first, to: calendar.startOfDay(for: now)).day, days + 1 > shownDays {
            shownDays = min(days + 1, Self.maxDays)
        }
    }

    private func rebuildRows() {
        let titles = reader.titles
        var previews: [String: TurnKey] = [:]
        for key in reader.words.keys where key.end > previews[key.sessionID]?.end ?? .distantPast {
            previews[key.sessionID] = key
        }
        let liveRows = ControlRoomChat.grouped(liveSessions.map { session in
            ControlRoomChat(
                chat: chats[session.id] ?? ControlRoomHistory.chat(session),
                title: titles[session.id],
                status: session.status,
                inTmux: tmux.sessionName(for: session) != nil,
                lastActivity: session.lastEventAt,
                preview: previews[session.id]
            )
        })
        let cutoff = clock().addingTimeInterval(-FeedBuilder.history)
        let endedRows = ControlRoomChat.byEnd(summaries.compactMap { id, summary in
            guard !liveIDs.contains(id), summary.hasActivity, summary.last >= cutoff, let chat = chats[id] else { return nil }
            return ControlRoomChat(chat: chat, title: titles[id], status: nil, inTmux: false, lastActivity: summary.last, preview: previews[id])
        })
        if liveRows != live {
            live = liveRows
        }
        if endedRows != ended {
            ended = endedRows
        }
    }

    // MARK: Reading words and titles

    /// Titles of the listed chats; words of the turns the feed shows and of each listed chat's newest. Each once.
    private func requestReads() {
        let rows = live + ended
        var wanted: [String: [TurnKey]] = [:]
        for row in rows {
            reader.readTitle(of: row.chat)
            if let end = summaries[row.id]?.newestWords {
                wanted[row.id, default: []].append(TurnKey(sessionID: row.id, end: end))
            }
        }
        for item in items {
            switch item {
            case let .words(_, key), let .needsYou(_, _, key, _): wanted[key.sessionID, default: []].append(key)
            case .you, .steps, .system, .day: break
            }
        }
        for (id, keys) in wanted.sorted(by: { $0.key < $1.key }) {
            if let chat = chats[id] {
                reader.readWords(keys, of: chat, events: events[id] ?? [])
            }
        }
    }

    /// Runs `work` on the main actor and keeps it until it ends, for `settle()`.
    private func track(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        tasks[id] = Task { [weak self] in
            await work()
            self?.tasks[id] = nil
        }
    }
}
