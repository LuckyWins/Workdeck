import Foundation
import Observation
import Synchronization
import Testing
@testable import Workdeck

/// The two stores' sessions, observed as the stores' are.
@MainActor
@Observable
final class FakeLiveSessions {
    var claude: [ClaudeSession] = []
    var codex: [ClaudeSession] = []
}

/// Answers words by turn end, prompts by turn start and waiting calls by ID, each from a given attempt on, and records
/// every call.
actor FakeWordsSource {
    struct Call: Equatable, Sendable {
        let sessionID: String
        let turnEnds: [Date]
    }

    struct PromptRead: Equatable, Sendable {
        let sessionID: String
        let starts: [Date]
    }

    private(set) var calls: [Call] = []
    private(set) var titleCalls: [String] = []
    private(set) var promptReads: [PromptRead] = []
    /// The IDs each read of waiting calls asked for, sorted, in order.
    private(set) var callReads: [[String]] = []
    /// Which kind each read was ("words", "prompts", "calls", "title"), in order.
    private(set) var order: [String] = []
    private var scripted: [Date: (words: AgentWords, fromAttempt: Int)] = [:]
    private var attempts: [Date: Int] = [:]
    private var titles: [String: String] = [:]
    private var scriptedPrompts: [Date: (words: AgentWords, fromAttempt: Int)] = [:]
    private var promptAttempts: [Date: Int] = [:]
    private var notYours: [Date: Int] = [:]
    private var scriptedCalls: [String: [(call: PendingCall, fromAttempt: Int)]] = [:]
    private var callAttempts: [String: Int] = [:]

    /// `text` is the answer for `end` from the `fromAttempt`-th call that asks for it on.
    func script(_ text: String, at end: Date, fromAttempt: Int = 1) {
        scripted[end] = (AgentWords(text: text), fromAttempt)
    }

    /// `text` is the prompt of the turn started at `start` from the `fromAttempt`-th read that asks for it on.
    func scriptPrompt(_ text: String, at start: Date, fromAttempt: Int = 1) {
        scriptedPrompts[start] = (AgentWords(text: text), fromAttempt)
    }

    /// The line of the turn started at `start` is not the user's.
    func scriptNotYours(at start: Date, fromAttempt: Int = 1) {
        notYours[start] = fromAttempt
    }

    /// `call` is the answer for the call `id` from the `fromAttempt`-th read that asks for it on.
    func scriptCall(_ call: PendingCall, id: String, fromAttempt: Int = 1) {
        scriptedCalls[id, default: []].append((call, fromAttempt))
    }

    func setTitle(_ title: String, for sessionID: String) {
        titles[sessionID] = title
    }

    func calls(asking end: Date) -> Int {
        calls.filter { $0.turnEnds.contains(end) }.count
    }

    func promptReads(asking start: Date) -> Int {
        promptReads.filter { $0.starts.contains(start) }.count
    }

    func callReads(asking id: String) -> Int {
        callReads.filter { $0.contains(id) }.count
    }

    func prompts(for chat: FeedChat, starts: [Date], activeAt: Date) async -> ReadPrompts {
        order.append("prompts")
        promptReads.append(PromptRead(sessionID: chat.sessionID, starts: starts.sorted()))
        var result = ReadPrompts()
        for start in Set(starts) {
            promptAttempts[start, default: 0] += 1
            if let from = notYours[start], promptAttempts[start, default: 0] >= from {
                result.notYours.insert(start)
            } else if let answer = scriptedPrompts[start], promptAttempts[start, default: 0] >= answer.fromAttempt {
                result.typed[start] = answer.words
            }
        }
        return result
    }

    func calls(for chat: FeedChat, ids: [String], activeAt: Date) async -> [String: PendingCall] {
        order.append("calls")
        callReads.append(ids.sorted())
        var result: [String: PendingCall] = [:]
        for id in Set(ids) {
            callAttempts[id, default: 0] += 1
            // The script that starts latest among those started.
            if let answer = scriptedCalls[id]?.filter({ callAttempts[id, default: 0] >= $0.fromAttempt }).max(by: { $0.fromAttempt < $1.fromAttempt }) {
                result[id] = answer.call
            }
        }
        return result
    }

    func words(for chat: FeedChat, turnEnds: [Date], activeAt: Date) async -> [Date: AgentWords] {
        order.append("words")
        calls.append(Call(sessionID: chat.sessionID, turnEnds: turnEnds.sorted()))
        var result: [Date: AgentWords] = [:]
        for end in Set(turnEnds) {
            attempts[end, default: 0] += 1
            if let answer = scripted[end], attempts[end, default: 0] >= answer.fromAttempt {
                result[end] = answer.words
            }
        }
        return result
    }

    func title(for chat: FeedChat, activeAt: Date) async -> String? {
        order.append("title")
        titleCalls.append(chat.sessionID)
        return titles[chat.sessionID]
    }
}

/// Apart from the actor itself: there the compiler may take the protocol's `nonisolated` for the actor's own, by the files it
/// compiles together, and refuses it.
extension FakeWordsSource: AgentWordsSource {}

/// The controller's clock, moved by the test.
@MainActor
final class ControlRoomTestClock {
    var now = fixedNow.addingTimeInterval(3600)
}

/// Stands in for `NSCalendarDayChanged`.
@MainActor
final class DayChangeTrigger {
    var handler: (@MainActor @Sendable () -> Void)?

    func fire() {
        handler?()
    }
}

/// A sleep the test holds: each call waits until `release()` while `isHolding`; records what was asked.
@MainActor
final class HeldSleep {
    private(set) var asked: [Duration] = []
    var isHolding = true
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var askWaiters: [(count: Int, waiter: CheckedContinuation<Void, Never>)] = []

    func sleep(_ duration: Duration) async {
        asked.append(duration)
        let reached = askWaiters.filter { $0.count <= asked.count }
        askWaiters.removeAll { $0.count <= asked.count }
        for entry in reached {
            entry.waiter.resume()
        }
        guard isHolding else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Returns once `count` sleeps have been asked for.
    func untilAsked(_ count: Int) async {
        guard asked.count < count else { return }
        await withCheckedContinuation { askWaiters.append((count, $0)) }
    }

    func release() {
        isHolding = false
        let released = waiters
        waiters = []
        for waiter in released {
            waiter.resume()
        }
    }
}

/// The accounts' usage as last read, by account name; one left out has none.
@MainActor
final class FakeAccountUsage {
    var windows: [String: [UsageWindow]] = [:]
    /// When it was captured; as it is read unless set.
    var capturedAt: Date?

    func snapshot(of account: String, now: Date) -> UsageSnapshot? {
        windows[account].map { windows in
            UsageSnapshot(capturedAt: capturedAt ?? now, fiveHour: windows.first { $0.kind == .fiveHour },
                          sevenDay: windows.first { $0.kind == .sevenDay })
        }
    }
}

/// Set by an observer that was told of a change.
final class ToldFlag: Sendable {
    private let state = Mutex(false)
    nonisolated var isSet: Bool { state.withLock { $0 } }
    nonisolated func set() { state.withLock { $0 = true } }
}

/// The pause between two looks at the plan limits, for a test that makes them itself: ends only when cancelled.
@Sendable
nonisolated func endlessPause() async {
    try? await Task.sleep(for: .seconds(86_400))
}

@MainActor
final class ActivatedSessions {
    var claude: [String] = []
    var codex: [String] = []
}

@MainActor
struct ControlRoomControllerTests {
    let root = makeTemporaryDirectory()
    let lists = FakeLiveSessions()
    let source = FakeWordsSource()
    let tmux = FakeWorkdeckTmux()
    let activated = ActivatedSessions()
    /// The controller's now: an hour after `fixedNow` until a test moves it.
    let clock = ControlRoomTestClock()
    let dayChange = DayChangeTrigger()
    let usage = FakeAccountUsage()

    var claudeLive: URL { root.appending(path: "sessions") }
    var claudeArchive: URL { ClaudeSessionStore.archiveDirectory(for: claudeLive) }
    var codexLive: URL { root.appending(path: "sessions-codex") }
    var codexArchive: URL { ClaudeSessionStore.archiveDirectory(for: codexLive) }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// `workdeckTmux` replaces the fake `tmux`.
    private func makeController(
        sleep: @escaping @Sendable (Duration) async -> Void = { _ in },
        liveness: any ProcessLiveness = FakeLiveness(),
        terminal: (any ChatTerminal)? = nil,
        workdeckTmux: (any WorkdeckTmuxing)? = nil,
        limitPause: @escaping @Sendable () async -> Void = { await endlessPause() },
        otherMacs: OtherMacs? = nil
    ) -> ControlRoomController {
        let lists = lists
        let usage = usage
        let activated = activated
        let clock = clock
        let dayChange = dayChange
        return ControlRoomController(
            claudeSessions: { lists.claude },
            codexSessions: { lists.codex },
            historyDirectories: [.claudeCode: [claudeLive, claudeArchive], .codex: [codexLive, codexArchive]],
            words: source,
            tmux: workdeckTmux ?? tmux,
            activateClaude: { activated.claude.append($0) },
            activateCodex: { activated.codex.append($0) },
            clock: { clock.now },
            calendar: calendar,
            sleep: sleep,
            terminal: { terminal },
            liveness: liveness,
            usage: { usage.snapshot(of: $0 ?? "main", now: clock.now) },
            limitPause: limitPause,
            otherMacs: otherMacs,
            dayChanges: { dayChange.handler = $0 }
        )
    }

    private func session(_ id: String, project: String = "Workdeck", agent: AgentKind = .claudeCode, last seconds: TimeInterval = 0, status: SessionStatus = .idle, blank: Bool = false) -> ClaudeSession {
        var session = ClaudeSession(id: id, cwd: "/p/\(project)", status: status, since: fixedNow.addingTimeInterval(seconds), lastEventAt: fixedNow.addingTimeInterval(seconds))
        session.agent = agent
        session.isBlank = blank
        return session
    }

    private func event(_ name: HookEventName, _ seconds: TimeInterval, session: String, project: String = "Workdeck", _ configure: (inout HookEvent) -> Void = { _ in }) -> HookEvent {
        hookEvent(name, at: seconds, session: session) {
            $0.cwd = "/p/\(project)"
            configure(&$0)
        }
    }

    /// A prompt, a step and a `Stop` `seconds` after `fixedNow`.
    private func turn(_ session: String, at seconds: TimeInterval, project: String = "Workdeck") -> [HookEvent] {
        [
            event(.userPromptSubmit, seconds, session: session, project: project),
            event(.preToolUse, seconds + 1, session: session, project: project) { $0.action = "Read a.swift"; $0.toolUseID = "\(session)-\(seconds)" },
            event(.stop, seconds + 2, session: session, project: project),
        ]
    }

    private func write(_ events: [HookEvent], to directory: URL) {
        for event in events {
            writeSessionEvent(event, to: directory)
        }
    }

    private func key(_ session: String, _ seconds: TimeInterval) -> TurnKey {
        TurnKey(sessionID: session, end: fixedNow.addingTimeInterval(seconds))
    }

    private func promptKey(_ session: String, _ seconds: TimeInterval) -> PromptKey {
        PromptKey(sessionID: session, at: fixedNow.addingTimeInterval(seconds))
    }

    /// A prompt `seconds` after `fixedNow`, a `Bash` call `id` a second later and its permission request at
    /// `seconds + 5`.
    private func waitingCall(_ session: String, at seconds: TimeInterval, id: String) -> [HookEvent] {
        [
            event(.userPromptSubmit, seconds, session: session),
            event(.preToolUse, seconds + 1, session: session) { $0.tool = "Bash"; $0.action = "Bash · Run the tests"; $0.toolUseID = id },
            event(.permissionRequest, seconds + 5, session: session),
        ]
    }

    private func wordsKeys(_ items: [FeedItem]) -> [TurnKey] {
        items.compactMap { if case let .words(_, key) = $0 { key } else { nil } }
    }

    private func count(_ items: [FeedItem], _ match: (FeedItem) -> Bool) -> Int {
        items.filter(match).count
    }

    // MARK: History

    @Test func openingLoadsHistoryFromLiveAndArchivedFiles() async {
        write(turn("live", at: 0), to: claudeLive)
        write(turn("old", at: -86_400), to: claudeArchive)
        write(turn("cx", at: -600, project: "Api"), to: codexArchive)
        write(turn("gone", at: -8 * 86_400), to: claudeArchive)
        lists.claude = [session("live", last: 2)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()

        #expect(Set(wordsKeys(controller.items)) == [key("live", 2), key("old", -86_398), key("cx", -598)])
        #expect(controller.live.map(\.id) == ["live"])
        #expect(controller.ended.map(\.id) == ["cx", "old"])
        #expect(controller.ended.first?.chat == FeedChat(sessionID: "cx", agent: .codex, project: "Api", account: nil))
    }

    @Test func anEventLoadedAndTappedShowsOnce() async {
        let events = turn("live", at: 0)
        write(events, to: claudeLive)
        lists.claude = [session("live", last: 2)]
        let controller = makeController()
        controller.isOpen = true
        controller.filter = FeedFilter(chat: "live", needsYouOnly: false)
        await controller.settle()
        // The store re-reads the file from the start after a relaunch or when it is recreated.
        controller.receive(events, from: .claudeCode)
        controller.receive([events[2]], from: .claudeCode)
        await controller.settle()

        #expect(wordsKeys(controller.items) == [key("live", 2)])
        #expect(count(controller.items) { if case .you = $0 { true } else { false } } == 1)
        let steps = controller.items.compactMap { if case let .steps(_, steps, _, _) = $0 { steps } else { nil } }
        #expect(steps.map(\.count) == [1])
    }

    @Test func tappedEventsDuringTheLoadShowOnce() async {
        let events = turn("live", at: 0)
        write(events, to: claudeLive)
        lists.claude = [session("live", last: 2)]
        let controller = makeController()
        controller.isOpen = true
        controller.filter = FeedFilter(chat: "live", needsYouOnly: false)
        controller.receive(events, from: .claudeCode)
        await controller.settle()
        #expect(wordsKeys(controller.items) == [key("live", 2)])
        let steps = controller.items.compactMap { if case let .steps(_, steps, _, _) = $0 { steps } else { nil } }
        #expect(steps.map(\.count) == [1])
    }

    @Test func aLateWrittenEarlierEventIsKept() async {
        lists.claude = [session("live", last: 10)]
        let controller = makeController()
        controller.isOpen = true
        controller.filter = FeedFilter(chat: "live", needsYouOnly: false)
        await controller.settle()
        controller.receive([event(.userPromptSubmit, 0, session: "live"), event(.stop, 10, session: "live")], from: .claudeCode)
        // Async hooks finish out of order: this step's line comes after the Stop's.
        controller.receive([event(.preToolUse, 5, session: "live") { $0.action = "Run the tests" }], from: .claudeCode)
        await controller.settle()
        let steps = controller.items.compactMap { if case let .steps(_, steps, _, _) = $0 { steps } else { nil } }
        #expect(steps.flatMap { $0.map(\.summary) } == ["Run the tests"])
    }

    @Test func closingDropsWordsAndHistory() async {
        write(turn("live", at: 0), to: claudeLive)
        lists.claude = [session("live", last: 2)]
        await source.script("Done.", at: fixedNow.addingTimeInterval(2))
        await source.setTitle("Fix the limiter", for: "live")
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.words(for: key("live", 2)) == AgentWords(text: "Done."))
        #expect(controller.live.first?.title == "Fix the limiter")

        controller.isOpen = false
        await controller.settle()
        #expect(controller.words(for: key("live", 2)) == nil)
        #expect(controller.items.isEmpty)
        #expect(controller.live.isEmpty && controller.ended.isEmpty)
    }

    @Test func reportsWhenItOpensAndCloses() {
        let controller = makeController()
        var reported: [Bool] = []
        controller.onOpenChange = { reported.append($0) }
        controller.isOpen = true
        controller.isOpen = true
        controller.isOpen = false
        #expect(reported == [true, false])
    }

    // MARK: Words

    @Test func aStopReadsTheTurnsWords() async {
        lists.claude = [session("live", last: 10)]
        await source.script("All tests pass.", at: fixedNow.addingTimeInterval(10))
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        controller.receive([event(.userPromptSubmit, 0, session: "live"), event(.stop, 10, session: "live")], from: .claudeCode)
        await controller.settle()

        #expect(controller.words(for: key("live", 10)) == AgentWords(text: "All tests pass."))
        // The prompt bounds the turn, so an earlier turn's text is never taken for this one.
        #expect(await source.calls == [.init(sessionID: "live", turnEnds: [fixedNow, fixedNow.addingTimeInterval(10)])])
        #expect(controller.live.first?.preview == key("live", 10))
    }

