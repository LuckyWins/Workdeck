import Foundation
import Testing
@testable import Workdeck

private func session(
    _ status: SessionStatus,
    id: String = "s1",
    since: TimeInterval,
    work: TimeInterval? = 0,
    stop: TimeInterval? = nil,
    agents: Int = 0,
    lastEvent: TimeInterval? = nil,
    host: String? = "com.microsoft.VSCode"
) -> ClaudeSession {
    var session = ClaudeSession(
        id: id,
        cwd: "/p/\(id == "s1" ? "Workdeck" : id)",
        status: status,
        since: fixedNow.addingTimeInterval(since),
        agents: (0..<agents).map { RunningAgent(id: "a\($0)", type: "Explore", startedAt: fixedNow) },
        hostBundleID: host,
        lastEventAt: fixedNow.addingTimeInterval(lastEvent ?? stop ?? since)
    )
    session.workStartedAt = work.map { fixedNow.addingTimeInterval($0) }
    session.lastStopAt = stop.map { fixedNow.addingTimeInterval($0) }
    return session
}

struct SessionAlertPolicyTests {
    private func alerts(
        _ previous: [ClaudeSession],
        _ current: [ClaudeSession],
        finished: Bool = true,
        after: TimeInterval = 600,
        needsYou: Bool = true,
        frontmost: String? = "com.apple.Terminal"
    ) -> [LimitsAlert] {
        SessionAlertPolicy.alerts(previous: previous, current: current, notifyFinished: finished, finishedAfter: after, notifyNeedsYou: needsYou, frontmostBundleID: frontmost)
    }

    @Test func longTurnFinishing() {
        let result = alerts([session(.working, since: 0)], [session(.idle, since: 900, stop: 900)])
        #expect(result == [.sessionFinished(project: "Workdeck", worked: 900, sessionID: "s1")])
    }

    @Test func thePolicyGivesTheSessionsID() {
        let outcome = SessionAlertPolicy.evaluate(
            previous: [session(.working, since: 0)], current: [session(.idle, since: 900, stop: 900)],
            notifyFinished: true, finishedAfter: 600, notifyNeedsYou: true, frontmostBundleID: nil
        )
        #expect(outcome.alerts == [.sessionFinished(project: "Workdeck", worked: 900, sessionID: "s1")])
        #expect(outcome.notes.allSatisfy { $0.hasPrefix("Workdeck:") })
    }

    @MainActor @Test func noTitleInTheNotes() async {
        let titles = SessionTitles(read: { _ in "Secret plan" })
        let previous = [session(.working, since: 0)]
        let current = [session(.idle, since: 900, stop: 900)]
        titles.update(current)
        await titles.settle()
        #expect(titles.titles["s1"] == "Secret plan")
        let outcome = SessionAlertPolicy.evaluate(previous: previous, current: current, notifyFinished: true, finishedAfter: 600, notifyNeedsYou: true, frontmostBundleID: nil)
        #expect(!outcome.notes.joined().contains("Secret"))
        #expect(!SessionChangeLog.lines(previous: previous, current: current).joined().contains("Secret"))
        // Cached titles go out at once, named; the alert's own descriptions leave the title out.
        let named = titles.named(outcome.alerts, sessions: current, showsAccounts: true)
        #expect(named == [.sessionFinished(project: "Workdeck", worked: 900, sessionID: "s1", title: "Secret plan")])
        #expect(!String(describing: named as Any).contains("Secret"))
    }

    @MainActor @Test func aMissingTitleWaitsThenGoesWithoutOne() async {
        let titles = SessionTitles(read: { _ in nil })
        let current = [session(.waiting, since: 10)]
        let alert = LimitsAlert.sessionNeedsYou(project: "Workdeck", sessionID: "s1")
        #expect(titles.named([alert], sessions: current, showsAccounts: true) == nil)
        let named = await titles.namedWaiting([alert], sessions: current, showsAccounts: true)
        #expect(named == [.sessionNeedsYou(project: "Workdeck", sessionID: "s1", title: nil, account: "main")])
    }

    @Test func shortTurnIsQuiet() {
        #expect(alerts([session(.working, since: 0)], [session(.idle, since: 300, stop: 300)]).isEmpty)
    }

    @Test func idlePromptIsNotAFinish() {
        // An interrupt: idle from the idle prompt, not from Stop.
        #expect(alerts([session(.working, since: 0)], [session(.idle, since: 900, stop: nil)]).isEmpty)
    }

