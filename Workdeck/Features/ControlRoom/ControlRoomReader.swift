import Foundation
import Observation

/// Reads the agents' words and the chats' titles for Control Room (control room spec §6, §7a): one read at a time, off
/// the main actor inside the source; each turn's words once, and each title once and again after each new `Stop` (a new
/// chat gets its title after its first turn, a renamed one its new title). What it read is held in memory only, never
/// stored or logged; `prune` drops what is past the kept days and `reset()` drops all of it.
@Observable
final class ControlRoomReader {
    /// A turn that just ended or a "needs you" that just came, whose words were not found, is read once more after
    /// this: the agent may not have written them yet.
    static let retryDelay: Duration = .seconds(1)

    private(set) var words: [TurnKey: AgentWords] = [:]
    private(set) var titles: [String: String] = [:]
    /// Something new was read.
    @ObservationIgnored var onRead: (() -> Void)?

    @ObservationIgnored private let source: any AgentWordsSource
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var askedWords: Set<TurnKey> = []
    /// The newest `Stop` each chat's title was asked after; `.distantPast` for a chat asked before its first.
    @ObservationIgnored private var titleTurns: [String: Date] = [:]
    /// Turns that just ended and "needs you" turns that just came: their words may not be written yet.
    @ObservationIgnored private var fresh: Set<TurnKey> = []
    @ObservationIgnored private var queue: [Read] = []
    @ObservationIgnored private var isReading = false
    /// Changes on every reset, so a read started before it never lands after it.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    private enum Read {
        case words(FeedChat, keys: [TurnKey], turnEnds: [Date], isRetry: Bool)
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

    /// A `Stop` or "needs you" that just came, by the tap or the history load: read once more if its words are not
    /// there yet.
    func noteFresh(_ key: TurnKey) {
        fresh.insert(key)
    }

    /// Titles of `rows` (again after each new `Stop`); words of the turns `items` show and of each row's newest.
    func request(rows: [ControlRoomChat], items: [FeedItem], held: HeldEvents, chats: [String: FeedChat]) {
        var wanted: [String: [TurnKey]] = [:]
        for row in rows {
            let summary = held.summaries[row.id]
            readTitle(of: row.chat, turn: summary?.newestStop, activeAt: summary?.newestStop ?? row.lastActivity)
            if let end = summary?.newestWords {
                wanted[row.id, default: []].append(TurnKey(sessionID: row.id, end: end))
            }
        }
        for item in items {
            switch item {
            case let .words(_, key), let .needsYou(_, _, key, _, _): wanted[key.sessionID, default: []].append(key)
            case .you, .steps, .system, .day: break
            }
        }
        for (id, keys) in wanted.sorted(by: { $0.key < $1.key }) {
            if let chat = chats[id] {
                readWords(keys, of: chat, events: held.events[id] ?? [])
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

    /// Drops words of turns that ended before `cutoff`, and the titles of chats no longer held.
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
        askedWords = []
        titleTurns = [:]
        fresh = []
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

/// Titles and words stay out of reflection and `dump`.
extension ControlRoomReader: CustomReflectable {
    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}
