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
        let slow = SessionTitles(clock: { fixedNow }, read: { _ in
            Thread.sleep(forTimeInterval: 2)
            return "Late"
        })
        let started = ContinuousClock.now
        let title = await slow.title(waitingFor: session())
        let elapsed = ContinuousClock.now - started
        #expect(title == nil)
        #expect(elapsed < .seconds(1.5))
        #expect(elapsed >= .milliseconds(400))

        source.set("Now", for: "s")
        let quick = makeTitles()
        #expect(await quick.title(waitingFor: session()) == "Now")
    }
}
