import Foundation
import Observation

/// Reads the agents' words, the prompts, the waiting calls and the chats' titles for Control Room (control room spec
/// §6, §7a, §12.4, §12.5): one read at a time, off the main actor inside the source; each turn's words and prompt once,
/// each waiting call once per ID, and each title once and again after each new `Stop` (a new chat gets its title after
/// its first turn, a renamed one its new title). What it read is held in memory only, never stored or logged; `prune`
/// drops what is past the kept days and `reset()` drops all of it.
@Observable
final class ControlRoomReader {
    /// A turn that just ended, a "needs you" or a prompt that just came, whose words, call or prompt were not found, is
    /// read once more after this: the agent may not have written them yet.
    static let retryDelay: Duration = .seconds(1)

    private(set) var words: [TurnKey: AgentWords] = [:]
    private(set) var titles: [String: String] = [:]
    /// The prompt of each turn shown, by its `UserPromptSubmit`.
    private(set) var prompts: [PromptKey: AgentWords] = [:]
    /// The call each "needs you" shown waits on, by the item's key.
    private(set) var calls: [TurnKey: PendingCall] = [:]
    /// Something new was read.
    @ObservationIgnored var onRead: (() -> Void)?

    @ObservationIgnored private let source: any AgentWordsSource
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var askedWords: Set<TurnKey> = []
    @ObservationIgnored private var askedPrompts: Set<PromptKey> = []
    /// The call ID each "needs you" was last asked for: a call written late may change it.
    @ObservationIgnored private var askedCalls: [TurnKey: String] = [:]
    /// The newest `Stop` each chat's title was asked after; `.distantPast` for a chat asked before its first.
    @ObservationIgnored private var titleTurns: [String: Date] = [:]
    /// Turns that just ended and "needs you" turns that just came: their words and call may not be written yet.
    @ObservationIgnored private var fresh: Set<TurnKey> = []
    /// Prompts that just came: their lines may not be written yet.
    @ObservationIgnored private var freshPrompts: Set<PromptKey> = []
    @ObservationIgnored private var queue: [Read] = []
    @ObservationIgnored private var isReading = false
    /// Changes on every reset, so a read started before it never lands after it.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    private enum Read {
        case words(FeedChat, keys: [TurnKey], turnEnds: [Date], isRetry: Bool)
        case prompts(FeedChat, keys: [PromptKey], starts: [Date], isRetry: Bool)
        case call(FeedChat, key: TurnKey, id: String, isRetry: Bool)
        case title(FeedChat, activeAt: Date)
    }

    init(source: any AgentWordsSource, sleep: @escaping @Sendable (Duration) async -> Void, clock: @escaping () -> Date = { Date() }) {
        self.source = source
        self.sleep = sleep
        self.clock = clock
    }

    var isIdle: Bool {
        tasks.isEmpty
    }

    /// A `Stop` or "needs you" that just came, by the tap or the history load: read once more if its words, or the
    /// call it waits on, are not there yet.
    func noteFresh(_ key: TurnKey) {
        fresh.insert(key)
    }

    /// A `UserPromptSubmit` that just came, by the tap or the history load: read once more if its prompt is not there
    /// yet.
    func noteFreshPrompt(_ key: PromptKey) {
        freshPrompts.insert(key)
    }

    /// Titles of `rows` (again after each new `Stop`); words of the turns `items` show and of each row's newest; the
    /// prompts of the "You" items and the calls the "needs you" items wait on.
    func request(rows: [ControlRoomChat], items: [FeedItem], held: HeldEvents, chats: [String: FeedChat]) {
        var wanted: [String: [TurnKey]] = [:]
        var wantedPrompts: [String: [PromptKey]] = [:]
        var wantedCalls: [(chat: FeedChat, key: TurnKey, id: String)] = []
        for row in rows {
            let summary = held.summaries[row.id]
            readTitle(of: row.chat, turn: summary?.newestStop, activeAt: summary?.newestStop ?? row.lastActivity)
            if let end = summary?.newestWords {
                wanted[row.id, default: []].append(TurnKey(sessionID: row.id, end: end))
            }
        }
        for item in items {
            switch item {
            case let .words(_, key):
                wanted[key.sessionID, default: []].append(key)
            case let .needsYou(chat, _, key, call, _):
                wanted[key.sessionID, default: []].append(key)
                if let call {
                    wantedCalls.append((chat, key, call))
                }
            case let .you(chat, at):
                wantedPrompts[chat.sessionID, default: []].append(PromptKey(sessionID: chat.sessionID, at: at))
            case .steps, .system, .day:
                break
            }
        }
        for (id, keys) in wanted.sorted(by: { $0.key < $1.key }) {
            if let chat = chats[id] {
                readWords(keys, of: chat, events: held.events[id] ?? [])
            }
        }
        for wantedCall in wantedCalls {
            readCall(wantedCall.id, key: wantedCall.key, of: wantedCall.chat)
        }
        for (id, keys) in wantedPrompts.sorted(by: { $0.key < $1.key }) {
            if let chat = chats[id] {
                readPrompts(keys, of: chat, events: held.events[id] ?? [])
            }
        }
    }

    /// Asks for the title once, and again for each newer `turn` (the chat's newest `Stop`); a title not found keeps the
    /// one already read.
    func readTitle(of chat: FeedChat, turn: Date?, activeAt: Date) {
        let turn = turn ?? .distantPast
        if let asked = titleTurns[chat.sessionID], asked >= turn { return }
        titleTurns[chat.sessionID] = turn
        enqueue(.title(chat, activeAt: activeAt))
    }

    /// Reads the keys not asked for yet; `events` are the chat's, which bound each turn.
    func readWords(_ keys: [TurnKey], of chat: FeedChat, events: [HookEvent]) {
        let new = keys.filter { askedWords.insert($0).inserted }
        guard !new.isEmpty else { return }
        enqueue(.words(chat, keys: new, turnEnds: ControlRoomHistory.turnEnds(for: new, in: events), isRetry: false))
    }

    /// Reads the prompts not asked for yet; `events` are the chat's, whose prompts near each key are read with it.
    func readPrompts(_ keys: [PromptKey], of chat: FeedChat, events: [HookEvent]) {
        let new = keys.filter { askedPrompts.insert($0).inserted }
        guard !new.isEmpty else { return }
        enqueue(.prompts(chat, keys: new, starts: ControlRoomHistory.promptStarts(for: new, in: events), isRetry: false))
    }

    /// Reads the call `id` the "needs you" at `key` waits on, unless it was the last one asked for there; a call read
    /// for another ID before is let go.
    func readCall(_ id: String, key: TurnKey, of chat: FeedChat) {
        guard askedCalls[key] != id else { return }
        askedCalls[key] = id
        if calls[key] != nil {
            calls[key] = nil
        }
        enqueue(.call(chat, key: key, id: id, isRetry: false))
    }

    /// Drops words, calls and prompts of turns before `cutoff`, and the titles of chats no longer held.
    func prune(before cutoff: Date, keeping sessions: Set<String>) {
        if words.keys.contains(where: { $0.end < cutoff }) {
            words = words.filter { $0.key.end >= cutoff }
        }
        if askedWords.contains(where: { $0.end < cutoff }) {
            askedWords = askedWords.filter { $0.end >= cutoff }
        }
        if fresh.contains(where: { $0.end < cutoff }) {
            fresh = fresh.filter { $0.end >= cutoff }
        }
        if calls.keys.contains(where: { $0.end < cutoff }) {
            calls = calls.filter { $0.key.end >= cutoff }
        }
        if askedCalls.keys.contains(where: { $0.end < cutoff }) {
            askedCalls = askedCalls.filter { $0.key.end >= cutoff }
        }
        if prompts.keys.contains(where: { $0.at < cutoff }) {
            prompts = prompts.filter { $0.key.at >= cutoff }
        }
        if askedPrompts.contains(where: { $0.at < cutoff }) {
            askedPrompts = askedPrompts.filter { $0.at >= cutoff }
        }
        if freshPrompts.contains(where: { $0.at < cutoff }) {
            freshPrompts = freshPrompts.filter { $0.at >= cutoff }
        }
        if titles.keys.contains(where: { !sessions.contains($0) }) {
            titles = titles.filter { sessions.contains($0.key) }
        }
        if titleTurns.keys.contains(where: { !sessions.contains($0) }) {
            titleTurns = titleTurns.filter { sessions.contains($0.key) }
        }
    }

    func reset() {
        generation += 1
        words = [:]
        titles = [:]
        prompts = [:]
        calls = [:]
        askedWords = []
        askedPrompts = []
        askedCalls = [:]
        titleTurns = [:]
        fresh = []
        freshPrompts = []
        queue = []
        isReading = false
    }

    /// For tests only: waits for every read, a retry's wait included.
    func settle() async {
        while let task = tasks.values.first {
            await task.value
        }
    }

    private func enqueue(_ read: Read) {
        queue.append(read)
        guard !isReading else { return }
        isReading = true
        let generation = generation
        track { [weak self] in
            while let self, self.generation == generation, !queue.isEmpty {
                await perform(queue.removeFirst(), generation: generation)
            }
            if let self, self.generation == generation {
                isReading = false
            }
        }
    }

    private func perform(_ read: Read, generation: Int) async {
        switch read {
        case let .title(chat, activeAt):
            let title = await source.title(for: chat, activeAt: activeAt)
            guard self.generation == generation, let title, title != titles[chat.sessionID] else { return }
            titles[chat.sessionID] = title
            onRead?()
        case let .words(chat, keys, turnEnds, isRetry):
            // The retry looks for a transcript the first read did not find: it may have been written since.
            let activeAt = isRetry ? clock() : turnEnds.max() ?? clock()
            let found = await source.words(for: chat, turnEnds: turnEnds, activeAt: activeAt)
            guard self.generation == generation else { return }
            var missing: [TurnKey] = []
            for key in keys {
                if let text = found[key.end] {
                    words[key] = text
                } else if !isRetry, fresh.contains(key) {
                    missing.append(key)
                }
            }
            if keys.contains(where: { found[$0.end] != nil }) {
                onRead?()
            }
            if !missing.isEmpty {
                retry(.words(chat, keys: missing, turnEnds: turnEnds, isRetry: true), generation: generation)
            }
        case let .prompts(chat, keys, starts, isRetry):
            let activeAt = isRetry ? clock() : starts.max() ?? clock()
            let found = await source.prompts(for: chat, starts: starts, activeAt: activeAt)
            guard self.generation == generation else { return }
            var missing: [PromptKey] = []
            var landed = false
            // A key pruned meanwhile is not held again.
            for key in keys where askedPrompts.contains(key) {
                if let text = found[key.at] {
                    prompts[key] = text
                    landed = true
                } else if !isRetry, freshPrompts.contains(key) {
                    missing.append(key)
                }
            }
            if landed {
                onRead?()
            }
            if !missing.isEmpty {
                retry(.prompts(chat, keys: missing, starts: starts, isRetry: true), generation: generation)
            }
        case let .call(chat, key, id, isRetry):
            let found = await source.call(for: chat, id: id, activeAt: isRetry ? clock() : key.end)
            // Pruned meanwhile, or asked for another ID since: that read decides.
            guard self.generation == generation, askedCalls[key] == id else { return }
            if let found {
                calls[key] = found
                onRead?()
            } else if !isRetry, fresh.contains(key) {
                retry(.call(chat, key: key, id: id, isRetry: true), generation: generation)
            }
        }
    }

    private func retry(_ read: Read, generation: Int) {
        let sleep = sleep
        track { [weak self] in
            await sleep(Self.retryDelay)
            guard let self, self.generation == generation else { return }
            enqueue(read)
        }
    }

    private func track(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        tasks[id] = Task { [weak self] in
            await work()
            self?.tasks[id] = nil
        }
    }
}

/// Titles, words, prompts and calls stay out of reflection and `dump`.
extension ControlRoomReader: CustomReflectable {
    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}