    @Test func needsYouRetriesOnce() async {
        lists.claude = [session("live", last: 3595, status: .waiting)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        controller.receive([
            event(.userPromptSubmit, 3590, session: "live"),
            event(.notification, 3595, session: "live") { $0.notificationType = "permission_prompt" },
        ], from: .claudeCode)
        await controller.settle()

        #expect(await source.calls(asking: fixedNow.addingTimeInterval(3595)) == 2)
        #expect(controller.words(for: key("live", 3595)) == nil)
    }

    @Test func needsYouWordsArriveOnTheRetry() async {
        lists.claude = [session("live", last: 3595, status: .waiting)]
        await source.script("May I run the tests?", at: fixedNow.addingTimeInterval(3595), fromAttempt: 2)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        controller.receive([
            event(.userPromptSubmit, 3590, session: "live"),
            event(.permissionRequest, 3595, session: "live"),
        ], from: .claudeCode)
        await controller.settle()

        #expect(controller.words(for: key("live", 3595)) == AgentWords(text: "May I run the tests?"))
        #expect(await source.calls(asking: fixedNow.addingTimeInterval(3595)) == 2)
    }

    @Test func aNeedsYouTakenByTheLoadIsRetriedToo() async {
        let events = [
            event(.userPromptSubmit, 3590, session: "live"),
            event(.permissionRequest, 3595, session: "live"),
        ]
        write(events, to: claudeLive)
        lists.claude = [session("live", last: 3595, status: .waiting)]
        let controller = makeController()
        controller.isOpen = true
        // The window opens as the store reads the same lines.
        controller.receive(events, from: .claudeCode)
        await controller.settle()
        #expect(await source.calls(asking: fixedNow.addingTimeInterval(3595)) == 2)
    }

    @Test func aStopThatJustCameIsReadOnceMoreWithoutWords() async {
        lists.claude = [session("live", last: 3595)]
        // Codex may write its closing line a moment after the Stop hook.
        await source.script("Done.", at: fixedNow.addingTimeInterval(3595), fromAttempt: 2)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        controller.receive([event(.userPromptSubmit, 3590, session: "live"), event(.stop, 3595, session: "live")], from: .claudeCode)
        await controller.settle()
        #expect(controller.words(for: key("live", 3595)) == AgentWords(text: "Done."))
        #expect(await source.calls(asking: fixedNow.addingTimeInterval(3595)) == 2)
    }

    @Test func anOldNeedsYouReadAgainIsNotRetried() async {
        lists.claude = [session("live", last: 5, status: .waiting)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        // A relaunch re-reads a file whose prompt is an hour old.
        controller.receive([
            event(.userPromptSubmit, 0, session: "live"),
            event(.permissionRequest, 5, session: "live"),
        ], from: .claudeCode)
        await controller.settle()
        #expect(await source.calls(asking: fixedNow.addingTimeInterval(5)) == 1)
    }

    @Test func loadedTurnsAreReadOnceForTheDaysShown() async {
        write(turn("live", at: 0), to: claudeLive)
        write(turn("live", at: -3 * 86_400), to: claudeLive)
        lists.claude = [session("live", last: 2)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        let firstCalls = await source.calls
        #expect(firstCalls.flatMap(\.turnEnds).contains(fixedNow.addingTimeInterval(2)))
        #expect(!firstCalls.flatMap(\.turnEnds).contains(fixedNow.addingTimeInterval(-3 * 86_400 + 2)))

        controller.loadEarlierDays()
        controller.loadEarlierDays()
        await controller.settle()
        let calls = await source.calls
        #expect(calls.flatMap(\.turnEnds).contains(fixedNow.addingTimeInterval(-3 * 86_400 + 2)))
        #expect(await source.calls(asking: fixedNow.addingTimeInterval(2)) == 1)
    }

    @Test func earlierDaysStopAtSeven() async {
        write(turn("live", at: 0), to: claudeLive)
        write(turn("live", at: -3 * 86_400), to: claudeLive)
        lists.claude = [session("live", last: 2)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(wordsKeys(controller.items) == [key("live", 2)])
        for _ in 0..<10 {
            controller.loadEarlierDays()
        }
        await controller.settle()
        #expect(controller.shownDays == 7)
        #expect(wordsKeys(controller.items) == [key("live", -3 * 86_400 + 2), key("live", 2)])
    }

    @Test func anEmptyRangeReachesBackToTheNewestMessage() async {
        write(turn("old", at: -4 * 86_400), to: claudeArchive)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(wordsKeys(controller.items) == [key("old", -4 * 86_400 + 2)])
        #expect(controller.shownDays == 5)
        controller.loadEarlierDays()
        #expect(controller.shownDays == 6)
    }

    @Test func aLoadedRecentNeedsYouIsRetried() async {
        write([event(.userPromptSubmit, 3590, session: "live"), event(.permissionRequest, 3595, session: "live")], to: claudeLive)
        lists.claude = [session("live", last: 3595, status: .waiting)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(await source.calls(asking: fixedNow.addingTimeInterval(3595)) == 2)
    }

    // MARK: Prompts and waiting calls

    @Test func shownPromptsAreReadOnce() async {
        write(turn("live", at: 0), to: claudeLive)
        lists.claude = [session("live", last: 2)]
        await source.scriptPrompt("Fix the limiter", at: fixedNow)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.prompt(for: promptKey("live", 0)) == AgentWords(text: "Fix the limiter"))

        // A refresh asks for nothing it asked for before.
        let rebuilds = controller.itemRebuilds
        controller.receive([event(.preToolUse, 50, session: "live") { $0.action = "Read b.swift" }], from: .claudeCode)
        await controller.settle()
        #expect(controller.itemRebuilds > rebuilds)
        #expect(await source.promptReads == [.init(sessionID: "live", starts: [fixedNow])])
    }

    @Test func aPromptIsReadWithTheNeighboursThatMayTakeItsLine() async {
        write(turn("live", at: 0), to: claudeLive)
        lists.claude = [session("live", last: 2)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        // Typed again five seconds after the first: a line between them could be taken for either.
        controller.receive([event(.userPromptSubmit, 5, session: "live")], from: .claudeCode)
        await controller.settle()
        #expect(await source.promptReads.map(\.starts) == [[fixedNow], [fixedNow, fixedNow.addingTimeInterval(5)]])
    }

    @Test func promptStartsTakeTheNeighboursWithinReach() {
        // Lines are taken from 10 seconds before a start to 2 after: starts up to 12 seconds apart compete for one.
        let events = [0, 3, 15, 16, 40].map { event(.userPromptSubmit, $0, session: "live") } + [event(.stop, 14, session: "live")]
        #expect(ControlRoomHistory.promptStarts(for: [promptKey("live", 3)], in: events) == [0, 3, 15].map { fixedNow.addingTimeInterval($0) })
        #expect(ControlRoomHistory.promptStarts(for: [promptKey("live", 40)], in: events) == [fixedNow.addingTimeInterval(40)])
    }

    @Test func aFreshPromptIsReadOnceMoreLater() async {
        lists.claude = [session("live", last: 3590, status: .working)]
        // Codex may write the prompt's line a moment after the hook.
        await source.scriptPrompt("Run the tests", at: fixedNow.addingTimeInterval(3590), fromAttempt: 2)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        controller.receive([event(.userPromptSubmit, 3590, session: "live")], from: .claudeCode)
        await controller.settle()
        #expect(controller.prompt(for: promptKey("live", 3590)) == AgentWords(text: "Run the tests"))
        #expect(await source.promptReads(asking: fixedNow.addingTimeInterval(3590)) == 2)
    }

    @Test func anOldPromptReadAgainIsNotRetried() async {
        lists.claude = [session("live", last: 5)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        // A relaunch re-reads a file whose prompt is an hour old.
        controller.receive([event(.userPromptSubmit, 0, session: "live")], from: .claudeCode)
        await controller.settle()
        #expect(await source.promptReads(asking: fixedNow) == 1)
    }

    @Test func aNeedsYouCallIsRead() async {
        lists.claude = [session("live", last: 3595, status: .waiting)]
        await source.scriptCall(.command("make test"), id: "b")
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        controller.receive(waitingCall("live", at: 3590, id: "b"), from: .claudeCode)
        await controller.settle()
        #expect(controller.call(for: key("live", 3595)) == .command("make test"))
        #expect(await source.callReads == [["b"]])
    }

    @Test func aChatsCallsAreReadInOneScanAfterItsPrompts() async {
        write(waitingCall("live", at: 0, id: "a") + waitingCall("live", at: 100, id: "b"), to: claudeLive)
        lists.claude = [session("live", last: 105, status: .waiting)]
        await source.scriptCall(.command("swift build"), id: "a")
        await source.scriptCall(.command("make test"), id: "b")
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.call(for: key("live", 5)) == .command("swift build"))
        #expect(controller.call(for: key("live", 105)) == .command("make test"))
        #expect(await source.callReads == [["a", "b"]])
        // "You" shows more than an earlier card: prompts are read first.
        #expect(await source.order.filter { $0 != "title" } == ["words", "prompts", "calls"])
    }

    @Test func aFreshCallIsReadOnceMoreLater() async {
        let held = HeldSleep()
        lists.claude = [session("live", last: 3595, status: .waiting)]
        await source.scriptCall(.command("make test"), id: "b", fromAttempt: 2)
        // The words and the prompt are found at once: the call's is the only retry.
        await source.script("May I run the tests?", at: fixedNow.addingTimeInterval(3595))
        await source.scriptPrompt("Run the tests", at: fixedNow.addingTimeInterval(3590))
        let controller = makeController { await held.sleep($0) }
        controller.isOpen = true
        await controller.settle()
        // Past the refresh interval, so the tap refreshes at once: the only wait is the retry's.
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive(waitingCall("live", at: 3590, id: "b"), from: .claudeCode)
        await held.untilAsked(1)
        #expect(held.asked == [ControlRoomReader.retryDelay])
        #expect(await source.callReads(asking: "b") == 1)
        #expect(controller.call(for: key("live", 3595)) == nil)

        held.release()
        await controller.settle()
        #expect(held.asked.contains(ControlRoomReader.retryDelay))
        #expect(controller.call(for: key("live", 3595)) == .command("make test"))
        #expect(await source.callReads(asking: "b") == 2)
    }

    @Test func anAnsweredQuestionIsReadForItsAnswers() async {
        let asked = AskedQuestion(header: nil, question: "Which database?", options: [
            AskedOption(label: "Postgres", detail: "The production one."), AskedOption(label: "SQLite", detail: nil),
        ], allowsSeveral: false)
        var answered = asked
        answered.answer = AskedAnswer(chosen: [1], typed: nil, note: nil)
        lists.claude = [session("live", last: 3595, status: .waiting)]
        await source.scriptCall(.questions([asked]), id: "q")
        // The answer is written a moment after the chat goes on: the read right after it does not find it yet.
        await source.scriptCall(.questions([answered]), id: "q", fromAttempt: 3)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([
            event(.userPromptSubmit, 3590, session: "live"),
            event(.preToolUse, 3591, session: "live") { $0.tool = "AskUserQuestion"; $0.action = "AskUserQuestion"; $0.toolUseID = "q" },
            event(.permissionRequest, 3595, session: "live"),
        ], from: .claudeCode)
        await controller.settle()
        #expect(controller.call(for: key("live", 3595)) == .questions([asked]))
        #expect(await source.callReads(asking: "q") == 1)

        // Answered: read again, and once more a second later, which finds the answer.
        clock.now = clock.now.addingTimeInterval(10)
        controller.receive([event(.postToolUse, 3605, session: "live") { $0.tool = "AskUserQuestion"; $0.toolUseID = "q" }], from: .claudeCode)
        await controller.settle()
        #expect(controller.call(for: key("live", 3595)) == .questions([answered]))
        #expect(await source.callReads(asking: "q") == 3)
        // Nothing more to read.
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.stop, 3610, session: "live")], from: .claudeCode)
        await controller.settle()
        #expect(await source.callReads(asking: "q") == 3)
    }

    @Test func anAnsweredCommandIsNotReadAgain() async {
        lists.claude = [session("live", last: 3595, status: .waiting)]
        await source.scriptCall(.command("make test"), id: "b")
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive(waitingCall("live", at: 3590, id: "b"), from: .claudeCode)
        await controller.settle()
        #expect(await source.callReads(asking: "b") == 1)
        clock.now = clock.now.addingTimeInterval(10)
        controller.receive([event(.postToolUse, 3605, session: "live") { $0.tool = "Bash"; $0.toolUseID = "b" }], from: .claudeCode)
        await controller.settle()
        #expect(await source.callReads(asking: "b") == 1)
        #expect(controller.call(for: key("live", 3595)) == .command("make test"))
    }

    @Test func aCallNotFoundKeepsTheSummary() async {
        lists.claude = [session("live", last: 3595, status: .waiting)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        // Not in the transcript read, as a subagent's call is not.
        controller.receive(waitingCall("live", at: 3590, id: "b"), from: .claudeCode)
        await controller.settle()
        #expect(controller.call(for: key("live", 3595)) == nil)
        let requests = controller.items.compactMap { if case let .needsYou(_, request, _, _, _) = $0 { request } else { nil } }
        #expect(requests == ["Bash · Run the tests"])
        // Fresh: looked for once more, then left.
        #expect(await source.callReads(asking: "b") == 2)
    }

    @Test func aCallWhoseIDChangesIsReadAgain() async {
        lists.claude = [session("live", last: 3595, status: .waiting)]
        await source.scriptCall(.command("swift build"), id: "a")
        await source.scriptCall(.command("make test"), id: "b")
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        controller.receive([
            event(.userPromptSubmit, 3590, session: "live"),
            event(.preToolUse, 3591, session: "live") { $0.tool = "Bash"; $0.action = "Bash · Build"; $0.toolUseID = "a" },
            event(.permissionRequest, 3595, session: "live"),
        ], from: .claudeCode)
        await controller.settle()
        #expect(controller.call(for: key("live", 3595)) == .command("swift build"))

        // Hooks finish out of order: the call that waits is written after its request.
        controller.receive([
            event(.preToolUse, 3592, session: "live") { $0.tool = "Bash"; $0.action = "Bash · Run the tests"; $0.toolUseID = "b" },
        ], from: .claudeCode)
        await controller.settle()
        #expect(controller.call(for: key("live", 3595)) == .command("make test"))
        #expect(await source.callReads == [["a"], ["b"]])
    }

    @Test func aQueuedReadThatWentStaleAsksTheSourceNothing() async {
        let reader = ControlRoomReader(source: source, sleep: { _ in })
        let chat = FeedChat(sessionID: "live", agent: .claudeCode, project: "Workdeck", account: nil)
        // Queued behind one another; each goes stale before its turn comes.
        reader.readWords([key("live", 2)], of: chat, events: turn("live", at: 0))
        reader.readPrompts([promptKey("live", 0)], of: chat, events: turn("live", at: 0))
        reader.readCalls([key("live", 5): .init(id: "a")], of: chat)
        reader.readCalls([key("live", 5): .init(id: "b")], of: chat)
        reader.prune(before: fixedNow.addingTimeInterval(3), keeping: ["live"])
        await reader.settle()
        #expect(await source.calls.isEmpty)
        #expect(await source.promptReads.isEmpty)
        #expect(await source.callReads == [["b"]])
    }

    @Test func aPromptRetryReadsThePromptsTypedSince() async {
        let held = HeldSleep()
        lists.claude = [session("live", last: 3595, status: .working)]
        let first = fixedNow.addingTimeInterval(3590)
        let second = fixedNow.addingTimeInterval(3595)
        await source.scriptPrompt("Run the tests", at: first, fromAttempt: 2)
        await source.scriptPrompt("Only the fast ones", at: second)
        let controller = makeController { await held.sleep($0) }
        controller.isOpen = true
        await controller.settle()
        // Past the refresh interval each time, so the taps refresh at once: the only wait is the retry's.
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.userPromptSubmit, 3590, session: "live")], from: .claudeCode)
        await held.untilAsked(1)

        // Typed again while the first prompt waits for its retry.
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.userPromptSubmit, 3595, session: "live")], from: .claudeCode)
        held.release()
        await controller.settle()
        let reads = await source.promptReads.filter { $0.starts.contains(first) }.map(\.starts)
        // The first read, the second prompt's, and the retry, which competes with the second prompt for lines.
        #expect(reads.count == 3)
        #expect(reads.filter { $0 == [first] }.count == 1)
        #expect(controller.prompt(for: promptKey("live", 3590)) == AgentWords(text: "Run the tests"))
        #expect(controller.prompt(for: promptKey("live", 3595)) == AgentWords(text: "Only the fast ones"))
    }

    @Test func aPromptWrittenLateIsReadAsItsChatMoves() async {
        lists.claude = [session("live", last: 3601, status: .working)]
        let queued = fixedNow.addingTimeInterval(3601)
        // Sent while the agent works, it is written once it reaches the agent, after the running call ends: neither the
        // first read nor its retry finds it.
        await source.scriptPrompt("Only the fast ones", at: queued, fromAttempt: 3)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.userPromptSubmit, 3601, session: "live")], from: .claudeCode)
        await controller.settle()
        #expect(controller.prompt(for: promptKey("live", 3601)) == nil)
        #expect(await source.promptReads(asking: queued) == 2)
        // The running call ends: read once more, and found.
        clock.now = clock.now.addingTimeInterval(20)
        controller.receive([event(.postToolUse, 3621, session: "live") { $0.tool = "Bash"; $0.toolUseID = "a" }], from: .claudeCode)
        await controller.settle()
        #expect(controller.prompt(for: promptKey("live", 3601)) == AgentWords(text: "Only the fast ones"))
        #expect(await source.promptReads(asking: queued) == 3)
        // Found: the chat's next events read it no more.
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.preToolUse, 3622, session: "live") { $0.tool = "Bash"; $0.toolUseID = "b" }], from: .claudeCode)
        await controller.settle()
        #expect(await source.promptReads(asking: queued) == 3)
    }

    @Test func aPromptWrittenJustAfterTheCallEndsIsReadASecondLater() async {
        let held = HeldSleep()
        lists.claude = [session("live", last: 3601, status: .working)]
        let queued = fixedNow.addingTimeInterval(3601)
        // Missed by the first read, its retry and the read on the call's end, which comes just before the line.
        await source.scriptPrompt("Only the fast ones", at: queued, fromAttempt: 4)
        let controller = makeController { await held.sleep($0) }
        held.release()
        controller.isOpen = true
        await controller.settle()
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.userPromptSubmit, 3601, session: "live")], from: .claudeCode)
        await controller.settle()
        let before = held.asked.count
        clock.now = clock.now.addingTimeInterval(20)
        controller.receive([event(.postToolUse, 3621, session: "live") { $0.tool = "Bash"; $0.toolUseID = "a" }], from: .claudeCode)
        await controller.settle()
        // A second later, with no other event of the chat: found.
        #expect(held.asked[before...].contains(ControlRoomReader.retryDelay))
        #expect(controller.prompt(for: promptKey("live", 3601)) == AgentWords(text: "Only the fast ones"))
        #expect(await source.promptReads(asking: queued) == 4)
    }

    @Test func aPromptNeverWrittenIsReadAgainOnlySoOften() async {
        lists.claude = [session("live", last: 3601, status: .working)]
        let typed = fixedNow.addingTimeInterval(3601)
        await source.scriptPrompt("Never written", at: typed, fromAttempt: 1000)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.userPromptSubmit, 3601, session: "live")], from: .claudeCode)
        await controller.settle()
        // Another chat's events read nothing of this one's.
        controller.receive([event(.preToolUse, 3602, session: "other") { $0.toolUseID = "o" }], from: .claudeCode)
        await controller.settle()
        #expect(await source.promptReads(asking: typed) == 2)
        for step in 0..<(ControlRoomReader.awaitedReads + 4) {
            let at = 3602 + TimeInterval(step)
            clock.now = fixedNow.addingTimeInterval(at)
            controller.receive([event(.preToolUse, at, session: "live") { $0.toolUseID = "s\(step)" }], from: .claudeCode)
            await controller.settle()
        }
        // Each event's read and its follow-up a second later.
        #expect(await source.promptReads(asking: typed) == 2 + 2 * ControlRoomReader.awaitedReads)
        #expect(controller.prompt(for: promptKey("live", 3601)) == nil)
    }

    @Test func aPromptQueuedWhileASubagentWorksIsReadWhenTheMainAgentMoves() async {
        lists.claude = [session("live", last: 3601, status: .working)]
        let queued = fixedNow.addingTimeInterval(3601)
        // Written once the main agent's running call, the subagent's, ends: after every event of the subagent.
        await source.scriptPrompt("Only the fast ones", at: queued, fromAttempt: 3)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.userPromptSubmit, 3601, session: "live")], from: .claudeCode)
        await controller.settle()
        #expect(await source.promptReads(asking: queued) == 2)
        // The subagent's events share the chat's session ID: more of them than the reads allowed, and none reads.
        for step in 0..<(ControlRoomReader.awaitedReads + 4) {
            let at = 3602 + TimeInterval(step)
            clock.now = fixedNow.addingTimeInterval(at)
            let name: HookEventName = step.isMultiple(of: 2) ? .preToolUse : .postToolUse
            controller.receive([event(name, at, session: "live") { $0.agentID = "explore"; $0.tool = "Read"; $0.toolUseID = "s\(step / 2)" }], from: .claudeCode)
            await controller.settle()
        }
        #expect(await source.promptReads(asking: queued) == 2)
        // The main agent's `Agent` call ends: read, and found.
        clock.now = fixedNow.addingTimeInterval(3620)
        controller.receive([event(.postToolUse, 3620, session: "live") { $0.tool = "Agent"; $0.toolUseID = "a" }], from: .claudeCode)
        await controller.settle()
        #expect(controller.prompt(for: promptKey("live", 3601)) == AgentWords(text: "Only the fast ones"))
        #expect(await source.promptReads(asking: queued) == 3)
    }

    @Test func aTurnYouDidNotStartIsNotAwaited() async {
        lists.claude = [session("live", last: 3601, status: .working)]
        let start = fixedNow.addingTimeInterval(3601)
        await source.scriptNotYours(at: start)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.userPromptSubmit, 3601, session: "live")], from: .claudeCode)
        await controller.settle()
        #expect(controller.isNotYours(promptKey("live", 3601)))
        #expect(controller.prompt(for: promptKey("live", 3601)) == nil)
        let reads = await source.promptReads(asking: start)
        for step in 0..<(ControlRoomReader.awaitedReads + 2) {
            let at = 3602 + TimeInterval(step)
            clock.now = fixedNow.addingTimeInterval(at)
            controller.receive([event(.preToolUse, at, session: "live") { $0.toolUseID = "s\(step)" }], from: .claudeCode)
            await controller.settle()
        }
        // Found as not the user's on the first read: never read again, whatever the chat does next.
        #expect(await source.promptReads(asking: start) == reads)
        #expect(reads == 1)
    }

    @Test func anAwaitedPromptFoundNotYoursIsReadNoMore() async {
        lists.claude = [session("live", last: 3601, status: .working)]
        let start = fixedNow.addingTimeInterval(3601)
        await source.scriptNotYours(at: start, fromAttempt: 4)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.userPromptSubmit, 3601, session: "live")], from: .claudeCode)
        await controller.settle()
        // Missing on its read and its retry: awaited.
        #expect(!controller.isNotYours(promptKey("live", 3601)))
        var found = 0
        for step in 0..<(ControlRoomReader.awaitedReads + 2) {
            let at = 3602 + TimeInterval(step)
            clock.now = fixedNow.addingTimeInterval(at)
            controller.receive([event(.preToolUse, at, session: "live") { $0.toolUseID = "s\(step)" }], from: .claudeCode)
            await controller.settle()
            if found == 0, controller.isNotYours(promptKey("live", 3601)) { found = await source.promptReads(asking: start) }
        }
        #expect(found > 0)
        #expect(controller.prompt(for: promptKey("live", 3601)) == nil)
        // Once found it leaves the awaited ones: no read after it.
        #expect(await source.promptReads(asking: start) == found)
    }

    @Test func closingStopsTheReadsOfAnAwaitedPrompt() async {
        let held = HeldSleep()
        held.release()
        lists.claude = [session("live", last: 3601, status: .working)]
        let typed = fixedNow.addingTimeInterval(3601)
        await source.scriptPrompt("Never written", at: typed, fromAttempt: 1000)
        let controller = makeController { await held.sleep($0) }
        controller.isOpen = true
        await controller.settle()
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.userPromptSubmit, 3601, session: "live")], from: .claudeCode)
        await controller.settle()
        #expect(await source.promptReads(asking: typed) == 2)
        // The main agent moves: read at once, and the follow-up waits its second.
        held.isHolding = true
        let before = held.asked.count
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.postToolUse, 3602, session: "live") { $0.tool = "Bash"; $0.toolUseID = "a" }], from: .claudeCode)
        await held.untilAsked(before + 1)
        #expect(await source.promptReads(asking: typed) == 3)

        // Closed meanwhile: the follow-up reads nothing, nor does the chat's next event once the window opens again.
        controller.isOpen = false
        held.release()
        await controller.settle()
        controller.isOpen = true
        await controller.settle()
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.postToolUse, 3603, session: "live") { $0.tool = "Bash"; $0.toolUseID = "b" }], from: .claudeCode)
        await controller.settle()
        #expect(await source.promptReads(asking: typed) == 3)
    }

    @Test func anAwaitedPromptPastTheKeptDaysIsReadNoMore() async {
        lists.claude = [session("live", last: 3601, status: .working)]
        let typed = fixedNow.addingTimeInterval(3601)
        await source.scriptPrompt("Never written", at: typed, fromAttempt: 1000)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.userPromptSubmit, 3601, session: "live")], from: .claudeCode)
        await controller.settle()
        #expect(await source.promptReads(asking: typed) == 2)

        // A week on the chat still runs; its prompt is past the kept days and pruned.
        let later = 3601 + 8 * 86_400.0
        clock.now = fixedNow.addingTimeInterval(later)
        dayChange.fire()
        await controller.settle()
        controller.receive([event(.postToolUse, later, session: "live") { $0.tool = "Bash"; $0.toolUseID = "a" }], from: .claudeCode)
        await controller.settle()
        #expect(await source.promptReads(asking: typed) == 2)
        #expect(controller.prompt(for: promptKey("live", 3601)) == nil)
    }

    @Test func closingDropsPromptsAndCalls() async {
        write(waitingCall("live", at: 3590, id: "b"), to: claudeLive)
        lists.claude = [session("live", last: 3595, status: .waiting)]
        await source.scriptPrompt("Run the tests", at: fixedNow.addingTimeInterval(3590))
        await source.scriptCall(.command("make test"), id: "b")
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.prompt(for: promptKey("live", 3590)) == AgentWords(text: "Run the tests"))
        #expect(controller.call(for: key("live", 3595)) == .command("make test"))

        controller.isOpen = false
        await controller.settle()
        #expect(controller.prompt(for: promptKey("live", 3590)) == nil)
        #expect(controller.call(for: key("live", 3595)) == nil)
    }

    @Test func pruningDropsOldPromptsAndCalls() async {
        let old = -6.4 * 86_400
        write(waitingCall("old", at: old, id: "old-b"), to: claudeArchive)
        write(turn("live", at: 0), to: claudeLive)
        lists.claude = [session("live", last: 2)]
        await source.scriptPrompt("Old prompt", at: fixedNow.addingTimeInterval(old))
        await source.scriptCall(.command("make test"), id: "old-b")
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        for _ in 0..<5 {
            controller.loadEarlierDays()
        }
        await controller.settle()
        #expect(controller.shownDays == ControlRoomController.maxDays)
        #expect(controller.prompt(for: promptKey("old", old)) == AgentWords(text: "Old prompt"))
        #expect(controller.call(for: key("old", old + 5)) == .command("make test"))

        clock.now = fixedNow.addingTimeInterval(86_400)
        dayChange.fire()
        await controller.settle()
        #expect(controller.prompt(for: promptKey("old", old)) == nil)
        #expect(controller.call(for: key("old", old + 5)) == nil)
    }

    @Test func theReaderLeavesPromptsAndCallsOutOfItsMirror() async {
        await source.scriptPrompt("Secret prompt", at: fixedNow)
        await source.scriptCall(.command("echo secret"), id: "b")
        let reader = ControlRoomReader(source: source, sleep: { _ in })
        let chat = FeedChat(sessionID: "live", agent: .claudeCode, project: "Workdeck", account: nil)
        reader.readPrompts([promptKey("live", 0)], of: chat, events: turn("live", at: 0))
        reader.readCalls([key("live", 5): .init(id: "b")], of: chat)
        await reader.settle()
        #expect(reader.prompts[promptKey("live", 0)] == AgentWords(text: "Secret prompt"))
        #expect(reader.calls[key("live", 5)] == .command("echo secret"))
        var dumped = ""
        dump(reader, to: &dumped)
        #expect(!dumped.lowercased().contains("secret"))
    }

    // MARK: Keeping only the kept days

    @Test func heldEventsOlderThanSevenDaysArePruned() async {
        write(turn("old", at: -6.5 * 86_400), to: claudeArchive)
        write(turn("live", at: 0), to: claudeLive)
        lists.claude = [session("live", last: 2)]
        await source.script("Old words.", at: fixedNow.addingTimeInterval(-6.5 * 86_400 + 2))
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.ended.map(\.id) == ["old"])
        #expect(controller.words(for: key("old", -6.5 * 86_400 + 2)) == AgentWords(text: "Old words."))
        #expect(controller.heldEventCount == 6)

        clock.now = fixedNow.addingTimeInterval(86_400)
        dayChange.fire()
        await controller.settle()
        #expect(controller.ended.isEmpty)
        #expect(controller.heldEventCount == 3)
        #expect(controller.words(for: key("old", -6.5 * 86_400 + 2)) == nil)
        // A line of the pruned days read again is not held again.
        controller.receive(turn("old", at: -6.5 * 86_400), from: .claudeCode)
        await controller.settle()
        #expect(controller.heldEventCount == 3)
    }

    @Test func aDayChangeRebuildsTheHeaders() async {
        write(turn("live", at: -86_400), to: claudeLive)
        write(turn("live", at: 0), to: claudeLive)
        lists.claude = [session("live", last: 2)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        let days = { controller.items.compactMap { if case let .day(day) = $0 { day } else { nil } } }
        let startOfToday = calendar.startOfDay(for: fixedNow)
        #expect(days() == [startOfToday.addingTimeInterval(-86_400), startOfToday])
        #expect(controller.today == startOfToday)

        clock.now = fixedNow.addingTimeInterval(86_400)
        dayChange.fire()
        await controller.settle()
        #expect(controller.today == startOfToday.addingTimeInterval(86_400))
        // The days shown grow with the new one: the oldest shown stays in view at midnight.
        #expect(controller.shownDays == ControlRoomController.initialDays + 1)
        #expect(days() == [startOfToday.addingTimeInterval(-86_400), startOfToday])
        for day in 2...10 {
            clock.now = fixedNow.addingTimeInterval(Double(day) * 86_400)
            dayChange.fire()
        }
        await controller.settle()
        #expect(controller.shownDays == ControlRoomController.maxDays)
    }

    // MARK: Refreshing

    @Test func burstsOfHookEventsRefreshTheFeedAtMostFourTimesASecond() async throws {
        let held = HeldSleep()
        lists.claude = [session("live", last: 2)]
        let controller = makeController { await held.sleep($0) }
        controller.isOpen = true
        await controller.settle()
        let rebuilds = controller.itemRebuilds

        // Batches as a store's reloads hand them over, each in its own main-actor turn, inside the interval.
        controller.receive([event(.userPromptSubmit, 0, session: "live")], from: .claudeCode)
        for _ in 0..<100 where held.asked.isEmpty {
            await Task.yield()
        }
        #expect(held.asked == [.seconds(ControlRoomController.refreshInterval)], "the refresh waits for the interval")
        controller.receive([event(.preToolUse, 1, session: "live") { $0.action = "Read a.swift" }], from: .claudeCode)
        await Task.yield()
        controller.receive([event(.stop, 2, session: "live")], from: .claudeCode)
        await Task.yield()
        #expect(controller.itemRebuilds == rebuilds)
        #expect(wordsKeys(controller.items).isEmpty)

        // One refresh, with every batch: the last one is not lost.
        held.release()
        await controller.settle()
        #expect(controller.itemRebuilds == rebuilds + 1)
        #expect(wordsKeys(controller.items) == [key("live", 2)])
        #expect(held.asked.count == 1)

        // After a quiet spell the next batch refreshes at once.
        held.isHolding = true
        clock.now = clock.now.addingTimeInterval(1)
        controller.receive([event(.userPromptSubmit, 10, session: "live")], from: .claudeCode)
        await controller.settle()
        #expect(held.asked.count == 1)
        #expect(controller.itemRebuilds == rebuilds + 2)
    }

    /// Set back by an hour, it held every refresh for that hour, a "needs you" among them.
    @Test func aClockSetBackHoldsNoRefreshLonger() async {
        let held = HeldSleep()
        lists.claude = [session("live", last: 2)]
        let controller = makeController { await held.sleep($0) }
        controller.isOpen = true
        await controller.settle()
        held.isHolding = false

        clock.now = clock.now.addingTimeInterval(-3600)
        controller.receive([event(.userPromptSubmit, 0, session: "live")], from: .claudeCode)
        await controller.settle()
        #expect(held.asked.first == .seconds(ControlRoomController.refreshInterval))
    }

    @Test func pruningTouchesNothingUntilTheOldestEventAges() {
        var held = HeldEvents()
        _ = held.take(turn("a", at: 0) + turn("b", at: 100), from: .claudeCode, cutoff: .distantPast)
        #expect(held.oldest == fixedNow)
        let nothingAged = held.prune(before: fixedNow, live: [])
        #expect(!nothingAged && held.count == 6)
        let aged = held.prune(before: fixedNow.addingTimeInterval(50), live: [])
        #expect(aged && held.count == 3)
        #expect(held.oldest == fixedNow.addingTimeInterval(100))
        let again = held.prune(before: fixedNow.addingTimeInterval(50), live: [])
        #expect(!again)
    }

    @Test func needsYouStillListsAnOlderWaitingRequest() async {
        // Waiting since three days ago: outside the two days shown, but "Needs you" lists it.
        write([
            event(.userPromptSubmit, -3 * 86_400, session: "live"),
            event(.permissionRequest, -3 * 86_400 + 5, session: "live") { $0.action = "Bash · Run the migration" },
        ], to: claudeLive)
        write(turn("other", at: 0), to: claudeLive)
        lists.claude = [session("live", last: -3 * 86_400 + 5, status: .waiting), session("other", last: 2)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(!controller.items.contains { if case .needsYou = $0 { true } else { false } })
        controller.filter.needsYouOnly = true
        await controller.settle()
        let requests = controller.items.compactMap { if case let .needsYou(_, request, _, _, false) = $0 { request } else { nil } }
        #expect(requests == ["Bash · Run the migration"])
    }

    @Test func turnEndsReachTheBoundsOnBothSides() {
        let events = turn("live", at: 0) + turn("live", at: 10) + turn("live", at: 20)
        // The Stop at 12: from the prompt at 10 to the next prompt at 20.
        #expect(ControlRoomHistory.turnEnds(for: [key("live", 12)], in: events) == [10, 12, 20].map { fixedNow.addingTimeInterval($0) })
        #expect(ControlRoomHistory.turnEnds(for: [key("live", 22)], in: events) == [20, 22].map { fixedNow.addingTimeInterval($0) })
    }

    // MARK: The list

    @Test func liveChatsAreGroupedAndOrdered() async {
        lists.claude = [
            session("a", project: "Alpha", last: 10),
            session("b", project: "Beta", last: 30, status: .working),
            session("c", project: "Alpha", last: 20),
            session("blank", project: "Gamma", last: 40, blank: true),
        ]
        lists.codex = [session("d", project: "Beta", agent: .codex, last: 5)]
        tmux.names = ["c": "c"]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()

        #expect(controller.live.map(\.id) == ["b", "d", "c", "a"])
        #expect(controller.live.map(\.status) == [.working, .idle, .idle, .idle])
        #expect(controller.live.map(\.inTmux) == [false, false, true, false])
        #expect(controller.live[1].chat.agent == .codex)
        #expect(tmux.refreshes >= 1)
    }

    /// A chat without a message yet stands in the list alone, last in its repository, until its first one.
    @Test func aBlankChatIsInTheListOnly() async throws {
        lists.claude = [
            session("a", last: 10), session("new", last: 40, blank: true), session("b", last: 20, status: .working),
            session("alone", project: "Gamma", last: 5, blank: true),
        ]
        tmux.names = ["new": "s1"]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()

        #expect(controller.listedLive.map(\.id) == ["b", "a", "new", "alone"])
        #expect(controller.listedLive.map(\.isBlank) == [false, false, true, true])
        #expect(controller.live.map(\.id) == ["b", "a"] && controller.composerChats.map(\.sessionID) == ["b", "a"])
        #expect(controller.everyoneLine == nil && !controller.waitingRequests.keys.contains("new"))
        let row = try #require(controller.listedLive.first { $0.id == "new" })
        let text = ControlRoomSidebar.text(of: row, in: controller)
        #expect((text.title, text.line, text.isQuiet, text.isOrange) == ("new chat", "No message yet", true, false))
        #expect(ControlRoomSidebar.dragPayload(for: row) == "s1")
        controller.open("new")
        #expect(activated.claude == ["new"])

        // Its feed.
        controller.pick(.chat("new"))
        #expect(controller.picked == .chat("new") && ControlRoomFeedView.placeholder(for: controller) == "No message yet")
        #expect(controller.composerField(in: .chat("new")) == ComposerField(isEnabled: false, placeholder: "No message yet", canSend: false, help: nil))

        // Its first message.
        lists.claude[1] = session("new", last: 50, status: .working)
        controller.receive([event(.userPromptSubmit, 50, session: "new")], from: .claudeCode)
        await controller.settle()
        #expect(controller.listedLive.map(\.id) == ["new", "b", "a", "alone"] && controller.live.map(\.id) == ["new", "b", "a"])
        #expect(controller.picked == .chat("new"))
        #expect(controller.composerField(in: .chat("new")).isEnabled)

        // One that goes without a message leaves no row, and no feed to show.
        controller.pick(.chat("alone"))
        lists.claude.removeLast()
        await controller.settle()
        #expect(controller.listedLive.map(\.id) == ["new", "b", "a"] && controller.picked == .everyone)
        controller.isOpen = false
        #expect(controller.listedLive.isEmpty)
    }

    /// Resumed in a terminal, a chat is blank until its next prompt, but it said something before: its title tells.
    @Test func aResumedChatHasItsTitle() async throws {
        lists.claude = [session("resumed", last: 40, blank: true), session("new", last: 30, blank: true)]
        await source.setTitle("Fix the limiter", for: "resumed")
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()

        let row = try #require(controller.listedLive.first { $0.id == "resumed" })
        let text = ControlRoomSidebar.text(of: row, in: controller)
        #expect((text.title, text.line, text.isQuiet, text.isOrange) == ("Fix the limiter", "idle", true, false))
        #expect(row.isBlank && controller.live.isEmpty, "still in the list only")
        controller.pick(.chat("resumed"))
        #expect(ControlRoomFeedView.placeholder(for: controller) == ControlRoomText.emptyFeed)
        #expect(controller.composerField(in: .chat("resumed"))
            == ComposerField(isEnabled: false, placeholder: ControlRoomText.composerNotInTmux, canSend: false, help: nil))

        let new = try #require(controller.listedLive.first { $0.id == "new" })
        #expect(ControlRoomSidebar.text(of: new, in: controller).line == "No message yet")
        controller.pick(.chat("new"))
        #expect(ControlRoomFeedView.placeholder(for: controller) == "No message yet")
        // Asked for once.
        controller.pick(.everyone)
        await controller.settle()
        #expect(await source.titleCalls.sorted() == ["new", "resumed"])
        controller.isOpen = false
    }

    /// Whatever another Mac says of one.
    @Test func anotherMacsBlankChatIsNew() throws {
        let id = try #require(MacChatID.make(.mini, "c1"))
        let row = ControlRoomChat.live([session(id, blank: true)], chats: [:], titles: [id: "Fix the limiter"], previews: [:]) { _ in nil }[0]
        #expect(ControlRoomRowText(row, waitingLine: nil, preview: nil).title == "new chat")
    }

    /// A chat in a worktree under its repository's `.claude/worktrees` is the repository's: in the list, live and ended,
    /// in the feed, and in a pane's header, which all show the chat's project.
    @Test func aWorktreesChatIsUnderItsRepository() async {
        var inWorktree = session("w", last: 30, status: .working)
        inWorktree.cwd = "/p/Workdeck/.claude/worktrees/review-screen/Sources"
        lists.claude = [session("a", last: 10), session("b", project: "Beta", last: 20), inWorktree]
        tmux.names = ["w": "s1"]
        let ended = turn("gone", at: -600).map { event in
            var event = event
            event.cwd = "/p/Workdeck/.claude/worktrees/fix-login"
            return event
        }
        write(ended, to: claudeArchive)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()

        #expect(controller.live.map(\.id) == ["w", "a", "b"])
        #expect(controller.live.map(\.chat.project) == ["Workdeck", "Workdeck", "Beta"])
        #expect(controller.tmuxChats["s1"]?.chat.project == "Workdeck")
        #expect(controller.ended.map(\.chat.project) == ["Workdeck"])
        let projects = Set(controller.items.compactMap { item -> String? in
            guard case let .words(chat, _) = item else { return nil }
            return chat.project
        })
        #expect(projects == ["Workdeck"])
    }

    // MARK: Chats by tmux session

    @Test func tmuxChatsAreKeyedBySessionName() async {
        lists.claude = [session("a", last: 10), session("b", last: 20)]
        tmux.names = ["a": "s1"]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()

        #expect(Set(controller.tmuxChats.keys) == ["s1"])
        #expect(controller.tmuxChats["s1"]?.chat.sessionID == "a")
        #expect(controller.tmuxChats["s1"]?.isBlank == false)
        #expect(controller.live.first { $0.id == "a" }?.tmuxSession == "s1")
    }

    @Test func aPaneFollowsItsSessionAcrossAClear() async {
        lists.claude = [session("a", last: 10)]
        tmux.names = ["a": "s1"]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.tmuxChats["s1"]?.chat.sessionID == "a")

        // /clear: the chat ends and a blank one takes its place in the same tmux session.
        lists.claude = [session("b", last: 30, blank: true)]
        tmux.names = ["b": "s1"]
        controller.receive([event(.sessionStart, 30, session: "b")], from: .claudeCode)
        await controller.settle()

        #expect(controller.tmuxChats["s1"]?.chat.sessionID == "b")
        #expect(controller.tmuxChats["s1"]?.isBlank == true)
        #expect(controller.tmuxChats["s1"]?.title == nil)
        #expect(controller.live.isEmpty)
    }

    @Test func aSessionThatLeavesTmuxLeavesTheMap() async {
        lists.claude = [session("a")]
        tmux.names = ["a": "s1"]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.tmuxChats.count == 1)

        tmux.names = [:]
        lists.claude = [session("a"), session("c")]
        controller.isOpen = false
        controller.isOpen = true
        await controller.settle()
        #expect(controller.tmuxChats.isEmpty)
    }

    @Test func theNewestChatOfASessionWins() async {
        lists.codex = [session("old", agent: .codex, last: 10), session("new", agent: .codex, last: 20)]
        tmux.names = ["old": "s1", "new": "s1"]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()

        #expect(controller.tmuxChats["s1"]?.chat.sessionID == "new")
        #expect(controller.tmuxChats["s1"]?.lastActivity == fixedNow.addingTimeInterval(20))
    }

    /// What ending a tmux session would end besides its chat (pane close spec): another pane (a split window) or
    /// another live chat of either agent there (a nested agent, Codex's app-server running several) makes it shared; a
    /// session the last listing has no pane of cannot be told.
    @Test func aTmuxSessionIsSharedWithAnotherPaneOrChat() async {
        lists.claude = [session("a"), session("b"), session("c"), session("d")]
        lists.codex = [session("x", agent: .codex), session("y", agent: .codex)]
        tmux.names = ["a": "s1", "b": "s2", "c": "s2", "x": "s3", "y": "s3", "d": "s4"]
        tmux.morePanes = ["s4": 1]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()

        #expect(controller.tmuxSessionIsShared("s1") == false)
        #expect(controller.tmuxSessionIsShared("s2") == true)
        #expect(controller.tmuxSessionIsShared("s3") == true)
        #expect(controller.tmuxSessionIsShared("s4") == true)
        #expect(controller.tmuxSessionIsShared("gone") == nil)
        // A chat whose session is not listed (started since the last listing) cannot be told alone either.
        lists.claude.append(session("e"))
        tmux.names["e"] = "s5"
        #expect(controller.tmuxSessionIsShared("s5") == nil)
    }

    /// After tmux refused to end a session, the check that it is gone reads tmux again; when a newer listing was
    /// stored while that one ran, the newer tells: a session it no longer has is gone already (no "could not end").
    @Test func aSessionIsGoneByANewerListingStoredWhileTheCheckRan() async throws {
        let fakeTmux = try FakeTmux()
        let socket = root.appending(path: "tmux-socket")
        FileManager.default.createFile(atPath: socket.path, contents: Data())
        fakeTmux.sessions = ["abc"]
        fakeTmux.panePIDs = ["abc": 100]
        let binary = fakeTmux.binary
        let workdeckTmux = WorkdeckTmuxController(
            tmux: { binary },
            starter: TmuxServerStarter(supportDirectory: root.appending(path: "Support"), runner: NothingStarts(),
                                       environment: ["PATH": "/usr/bin"], isExecutable: { _ in true },
                                       call: { _ in TmuxCallResult(status: 113, output: "") }),
            workdeck: URL(filePath: "/Applications/Workdeck.app/Contents/Helpers/workdeck"),
            launcher: FakeTerminalLauncher(),
            scripts: FakeScriptRunner(),
            scriptFolder: root.appending(path: "Scripts"),
            call: fakeTmux.call,
            parentPID: { _ in nil },
            workspace: FakeWorkspace(),
            socket: socket
        )
        let controller = makeController(workdeckTmux: workdeckTmux)
        controller.isOpen = true
        await controller.settle()
        #expect(workdeckTmux.isListed("abc"))
        // The check's listing is slow; meanwhile the session ends and a newer listing is stored.
        let held = HeldTmuxListing(fakeTmux)
        let check = Task { await controller.tmuxSessionIsGone("abc") }
        await held.waitUntilHeld()
        fakeTmux.sessions = []
        #expect(await workdeckTmux.refresh())
        held.release()
        #expect(await check.value)
        controller.isOpen = false
    }

    // MARK: Writing

    @Test func writableChatsFollowTheStoresAndTmux() {
        var waiting = session("w", status: .waiting)
        waiting.pid = 101
        var outside = session("o")
        outside.pid = 102
        var old = session("old", agent: .codex, last: 10)
        old.pid = 103
        var new = session("new", agent: .codex, last: 20, blank: true)
        new.pid = 103
        lists.claude = [waiting, outside]
        lists.codex = [old, new]
        tmux.names = ["w": "s1", "old": "s2", "new": "s2"]
        let liveness = FakeLiveness()
        liveness.startTimes = [101: fixedNow.addingTimeInterval(-60), 102: fixedNow.addingTimeInterval(-60), 103: fixedNow]
        // Read at each call, whether the window is open or not.
        let controller = makeController(liveness: liveness)

        // With the other live chats' processes, for the writer's shared-pane check.
        #expect(controller.writableChat("w")
                == WritableChat(agent: .claudeCode, pid: 101, isWaiting: true, isInTmux: true, otherProcesses: [102, 103]))
        #expect(controller.writableChat("o")
                == WritableChat(agent: .claudeCode, pid: 102, isWaiting: false, isInTmux: false, otherProcesses: [101, 103]))
        // A tmux session shows its newest chat: an older one there cannot be written to. Its own process, which runs
        // the older chat too, is no other.
        #expect(controller.writableChat("new")
                == WritableChat(agent: .codex, pid: 103, isWaiting: false, isInTmux: true, otherProcesses: [101, 102]))
        #expect(controller.writableChat("old")?.isInTmux == false)
        #expect(controller.writableChat("gone") == nil)

        tmux.isAvailable = false
        #expect(controller.writableChat("w")?.isInTmux == false)
    }

    @Test func aChatWhoseProcessIsGoneOrReusedIsNotWritable() {
        var chat = session("a", last: 30)
        chat.pid = 201
        var reported = session("b", last: 30)
        reported.pid = 202
        reported.pidSince = fixedNow.addingTimeInterval(10)
        var gone = session("c", last: 30)
        gone.pid = 203
        lists.claude = [chat, reported, gone]
        tmux.names = ["a": "s1", "b": "s2", "c": "s3"]
        let liveness = FakeLiveness()
        // 201 started after the chat last reported it: another process took the PID. 202 started before its PID was
        // first reported (within the store's tolerance); 203 runs no more.
        liveness.startTimes = [201: fixedNow.addingTimeInterval(32), 202: fixedNow.addingTimeInterval(11)]
        let controller = makeController(liveness: liveness)

        #expect(controller.writableChat("a") == nil)
        #expect(controller.writableChat("b")?.isInTmux == true)
        #expect(controller.writableChat("c") == nil)

        // A chat with no process known is live, and the writer finds it not in Workdeck's tmux.
        lists.claude = [session("d")]
        #expect(controller.writableChat("d") == WritableChat(agent: .claudeCode, pid: nil, isWaiting: false, isInTmux: false))
    }

    @Test func loadChatsAreTheLiveOnes() {
        func chat(_ id: String, pid: Int32, agent: AgentKind = .claudeCode, blank: Bool = false) -> ClaudeSession {
            var chat = session(id, agent: agent, blank: blank)
            chat.pid = pid
            return chat
        }
        lists.claude = [chat("a", pid: 101), chat("new", pid: 102, blank: true), chat("gone", pid: 103), chat("reused", pid: 104), session("none")]
        lists.codex = [chat("one", pid: 105, agent: .codex), chat("two", pid: 105, agent: .codex)]
        let liveness = FakeLiveness()
        liveness.startTimes = [101: fixedNow, 102: fixedNow, 104: fixedNow.addingTimeInterval(3600), 105: fixedNow]
        #expect(makeController(liveness: liveness).loadChats == [101: ["a"], 102: ["new"], 105: ["one", "two"]])
    }

    @Test func theWriterAsksTheControllerForItsChats() async {
        var waiting = session("w", status: .waiting)
        waiting.pid = 101
        var outside = session("o")
        outside.pid = 102
        lists.claude = [waiting, outside]
        tmux.names = ["w": "s1"]
        let terminal = FakeChatTerminal()
        let liveness = FakeLiveness()
        liveness.startTimes = [101: fixedNow, 102: fixedNow]
        let lists = lists
        let controller = ControlRoomController(
            claudeSessions: { lists.claude },
            codexSessions: { lists.codex },
            historyDirectories: [:],
            words: source,
            tmux: tmux,
            activateClaude: { _ in },
            activateCodex: { _ in },
            terminal: { terminal },
            liveness: liveness,
            dayChanges: { _ in }
        )

        let result = await controller.writer.send("Ship it", to: ["w", "o", "gone"])
        #expect(result == SendResult(sent: [], notSent: [("w", .waitingForYou), ("o", .notInTmux), ("gone", .ended)]))
        #expect(terminal.calls.isEmpty)
    }

    @Test func aTieInTimeIsBrokenBySessionID() {
        let sessions = [session("x", last: 5), session("y", last: 5)]
        for order in [sessions, sessions.reversed()] {
            let chats = ControlRoomTmuxChat.bySession(Array(order), titles: [:]) { _ in "s1" }
            #expect(chats["s1"]?.chat.sessionID == "y")
        }
    }

    @Test func waitingCallIsTheCallAWaitingChatAsks() async {
        lists.claude = [session("a", last: 3503, status: .waiting), session("idle", last: 3000)]
        await source.scriptCall(asked("Which database?"), id: "a-ask")
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        controller.receive(question("a", at: 3500, id: "a-ask", project: "Workdeck"), from: .claudeCode)
        await controller.settle()

        guard case let .questions(questions)? = controller.waitingCall(for: "a") else {
            Issue.record("no call read for a")
            return
        }
        #expect(questions.first?.question == "Which database?")
        #expect(controller.waitingCall(for: "idle") == nil)
        #expect(controller.waitingCall(for: "gone") == nil)
    }

    /// Installed with the window open: found at the next look, and its sessions are read.
    @Test func tmuxThatComesIsRead() async {
        tmux.isAvailable = false
        lists.claude = [session("a")]
        tmux.names = ["a": "s1"]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        tmux.isAvailable = true
        #expect(!controller.hasTmux)
        controller.lookForTmux()
        #expect(controller.hasTmux && !controller.composerKnowsChats)
        await controller.settle()
        #expect(controller.composerKnowsChats && controller.tmuxChats["s1"] != nil)
        controller.isOpen = false
    }

    @Test func hasReadTmuxStaysFalseWithoutTmux() async {
        tmux.isAvailable = false
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(!controller.hasReadTmux)
        #expect(tmux.refreshes == 0)
    }

    /// The grid's panes wait for the first tmux read (terminals spec §10): it is asked for as the window opens, while
    /// the kept days still load, and it knows the sessions then.
    @Test func theFirstTmuxReadDoesNotWaitForTheHistory() async {
        write(turn("a", at: 0), to: claudeLive)
        lists.claude = [session("a")]
        tmux.names = ["a": "s1"]
        let controller = makeController()
        var reads: [(loading: Bool, sessions: Set<String>)] = []
        controller.onTmuxRead = { reads.append((controller.isLoading, Set(controller.tmuxChats.keys))) }
        controller.isOpen = true
        await controller.settle()
        #expect(reads.first?.loading == true, "the first tmux read waited for the history")
        #expect(reads.first?.sessions == ["s1"])
        #expect(controller.tmuxChats["s1"] != nil)
    }

    /// A tmux listing that failed is no read: `hasReadTmux` stays `false` and nothing is told. tmux is asked again at
    /// the first refresh `tmuxRetryInterval` later, not at every refresh before it (a server that keeps failing).
    @Test func aFailedTmuxListingIsNoRead() async {
        write(turn("a", at: 0), to: claudeLive)
        lists.claude = [session("a")]
        tmux.names = ["a": "s1"]
        tmux.refreshSucceeds = false
        let controller = makeController()
        var reads = 0
        controller.onTmuxRead = { reads += 1 }
        controller.isOpen = true
        await controller.settle()
        #expect(!controller.hasReadTmux)
        #expect(reads == 0)
        let asked = tmux.refreshes
        controller.receive([event(.preToolUse, 5, session: "a")], from: .claudeCode)
        await controller.settle()
        #expect(tmux.refreshes == asked, "tmux was asked again at once")
        tmux.refreshSucceeds = true
        clock.now = clock.now.addingTimeInterval(ControlRoomController.tmuxRetryInterval)
        controller.receive([event(.preToolUse, 6, session: "a")], from: .claudeCode)
        await controller.settle()
        #expect(tmux.refreshes == asked + 1)
        #expect(controller.hasReadTmux)
        #expect(reads == 1)
    }

    @Test func hasReadTmuxTurnsTrueAfterTheFirstRefreshAndFalseOnClose() async {
        let controller = makeController()
        #expect(!controller.hasReadTmux)
        controller.isOpen = true
        await controller.settle()
        #expect(controller.hasReadTmux)
        controller.isOpen = false
        #expect(!controller.hasReadTmux)
        #expect(controller.tmuxChats.isEmpty)
    }

    @Test func endedChatsComeFromTheArchive() async {
        write(turn("live", at: 0), to: claudeLive)
        write(turn("e1", at: -2 * 86_400), to: claudeArchive)
        write(turn("e2", at: -1800), to: claudeArchive)
        write([event(.sessionStart, -900, session: "blank")], to: claudeArchive)
        write(turn("expired", at: -8 * 86_400), to: claudeArchive)
        lists.claude = [session("live", last: 2)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()

        #expect(controller.ended.map(\.id) == ["e2", "e1"])
        #expect(controller.ended.map(\.lastActivity) == [fixedNow.addingTimeInterval(-1798), fixedNow.addingTimeInterval(-2 * 86_400 + 2)])
        #expect(controller.ended.allSatisfy { $0.status == nil && !$0.inTmux })
    }

    @Test func aPickedChatThatEndsStaysPicked() async {
        write(turn("live", at: 0), to: claudeLive)
        lists.claude = [session("live", last: 2)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        controller.filter.chat = "live"
        await controller.settle()

        lists.claude = []
        await controller.settle()
        #expect(controller.filter.chat == "live")
        #expect(controller.live.isEmpty)
        #expect(controller.ended.map(\.id) == ["live"])
        #expect(controller.items.contains { if case .system(_, .ended, _) = $0 { true } else { false } })
    }

    @Test func aNewChatsTitleIsReadAfterItsFirstTurn() async {
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        // Its row comes with its first prompt, before Claude Code has written a title.
        lists.claude = [session("new", last: 3590, status: .working)]
        controller.receive([event(.userPromptSubmit, 3590, session: "new")], from: .claudeCode)
        await controller.settle()
        #expect(controller.live.first?.title == nil)

        await source.setTitle("Fix the limiter", for: "new")
        controller.receive([event(.stop, 3592, session: "new")], from: .claudeCode)
        await controller.settle()
        #expect(controller.live.first?.title == "Fix the limiter")

        // A step asks for nothing; a renamed chat's next turn brings its new title.
        controller.receive([event(.preToolUse, 3594, session: "new") { $0.action = "Read a.swift" }], from: .claudeCode)
        await controller.settle()
        #expect(await source.titleCalls.count == 2)
        await source.setTitle("Rate limiter", for: "new")
        controller.receive([event(.stop, 3596, session: "new")], from: .claudeCode)
        await controller.settle()
        #expect(controller.live.first?.title == "Rate limiter")
        #expect(await source.titleCalls.count == 3)
    }

    @Test func aChatWithNothingHeldIsDroppedWhenItEnds() async {
        // Live for over a week with nothing in the kept days.
        lists.claude = [session("idle", last: -8 * 86_400), session("live", last: 2)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.heldChatCount == 2)
        lists.claude = [session("live", last: 2)]
        await controller.settle()
        #expect(controller.heldChatCount == 1)
        #expect(controller.ended.isEmpty)
    }

    @Test func titlesAreReadOncePerChatWhileOpen() async {
        lists.claude = [session("live", last: 2)]
        await source.setTitle("Fix the limiter", for: "live")
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        controller.receive([event(.userPromptSubmit, 0, session: "live"), event(.preToolUse, 1, session: "live") { $0.action = "Read a.swift" }], from: .claudeCode)
        await controller.settle()
        #expect(controller.live.first?.title == "Fix the limiter")
        #expect(await source.titleCalls == ["live"])
    }

    /// A prompt `seconds` after `fixedNow`, an `AskUserQuestion` call `id` a second later and Claude Code's permission
    /// prompt for it a second after that.
    private func question(_ session: String, at seconds: TimeInterval, id: String, project: String) -> [HookEvent] {
        [
            event(.userPromptSubmit, seconds, session: session, project: project),
            event(.preToolUse, seconds + 1, session: session, project: project) { $0.tool = "AskUserQuestion"; $0.action = "AskUserQuestion"; $0.toolUseID = id },
            event(.notification, seconds + 2, session: session, project: project) { $0.notificationType = "permission_prompt"; $0.action = "AskUserQuestion" },
        ]
    }

    private func asked(_ text: String) -> PendingCall {
        .questions([
            AskedQuestion(header: "Pick", question: text, options: [AskedOption(label: "Yes", detail: nil)], allowsSeveral: false),
            AskedQuestion(header: "Then", question: "And after that?", options: [], allowsSeveral: false),
        ])
    }

    @Test func theWaitingLineIsTheChatsOwnNewestRequest() async {
        lists.claude = [
            session("a", project: "api-server", last: 3503, status: .waiting),
            session("b", project: "landing", last: 3553, status: .waiting),
            session("c", project: "Workdeck", last: 3565, status: .waiting),
            session("idle", project: "Workdeck", last: 3000),
        ]
        await source.scriptCall(asked("Which database?"), id: "a-ask")
        await source.scriptCall(asked("Keep variant A\nor B?"), id: "b-ask")
        await source.scriptCall(.command("npm run migrate"), id: "c-run")
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        // Only chat a's feed shows: b's and c's rows still say what they ask.
        controller.filter.chat = "a"
        // a answered an earlier request before it asked its question.
        controller.receive([
            event(.preToolUse, 3400, session: "a", project: "api-server") { $0.tool = "Bash"; $0.action = "Bash · Build"; $0.toolUseID = "a-old" },
            event(.notification, 3401, session: "a", project: "api-server") { $0.notificationType = "permission_prompt"; $0.action = "Bash · Build" },
            event(.postToolUse, 3402, session: "a", project: "api-server") { $0.toolUseID = "a-old" },
        ] + question("a", at: 3500, id: "a-ask", project: "api-server"), from: .claudeCode)
        controller.receive(question("b", at: 3550, id: "b-ask", project: "landing"), from: .claudeCode)
        controller.receive([
            event(.userPromptSubmit, 3560, session: "c"),
            event(.preToolUse, 3561, session: "c") { $0.tool = "Bash"; $0.action = "Bash · Run npm run migrate"; $0.toolUseID = "c-run" },
            event(.permissionRequest, 3565, session: "c"),
        ], from: .claudeCode)
        // The idle chat's request was left unanswered when it went idle: it no longer waits.
        controller.receive(question("idle", at: 2990, id: "idle-ask", project: "Workdeck"), from: .claudeCode)
        await controller.settle()

        // Each chat's own newest request: a question's first question on one line, else the request's summary.
        #expect(controller.waitingLine(for: "a") == "Which database?")
        #expect(controller.waitingLine(for: "b") == "Keep variant A or B?")
        #expect(controller.waitingLine(for: "c") == "Bash · Run npm run migrate")
        #expect(controller.waitingLine(for: "idle") == nil)
        #expect(controller.waitingLine(for: "gone") == nil)
        // The calls of the chats the feed does not show were read, one read per chat.
        #expect(await source.callReads(asking: "b-ask") == 1)
        #expect(await source.callReads(asking: "c-run") == 1)
        #expect(await source.callReads(asking: "idle-ask") == 0)

        // Answered: the chat no longer asks, whatever the store still says.
        controller.receive([event(.postToolUse, 3570, session: "c") { $0.toolUseID = "c-run" }], from: .claudeCode)
        await controller.settle()
        #expect(controller.waitingLine(for: "c") == nil)
        #expect(controller.waitingLine(for: "a") == "Which database?")

        // A request whose call was not read gives its summary.
        lists.claude.append(session("d", project: "docs", last: 3585, status: .waiting))
        controller.receive([
            event(.userPromptSubmit, 3580, session: "d", project: "docs"),
            event(.notification, 3585, session: "d", project: "docs") { $0.notificationType = "permission_prompt"; $0.action = "Bash · Deploy the docs" },
        ], from: .claudeCode)
        await controller.settle()
        #expect(controller.waitingLine(for: "d") == "Bash · Deploy the docs")
    }

    @Test func onlyAChatThatWaitsHasAWaitingRequest() async {
        await source.scriptCall(asked("Which database?"), id: "a-ask")
        lists.claude = [session("a", project: "api-server", last: 3502, status: .working)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        // It asked, but its store says it works: nothing is worked out for it.
        controller.receive(question("a", at: 3500, id: "a-ask", project: "api-server"), from: .claudeCode)
        await controller.settle()
        #expect(controller.waitingRequests.isEmpty)
        #expect(controller.waitingLine(for: "a") == nil)
        // The store moves it to waiting without an event of its own: the next refresh works its request out.
        lists.claude = [session("a", project: "api-server", last: 3502, status: .waiting)]
        await controller.settle()
        #expect(Array(controller.waitingRequests.keys) == ["a"])
        #expect(controller.waitingLine(for: "a") == "Which database?")
        // Back at work: none again.
        lists.claude = [session("a", project: "api-server", last: 3510, status: .working)]
        await controller.settle()
        #expect(controller.waitingRequests.isEmpty)
    }

    @Test func everyoneLineNamesTheNewestWaitingChat() async {
        write(turn("done", at: 3000), to: claudeLive)
        await source.script("Done: the **limiter** tests pass.\n\nNext I would add a guest limit.", at: fixedNow.addingTimeInterval(3002))
        lists.claude = [session("done", project: "Workdeck", last: 3002)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        // No chat waits: the newest words' preview.
        #expect(controller.everyoneLine == "Done: the limiter tests pass. Next I would add a guest limit.")

        await source.scriptCall(asked("Which database?"), id: "a-ask")
        await source.scriptCall(asked("Keep variant A or B?"), id: "b-ask")
        lists.claude = [
            session("done", project: "Workdeck", last: 3002),
            session("a", project: "api-server", last: 3502, status: .waiting),
            session("b", project: "landing", last: 3552, status: .waiting),
        ]
        controller.receive(question("a", at: 3500, id: "a-ask", project: "api-server"), from: .claudeCode)
        controller.receive(question("b", at: 3550, id: "b-ask", project: "landing"), from: .claudeCode)
        await controller.settle()
        #expect(controller.everyoneLine == "landing: Keep variant A or B?")

        // b moves on: a is the newest chat that waits.
        lists.claude[2] = session("b", project: "landing", last: 3560, status: .working)
        controller.receive([event(.postToolUse, 3560, session: "b", project: "landing") { $0.toolUseID = "b-ask" }], from: .claudeCode)
        await controller.settle()
        #expect(controller.everyoneLine == "api-server: Which database?")
    }

    @Test func everyoneLineIsNilWithNothingToSay() async {
        lists.claude = [session("quiet", last: 2)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.everyoneLine == nil)
    }

    @Test func aRowLeavesItsTitleOutOfItsDescriptions() {
        let row = ControlRoomChat(chat: FeedChat(sessionID: "s1", agent: .claudeCode, project: "Workdeck", account: nil), title: "Secret plan", status: .idle, tmuxSession: nil, lastActivity: fixedNow, preview: nil)
        #expect(!String(describing: row).contains("Secret"))
        #expect(!String(reflecting: row).contains("Secret"))
        #expect(!Mirror(reflecting: row).children.contains { "\($0.value)".contains("Secret") })
    }

    @Test func theReaderLeavesWordsAndTitlesOutOfItsMirror() async {
        await source.script("Secret words", at: fixedNow.addingTimeInterval(2))
        await source.setTitle("Secret title", for: "live")
        let reader = ControlRoomReader(source: source, sleep: { _ in })
        let chat = FeedChat(sessionID: "live", agent: .claudeCode, project: "Workdeck", account: nil)
        reader.readTitle(of: chat, turn: nil, activeAt: fixedNow)
        reader.readWords([key("live", 2)], of: chat, events: turn("live", at: 0))
        await reader.settle()
        #expect(reader.titles["live"] == "Secret title")
        var dumped = ""
        dump(reader, to: &dumped)
        #expect(!dumped.contains("Secret"))
    }

    // MARK: Limits, Open, closed

    @Test func limitsSinceStartShowInEveryone() async {
        let window = UsageWindow(kind: .fiveHour, usedPercent: 85, resetsAt: fixedNow.addingTimeInterval(7200))
        let controller = makeController()
        controller.noteAlert(.threshold(window, threshold: 80), at: fixedNow.addingTimeInterval(60))
        controller.noteAlert(.sessionFinished(project: "Workdeck", worked: 60), at: fixedNow.addingTimeInterval(70))
        write(turn("live", at: 0), to: claudeLive)
        lists.claude = [session("live", last: 2)]
        controller.isOpen = true
        await controller.settle()

        let limits = controller.items.compactMap { if case let .system(nil, .limit(label), _) = $0 { label } else { nil } }
        #expect(limits == ["5-hour limit at 80% · main"])
        controller.filter.chat = "live"
        await controller.settle()
        #expect(!controller.items.contains { if case .system(_, .limit, _) = $0 { true } else { false } })
    }

    @Test func openCallsTheOwningController() async {
        lists.claude = [session("c1", last: 1)]
        lists.codex = [session("x1", agent: .codex, last: 2)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        controller.open("c1")
        controller.open("x1")
        controller.open("unknown")
        #expect(activated.claude == ["c1"])
        #expect(activated.codex == ["x1"])
    }

    @Test func nothingIsReadWhileClosed() async {
        write(turn("live", at: 0), to: claudeLive)
        lists.claude = [session("live", last: 12)]
        let controller = makeController()
        controller.receive(turn("live", at: 10), from: .claudeCode)
        lists.claude = [session("live", last: 13)]
        controller.loadEarlierDays()
        await controller.settle()

        #expect(await source.calls.isEmpty)
        #expect(await source.titleCalls.isEmpty)
        #expect(tmux.refreshes == 0)
        #expect(controller.shownDays == ControlRoomController.initialDays)
        #expect(controller.items.isEmpty && controller.live.isEmpty && controller.ended.isEmpty)
    }

    @Test func nothingIsReadAfterClosing() async {
        write(turn("live", at: 0), to: claudeLive)
        lists.claude = [session("live", last: 2)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        controller.isOpen = false
        await controller.settle()
        let calls = await source.calls.count
        let titleCalls = await source.titleCalls.count
        let refreshes = tmux.refreshes

        controller.receive(turn("live", at: 3590), from: .claudeCode)
        lists.claude = [session("live", last: 3592), session("other", project: "Api", last: 3592)]
        dayChange.fire()
        await controller.settle()
        #expect(await source.calls.count == calls)
        #expect(await source.titleCalls.count == titleCalls)
        #expect(tmux.refreshes == refreshes)
        #expect(controller.heldEventCount == 0)
        #expect(controller.items.isEmpty && controller.live.isEmpty && controller.ended.isEmpty)
    }

    @Test func anInterruptTappedWhileClosedShowsWhenOpened() async {
        write([event(.userPromptSubmit, 0, session: "live")], to: claudeLive)
        lists.claude = [session("live", last: 0)]
        let controller = makeController()
        // The store adds it from the transcript; it is in no event file.
        controller.receive([HookEvent(time: fixedNow.addingTimeInterval(30), name: .interrupt, sessionID: "live")], from: .claudeCode)
        controller.isOpen = true
        await controller.settle()
        #expect(controller.items.contains { if case .system(_, .interrupted, _) = $0 { true } else { false } })
    }

    // MARK: The composer

    /// Claude Code's empty prompt box as `tmux capture-pane -p -e` gives it (`ControlRoomWriterTests`' fixture).
    private static let emptyPrompt: [String] = {
        let rule = "\u{1B}[38;5;244m" + String(repeating: "─", count: 60) + "\u{1B}[39m"
        let history = [
            "\u{1B}[38;5;174m ▐▛███▜▌\u{1B}[39m   Claude Code v2.1.349", "", "❯ Tidy up the readme", "",
            "\u{1B}[38;5;231m⏺ \u{1B}[39mThe readme is tidy now.", "", "\u{1B}[38;5;248m✻ Worked for 3s\u{1B}[39m", "",
        ]
        let box = "\u{1B}[39m❯\u{A0}\u{1B}[2mTry \"fix the flaky test\"\u{1B}[0m"
        let footer = ["\u{1B}[39m  \u{1B}[38;5;248m5h 12%\u{1B}[39m", "  \u{1B}[38;5;248m⏸ manual mode on\u{1B}[39m"]
        return history + [rule, box, rule] + footer + ["", "", ""]
    }()

    /// Chats `ids` with processes 101, 102… in Workdeck's tmux, their panes showing an empty prompt box (holding a
    /// pasted text until its Enter).
    private func writableController(
        _ sessions: [ClaudeSession], terminal: FakeChatTerminal, sleep: @escaping @Sendable (Duration) async -> Void = { _ in }
    ) async -> ControlRoomController {
        let liveness = FakeLiveness()
        var placed: [ClaudeSession] = []
        for (index, var chat) in sessions.enumerated() {
            let pid = Int32(101 + index)
            chat.pid = pid
            liveness.startTimes[pid] = fixedNow.addingTimeInterval(-60)
            terminal.add(pid: pid, pane: "%\(index)", screens: [Self.emptyPrompt], whilePasted: ChatScreenFixtures.pasted)
            placed.append(chat)
        }
        lists.claude = placed
        tmux.names = Dictionary(uniqueKeysWithValues: placed.map { ($0.id, "s-\($0.id)") })
        let controller = makeController(sleep: sleep, liveness: liveness, terminal: terminal)
        controller.isOpen = true
        await controller.settle()
        return controller
    }

    @Test func theComposersChatsAreTheLiveOnesWithTmuxAndTitles() async {
        lists.claude = [session("a", project: "api-server", last: 10, status: .waiting), session("b", last: 20)]
        lists.codex = [session("c", project: "landing", agent: .codex, last: 5), session("blank", last: 30, blank: true)]
        tmux.names = ["a": "s1", "c": "s2", "blank": "s3"]
        await source.setTitle("Add last_seen and migrate", for: "a")
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()

        let chats = controller.composerChats.sorted { $0.sessionID < $1.sessionID }
        #expect(chats == [
            ComposerChat(sessionID: "a", project: "api-server", name: "Add last_seen and migrate", status: .waiting, isInTmux: true,
                         lastActivity: fixedNow.addingTimeInterval(10)),
            ComposerChat(sessionID: "b", project: "Workdeck", name: "new chat", status: .idle, isInTmux: false,
                         lastActivity: fixedNow.addingTimeInterval(20)),
            // Codex chats in Workdeck's tmux are written to as well.
            ComposerChat(sessionID: "c", project: "landing", name: "new chat", status: .idle, isInTmux: true,
                         lastActivity: fixedNow.addingTimeInterval(5)),
        ])
        #expect(controller.composerFeed == .everyone)
        controller.filter.chat = "a"
        #expect(controller.composerFeed == .chat("a"))
    }

    @Test(.hangGuard) func aSentMessageShowsAtOnceAndFillsInAsEachChatIsDone() async {
        let held = HeldSleep()
        held.isHolding = false
        let terminal = FakeChatTerminal()
        let controller = await writableController(
            [session("a", last: 10), session("w", last: 20, status: .waiting)], terminal: terminal, sleep: { await held.sleep($0) }
        )
        held.isHolding = true
        let asked = held.asked.count

        let id = controller.sendMessage("Ship it", to: ["w", "a"], address: .all(count: 2), feed: .everyone)
        // The bubble shows at once.
        #expect(controller.sentMessages.map(\.id) == [id])
        #expect(controller.sentMessages.first?.text == "Ship it")
        #expect(controller.sentMessages.first?.to == .all(count: 2))
        #expect(controller.sentMessages.first?.feed == .everyone)
        #expect(controller.sentMessages.first?.sessionIDs == ["w", "a"])
        #expect(controller.sentMessages.first?.result == SendResult())
        // The waiting chat is done at once; the other's screen is being checked.
        await held.untilAsked(asked + 1)
        #expect(controller.sentMessages.first?.result == SendResult(sent: [], notSent: [("w", .waitingForYou)]))
        #expect(controller.sentMessages.first?.isDone == false)
        held.release()
        await controller.settle()
        #expect(controller.sentMessages.first?.result == SendResult(sent: ["a"], notSent: [("w", .waitingForYou)]))
        #expect(controller.sentMessages.first?.isDone == true)
        #expect(terminal.pastes == ["Ship it"])
        // The record keeps no text in its description.
        #expect(!String(describing: controller.sentMessages).contains("Ship"))
        var dumped = ""
        dump(controller.sentMessages, to: &dumped)
        #expect(!dumped.contains("Ship"))

        // Closing the window drops the messages and the drafts.
        controller.composer.edit("a draft", caret: 7, in: .chat("a"))
        controller.isOpen = false
        #expect(controller.sentMessages.isEmpty)
        #expect(controller.composer == ComposerModel())
    }

    @Test func enterSendsTheFeedsDraftAndClearsIt() async {
        let terminal = FakeChatTerminal()
        let controller = await writableController([session("a", last: 10)], terminal: terminal)
        controller.filter.chat = "a"
        controller.composer.edit("Commit what you have", caret: 20, in: .chat("a"))
        controller.submitComposer()
        #expect(controller.sentMessages.map(\.text) == ["Commit what you have"])
        #expect(controller.sentMessages.first?.to == .chat)
        #expect(controller.sentMessages.first?.feed == .chat("a"))
        #expect(controller.sentMessages.first?.sessionIDs == ["a"])
        #expect(controller.composer.text(in: .chat("a")) == "")
        await controller.settle()
        #expect(terminal.pastes == ["Commit what you have"])

        // Everyone without an address: nothing goes, and the draft stays.
        controller.filter.chat = nil
        controller.composer.edit("hello", caret: 5, in: .everyone)
        controller.submitComposer()
        #expect(controller.sentMessages.count == 1)
        #expect(controller.composer.text(in: .everyone) == "hello")
        // With @all: every chat in Workdeck's tmux.
        controller.composer.edit("@ hello", caret: 1, in: .everyone)
        #expect(controller.composer.pick(.all, in: .everyone, caret: 1, chats: controller.composerChats) == 0)
        controller.submitComposer()
        #expect(controller.composer.addresses(in: .everyone).isEmpty && controller.composer.text(in: .everyone) == "")
        await controller.settle()
        #expect(controller.sentMessages.last?.to == .all(count: 1))
        #expect(controller.sentMessages.last?.result == SendResult(sent: ["a"]))
        #expect(terminal.pastes == ["Commit what you have", "hello"])
    }

    @Test func afterNoTheComposersWordsAnswerThatChat() async {
        let terminal = FakeChatTerminal()
        let controller = await writableController([session("w", last: 10, status: .waiting)], terminal: terminal)
        controller.filter.chat = "w"
        #expect(!controller.composer.field(in: .chat("w"), chats: controller.composerChats).isEnabled)

        controller.composeInstead(sessionID: "w")
        #expect(controller.composer.field(in: .chat("w"), chats: controller.composerChats) == ComposerField(
            isEnabled: true, placeholder: "Tell Claude what to do instead…", canSend: false, help: nil
        ))
        controller.composer.edit("Use the staging database", caret: 24, in: .chat("w"))
        controller.submitComposer()
        #expect(controller.composer.insteadChat == nil)
        await controller.settle()
        // Typed into its empty prompt box although the hooks still say it waits: a message would skip it.
        #expect(terminal.pastes == ["Use the staging database"])
        #expect(controller.sentMessages.last?.to == .chat)
        #expect(controller.sentMessages.last?.result == SendResult(sent: ["w"]))
        #expect(controller.sentMessages.last?.isDone == true)

        // An answer that fails is listed: the chat could not be reached.
        terminal.setPasteOutcome(.failed, pane: "%0")
        controller.composeInstead(sessionID: "w")
        controller.composer.edit("Skip it", caret: 7, in: .chat("w"))
        controller.submitComposer()
        await controller.settle()
        #expect(controller.sentMessages.last?.result == SendResult(sent: [], notSent: [("w", .couldNotBeReached)]))

        // Another feed ends it, and so does closing the window.
        controller.composeInstead(sessionID: "w")
        controller.filter.chat = nil
        #expect(controller.composer.insteadChat == nil)
        controller.filter.chat = "w"
        controller.composeInstead(sessionID: "w")
        controller.filter.needsYouOnly = true
        #expect(controller.composer.insteadChat == "w", "the same chat's feed, filtered, is the same field")
        controller.isOpen = false
        #expect(controller.composer.insteadChat == nil)
    }

    @Test func aChatsFieldWaitsUntilWhereTheChatsAreIsKnown() async {
        lists.claude = [session("a", last: 10)]
        tmux.names = ["a": "s1"]
        // tmux's listing fails: Workdeck's tmux is not read.
        tmux.refreshSucceeds = false
        let controller = makeController()
        controller.filter.chat = "a"
        let cold = ComposerField(isEnabled: false, placeholder: "Message this chat…", canSend: false, help: nil)
        controller.isOpen = true
        // The kept days load: the live list is still empty, which would read as ended.
        #expect(controller.isLoading)
        #expect(controller.composerField(in: .chat("a")) == cold)
        #expect(controller.composerField(in: .chat("gone")) == cold)
        await controller.settle()
        // Loaded, but tmux not read: nothing says the chat is outside Workdeck's tmux.
        #expect(!controller.isLoading && !controller.hasReadTmux && controller.live.map(\.id) == ["a"])
        #expect(controller.composerField(in: .chat("a")) == cold)
        // Everyone takes typing, sends nothing and says nothing about tmux; the picker waits too.
        controller.composer.edit("@", caret: 1, in: .everyone)
        #expect(controller.composerPicker(in: .everyone, caret: 1) == nil)
        _ = controller.composer.pick(.all, in: .everyone, caret: 1, chats: controller.composerChats)
        controller.composer.edit("Ship it", caret: 7, in: .everyone)
        #expect(controller.composerField(in: .everyone) == ComposerField(
            isEnabled: true, placeholder: "Message @all, or @chat…", canSend: false, help: nil
        ))
        controller.filter.chat = nil
        controller.submitComposer()
        #expect(controller.sentMessages.isEmpty)
        #expect(controller.composer.text(in: .everyone) == "Ship it")
    }

    @Test func onceReadTheFieldSaysWhyAndAllWithoutTmuxChatsSaysSo() async {
        lists.claude = [session("a", last: 10)]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.composerKnowsChats)
        #expect(controller.composerField(in: .chat("a")).placeholder == "Not in Workdeck's tmux")
        #expect(controller.composerField(in: .chat("gone")).placeholder == "This chat ended")
        // No chat in Workdeck's tmux: @all is dimmed in the picker.
        controller.composer.edit("@", caret: 1, in: .everyone)
        #expect(controller.composerPicker(in: .everyone, caret: 1)?.entries.first?.dimmed == .nobody)
        // Without tmux installed, where the chats are is known once the days loaded.
        tmux.isAvailable = false
        lists.claude = [session("b", last: 10)]
        let withoutTmux = makeController()
        withoutTmux.isOpen = true
        await withoutTmux.settle()
        #expect(!withoutTmux.hasReadTmux && withoutTmux.composerKnowsChats)
        #expect(withoutTmux.composerField(in: .chat("b")).placeholder == "Not in Workdeck's tmux")
    }

    /// The picker's other Macs: connected ones' chats with a message, newest first; `@all` and the field know none of them.
    @Test func thePickerHasOtherMacsChats() async throws {
        lists.claude = [session("a", last: 10)]
        tmux.names = ["a": "a"]
        let link = ManualClock()
        let others = OtherMacs(clock: link)
        let controller = makeController(otherMacs: others)
        others.onChange = { controller.otherMacChanged($0) }
        func mac(_ status: MacStatus) -> SeenMac {
            SeenMac(id: .mini, name: "mini", fullName: "Mac mini", version: "1.6.0", status: status)
        }
        func chat(_ id: String, last seconds: TimeInterval, title: String?, tmux: String?) -> MacChat {
            MacChat(session(id, project: "landing", last: seconds), title: title, tmuxSession: tmux)
        }
        others.update([mac(.connected(since: fixedNow))])
        link.advance(by: .seconds(1))
        others.receive(.made([
            chat("old", last: 1, title: "Old", tmux: "x"), chat("new", last: 9, title: nil, tmux: nil), .blank("blank", tmuxSession: "y"),
        ]), from: .mini)
        controller.isOpen = true
        await controller.settle()
        controller.composer.edit("@", caret: 1, in: .everyone)
        let shown = try #require(controller.composerPicker(in: .everyone, caret: 1))
        #expect(shown.entries.map(\.address) == [.all, .chat("a")] && shown.entries.first?.note == "1 chat on this Mac")
        let there = try #require(shown.others.first)
        #expect(shown.others.count == 1 && (there.name, there.fullName) == ("mini", "Mac mini"))
        #expect(there.chats == [
            ComposerOtherChat(id: MacChatID.make(.mini, "new")!, project: "landing", name: "new chat", canOpen: false),
            ComposerOtherChat(id: MacChatID.make(.mini, "old")!, project: "landing", name: "Old", canOpen: true),
        ])
        // @all, sent, goes to this Mac's.
        _ = controller.composer.pick(.all, in: .everyone, caret: 1, chats: controller.composerChats)
        controller.composer.edit("Ship it", caret: 7, in: .everyone)
        #expect(controller.composer.submission(in: .everyone, chats: controller.composerChats) == .send("Ship it", to: ["a"], address: .all(count: 1)))
        // Without tmux here no pane can show one.
        tmux.isAvailable = false
        controller.lookForTmux()
        #expect(controller.composerOthers.first?.chats.contains(where: \.canOpen) == false)
        others.update([mac(.offline(.noAnswer, since: fixedNow))])
        controller.composer.edit("@", caret: 1, in: .everyone)
        #expect(controller.composerPicker(in: .everyone, caret: 1)?.others.isEmpty != false && controller.composerOthers.map(\.chats) == [[]])
        controller.isOpen = false
    }

    /// The field, its picker and the list's rows ask on every draw: none of it looks on disk, with tmux or without.
    @Test(arguments: [true, false]) func drawingTheFieldLooksForNoTmux(isInstalled: Bool) async throws {
        tmux.isAvailable = isInstalled
        lists.claude = [session("a", last: 10)]
        let link = ManualClock()
        let others = OtherMacs(clock: link)
        let controller = makeController(otherMacs: others)
        others.onChange = { controller.otherMacChanged($0) }
        others.update([SeenMac(id: .mini, name: "mini", fullName: "Mac mini", version: "1.6.0", status: .connected(since: fixedNow))])
        link.advance(by: .seconds(1))
        others.receive(.made((1...5).map { .made("c\($0)", title: "Chat \($0)", tmuxSession: "x\($0)") }), from: .mini)
        controller.isOpen = true
        await controller.settle()
        controller.composer.edit("@", caret: 1, in: .everyone)
        let before = tmux.looks
        #expect(controller.composerKnowsChats && controller.composerField(in: .everyone).isEnabled)
        let shown = try #require(controller.composerPicker(in: .everyone, caret: 1)?.others.first)
        #expect(shown.chats.count == 5 && shown.chats.allSatisfy { $0.canOpen == isInstalled })
        #expect(tmux.looks == before)
        controller.isOpen = false
    }

    @Test func allWithNoChatInWorkdecksTmuxSaysSo() async {
        let terminal = FakeChatTerminal()
        let controller = await writableController([session("a", last: 10)], terminal: terminal)
        controller.composer.edit("@", caret: 1, in: .everyone)
        _ = controller.composer.pick(.all, in: .everyone, caret: 1, chats: controller.composerChats)
        controller.composer.edit("Ship it", caret: 7, in: .everyone)
        #expect(controller.composerField(in: .everyone).canSend)
        // The chat leaves Workdeck's tmux, and another starts outside it (the live set changes: tmux is read again).
        tmux.names = [:]
        lists.claude += [session("b", last: 5)]
        await controller.settle()
        #expect(controller.tmuxChats.isEmpty)
        #expect(controller.composerField(in: .everyone) == ComposerField(
            isEnabled: true, placeholder: "Message @all, or @chat…", canSend: false, help: "No chats in Workdeck's tmux"
        ))
        controller.submitComposer()
        #expect(controller.sentMessages.isEmpty)
    }

    @Test func allTakesAMessageWhenEveryChatInTmuxWaits() async {
        let terminal = FakeChatTerminal()
        let controller = await writableController([session("w", last: 10, status: .waiting)], terminal: terminal)
        controller.composer.edit("@", caret: 1, in: .everyone)
        // C33: the chats it is tried in, and apart the waiting ones.
        #expect(controller.composerPicker(in: .everyone, caret: 1)?.entries.first?.note == "0 chats · 1 waits for you")
        _ = controller.composer.pick(.all, in: .everyone, caret: 1, chats: controller.composerChats)
        controller.composer.edit("Ship it", caret: 7, in: .everyone)
        #expect(controller.composerField(in: .everyone).canSend)
        controller.submitComposer()
        await controller.settle()
        // The writer lists it under Not sent:.
        #expect(controller.sentMessages.last?.to == .all(count: 0))
        #expect(controller.sentMessages.last?.result == SendResult(sent: [], notSent: [("w", .waitingForYou)]))
        #expect(terminal.pastes.isEmpty)
    }

    // MARK: Sent bubbles (part 3 spec §4, C31)

    private func sentItems(_ items: [FeedItem]) -> [SentMessage] {
        items.compactMap { if case let .sent(message) = $0 { message } else { nil } }
    }

    @Test func sentBubblesFoldTheirChatsPromptsOnceRead() async {
        let terminal = FakeChatTerminal()
        let controller = await writableController([session("a", last: 10), session("b", last: 20)], terminal: terminal)
        let id = controller.sendMessage("Ship it", to: ["a", "b"], address: .all(count: 2), feed: .everyone)
        // In the feed at once, as one bubble.
        #expect(sentItems(controller.items).map(\.id) == [id])
        let rebuilds = controller.itemRebuilds
        await controller.settle()
        #expect(terminal.pastes == ["Ship it", "Ship it"])
        // Each chat's result fills the bubble in place: the feed is not built again for it.
        #expect(sentItems(controller.items).first?.result == SendResult(sent: ["a", "b"]))
        #expect(sentItems(controller.items).first?.isDone == true)
        #expect(controller.itemRebuilds == rebuilds)
        // Each chat records a prompt: a's is the message; in b something else was typed right after.
        await source.scriptPrompt("Ship it\n", at: fixedNow.addingTimeInterval(3602))
        await source.scriptPrompt("Something else", at: fixedNow.addingTimeInterval(3603))
        controller.receive([event(.userPromptSubmit, 3602, session: "a"), event(.userPromptSubmit, 3603, session: "b")], from: .claudeCode)
        await controller.settle()
        #expect(controller.prompt(for: promptKey("a", 3602)) != nil && controller.prompt(for: promptKey("b", 3603)) != nil)
        let fold = controller.sentFold(in: controller.items)
        #expect(fold == SentFold.Hidden(prompts: [promptKey("a", 3602)]))
        let rows = ControlRoomFeedRow.rows(controller.items, everyone: true, hasWords: { _ in true }, isNotYours: controller.isNotYours, hidden: fold)
        let yous = rows.compactMap { row -> String? in
            if case let .item(.you(chat, _)) = row { chat.sessionID } else { nil }
        }
        #expect(yous == ["b"])
        #expect(sentItems(controller.items).first.map { rows.contains(.item(.sent($0))) } == true)

        // Sent from a's own feed: the bubble there until a's "You" with the same text is read, then the "You".
        clock.now = fixedNow.addingTimeInterval(3605)
        controller.filter.chat = "a"
        let own = controller.sendMessage("Commit it", to: ["a"], address: .chat, feed: .chat("a"))
        #expect(sentItems(controller.items).map(\.id) == [own])
        await controller.settle()
        #expect(controller.sentFold(in: controller.items) == SentFold.Hidden())
        await source.scriptPrompt("Commit it", at: fixedNow.addingTimeInterval(3610))
        controller.receive([event(.userPromptSubmit, 3610, session: "a")], from: .claudeCode)
        await controller.settle()
        #expect(controller.sentFold(in: controller.items) == SentFold.Hidden(sent: [own], replacing: [promptKey("a", 3610)]))
        // Everyone shows a's "You" for it as today, without a bubble.
        controller.filter.chat = nil
        #expect(sentItems(controller.items).map(\.id) == [id])
        #expect(!controller.sentFold(in: controller.items).prompts.contains(promptKey("a", 3610)))
    }

    @Test(.hangGuard) func closingTheWindowDropsSentMessages() async {
        let held = HeldSleep()
        held.isHolding = false
        let terminal = FakeChatTerminal()
        let controller = await writableController([session("a", last: 10)], terminal: terminal, sleep: { await held.sleep($0) })
        let first = controller.sendMessage("Ship it", to: ["a"], address: .all(count: 1), feed: .everyone)
        #expect(sentItems(controller.items).map(\.id) == [first])
        await controller.settle()
        // Its result fills the feed's bubble.
        #expect(sentItems(controller.items).first?.result == SendResult(sent: ["a"]))
        #expect(sentItems(controller.items).first?.isDone == true)

        // Closed while another is being written: its result comes after and is dropped with it.
        held.isHolding = true
        let asked = held.asked.count
        controller.sendMessage("Commit it", to: ["a"], address: .all(count: 1), feed: .everyone)
        await held.untilAsked(asked + 1)
        controller.isOpen = false
        #expect(controller.sentMessages.isEmpty)
        #expect(controller.items.isEmpty)
        held.release()
        await controller.settle()
        #expect(controller.sentMessages.isEmpty)

        // Opened again, nothing of them shows.
        controller.isOpen = true
        await controller.settle()
        #expect(controller.sentMessages.isEmpty)
        #expect(sentItems(controller.items).isEmpty)
        #expect(controller.sentFold(in: controller.items) == SentFold.Hidden())
    }

    @Test func aMessageSentWithNeedsYouOnShowsThere() async {
        let terminal = FakeChatTerminal()
        let controller = await writableController([session("a", last: 10), session("w", last: 20, status: .waiting)], terminal: terminal)
        // "Needs you" on: the field still writes, and what it sent shows with its Not sent: line.
        controller.filter.needsYouOnly = true
        let id = controller.sendMessage("Ship it", to: ["w", "a"], address: .all(count: 1), feed: .everyone)
        #expect(sentItems(controller.items).map(\.id) == [id])
        await controller.settle()
        #expect(sentItems(controller.items).first?.result == SendResult(sent: ["a"], notSent: [("w", .waitingForYou)]))
        #expect(terminal.pastes == ["Ship it"])

        // The words after No… typed in the waiting chat's feed with "Needs you" on, which fail: listed there.
        controller.filter.chat = "w"
        terminal.setPasteOutcome(.failed, pane: "%1")
        controller.composeInstead(sessionID: "w")
        controller.composer.edit("Skip it", caret: 7, in: .chat("w"))
        controller.submitComposer()
        await controller.settle()
        #expect(sentItems(controller.items).map(\.to) == [.chat])
        #expect(sentItems(controller.items).first?.result == SendResult(sent: [], notSent: [("w", .couldNotBeReached)]))
    }

    @Test func aYouTheReaderNeverFindsShowsOnceGivenUp() async {
        let terminal = FakeChatTerminal()
        let controller = await writableController([session("a", last: 10, status: .working)], terminal: terminal)
        controller.sendMessage("Ship it", to: ["a"], address: .all(count: 1), feed: .everyone)
        await controller.settle()
        // Its prompt is never found: not on the first read, its retry, nor as its chat moves on.
        clock.now = fixedNow.addingTimeInterval(3602)
        controller.receive([event(.userPromptSubmit, 3602, session: "a")], from: .claudeCode)
        await controller.settle()
        let typed = promptKey("a", 3602)
        #expect(controller.prompt(for: typed) == nil)
        // Awaited: the bubble stands for it, until a minute after its own time.
        #expect(controller.sentFold(in: controller.items) == SentFold.Hidden(prompts: [typed], relooksAt: typed.at.addingTimeInterval(60)))
        clock.now = typed.at.addingTimeInterval(60)
        #expect(controller.sentFold(in: controller.items) == SentFold.Hidden())
        // Sooner once the reader gives up on it: its awaited reads spent as the chat's main agent moves.
        for step in 0..<ControlRoomReader.awaitedReads {
            let at = 3603 + TimeInterval(step)
            clock.now = fixedNow.addingTimeInterval(at)
            #expect(controller.sentFold(in: controller.items).prompts == [typed])
            controller.receive([event(.preToolUse, at, session: "a") { $0.toolUseID = "s\(step)" }], from: .claudeCode)
            await controller.settle()
        }
        #expect(clock.now.timeIntervalSince(typed.at) < 60)
        #expect(controller.sentFold(in: controller.items) == SentFold.Hidden())
    }

    // MARK: Quick answers (part 3 spec §5)

    private typealias Screens = ChatScreenFixtures

    /// A chat `id` of `agent` waiting on the call `call-<id>` of `tool` (whose transcript gives `call`), its process `pid`
    /// in pane `%<pid>` showing `screens`, in Workdeck's tmux unless `inTmux` is false; the window open on Everyone.
    /// Returns the controller and the chat's needs-you item.
    private func waiting(
        _ id: String = "w", pid: Int32 = 101, on tool: String, call: PendingCall?, screens: [[String]], agent: AgentKind = .claudeCode,
        inTmux: Bool = true, terminal: FakeChatTerminal, sleep: @escaping @Sendable (Duration) async -> Void = { _ in }
    ) async throws -> (ControlRoomController, FeedItem) {
        var chat = session(id, agent: agent, last: 5, status: .waiting)
        chat.pid = pid
        let liveness = FakeLiveness()
        liveness.startTimes[pid] = fixedNow.addingTimeInterval(-60)
        terminal.add(pid: pid, pane: "%\(pid)", screens: screens)
        if agent == .codex {
            lists.codex = [chat]
        } else {
            lists.claude = [chat]
        }
        tmux.names = inTmux ? [id: "s-\(id)"] : [:]
        write([
            event(.userPromptSubmit, 0, session: id),
            event(.preToolUse, 1, session: id) { $0.tool = tool; $0.action = "\(tool) · something"; $0.toolUseID = "call-\(id)" },
            event(.permissionRequest, 5, session: id),
        ], to: agent == .codex ? codexLive : claudeLive)
        if let call {
            await source.scriptCall(call, id: "call-\(id)")
        }
        let controller = makeController(sleep: sleep, liveness: liveness, terminal: terminal)
        controller.isOpen = true
        await controller.settle()
        let item = try #require(controller.items.first {
            if case let .needsYou(chat, _, _, _, answered) = $0 { chat.sessionID == id && !answered } else { false }
        })
        return (controller, item)
    }

    private var waitingKey: TurnKey {
        key("w", 5)
    }

    private func captures(_ terminal: FakeChatTerminal) -> Int {
        terminal.calls.count { if case .capture = $0 { true } else { false } }
    }

    @Test(.hangGuard) func aClickMarksAndSubmitSends() async throws {
        let terminal = FakeChatTerminal()
        let wait = HeldSleep()
        let (controller, item) = try await waiting(
            on: "AskUserQuestion", call: .questions([Screens.lunchAsked]), screens: [Screens.lunch, Screens.empty], terminal: terminal,
            sleep: { if $0 == .seconds(10) { await wait.sleep($0) } }
        )
        let offer = controller.quickAnswerOffer(for: item)
        #expect(offer == .questions([Screens.lunchAsked]))
        // Nothing marked: Submit is off and sends nothing.
        #expect(!controller.quickAnswer(for: waitingKey).canSubmit(offer))
        controller.submitQuickAnswer(for: item)
        await controller.settle()
        #expect(terminal.calls.isEmpty, "the writer was asked")

        // A click marks, another option takes the mark, a click on the marked one clears it; no click sends anything.
        controller.toggleQuickAnswer(.option(question: 0, number: 1), for: item)
        #expect(controller.quickAnswer(for: waitingKey).marks.chosen == [[1]])
        controller.toggleQuickAnswer(.option(question: 0, number: 2), for: item)
        #expect(controller.quickAnswer(for: waitingKey).marks.chosen == [[2]])
        controller.toggleQuickAnswer(.option(question: 0, number: 2), for: item)
        #expect(controller.quickAnswer(for: waitingKey).marks.chosen == [[]])
        controller.toggleQuickAnswer(.option(question: 0, number: 2), for: item)
        #expect(controller.quickAnswer(for: waitingKey).canSubmit(offer))
        await controller.settle()
        #expect(terminal.calls.isEmpty)

        // Submit: the screen check, then the digit. Meanwhile the options are dimmed and take no click.
        controller.submitQuickAnswer(for: item)
        #expect(controller.quickAnswer(for: waitingKey).isSending)
        #expect(!controller.quickAnswer(for: waitingKey).canSubmit(offer))
        controller.toggleQuickAnswer(.option(question: 0, number: 1), for: item)
        #expect(controller.quickAnswer(for: waitingKey).marks.chosen == [[2]])
        await wait.untilAsked(1)
        #expect(terminal.keyPresses == [["2"]])
        // The transcript does not show the answer yet: still dimmed, for ten seconds at most.
        #expect(controller.quickAnswer(for: waitingKey).isSending)
        #expect(wait.asked == [.seconds(10)])
        wait.release()
        await controller.settle()
        #expect(!controller.quickAnswer(for: waitingKey).isSending)
        #expect(!controller.quickAnswer(for: waitingKey).failed)
        #expect(controller.quickAnswer(for: waitingKey).marks.chosen == [[2]])
        // A question's answer does not hand the field over.
        #expect(controller.composer.insteadChat == nil)
    }

    @Test func submitWaitsForEveryQuestion() async throws {
        let terminal = FakeChatTerminal()
        let questions = [Screens.lunchAsked, Screens.toppingsAsked]
        let (controller, item) = try await waiting(
            on: "AskUserQuestion", call: .questions(questions),
            screens: [Screens.twoFirst, Screens.twoSecond, Screens.twoSecond, Screens.twoSecond, Screens.twoReview, Screens.empty],
            terminal: terminal
        )
        let offer = controller.quickAnswerOffer(for: item)
        #expect(offer == .questions(questions))
        controller.toggleQuickAnswer(.option(question: 0, number: 1), for: item)
        #expect(!controller.quickAnswer(for: waitingKey).canSubmit(offer))
        controller.submitQuickAnswer(for: item)
        await controller.settle()
        #expect(terminal.calls.isEmpty, "the writer was asked")

        // Marks gather on the question that takes several; one Submit answers both, in order.
        controller.toggleQuickAnswer(.option(question: 1, number: 1), for: item)
        controller.toggleQuickAnswer(.option(question: 1, number: 2), for: item)
        #expect(controller.quickAnswer(for: waitingKey).marks.chosen == [[1], [1, 2]])
        #expect(controller.quickAnswer(for: waitingKey).canSubmit(offer))
        controller.submitQuickAnswer(for: item)
        await controller.settle()
        #expect(terminal.keyPresses == [["1"], ["1"], ["2"], ["Right"], ["1"]])

        // A mark the offer does not have is not taken: a fourth option, a third question, a permission's choice.
        var answer = QuickAnswer()
        answer.toggle(.option(question: 0, number: 4), in: offer)
        answer.toggle(.option(question: 2, number: 1), in: offer)
        answer.toggle(.permission(.yes), in: offer)
        #expect(answer == QuickAnswer())
        answer.toggle(.option(question: 0, number: 1), in: .readOnly(isPermission: false))
        answer.toggle(.option(question: 0, number: 1), in: .terminal)
        #expect(answer == QuickAnswer())
    }

    @Test func otherNeedsText() async throws {
        let terminal = FakeChatTerminal()
        let (controller, item) = try await waiting(
            on: "AskUserQuestion", call: .questions([Screens.lunchAsked]),
            screens: [Screens.lunch, Screens.lunchOtherTyped, Screens.lunchOtherTyped, Screens.empty], terminal: terminal
        )
        let offer = controller.quickAnswerOffer(for: item)
        // "Other" is the option after the question's own: 3 here. Marked, it needs words; its line is to take the
        // keyboard once, which the line says it did.
        #expect(controller.otherLineFocus == nil)
        controller.toggleQuickAnswer(.option(question: 0, number: 1), for: item)
        #expect(controller.otherLineFocus == nil)
        controller.toggleQuickAnswer(.option(question: 0, number: 3), for: item)
        #expect(controller.quickAnswer(for: waitingKey).marks.chosen == [[3]])
        #expect(controller.otherLineFocus == OtherLineFocus(key: waitingKey, question: 0))
        controller.otherLineFocused()
        #expect(controller.otherLineFocus == nil)
        // Cleared, then marked again: asked once more.
        controller.toggleQuickAnswer(.option(question: 0, number: 3), for: item)
        #expect(controller.otherLineFocus == nil)
        controller.toggleQuickAnswer(.option(question: 0, number: 3), for: item)
        #expect(controller.otherLineFocus == OtherLineFocus(key: waitingKey, question: 0))
        #expect(!controller.quickAnswer(for: waitingKey).canSubmit(offer))
        controller.setOtherText("   ", question: 0, for: waitingKey)
        #expect(!controller.quickAnswer(for: waitingKey).canSubmit(offer))
        controller.setOtherText("Pasta, the place on the corner", question: 0, for: waitingKey)
        #expect(controller.quickAnswer(for: waitingKey).canSubmit(offer))
        controller.submitQuickAnswer(for: item)
        await controller.settle()
        #expect(terminal.keyPresses == [["3"]])
        #expect(terminal.pastes == ["Pasta, the place on the corner"])
        // Enter went once the question still showed with its field typed in.
        #expect(terminal.enters == ["%101"])
        // The words were typed under the question: the field is not handed over (C26).
        #expect(controller.composer.insteadChat == nil)
        // In memory only.
        #expect(!String(describing: controller.quickAnswer(for: waitingKey)).contains("Pasta"))
        var dumped = ""
        dump(controller.quickAnswers, to: &dumped)
        #expect(!dumped.contains("Pasta"))
        // Closing the window drops the marks and the words.
        controller.isOpen = false
        #expect(controller.quickAnswers.isEmpty && controller.permissionReads.isEmpty && controller.answeredPermissions.isEmpty)
    }

    @Test func permissionCapsulesFollowTheScreen() async throws {
        let terminal = FakeChatTerminal()
        let (controller, item) = try await waiting(
            on: "Bash", call: .command("npm run build"), screens: [Screens.bash, Screens.empty], terminal: terminal
        )
        let offer = controller.quickAnswerOffer(for: item)
        guard case let .permission(menu) = offer else {
            Issue.record("no menu: \(offer)")
            return
        }
        // The menu's own digits; capsule 2 with the rule it would save.
        #expect(PermissionCapsule.capsules(menu).map(\.option.capsule)
                == ["1 · Yes", "2 · Always: npm run build *", "3 · Yes + auto mode", "4 · No…"])
        #expect(PermissionCapsule.capsules(menu).map(\.choice) == [.yes, .always, .autoMode, .no])
        // Reading the menu typed nothing.
        #expect(terminal.keyPresses.isEmpty && terminal.pastes.isEmpty)
        #expect(controller.waitingTool(sessionID: "w", call: "call-w") == "Bash")
        #expect(controller.waitingTool(sessionID: "w", call: "call-x") == nil)

        // A click marks, another moves the mark, a click on the marked one clears it.
        controller.toggleQuickAnswer(.permission(.always), for: item)
        #expect(controller.quickAnswer(for: waitingKey).permission == .always)
        controller.toggleQuickAnswer(.permission(.always), for: item)
        #expect(controller.quickAnswer(for: waitingKey).permission == nil)
        #expect(!controller.quickAnswer(for: waitingKey).canSubmit(offer))
        controller.toggleQuickAnswer(.permission(.autoMode), for: item)
        #expect(controller.quickAnswer(for: waitingKey).steps(for: offer) == [.expect(.permission(menu)), .keys(["3"]), .expect(.notPermission(menu))])
        controller.toggleQuickAnswer(.permission(.yes), for: item)
        controller.toggleQuickAnswer(.permission(.no), for: item)
        #expect(controller.quickAnswer(for: waitingKey).permission == .no)
        // Its digit, then a steady screen without that menu (C42).
        #expect(controller.quickAnswer(for: waitingKey).steps(for: offer) == [.expect(.permission(menu)), .keys(["4"]), .expect(.notPermission(menu))])
        // No… presses the menu's own digit; then the field takes what to do instead (C26).
        controller.submitQuickAnswer(for: item)
        await controller.settle()
        #expect(terminal.keyPresses == [["4"]])
        #expect(controller.composer.insteadChat == "w")
        // Answered from here: shown so at once, with nothing left to mark (0K panel 5).
        #expect(controller.answeredPermission(for: waitingKey) == AnsweredPermission(menu: menu, choice: .no))
        #expect(controller.quickAnswerOffer(for: item) == .none)
        // It keeps the digits and the rule its capsules draw, not the menu's screen lines (spec §7).
        #expect(controller.answeredPermission(for: waitingKey)?.menu.shown.isEmpty == true)
        // Nor is the menu read kept while the call runs, nor read again as the feed moves on.
        #expect(controller.permissionReads[waitingKey] == nil)
        let read = captures(terminal)
        controller.receive([event(.subagentStop, 40, session: "w") { $0.agentID = "a1" }], from: .claudeCode)
        await controller.settle()
        #expect(controller.items.contains(item))
        #expect(controller.permissionReads[waitingKey] == nil && captures(terminal) == read)
        #expect(controller.answeredPermission(for: waitingKey)?.menu.alwaysRule == "npm run build *")

        // A menu without a "don't ask again" choice, as the screen shows it: no capsule 2, and Always cannot be marked.
        let plainTerminal = FakeChatTerminal()
        let (plainRoom, plainItem) = try await waiting(
            "y", pid: 104, on: "Bash", call: .command("npm run build"), screens: [Screens.bashYesNo], terminal: plainTerminal
        )
        guard case let .permission(plain) = plainRoom.quickAnswerOffer(for: plainItem) else {
            Issue.record("no menu without always")
            return
        }
        #expect(PermissionCapsule.capsules(plain).map(\.option.capsule) == ["1 · Yes", "2 · No…"])
        plainRoom.toggleQuickAnswer(.permission(.always), for: plainItem)
        #expect(plainRoom.quickAnswer(for: key("y", 5)).permission == nil)
        plainRoom.toggleQuickAnswer(.permission(.autoMode), for: plainItem)
        #expect(plainRoom.quickAnswer(for: key("y", 5)).permission == nil)

        // A screen that shows no menu for this call: read four times, a second apart, then no capsules and the link.
        let slept = HeldSleep()
        slept.isHolding = false
        let other = FakeChatTerminal()
        let (unknown, unknownItem) = try await waiting(
            "u", pid: 102, on: "Bash", call: .command("npm run build"), screens: [Screens.empty], terminal: other,
            sleep: { await slept.sleep($0) }
        )
        #expect(unknown.quickAnswerOffer(for: unknownItem) == .terminal)
        #expect(captures(other) == 2 * ControlRoomController.permissionReadAttempts)
        #expect(slept.asked.count { $0 == .seconds(1) } == ControlRoomController.permissionReadAttempts - 1)
        #expect(other.keyPresses.isEmpty && other.pastes.isEmpty)

        // A tool with no keys of Workdeck's: the link, and the screen is not read.
        let web = FakeChatTerminal()
        let (fetch, fetchItem) = try await waiting("f", pid: 103, on: "WebFetch", call: nil, screens: [Screens.bash], terminal: web)
        #expect(fetch.quickAnswerOffer(for: fetchItem) == .terminal)
        #expect(captures(web) == 0)
        // No call ID (a subagent's prompt): the link.
        guard case let .needsYou(chat, request, key, _, _) = fetchItem else { return }
        #expect(fetch.quickAnswerOffer(for: .needsYou(chat, request: request, key: key, call: nil, answered: false)) == .terminal)
    }

    @Test func aPermissionWhoseMenuStaysIsNotAnswered() async throws {
        // The digit goes out but the same menu stays (C42): no answer, the line and the link, the mark kept.
        let terminal = FakeChatTerminal()
        let (controller, item) = try await waiting(on: "Bash", call: .command("npm run build"), screens: [Screens.bash], terminal: terminal)
        controller.toggleQuickAnswer(.permission(.yes), for: item)
        controller.submitQuickAnswer(for: item)
        await controller.settle()
        #expect(terminal.keyPresses == [["1"]])
        #expect(controller.quickAnswer(for: waitingKey).failed && !controller.quickAnswer(for: waitingKey).isSending)
        #expect(controller.quickAnswer(for: waitingKey).permission == .yes)
        #expect(controller.answeredPermission(for: waitingKey) == nil)
        guard case .permission = controller.quickAnswerOffer(for: item) else {
            Issue.record("the menu is no longer offered")
            return
        }

        // The menu leaves after the digit: answered.
        let other = FakeChatTerminal()
        let (left, leftItem) = try await waiting(
            "l", pid: 102, on: "Bash", call: .command("npm run build"), screens: [Screens.bash, Screens.working("✶")], terminal: other
        )
        left.toggleQuickAnswer(.permission(.yes), for: leftItem)
        left.submitQuickAnswer(for: leftItem)
        await left.settle()
        #expect(other.keyPresses == [["1"]])
        #expect(left.answeredPermission(for: key("l", 5))?.choice == .yes)
        #expect(!left.quickAnswer(for: key("l", 5)).failed)
    }

    @Test(.hangGuard) func afterNoTheFieldTakesTheWordsOnlyInTheFeedItWasAnsweredFrom() async throws {
        // Answered from Everyone, then another chat's feed is shown before the answer is done: the field stays as it is.
        let held = HeldSleep()
        held.isHolding = false
        let terminal = FakeChatTerminal()
        let (controller, item) = try await waiting(
            on: "Bash", call: .command("npm run build"), screens: [Screens.bash, Screens.empty], terminal: terminal,
            sleep: { await held.sleep($0) }
        )
        held.isHolding = true
        let asked = held.asked.count
        controller.toggleQuickAnswer(.permission(.no), for: item)
        controller.submitQuickAnswer(for: item)
        await held.untilAsked(asked + 1)
        controller.filter = FeedFilter(chat: "elsewhere", needsYouOnly: false)
        held.release()
        await controller.settle()
        #expect(terminal.keyPresses == [["4"]])
        #expect(controller.answeredPermission(for: waitingKey)?.choice == .no)
        #expect(controller.composer.insteadChat == nil)

        // Answered from the chat's own feed, which still shows: the field there takes the words.
        let other = FakeChatTerminal()
        let (own, ownItem) = try await waiting(
            "v", pid: 102, on: "Bash", call: .command("npm run build"), screens: [Screens.bash, Screens.empty], terminal: other
        )
        own.filter = FeedFilter(chat: "v", needsYouOnly: false)
        own.toggleQuickAnswer(.permission(.no), for: ownItem)
        own.submitQuickAnswer(for: ownItem)
        await own.settle()
        #expect(own.composer.insteadChat == "v")
        #expect(own.composer.isInstead(in: .chat("v")))
    }

    @Test func afterNoTheChatsOwnFeedStillTakesWhatToDoInstead() async throws {
        // `No…` answered from Everyone; the chat's own feed shown next ends that field's state, but Claude Code sent no
        // hook, so the chat still reads as waiting: its own field takes what to do instead.
        let terminal = FakeChatTerminal()
        let (controller, item) = try await waiting(
            on: "Bash", call: .command("npm run build"), screens: [Screens.bash, Screens.empty, Screens.pasted, Screens.empty],
            terminal: terminal
        )
        #expect(controller.composerField(in: .chat("w")).placeholder == "Answer the question above first")
        controller.toggleQuickAnswer(.permission(.no), for: item)
        controller.submitQuickAnswer(for: item)
        await controller.settle()
        #expect(controller.composer.insteadChat == "w")
        controller.filter = FeedFilter(chat: "w", needsYouOnly: false)
        #expect(controller.composer.insteadChat == nil)
        #expect(controller.composerField(in: .chat("w")) == ComposerField(
            isEnabled: true, placeholder: "Tell Claude what to do instead…", canSend: false, help: nil
        ))
        controller.composer.edit("Use the staging database", caret: 24, in: .chat("w"))
        controller.submitComposer()
        await controller.settle()
        // Into its empty prompt box, as right after No…, although the hooks still say it waits.
        #expect(terminal.keyPresses == [["4"]])
        #expect(terminal.pastes == ["Use the staging database"])
        #expect(terminal.enters == ["%101"])
        #expect(controller.sentMessages.last?.result == SendResult(sent: ["w"]))
        #expect(controller.composer.text(in: .chat("w")) == "")
    }

    @Test func aQuestionWhoseCallIsNeverFoundGetsTheLink() async throws {
        // In Workdeck's tmux, a question whose transcript line is not found: nothing to mark, the link.
        let terminal = FakeChatTerminal()
        let (controller, item) = try await waiting(on: "AskUserQuestion", call: nil, screens: [Screens.lunch], terminal: terminal)
        #expect(controller.quickAnswerOffer(for: item) == .terminal)
        #expect(terminal.calls.isEmpty)
    }

    @Test func anEditsMenuIsMatchedByItsFilesName() async throws {
        let terminal = FakeChatTerminal()
        let (controller, item) = try await waiting(
            on: "Edit", call: .file("notes.md"), screens: [Screens.editNotes], terminal: terminal
        )
        guard case var .permission(menu) = controller.quickAnswerOffer(for: item) else {
            Issue.record("no menu")
            return
        }
        menu.shown = []
        #expect(menu == PermissionMenu(yes: 1, alwaysRule: nil, always: nil, no: 3))
        // Another file's name: not this menu.
        let other = FakeChatTerminal()
        let (elsewhere, elsewhereItem) = try await waiting(
            "e", pid: 102, on: "Edit", call: .file("readme.md"), screens: [Screens.editNotes], terminal: other
        )
        #expect(elsewhere.quickAnswerOffer(for: elsewhereItem) == .terminal)
    }

    @Test func aFailedAnswerSaysSoAndKeepsTheMarks() async throws {
        let terminal = FakeChatTerminal()
        // The hooks say it waits, but it was answered in its terminal: the prompt box shows.
        let (controller, item) = try await waiting(
            on: "AskUserQuestion", call: .questions([Screens.lunchAsked]), screens: [Screens.empty], terminal: terminal
        )
        let offer = controller.quickAnswerOffer(for: item)
        controller.toggleQuickAnswer(.option(question: 0, number: 1), for: item)
        controller.submitQuickAnswer(for: item)
        await controller.settle()
        #expect(terminal.keyPresses.isEmpty)
        let failed = controller.quickAnswer(for: waitingKey)
        #expect(failed.failed && !failed.isSending)
        #expect(failed.marks.chosen == [[1]])
        #expect(failed.canSubmit(offer))
        #expect(ControlRoomText.answerFailed == "Couldn't answer from here — answer in the terminal")
        #expect(ControlRoomText.answerInTerminal == "Answer in the terminal")

        // Submitted again once the question shows: the line goes.
        terminal.add(pid: 101, pane: "%101", screens: [Screens.lunch, Screens.empty])
        controller.submitQuickAnswer(for: item)
        #expect(!controller.quickAnswer(for: waitingKey).failed)
        await controller.settle()
        #expect(terminal.keyPresses == [["1"]])
        #expect(!controller.quickAnswer(for: waitingKey).failed)

        // A permission that cannot be answered keeps its mark too, and is not shown answered.
        let other = FakeChatTerminal()
        let (permission, permissionItem) = try await waiting(
            "p", pid: 102, on: "Bash", call: .command("npm run build"), screens: [Screens.bash], terminal: other
        )
        permission.toggleQuickAnswer(.permission(.yes), for: permissionItem)
        other.failKeys(pane: "%102")
        permission.submitQuickAnswer(for: permissionItem)
        await permission.settle()
        let permissionKey = key("p", 5)
        #expect(permission.quickAnswer(for: permissionKey).failed && permission.quickAnswer(for: permissionKey).permission == .yes)
        #expect(permission.answeredPermission(for: permissionKey) == nil)
        #expect(permission.composer.insteadChat == nil)
    }

    @Test(.hangGuard) func answeredInTheTerminalDropsTheMarks() async throws {
        let terminal = FakeChatTerminal()
        let (controller, item) = try await waiting(
            on: "Bash", call: .command("npm run build"), screens: [Screens.bash], terminal: terminal
        )
        controller.toggleQuickAnswer(.permission(.yes), for: item)
        #expect(controller.permissionReads[waitingKey] != nil)
        // The call runs: it was answered in the terminal.
        controller.receive([event(.postToolUse, 30, session: "w") { $0.toolUseID = "call-w" }], from: .claudeCode)
        await controller.settle()
        let answered = try #require(controller.items.first { if case .needsYou(_, _, _, _, true) = $0 { true } else { false } })
        #expect(controller.quickAnswer(for: waitingKey) == QuickAnswer())
        #expect(controller.permissionReads[waitingKey] == nil)
        #expect(controller.quickAnswerOffer(for: answered) == .none)

        // A question answered there while its answer from here waits for the transcript: the marks go too.
        let wait = HeldSleep()
        let other = FakeChatTerminal()
        let (asking, question) = try await waiting(
            "q", pid: 102, on: "AskUserQuestion", call: .questions([Screens.lunchAsked]), screens: [Screens.lunch, Screens.empty],
            terminal: other, sleep: { if $0 == .seconds(10) { await wait.sleep($0) } }
        )
        let questionKey = key("q", 5)
        asking.toggleQuickAnswer(.option(question: 0, number: 2), for: question)
        asking.submitQuickAnswer(for: question)
        await wait.untilAsked(1)
        #expect(asking.quickAnswer(for: questionKey).isSending)
        asking.receive([event(.postToolUse, 30, session: "q") { $0.toolUseID = "call-q" }], from: .claudeCode)
        wait.release()
        await asking.settle()
        #expect(asking.quickAnswer(for: questionKey) == QuickAnswer())
    }

    @Test func chatsOutsideTmuxShowOptionsForReadingOnly() async throws {
        let terminal = FakeChatTerminal()
        let (controller, item) = try await waiting(
            on: "AskUserQuestion", call: .questions([Screens.lunchAsked]), screens: [Screens.lunch], inTmux: false, terminal: terminal
        )
        #expect(controller.quickAnswerOffer(for: item) == .readOnly(isPermission: false))
        controller.toggleQuickAnswer(.option(question: 0, number: 1), for: item)
        controller.submitQuickAnswer(for: item)
        await controller.settle()
        #expect(controller.quickAnswer(for: waitingKey) == QuickAnswer())
        #expect(terminal.calls.isEmpty)

        // A permission outside tmux: its menu is not read.
        let (permission, permissionItem) = try await waiting(
            "p", pid: 102, on: "Bash", call: .command("npm run build"), screens: [Screens.bash], inTmux: false, terminal: terminal
        )
        #expect(permission.quickAnswerOffer(for: permissionItem) == .readOnly(isPermission: true))
        #expect(terminal.calls.isEmpty)
        // Another tool's prompt outside tmux: no capsules (its menu is not one Workdeck knows).
        let (plan, planItem) = try await waiting(
            "x", pid: 106, on: "ExitPlanMode", call: nil, screens: [Screens.bash], inTmux: false, terminal: terminal
        )
        #expect(plan.quickAnswerOffer(for: planItem) == .none)

        // Codex: no capsules; in Workdeck's tmux the link, outside it nothing.
        let (codexIn, codexInItem) = try await waiting(
            "c", pid: 103, on: "shell", call: .command("ls"), screens: [Screens.codexEmpty], agent: .codex, terminal: terminal
        )
        #expect(codexIn.quickAnswerOffer(for: codexInItem) == .terminal)
        let (codexOut, codexOutItem) = try await waiting(
            "d", pid: 104, on: "shell", call: .command("ls"), screens: [Screens.codexEmpty], agent: .codex, inTmux: false, terminal: terminal
        )
        #expect(codexOut.quickAnswerOffer(for: codexOutItem) == .none)
        #expect(terminal.calls.isEmpty)

        // Before Workdeck's tmux is read, where the chat runs is not known: nothing more than part 1 shows (C28).
        tmux.refreshSucceeds = false
        let (cold, coldItem) = try await waiting(
            "k", pid: 105, on: "AskUserQuestion", call: .questions([Screens.lunchAsked]), screens: [Screens.lunch], terminal: terminal
        )
        #expect(cold.quickAnswerOffer(for: coldItem) == .none)
    }

    // MARK: Plan limits (dialogs spec §5)

    /// A window `resetsIn` seconds after the controller's now.
    private func used(_ kind: UsageWindowKind, _ percent: Double, resetsIn seconds: TimeInterval = 3600) -> UsageWindow {
        UsageWindow(kind: kind, usedPercent: percent, resetsAt: clock.now.addingTimeInterval(seconds))
    }

    /// A chat in Workdeck's tmux as its events make it; their times are seconds before the controller's now.
    private func reduced(_ id: String, _ events: [(HookEventName, TimeInterval, (inout HookEvent) -> Void)]) throws -> ClaudeSession {
        tmux.names[id] = "s-\(id)"
        return try #require(SessionReducer.reduce(events.map { name, ago, configure in
            event(name, 3600 - ago, session: id, configure)
        }))
    }

    /// A prompt 100 s ago and the turn's `rate_limit` failure 90 s ago, then `events`.
    private func limited(_ id: String, _ events: (HookEventName, TimeInterval, (inout HookEvent) -> Void)...) throws -> ClaudeSession {
        try reduced(id, [(.userPromptSubmit, 100, { _ in }), (.stopFailure, 90, { $0.errorKind = "rate_limit" })] + events)
    }

    /// The chat's own feed follows its limit with no event of the chat: the row comes at the time it was known, or after the
    /// chat's last event, and goes with the limit.
    @Test func aChatsFeedFollowsItsLimit() async throws {
        lists.claude = [session("a", last: 2, status: .working), session("b", last: 1)]
        tmux.names = ["a": "s1", "b": "s2"]
        write(turn("a", at: 0), to: claudeLive)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        controller.filter.chat = "a"
        await controller.settle()
        func row() -> (limit: ChatLimit, at: Date)? {
            guard case let .system(chat?, .reached(limit), at)? = controller.items.last, chat.sessionID == "a" else { return nil }
            return (limit, at)
        }
        #expect(row() == nil)
        let known = clock.now
        usage.windows = ["main": [used(.fiveHour, 100)]]
        await controller.checkLimits()
        #expect(row()?.limit == controller.limit(of: "a") && row()?.at == known)
        // Later looks change nothing.
        clock.now = known.addingTimeInterval(30)
        let builds = controller.itemRebuilds
        await controller.checkLimits()
        #expect(row()?.at == known && controller.itemRebuilds == builds)
        // Another chat's feed has its own.
        controller.filter.chat = "b"
        #expect(controller.items.contains { if case let .system(chat?, .reached, _) = $0 { chat.sessionID == "b" } else { false } })
        controller.filter.chat = nil
        #expect(!controller.items.contains { if case .system(_, .reached, _) = $0 { true } else { false } })
        controller.filter.chat = "a"
        #expect(row()?.at == known)
        usage.windows = ["main": [used(.fiveHour, 3)]]
        await controller.checkLimits()
        #expect(row() == nil && !controller.items.isEmpty)
        controller.isOpen = false
    }

    /// The row stands under what a silent chat said days ago; it is no message that would leave that out of the days shown.
    @Test func theLimitOfASilentChatStandsUnderItsLastWords() async {
        let days: TimeInterval = 4 * 86_400
        lists.claude = [session("a", last: 2 - days), session("b", last: 2)]
        tmux.names = ["a": "s1"]
        write(turn("a", at: -days) + turn("b", at: 0), to: claudeLive)
        usage.windows = ["main": [used(.sevenDay, 100)]]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.limit(of: "a") != nil)
        controller.filter.chat = "a"
        await controller.settle()
        #expect(controller.items.contains { if case .you = $0 { true } else { false } }, "\(controller.items)")
        #expect(controller.items.last.map { if case .system(_, .reached, _) = $0 { true } else { false } } == true)
        controller.isOpen = false
    }

    /// Claude Code sends no event as it stops at a limit: 30 s of silence say it, at the next look, and everything that
    /// shows the chat reads it from its rows. Its next event brings it back.
    @Test func aSilentChatAtItsLimitReadsAsStopped() async {
        var other = session("other", last: 1000, status: .working)
        other.instance = "work"
        lists.claude = [
            session("quiet", last: 3590, status: .working), other, session("asks", last: 1000, status: .waiting),
            session("idle", last: 1000), session("outside", last: 1000, status: .working),
        ]
        for id in ["quiet", "other", "asks", "idle"] { tmux.names[id] = "s-\(id)" }
        usage.windows = ["main": [used(.fiveHour, 100)]]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        func states(_ id: String) -> [ControlRoomChatState?] {
            let composer = controller.composerChats.first { $0.sessionID == id }
            return [
                controller.live.first { $0.id == id }?.state, controller.tmuxChats["s-\(id)"]?.state,
                composer.map { ControlRoomChatState($0.status, stop: $0.stop) },
            ]
        }
        func all(_ state: ControlRoomChatState) -> [ControlRoomChatState?] { [state, state, state] }
        #expect(controller.limit(of: "quiet")?.stoppedMidTask == true)
        #expect(states("quiet") == all(.live(.working)), "10 s after its last event")
        clock.now = clock.now.addingTimeInterval(19)
        await controller.checkLimits()
        #expect(states("quiet") == all(.live(.working)), "29 s: a call may still run")
        clock.now = clock.now.addingTimeInterval(1)
        await controller.checkLimits()
        #expect(states("quiet") == all(.stopped(.atLimit)))
        #expect(states("other") == all(.live(.working)), "at no limit")
        #expect(states("asks") == all(.live(.waiting)) && controller.limit(of: "asks") != nil, "it can be answered")
        #expect(states("idle") == all(.live(.idle)) && controller.limit(of: "idle") != nil)
        #expect(controller.live.first { $0.id == "outside" }?.state == .live(.working), "outside tmux no limit is known")

        // Its next event, and then another 30 s.
        lists.claude[0].lastEventAt = clock.now
        controller.receive([event(.preToolUse, clock.now.timeIntervalSince(fixedNow), session: "quiet")], from: .claudeCode)
        await controller.settle()
        #expect(states("quiet") == all(.live(.working)))
        clock.now = clock.now.addingTimeInterval(30)
        await controller.checkLimits()
        #expect(states("quiet") == all(.stopped(.atLimit)))
        controller.isOpen = false
    }

    /// The limit is over, by its reset or as the account works on past it, and nothing sets the chat going again: it reads as
    /// stopped until its next event, in a window opened later too.
    @Test(arguments: [true, false]) func aStoppedChatStaysSoUntilItsNextEvent(resets: Bool) async {
        lists.claude = [session("quiet", last: 1000, status: .working), session("busy", last: 3595, status: .working)]
        tmux.names = ["quiet": "s1", "busy": "s2"]
        usage.windows = ["main": [used(.fiveHour, 100)]]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        func states(_ id: String) -> [ControlRoomChatState?] {
            [controller.live.first { $0.id == id }?.state, controller.tmuxChats.values.first { $0.chat.sessionID == id }?.state]
        }
        #expect(states("quiet") == [.stopped(.atLimit), .stopped(.atLimit)] && states("busy") == [.live(.working), .live(.working)])
        if resets {
            clock.now = clock.now.addingTimeInterval(3600)
            usage.windows = ["main": [used(.fiveHour, 3)]]
        } else {
            lists.claude[1].lastWorkAt = clock.now.addingTimeInterval(120)
            clock.now = clock.now.addingTimeInterval(120)
            controller.receive([event(.preToolUse, clock.now.timeIntervalSince(fixedNow), session: "busy")], from: .claudeCode)
            await controller.settle()
        }
        await controller.checkLimits()
        #expect(controller.limit(of: "quiet") == nil)
        #expect(states("quiet") == [.stopped(.afterLimit), .stopped(.afterLimit)], "nothing came of it")
        #expect(states("busy") == [.live(.working), .live(.working)], "its limit never stopped it")

        controller.isOpen = false
        controller.isOpen = true
        await controller.settle()
        await controller.checkLimits()
        #expect(states("quiet") == [.stopped(.afterLimit), .stopped(.afterLimit)])

        lists.claude[0].lastEventAt = clock.now
        controller.receive([event(.userPromptSubmit, clock.now.timeIntervalSince(fixedNow), session: "quiet")], from: .claudeCode)
        await controller.settle()
        #expect(states("quiet") == [.live(.working), .live(.working)])
        clock.now = clock.now.addingTimeInterval(600)
        await controller.checkLimits()
        #expect(states("quiet") == [.live(.working), .live(.working)], "a long call")
        controller.isOpen = false
    }

    @Test func aFullWindowPutsItsAccountsChatsAtTheLimit() async {
        var work = session("work", status: .working)
        work.instance = "work"
        var other = session("other", status: .working)
        other.instance = "other"
        lists.claude = [session("busy", status: .working), session("idle"), work, other]
        tmux.names = ["busy": "s1", "idle": "s2", "work": "s3", "other": "s4"]
        usage.windows = ["main": [used(.fiveHour, 100), used(.sevenDay, 40, resetsIn: 90_000)], "work": [used(.fiveHour, 99)]]
        let controller = makeController()
        #expect(controller.limit(of: "busy") == nil, "nothing is known while the window is closed")
        controller.isOpen = true
        await controller.settle()

        let resetsAt = clock.now.addingTimeInterval(3600)
        #expect(controller.limit(of: "busy") == ChatLimit(account: "main", window: .fiveHour, resetsAt: resetsAt, stoppedMidTask: true))
        #expect(controller.limit(of: "idle") == ChatLimit(account: "main", window: .fiveHour, resetsAt: resetsAt, stoppedMidTask: false))
        #expect(controller.limit(of: "work") == nil)
        #expect(controller.limit(of: "other") == nil, "an account without usage is not at its limit")
        #expect(controller.limit(of: "gone") == nil)

        // Another account fills with no event of its chats: the next look finds it.
        usage.windows["work"] = [used(.sevenDay, 100, resetsIn: 90_000)]
        await controller.checkLimits()
        #expect(controller.limit(of: "work")?.account == "work")
        #expect(controller.limit(of: "work")?.window == .sevenDay)

        controller.isOpen = false
        #expect(controller.limit(of: "busy") == nil)
    }

    @Test func aResetEndsIt() async throws {
        lists.claude = [session("full", status: .working), try limited("failed")]
        tmux.names["full"] = "s-full"
        usage.windows = ["main": [used(.fiveHour, 100)]]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.limit(of: "full") != nil)
        #expect(controller.limit(of: "failed") != nil)

        clock.now = clock.now.addingTimeInterval(3599)
        await controller.checkLimits()
        #expect(controller.limit(of: "full") != nil)
        #expect(controller.limit(of: "failed") != nil)
        clock.now = clock.now.addingTimeInterval(1)
        await controller.checkLimits()
        #expect(controller.limit(of: "full") == nil)
        #expect(controller.limit(of: "failed") == nil)
        // The next window's usage does not bring the old mark back, not even in a window opened later.
        usage.windows = ["main": [used(.fiveHour, 2, resetsIn: 5 * 3600 - 10)]]
        await controller.checkLimits()
        #expect(controller.limit(of: "failed") == nil)
        controller.isOpen = false
        controller.isOpen = true
        await controller.settle()
        #expect(controller.limit(of: "failed") == nil)
    }

    @Test func aRateLimitFailureMarksItsChat() async throws {
        // The weekly window often stops short of 100 %.
        usage.windows = ["main": [used(.fiveHour, 30), used(.sevenDay, 98, resetsIn: 90_000)]]
        var work = try limited("work")
        work.instance = "work"
        lists.claude = [
            try limited("failed"), work, session("fine", status: .working),
            // Another API error is no limit.
            try reduced("error", [(.userPromptSubmit, 100, { _ in }), (.stopFailure, 90, { _ in })]),
        ]
        tmux.names["fine"] = "s-fine"
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()

        // It reads as idle, and its task was cut short.
        #expect(lists.claude[0].status == .idle)
        #expect(controller.limit(of: "failed")
                == ChatLimit(account: "main", window: .sevenDay, resetsAt: clock.now.addingTimeInterval(90_000), stoppedMidTask: true))
        // No usage is known for its account.
        #expect(controller.limit(of: "work") == ChatLimit(account: "work", window: nil, resetsAt: nil, stoppedMidTask: true))
        #expect(controller.limit(of: "fine") == nil)
        #expect(controller.limit(of: "error") == nil)

        // Found again when the window opens again.
        controller.isOpen = false
        #expect(controller.limit(of: "failed") == nil)
        controller.isOpen = true
        await controller.settle()
        #expect(controller.limit(of: "failed")?.window == .sevenDay)
    }

    @Test func aPromptOrAnEventAfterItEndsTheMark() async throws {
        lists.claude = [
            try limited("prompt", (.userPromptSubmit, 50, { _ in })),
            try limited("tool", (.preToolUse, 50, { $0.action = "Read a.swift" })),
            try limited("stop", (.stop, 50, { _ in })),
            try limited("start", (.sessionStart, 50, { $0.source = "resume" })),
            try limited("agent", (.subagentStart, 50, { $0.agentID = "a1" }), (.preToolUse, 40, { $0.agentID = "a1" })),
        ]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        for id in ["prompt", "tool", "stop", "start"] {
            #expect(controller.limit(of: id) == nil, "\(id)")
        }
        #expect(controller.limit(of: "agent") != nil, "a subagent's event is not the chat going on")

        // While the window is open too, as soon as the store has it.
        lists.claude = [try limited("agent", (.userPromptSubmit, 5, { _ in }))]
        await controller.settle()
        #expect(controller.limit(of: "agent") == nil)
    }

    @Test func anIdlePromptKeepsTheMark() async throws {
        lists.claude = [try limited("a", (.notification, 30, { $0.notificationType = "idle_prompt" }))]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.limit(of: "a")?.stoppedMidTask == true)
    }

    /// Chats whose panes show the line of a reached limit, their processes 201, 202… in panes `%201`, `%202`…
    private func showingTheLimit(_ sessions: [ClaudeSession], terminal: FakeChatTerminal, liveness: FakeLiveness) -> [ClaudeSession] {
        sessions.enumerated().map { index, chat in
            var chat = chat
            let pid = Int32(201 + index)
            chat.pid = pid
            liveness.startTimes[pid] = fixedNow.addingTimeInterval(-60)
            terminal.add(pid: pid, pane: "%\(pid)", screens: [Screens.limitReached])
            return chat
        }
    }

    @Test func theScreenIsReadOnlyWhenSilentAndNearlyFull() async throws {
        let terminal = FakeChatTerminal()
        let liveness = FakeLiveness()
        func chat(_ id: String, silent seconds: TimeInterval, status: SessionStatus = .working, instance: String? = nil) -> ClaudeSession {
            var chat = session(id, last: 3600 - seconds, status: status)
            chat.instance = instance
            return chat
        }
        lists.claude = showingTheLimit([
            chat("silent", silent: 30), chat("speaking", silent: 29), chat("idle", silent: 300, status: .idle),
            chat("waiting", silent: 300, status: .waiting), chat("room", silent: 300, instance: "room"),
            chat("unknown", silent: 300, instance: "unknown"), chat("reset", silent: 300, instance: "reset"),
        ], terminal: terminal, liveness: liveness)
        tmux.names = Dictionary(uniqueKeysWithValues: lists.claude.map { ($0.id, "s-\($0.id)") })
        usage.windows = [
            "main": [used(.fiveHour, 20), used(.sevenDay, 90, resetsIn: 90_000)],
            "room": [used(.fiveHour, 89.9)],
            "reset": [used(.fiveHour, 99, resetsIn: -1)],
        ]
        let controller = makeController(liveness: liveness, terminal: terminal)
        await controller.checkLimits()
        #expect(terminal.calls.isEmpty, "nothing is read while the window is closed")
        controller.isOpen = true
        await controller.settle()
        #expect(terminal.calls.isEmpty, "opening reads no screen")

        await controller.checkLimits()
        #expect(controller.limit(of: "silent")
                == ChatLimit(account: "main", window: .sevenDay, resetsAt: clock.now.addingTimeInterval(90_000), stoppedMidTask: true))
        #expect(Set(terminal.calls.compactMap(\.pane)) == ["%201"])
        for id in ["speaking", "idle", "waiting", "room", "unknown", "reset"] {
            #expect(controller.limit(of: id) == nil, "\(id)")
        }
        // Known to be at its limit: its screen is not read again, whatever the notification a minute later says.
        let calls = terminal.calls.count
        await controller.checkLimits()
        #expect(terminal.calls.count == calls)
        lists.claude[0].status = .idle
        lists.claude[0].lastEventAt = clock.now
        await controller.settle()
        await controller.checkLimits()
        #expect(terminal.calls.count == calls)
        #expect(controller.limit(of: "silent")?.stoppedMidTask == true)

        // The chat goes on: the mark ends, and once it is silent again its screen is read again.
        lists.claude[0].status = .working
        lists.claude[0].lastMoveAt = clock.now.addingTimeInterval(1)
        lists.claude[0].lastEventAt = clock.now.addingTimeInterval(1)
        await controller.settle()
        #expect(controller.limit(of: "silent") == nil)
        clock.now = clock.now.addingTimeInterval(31)
        await controller.checkLimits()
        #expect(controller.limit(of: "silent") != nil)
    }

    @Test func aScreenWithoutTheLineMarksNothing() async {
        let terminal = FakeChatTerminal()
        let controller = await writableController([session("a", status: .working)], terminal: terminal)
        usage.windows = ["main": [used(.fiveHour, 95)]]
        await controller.checkLimits()
        #expect(captures(terminal) == 1, "one that does not show it settles it")
        #expect(controller.limit(of: "a") == nil)
    }

    @Test func codexAndOutsideTmuxAreLeftOut() async throws {
        let terminal = FakeChatTerminal()
        let liveness = FakeLiveness()
        let placed = showingTheLimit(
            [session("codex", agent: .codex, status: .working), session("outside", status: .working), try limited("failed")],
            terminal: terminal, liveness: liveness
        )
        lists.codex = [placed[0]]
        lists.claude = [placed[1], placed[2]]
        tmux.names = ["codex": "s1"]
        usage.windows = ["main": [used(.fiveHour, 100)]]
        let controller = makeController(liveness: liveness, terminal: terminal)
        controller.isOpen = true
        await controller.settle()
        await controller.checkLimits()
        for id in ["codex", "outside", "failed"] {
            #expect(controller.limit(of: id) == nil, "\(id)")
        }
        #expect(terminal.calls.isEmpty)
        // One that comes to Workdeck's tmux is at it.
        tmux.names["failed"] = "s2"
        #expect(await controller.readTmuxNow())
        #expect(controller.limit(of: "failed") != nil)
    }

    @Test(.hangGuard) func limitsAreLookedAtAfterEachPauseWhileOpen() async {
        let terminal = FakeChatTerminal()
        let liveness = FakeLiveness()
        lists.claude = showingTheLimit([session("a", status: .working), session("b", status: .working)], terminal: terminal, liveness: liveness)
        tmux.names = ["a": "s1", "b": "s2"]
        usage.windows = ["main": [used(.fiveHour, 95)]]
        let (pauses, asked) = AsyncStream.makeStream(of: CheckedContinuation<Void, Never>.self)
        let controller = makeController(liveness: liveness, terminal: terminal, limitPause: { await withCheckedContinuation { asked.yield($0) } })
        controller.isOpen = true
        await controller.settle()
        var pause = pauses.makeAsyncIterator()
        let first = await pause.next()
        #expect(terminal.calls.isEmpty)

        // One look, one chat after the other; then the next pause.
        first?.resume()
        let second = await pause.next()
        #expect(terminal.calls.compactMap(\.pane) == ["%201", "%201", "%201", "%202", "%202", "%202"])
        #expect(controller.limit(of: "a") != nil && controller.limit(of: "b") != nil)

        // Closed meanwhile: no look comes after it, also once the window is open again with a pause of its own.
        controller.isOpen = false
        controller.isOpen = true
        let third = await pause.next()
        await controller.settle()
        let calls = terminal.calls.count
        second?.resume()
        for _ in 0..<20 { await Task.yield() }
        await controller.settle()
        #expect(terminal.calls.count == calls)
        controller.isOpen = false
        third?.resume()
    }

    @Test(.hangGuard) func closingDropsAScreenBeingRead() async {
        let terminal = FakeChatTerminal()
        let liveness = FakeLiveness()
        lists.claude = showingTheLimit([session("a", status: .working), session("b", status: .working)], terminal: terminal, liveness: liveness)
        tmux.names = ["a": "s1", "b": "s2"]
        usage.windows = ["main": [used(.fiveHour, 95)]]
        let controller = makeController(liveness: liveness, terminal: terminal)
        controller.isOpen = true
        await controller.settle()
        let (held, hold) = AsyncStream.makeStream(of: Void.self)
        let (reached, reach) = AsyncStream.makeStream(of: Void.self)
        terminal.captureGate = {
            terminal.captureGate = nil
            reach.yield()
            for await _ in held { break }
        }
        let look = Task { await controller.checkLimits() }
        for await _ in reached { break }
        controller.isOpen = false
        controller.isOpen = true
        await controller.settle()
        hold.yield()
        await look.value
        #expect(controller.limit(of: "a") == nil, "read for a window that closed since")
        // Nor is any further call made for the chat it was reading.
        #expect(terminal.calls == [.pane(201), .panes([202]), .mode("%201"), .capture("%201")])
    }

    /// The normal moment to open it: a window that reset and was not used since is absent from the usage.
    @Test func openedAfterTheResetNoChatIsAtItsLimit() async throws {
        lists.claude = [try limited("failed")]
        usage.windows = ["main": [used(.fiveHour, 100, resetsIn: -30), used(.sevenDay, 40, resetsIn: 90_000)]]
        usage.capturedAt = clock.now.addingTimeInterval(-95)
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.limit(of: "failed") == nil)
        controller.isOpen = false

        usage.windows = ["main": [used(.sevenDay, 40, resetsIn: 90_000)]]
        usage.capturedAt = clock.now.addingTimeInterval(-10)
        controller.isOpen = true
        await controller.settle()
        #expect(controller.limit(of: "failed") == nil)
        controller.isOpen = false

        // Captured before the failure it says nothing of a reset.
        usage.capturedAt = clock.now.addingTimeInterval(-95)
        controller.isOpen = true
        await controller.settle()
        #expect(controller.limit(of: "failed") == ChatLimit(account: "main", window: nil, resetsAt: nil, stoppedMidTask: true))
    }

    @Test func anAccountThatWorksOnPastItsFullWindowMarksNoChat() async throws {
        let full = [used(.fiveHour, 100, resetsIn: 3600)]
        usage.windows = ["main": full, "work": full]
        /// The chat that works, its last tool call `after` seconds after the window was opened.
        let opened = clock.now
        func working(_ id: String, _ after: TimeInterval, instance: String? = nil) -> ClaudeSession {
            var chat = session(id, last: 3600 + after, status: .working)
            chat.lastWorkAt = opened.addingTimeInterval(after)
            chat.lastMoveAt = chat.lastWorkAt
            chat.instance = instance
            return chat
        }
        var other = session("other")
        other.instance = "work"
        tmux.names = ["idle": "s1", "other": "s2", "failed": "s3"]
        // The one that works is outside Workdeck's tmux: it is the account's all the same.
        lists.claude = [working("busy", -10), session("idle"), other]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.limit(of: "idle") != nil)
        #expect(controller.limit(of: "other") != nil)

        clock.now = opened.addingTimeInterval(59)
        lists.claude[0] = working("busy", 59)
        await controller.settle()
        #expect(controller.limit(of: "idle") != nil, "what was under way may still end")
        clock.now = opened.addingTimeInterval(90)
        lists.claude[0] = working("busy", 90)
        await controller.settle()
        #expect(controller.limit(of: "idle") == nil)
        #expect(controller.limit(of: "other") != nil, "another account")

        // Until the reset, also with that chat gone and the window opened again.
        lists.claude = [session("idle"), other]
        await controller.settle()
        await controller.checkLimits()
        #expect(controller.limit(of: "idle") == nil)
        controller.isOpen = false
        controller.isOpen = true
        await controller.settle()
        #expect(controller.limit(of: "idle") == nil)

        // A failure still says it.
        var failed = try limited("failed")
        failed.rateLimitFailureAt = clock.now
        lists.claude.append(failed)
        await controller.settle()
        #expect(controller.limit(of: "failed")?.window == .fiveHour)
        #expect(controller.limit(of: "idle") == nil)

        // The next window is another one.
        clock.now = opened.addingTimeInterval(3700)
        usage.windows["main"] = [used(.fiveHour, 100, resetsIn: 5 * 3600)]
        await controller.checkLimits()
        #expect(controller.limit(of: "idle") != nil)
    }

    /// At the limit a prompt fails at once, which says nothing of the account's other chats.
    @Test func aPromptRetriedAtTheLimitKeepsTheOtherChatsMarks() async throws {
        usage.windows = ["main": [used(.fiveHour, 100)]]
        lists.claude = [session("idle"), try limited("failed")]
        tmux.names = ["idle": "s1", "failed": "s2"]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.limit(of: "idle") != nil)

        clock.now = clock.now.addingTimeInterval(120)
        let retried = try limited("failed", (.userPromptSubmit, -118, { _ in }))
        for chat in [retried, SessionReducer.apply(hookEvent(.stopFailure, at: 3719) { $0.sessionID = "failed"; $0.errorKind = "rate_limit" }, to: retried)] {
            lists.claude[1] = chat
            await controller.settle()
            await controller.checkLimits()
            #expect(controller.limit(of: "idle") != nil)
            #expect(controller.limit(of: "failed") != nil)
        }
        // A call it makes is the account working on.
        lists.claude[1] = try limited("failed", (.userPromptSubmit, -118, { _ in }), (.preToolUse, -119, { $0.action = "Read a.swift" }))
        await controller.settle()
        #expect(controller.limit(of: "idle") == nil)
    }

    @Test func theLineStillMarksAChatOfAnAccountThatWorksOn() async {
        let terminal = FakeChatTerminal()
        let liveness = FakeLiveness()
        lists.claude = showingTheLimit([session("a", status: .working), session("busy")], terminal: terminal, liveness: liveness)
        tmux.names = ["a": "s1", "busy": "s2"]
        usage.windows = ["main": [used(.fiveHour, 100)]]
        let controller = makeController(liveness: liveness, terminal: terminal)
        controller.isOpen = true
        await controller.settle()
        clock.now = clock.now.addingTimeInterval(120)
        lists.claude[1].lastWorkAt = clock.now
        await controller.settle()
        #expect(controller.limit(of: "a") == nil)
        await controller.checkLimits()
        #expect(controller.limit(of: "a")?.window == .fiveHour)
        #expect(controller.limit(of: "busy") == nil)
    }

    @Test func aLookThatChangesNothingTellsNoOne() async throws {
        lists.claude = [try limited("failed"), session("idle"), session("fine", status: .working)]
        lists.claude[2].instance = "work"
        tmux.names = ["failed": "s1", "idle": "s2", "fine": "s3"]
        usage.windows = ["main": [used(.fiveHour, 100)], "work": [used(.fiveHour, 20)]]
        let controller = makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.chatLimits.count == 2)

        let told = ToldFlag()
        withObservationTracking { _ = controller.chatLimits } onChange: { told.set() }
        // The usage is captured anew each time.
        for _ in 0..<3 {
            clock.now = clock.now.addingTimeInterval(30)
            await controller.checkLimits()
        }
        #expect(!told.isSet)
        // One that does is told.
        usage.windows["work"] = [used(.fiveHour, 100)]
        await controller.checkLimits()
        #expect(told.isSet)
    }
}

/// Starts no tmux server and runs nothing.
private struct NothingStarts: ProgramRunning {
    func run(_ arguments: [String], environment: [String: String]) -> Int32? {
        nil
    }
}
