import Foundation
import Observation

/// Reads the agents' words, the prompts, the waiting calls and the chats' titles for Control Room (control room spec
/// §6, §7a, §12.4, §12.5): one read at a time, off the main actor inside the source; each turn's words and prompt once,
/// each waiting call once per ID, and each title once and again after each new `Stop` (a new chat gets its title after
/// its first turn, a renamed one its new title). The words' Markdown is parsed with them, off the main actor too. What it
/// read is held in memory only, never stored or logged; `prune` drops what is past the kept days and `reset()` drops all
/// of it.
@Observable
final class ControlRoomReader {
    /// A turn that just ended, a "needs you" or a prompt that just came, whose words, call or prompt were not found, is
    /// read once more after this: the agent may not have written them yet.
    static let retryDelay: Duration = .seconds(1)
    /// How many times a prompt that just came and was not found, even on its retry, is read again as its chat's main
    /// agent's next events come: Claude Code writes a prompt sent while the agent works only when it reaches the agent,
    /// after the running call ends, though stamped when it was sent.
    static let awaitedReads = 8

    private(set) var words: [TurnKey: AgentWords] = [:]
    private(set) var titles: [String: String] = [:]
    /// The prompt of each turn shown, by its `UserPromptSubmit`.
    private(set) var prompts: [PromptKey: AgentWords] = [:]
    /// The turns shown whose line is not the user's (a subagent's hand-back, a task notification): no "You", never read
    /// again.
    private(set) var notYours: Set<PromptKey> = []
    /// The turns shown whose prompt was not found and will not be read again: no longer awaited.
    private(set) var missedPrompts: Set<PromptKey> = []
    /// The call each "needs you" shown waits on, by the item's key.
    private(set) var calls: [TurnKey: PendingCall] = [:]
    /// The "needs you" shown whose call was not found and will not be read again (until it is asked for another ID):
    /// no longer awaited.
    private(set) var missedCalls: Set<TurnKey> = []
    /// Something new was read.
    @ObservationIgnored var onRead: (() -> Void)?
    /// The events a chat holds now, by session ID: a prompt's retry is read with the prompts typed since its first
    /// read, so none of them loses its line to it. Without it a retry reads the starts of its first read.
    @ObservationIgnored var heldEvents: ((String) -> [HookEvent])?

    /// The blocks to draw of each text in `words`, `nil` for one shown as plain text: parsed once, as it was read. Not
    /// observed: a text's blocks never change, and the views see the text itself come.
    @ObservationIgnored private var markdown: [String: [FeedMarkdownBlock]?] = [:]
    @ObservationIgnored private let source: any AgentWordsSource
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var askedWords: Set<TurnKey> = []
    @ObservationIgnored private var askedPrompts: Set<PromptKey> = []
    /// What each "needs you" last asked of its call: a call written late may change its ID, and an answer brings the
    /// question's answers.
    @ObservationIgnored private var askedCalls: [TurnKey: CallAsk] = [:]
    /// The newest `Stop` each chat's title was asked after; `.distantPast` for a chat asked before its first.
    @ObservationIgnored private var titleTurns: [String: Date] = [:]
    /// Turns that just ended and "needs you" turns that just came: their words and call may not be written yet.
    @ObservationIgnored private var fresh: Set<TurnKey> = []
    /// Prompts that just came: their lines may not be written yet.
    @ObservationIgnored private var freshPrompts: Set<PromptKey> = []
    /// Prompts that just came and were not found on their retry either, with their chat and the reads left.
    @ObservationIgnored private var awaitedPrompts: [PromptKey: (chat: FeedChat, left: Int)] = [:]
    @ObservationIgnored private var queue: [Read] = []
    @ObservationIgnored private var isReading = false
    /// Changes on every reset, so a read started before it never lands after it.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    /// What a "needs you" asks of the call it waits on: the call's ID, and whether it was answered (a question's answers
    /// are written then).
    struct CallAsk: Hashable, Sendable {
        let id: String
        var answered = false
    }

