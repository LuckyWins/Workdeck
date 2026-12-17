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

    @Test func anAlertWaitsForTheReadAtMostHalfASecond() async {
        let gate = DispatchSemaphore(value: 0)
        let slow = SessionTitles(clock: { fixedNow }, read: { _ in
            _ = gate.wait(timeout: .now() + 3)
            return "Late"
        })
        let started = ContinuousClock.now
        let title = await slow.title(waitingFor: session())
        let elapsed = ContinuousClock.now - started
        gate.signal()
        #expect(title == nil)
        #expect(elapsed < .seconds(1.5))
        #expect(elapsed >= .milliseconds(400))
    }

    @Test func aQuickReadWakesTheAlertAtOnce() async {
        source.set("Now", for: "s")
        let titles = makeTitles()
        let started = ContinuousClock.now
        let title = await titles.title(waitingFor: session(), upTo: .seconds(5))
        #expect(title == "Now")
        #expect(ContinuousClock.now - started < .seconds(1))
    }

    @Test func twoAlertsWaitingTogetherBothGetTheTitle() async {
        source.set("Now", for: "s")
        let titles = makeTitles()
        async let first = titles.title(waitingFor: session(), upTo: .seconds(5))
        async let second = titles.title(waitingFor: session(), upTo: .seconds(5))
        #expect(await first == "Now")
        #expect(await second == "Now")
        #expect(source.calls == 1)
    }

    @Test func aLateResultAfterTheSessionLeftDoesNotBringTheTitleBack() async throws {
        let gate = DispatchSemaphore(value: 0)
        let titles = SessionTitles(clock: { fixedNow }, read: { _ in
            _ = gate.wait(timeout: .now() + 3)
            return "Late"
        })
        titles.update([session()])
        titles.update([])
        gate.signal()
        try await Task.sleep(for: .milliseconds(200))
        #expect(titles.titles.isEmpty)
    }

    @Test func aReadThatFinishesAfterTheSessionReturnedIsIgnored() async throws {
        let gate = DispatchSemaphore(value: 0)
        let calls = Mutex(0)
        let titles = SessionTitles(clock: { fixedNow }, read: { _ in
            let call = calls.withLock { $0 += 1; return $0 }
            if call == 1 {
                _ = gate.wait(timeout: .now() + 3)
                return "First"
            }
            return "Second"
        })
        titles.update([session()])
        titles.update([])
        titles.update([session()])
        await titles.settle()
        #expect(titles.titles["s"] == "Second")
        gate.signal()
        try await Task.sleep(for: .milliseconds(200))
        #expect(titles.titles["s"] == "Second")
        titles.update([session()])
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