    @Test func compactionIsNotAFinish() {
        #expect(alerts([session(.compacting, since: 800)], [session(.working, since: 900)]).isEmpty)
    }

    @Test func workIsMeasuredFromWhenItStarted() {
        let result = alerts([session(.compacting, since: 800, work: 0)], [session(.idle, since: 900, work: 0, stop: 900)])
        #expect(result == [.sessionFinished(project: "Workdeck", worked: 900, sessionID: "s1")])
    }

    @Test func withoutAWorkStartThePreviousStatusTimeCounts() {
        let result = alerts([session(.working, since: 100, work: nil)], [session(.idle, since: 900, work: nil, stop: 900)])
        #expect(result == [.sessionFinished(project: "Workdeck", worked: 800, sessionID: "s1")])
    }

    @Test func needsYou() {
        #expect(alerts([session(.working, since: 0)], [session(.waiting, since: 10)]) == [.sessionNeedsYou(project: "Workdeck", sessionID: "s1")])
        #expect(alerts([session(.waiting, since: 10)], [session(.waiting, since: 10)]).isEmpty)
    }

    @Test func frontmostHostIsQuiet() {
        #expect(alerts([session(.working, since: 0)], [session(.waiting, since: 10)], frontmost: "com.microsoft.VSCode").isEmpty)
    }

    @Test func firstSightingIsQuiet() {
        #expect(alerts([], [session(.idle, since: 900, stop: 900), session(.waiting, since: 10)]).isEmpty)
    }

    @Test func settingsOffAreQuiet() {
        #expect(alerts([session(.working, since: 0)], [session(.idle, since: 900, stop: 900)], finished: false).isEmpty)
        #expect(alerts([session(.working, since: 0)], [session(.waiting, since: 10)], needsYou: false).isEmpty)
    }

    @Test func aHostWithSeveralSessionsIsNotMuted() {
        // Two VS Code windows: which one is in front is unknown, so the alert shows.
        let previous = [session(.working, since: 0), session(.idle, id: "vitastir", since: 0)]
        let current = [session(.waiting, since: 10), session(.idle, id: "vitastir", since: 0)]
        #expect(alerts(previous, current, frontmost: "com.microsoft.VSCode") == [.sessionNeedsYou(project: "Workdeck", sessionID: "s1")])
    }

    @Test func runningAgentsDelayTheFinish() {
        #expect(alerts([session(.working, since: 0)], [session(.idle, since: 900, stop: 900, agents: 2)]).isEmpty)
    }

    @Test func anAgentStoppingIsNotAFinish() {
        // Claude Code re-invokes the model after a background agent; the Stop that follows is the finish.
        let previous = [session(.idle, since: 900, stop: 900, agents: 1)]
        let current = [session(.idle, since: 900, stop: 900, lastEvent: 1500)]
        #expect(alerts(previous, current).isEmpty)
    }

    @Test func theFinishAfterBackgroundAgentsCountsAllTheWork() {
        let previous = [session(.working, since: 1501, work: 0)]
        let current = [session(.idle, since: 1520, work: 0, stop: 1520)]
        #expect(alerts(previous, current) == [.sessionFinished(project: "Workdeck", worked: 1520, sessionID: "s1")])
    }

    @Test func decisionsExplainQuietAlerts() {
        func notes(_ previous: [ClaudeSession], _ current: [ClaudeSession], frontmost: String? = "com.apple.Terminal") -> [String] {
            SessionAlertPolicy.evaluate(previous: previous, current: current, notifyFinished: true, finishedAfter: 600, notifyNeedsYou: true, frontmostBundleID: frontmost).notes
        }
        #expect(notes([session(.working, since: 0)], [session(.idle, since: 300, stop: 300)]) == ["Workdeck: finished after 5m, below 10m"])
        #expect(notes([session(.working, since: 0)], [session(.idle, since: 900, stop: 900, agents: 2)]) == ["Workdeck: stopped with 2 agents running, waiting for them"])
        #expect(notes([session(.working, since: 0)], [session(.waiting, since: 10)], frontmost: "com.microsoft.VSCode") == ["Workdeck: not shown, its app is in front"])
        #expect(notes([session(.working, since: 0)], [session(.idle, since: 900, stop: 900)]) == ["Workdeck: finished after 15m, shown"])
    }
}