    private enum Read {
        case words(FeedChat, keys: [TurnKey], turnEnds: [Date], isRetry: Bool)
        /// `followsUp`: a prompt still missing is read once more after `retryDelay`.
        case prompts(FeedChat, keys: [PromptKey], starts: [Date], isRetry: Bool, followsUp: Bool = false)
        case calls(FeedChat, asks: [TurnKey: CallAsk], isRetry: Bool)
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

    /// Whether the prompt of `key` may still be read: not found yet, not a turn the user did not start, and not given up
    /// on (a key not asked for yet is awaited: the next request asks for it).
    func isAwaitingPrompt(_ key: PromptKey) -> Bool {
        prompts[key] == nil && !notYours.contains(key) && !missedPrompts.contains(key)
    }

    /// What `FeedMarkdown.parse` gives for `text`: held for the words read, else parsed here and held with them.
    func markdown(for text: String) -> [FeedMarkdownBlock]? {
        if let held = markdown[text] { return held }
        let blocks = FeedMarkdown.parse(text)
        markdown.updateValue(blocks, forKey: text)
        return blocks
    }

    /// For tests only: how many texts' blocks are held.
    var markdownCount: Int {
        markdown.count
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

    /// New events of the chat `sessionID`'s main agent came by the tap or the history load (a subagent's do not count:
    /// they come before the running call ends): its awaited prompts are read once more, and again a second later, since
    /// the event that ends the running call may come just before the prompt's line.
    func noteMoved(_ sessionID: String) {
        let awaited = awaitedPrompts.filter { $0.key.sessionID == sessionID }
        guard let chat = awaited.first?.value.chat else { return }
        for (key, value) in awaited {
            awaitedPrompts[key] = value.left > 1 ? (value.chat, value.left - 1) : nil
        }
        let keys = awaited.keys.sorted { $0.at < $1.at }
        enqueue(.prompts(chat, keys: keys, starts: keys.map(\.at), isRetry: true, followsUp: true))
    }

    /// Titles of `rows` (again after each new `Stop`); words of the turns `items` show and of each row's newest; the
    /// prompts of the "You" items and the calls the "needs you" items wait on.
    func request(rows: [ControlRoomChat], items: [FeedItem], held: HeldEvents, chats: [String: FeedChat]) {
        var wanted: [String: [TurnKey]] = [:]
        var wantedPrompts: [String: [PromptKey]] = [:]
        var wantedCalls: [String: [TurnKey: CallAsk]] = [:]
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
            case let .needsYou(_, _, key, call, answered):
                wanted[key.sessionID, default: []].append(key)
                if let call {
                    wantedCalls[key.sessionID, default: [:]][key] = CallAsk(id: call, answered: answered)
                }
            case let .you(chat, at):
                wantedPrompts[chat.sessionID, default: []].append(PromptKey(sessionID: chat.sessionID, at: at))
            case .steps, .system, .day, .sent:
                break
            }
        }
        for (id, keys) in wanted.sorted(by: { $0.key < $1.key }) {
            if let chat = chats[id] {
                readWords(keys, of: chat, events: held.events[id] ?? [])
            }
        }
        // "You" shows more than an earlier card: prompts before calls.
        for (id, keys) in wantedPrompts.sorted(by: { $0.key < $1.key }) {
            if let chat = chats[id] {
                readPrompts(keys, of: chat, events: held.events[id] ?? [])
            }
        }
        for (id, ids) in wantedCalls.sorted(by: { $0.key < $1.key }) {
            if let chat = chats[id] {
                readCalls(ids, of: chat)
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

    /// Reads, in one go, the call each "needs you" key waits on (by call ID), unless it is the one last asked for
    /// there; a call read for another ID before is let go. Answered since, a question is read again for its answers.
    func readCalls(_ asks: [TurnKey: CallAsk], of chat: FeedChat) {
        var new: [TurnKey: CallAsk] = [:]
        for (key, ask) in asks where askedCalls[key] != ask {
            let before = askedCalls[key]
            askedCalls[key] = ask
            if before?.id == ask.id {
                // Only the answer changed: a command or a file shows nothing more, and an answer is never taken back.
                if !ask.answered { continue }
                switch calls[key] {
                case .command?, .file?: continue
                case .questions?, nil: break
                }
            } else if calls[key] != nil {
                calls[key] = nil
            }
            missedCalls.remove(key)
            new[key] = ask
        }
        guard !new.isEmpty else { return }
        enqueue(.calls(chat, asks: new, isRetry: false))
    }

    /// Drops words, calls and prompts of turns before `cutoff`, and the titles of chats no longer held.
    func prune(before cutoff: Date, keeping sessions: Set<String>) {
        if words.keys.contains(where: { $0.end < cutoff }) {
            words = words.filter { $0.key.end >= cutoff }
            let texts = Set(words.values.map(\.text))
            markdown = markdown.filter { texts.contains($0.key) }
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
        if missedCalls.contains(where: { $0.end < cutoff }) {
            missedCalls = missedCalls.filter { $0.end >= cutoff }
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
        if notYours.contains(where: { $0.at < cutoff }) {
            notYours = notYours.filter { $0.at >= cutoff }
        }
        if missedPrompts.contains(where: { $0.at < cutoff }) {
            missedPrompts = missedPrompts.filter { $0.at >= cutoff }
        }
        if awaitedPrompts.keys.contains(where: { $0.at < cutoff }) {
            awaitedPrompts = awaitedPrompts.filter { $0.key.at >= cutoff }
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
        markdown = [:]
        titles = [:]
        prompts = [:]
        notYours = []
        missedPrompts = []
        calls = [:]
        missedCalls = []
        askedWords = []
        askedPrompts = []
        askedCalls = [:]
        titleTurns = [:]
        fresh = []
        freshPrompts = []
        awaitedPrompts = [:]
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
            // Keys pruned while the read waited in the queue are not read; nor held if pruned during it.
            let keys = keys.filter(askedWords.contains)
            guard !keys.isEmpty else { return }
            // The retry looks for a transcript the first read did not find: it may have been written since.
            let activeAt = isRetry ? clock() : turnEnds.max() ?? clock()
            let found = await source.words(for: chat, turnEnds: turnEnds, activeAt: activeAt)
            guard self.generation == generation else { return }
            // Parsed before they land, so no view ever parses a long text on the main actor.
            let parsed = await Self.parse(Set(found.values.map(\.text)).subtracting(markdown.keys))
            guard self.generation == generation else { return }
            for key in keys where askedWords.contains(key) {
                if let text = found[key.end]?.text, let blocks = parsed[text] {
                    markdown.updateValue(blocks, forKey: text)
                }
            }
            let missing = hold(keys, into: \.words, isAsked: askedWords.contains, fresh: fresh, isRetry: isRetry) {
                found[$0.end]
            }
            if !missing.isEmpty {
                retry(.words(chat, keys: missing, turnEnds: turnEnds, isRetry: true), generation: generation)
            }
        case let .prompts(chat, keys, starts, isRetry, followsUp):
            let keys = keys.filter(askedPrompts.contains)
            guard !keys.isEmpty else { return }
            var starts = starts
            if isRetry, let heldEvents {
                starts = ControlRoomHistory.promptStarts(for: keys, in: heldEvents(chat.sessionID))
            }
            let activeAt = isRetry ? clock() : starts.max() ?? clock()
            let found = await source.prompts(for: chat, starts: starts, activeAt: activeAt)
            guard self.generation == generation else { return }
            for key in keys where askedPrompts.contains(key) && found.notYours.contains(key.at) {
                freshPrompts.remove(key)
                if notYours.insert(key).inserted { onRead?() }
            }
            let missing = hold(keys, into: \.prompts, isAsked: askedPrompts.contains, fresh: freshPrompts, isRetry: isRetry) {
                notYours.contains($0) ? nil : found.typed[$0.at]
            }.filter { !notYours.contains($0) }
            if !missing.isEmpty {
                retry(.prompts(chat, keys: missing, starts: starts, isRetry: true), generation: generation)
            }
            let stillMissing = keys.filter { askedPrompts.contains($0) && prompts[$0] == nil && !notYours.contains($0) }
            if followsUp, !stillMissing.isEmpty {
                retry(.prompts(chat, keys: stillMissing, starts: starts, isRetry: true), generation: generation)
            }
            if isRetry {
                for key in keys where askedPrompts.contains(key) {
                    if prompts[key] != nil || notYours.contains(key) {
                        awaitedPrompts[key] = nil
                    } else if freshPrompts.remove(key) != nil {
                        // Not found on its retry: awaited from now on, so a later read never awaits it again.
                        awaitedPrompts[key] = (chat, Self.awaitedReads)
                    }
                }
            }
            // Still missing with no read of it to come: a first read with no retry, a follow-up with none after it, or a
            // retry whose prompt is not awaited (its awaited reads spent).
            for key in stillMissing where askedPrompts.contains(key) && prompts[key] == nil && !notYours.contains(key) {
                let readsAgain = isRetry ? followsUp || awaitedPrompts[key] != nil : missing.contains(key)
                if !readsAgain, !missedPrompts.contains(key) {
                    missedPrompts.insert(key)
                }
            }
        case let .calls(chat, asks, isRetry):
            // Pruned, or asked for another ID or answered since: that read decides.
            let asks = asks.filter { askedCalls[$0.key] == $0.value }
            guard !asks.isEmpty else { return }
            let activeAt = isRetry ? clock() : asks.keys.map(\.end).max() ?? clock()
            let found = await source.calls(for: chat, ids: Set(asks.values.map(\.id)).sorted(), activeAt: activeAt)
            guard self.generation == generation else { return }
            var missing = hold(Array(asks.keys), into: \.calls, isAsked: { askedCalls[$0] == asks[$0] }, fresh: fresh, isRetry: isRetry) {
                asks[$0].flatMap { found[$0.id] }
            }
            if !isRetry {
                // Its answers may be written a moment after the answer: a question found without them is read once more.
                missing += asks.filter { key, ask in
                    ask.answered && !missing.contains(key) && found[ask.id].map(Self.lacksAnswers) == true
                }.map(\.key)
            }
            if !missing.isEmpty {
                retry(.calls(chat, asks: asks.filter { missing.contains($0.key) }, isRetry: true), generation: generation)
            }
            // Not found, with no read of it to come: given up on, which a waiting permission's capsules need to know.
            let missed = asks.keys.filter { askedCalls[$0] == asks[$0] && calls[$0] == nil && !missing.contains($0) && !missedCalls.contains($0) }
            if !missed.isEmpty {
                missedCalls.formUnion(missed)
                onRead?()
            }
        }
    }

    /// Holds in `store` what `found` gives for each of `keys` still asked for (not pruned or superseded during the
    /// read) and tells `onRead` if anything landed. Returns the keys that just came and were not found, for a first
    /// read to try once more.
    private func hold<Key: Hashable, Value>(
        _ keys: [Key],
        into store: ReferenceWritableKeyPath<ControlRoomReader, [Key: Value]>,
        isAsked: (Key) -> Bool,
        fresh: Set<Key>,
        isRetry: Bool,
        found: (Key) -> Value?
    ) -> [Key] {
        var missing: [Key] = []
        var landed = false
        for key in keys where isAsked(key) {
            if let value = found(key) {
                self[keyPath: store][key] = value
                landed = true
            } else if !isRetry, fresh.contains(key) {
                missing.append(key)
            }
        }
        if landed {
            onRead?()
        }
        return missing
    }

    @concurrent
    private nonisolated static func parse(_ texts: Set<String>) async -> [String: [FeedMarkdownBlock]?] {
        Dictionary(uniqueKeysWithValues: texts.map { ($0, FeedMarkdown.parse($0)) })
    }

    private static func lacksAnswers(_ call: PendingCall) -> Bool {
        guard case let .questions(questions) = call else { return false }
        return questions.allSatisfy { $0.answer == nil }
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
