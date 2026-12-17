import Foundation
import Synchronization
import Testing
@testable import Workdeck

private final class TitleSource: Sendable {
    private let state = Mutex((calls: 0, titles: [String: String]()))
    var calls: Int { state.withLock { $0.calls } }

    func set(_ title: String?, for id: String) {
        state.withLock { $0.titles[id] = title }
    }

    func read(_ session: ClaudeSession) -> String? {
        state.withLock { state in
            state.calls += 1
            return state.titles[session.id]
        }
    }
}

@MainActor
private final class Clock {
    var now = fixedNow
}

@MainActor
struct SessionTitlesTests {
    private let source = TitleSource()
    private let clock = Clock()

    private func makeTitles() -> SessionTitles {
        let source = source
        let clock = clock
        return SessionTitles(clock: { clock.now }, read: { source.read($0) })
    }

    private func session(_ id: String = "s", eventAt seconds: TimeInterval = 0) -> ClaudeSession {
        ClaudeSession(id: id, cwd: "/p/\(id)", status: .working, since: fixedNow, lastEventAt: fixedNow.addingTimeInterval(seconds))
    }

    @Test func aNewSessionIsReadOnce() async {
        source.set("One", for: "s")
        let titles = makeTitles()
        titles.update([session()])
        await titles.settle()
        titles.update([session()])
        await titles.settle()
        #expect(source.calls == 1)
        #expect(titles.titles["s"] == "One")
    }

    @Test func newEventsReadAgainAfterTheInterval() async {
        source.set("One", for: "s")
        let titles = makeTitles()
        var changes = 0
        titles.onChange = { changes += 1 }
        titles.update([session()])
        await titles.settle()
        #expect(changes == 1)
        source.set("Two", for: "s")
        clock.now = fixedNow.addingTimeInterval(2)
        titles.update([session(eventAt: 2)])
        await titles.settle()
        #expect(source.calls == 1)
        clock.now = fixedNow.addingTimeInterval(SessionTitles.minimumInterval)
        titles.update([session(eventAt: SessionTitles.minimumInterval)])
        await titles.settle()
        #expect(source.calls == 2)
        #expect(titles.titles["s"] == "Two")
        #expect(changes == 2)
    }

    @Test func aMissIsRetriedWithTheNextEvents() async {
        let titles = makeTitles()
        titles.update([session()])
        await titles.settle()
        #expect(titles.titles["s"] == nil)
        source.set("Found", for: "s")
        clock.now = fixedNow.addingTimeInterval(5)
        titles.update([session(eventAt: 5)])
        await titles.settle()
        #expect(source.calls == 2)
        #expect(titles.titles["s"] == "Found")
    }

    @Test func aSessionThatLeavesDropsItsTitle() async {
        source.set("One", for: "s")
        let titles = makeTitles()
        titles.update([session()])
        await titles.settle()
        titles.update([])
        #expect(titles.titles.isEmpty)
    }

    @Test func aChatWithoutATitleIsReadAgainOnTheListsChangesForAFewMinutes() async {
        // Claude Code writes the title after the answer, maybe after the turn's last hook: no new event follows.
        let titles = makeTitles()
        titles.update([session()])
        await titles.settle()
        #expect(titles.titles["s"] == nil)
        source.set("Written late", for: "s")
        // Within the interval: not yet.
        clock.now = fixedNow.addingTimeInterval(SessionTitles.minimumInterval - 1)
        titles.update([session()])
        await titles.settle()
        #expect(source.calls == 1)
        // The store's minute tick, without a new event.
        clock.now = fixedNow.addingTimeInterval(60)
        titles.update([session()])
        await titles.settle()
        #expect(source.calls == 2)
        #expect(titles.titles["s"] == "Written late")
        // Found: read again only with new events.
        clock.now = fixedNow.addingTimeInterval(120)
        titles.update([session()])
        await titles.settle()
        #expect(source.calls == 2)
    }

    @Test func aChatWithoutATitleIsNotReadAgainLongAfterItsLastEvent() async {
        let titles = makeTitles()
        titles.update([session()])
        await titles.settle()
        clock.now = fixedNow.addingTimeInterval(SessionTitles.untitledRetryWindow)
        titles.update([session()])
        await titles.settle()
        #expect(source.calls == 2)
        clock.now = fixedNow.addingTimeInterval(SessionTitles.untitledRetryWindow + 60)
        titles.update([session()])
        await titles.settle()
        #expect(source.calls == 2)
    }

    @Test func titlesTellTheReaderWhichChatsAreListed() async {
        var listed: [Set<String>] = []
        let titles = SessionTitles(read: { _ in nil }, onListed: { listed.append($0) })
        titles.update([session("a"), session("b")])
        titles.update([session("b")])
        await titles.settle()
        #expect(listed == [["a", "b"], ["b"]])
    }

    // Timing: the full suite keeps the main actor busy for seconds, so no assertion here needs it to be free; the
    // slow reads are held until the waits returned, with a minute's safety so a failing test never hangs.

    @Test func anAlertWaitsForTheReadAtMostHalfASecond() async {
        let gate = DispatchSemaphore(value: 0)
        let slow = SessionTitles(clock: { fixedNow }, read: { _ in
            _ = gate.wait(timeout: .now() + 60)
            return "Late"
        })
        let started = ContinuousClock.now
        let title = await slow.title(waitingFor: session())
        let elapsed = ContinuousClock.now - started
        gate.signal()
        await slow.settle()
        #expect(title == nil)
        #expect(elapsed >= .milliseconds(400))
        // The read still fills the cache when it ends.
        #expect(slow.titles["s"] == "Late")
    }

    @Test func aQuickReadWakesTheAlertAtOnce() async {
        source.set("Now", for: "s")
        let titles = makeTitles()
        let started = ContinuousClock.now
        // Only the read's end can wake the wait within the minute.
        let title = await titles.title(waitingFor: session(), upTo: .seconds(60))
        #expect(title == "Now")
        #expect(ContinuousClock.now - started < .seconds(30))
    }

    @Test func twoAlertsWaitingTogetherBothGetTheTitle() async {
        source.set("Now", for: "s")
        let titles = makeTitles()
        async let first = titles.title(waitingFor: session(), upTo: .seconds(60))
        async let second = titles.title(waitingFor: session(), upTo: .seconds(60))
        #expect(await first == "Now")
        #expect(await second == "Now")
        #expect(source.calls == 1)
    }

    @Test func aLateResultAfterTheSessionLeftDoesNotBringTheTitleBack() async {
        let gate = DispatchSemaphore(value: 0)
        let finished = Mutex(false)
        let titles = SessionTitles(clock: { fixedNow }, read: { _ in
            _ = gate.wait(timeout: .now() + 60)
            finished.withLock { $0 = true }
            return "Late"
        })
        titles.update([session()])
        titles.update([])
        gate.signal()
        // Waits for the dropped read too.
        await titles.settle()
        #expect(finished.withLock { $0 })
        #expect(titles.titles.isEmpty)
    }

    @Test func aReadThatFinishesAfterTheSessionReturnedIsIgnored() async {
        let gate = DispatchSemaphore(value: 0)
        let calls = Mutex(0)
        let firstFinished = Mutex(false)
        // The reads run concurrently, so the first one is told by the session it reads, not by which starts first.
        let titles = SessionTitles(clock: { fixedNow }, read: { session in
            calls.withLock { $0 += 1 }
            if session.lastEventAt == fixedNow {
                _ = gate.wait(timeout: .now() + 60)
                firstFinished.withLock { $0 = true }
                return "First"
            }
            return "Second"
        })
        titles.update([session()])
        titles.update([])
        titles.update([session(eventAt: 1)])
        // The second read wakes the wait; the first is still held.
        #expect(await titles.title(waitingFor: session(eventAt: 1), upTo: .seconds(60)) == "Second")
        gate.signal()
        await titles.settle()
        #expect(firstFinished.withLock { $0 })
        #expect(titles.titles["s"] == "Second")
        titles.update([session(eventAt: 1)])
        #expect(calls.withLock { $0 } == 2)
    }

    @Test func titlesStayOutOfDescriptionsAndMirrors() async {
        let title = "Secret chat title"
        source.set(title, for: "s")
        let titles = makeTitles()
        titles.update([session()])
        await titles.settle()
        #expect(titles.titles["s"] == title)
        let state = SessionsPresentation.viewState(sessions: [session()], now: fixedNow, titles: titles.titles)
        #expect(state.rows.first?.title == title)
        var part = AgentNotchPart(
            agent: .claudeCode, isEnabled: true, hasSource: true, showsLimits: false, accounts: [], compactIndex: 0, compactLabel: nil,
            now: fixedNow, sessions: [session()], sessionsNow: fixedNow, showsAccounts: false, sessionsConnected: true, activeCount: 1
        )
        part.sessionTitles = titles.titles
        let values: [Any] = [state.rows[0], state, part, titles]
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            #expect(!String(describing: value).contains(title))
            #expect(!String(reflecting: value).contains(title))
            #expect(!dumped.contains(title))
            #expect(!Mirror(reflecting: value).children.contains { String(describing: $0.value).contains(title) })
        }
    }
}
