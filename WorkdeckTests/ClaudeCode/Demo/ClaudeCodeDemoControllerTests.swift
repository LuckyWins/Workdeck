import Foundation
import Testing
@testable import Workdeck

@MainActor
struct ClaudeCodeDemoControllerTests {
    let calendar = RecapCalendar.calendar(timeZone: TimeZone(identifier: "Europe/Berlin")!)
    let directory = makeTemporaryDirectory()
    let presenter = FakePresenter()
    let connector = FakeConnector()
    let activity = FakeActivity()
    let hooksConnector = FakeHooksConnector()
    let liveness = FakeLiveness()
    let settings = ClaudeCodeSettings(defaults: makeTestDefaults())
    /// A Monday morning; last week ran 2026-10-05 to 2026-10-11.
    var monday: Date { RecapCalendar.date(ofKey: "2026-10-12", calendar: calendar)!.addingTimeInterval(9 * 3600) }
    var usageURL: URL { directory.appending(path: "claude-usage.json") }

    private func makeController(now: Date? = nil) -> (ClaudeCodeController, ClaudeUsageStore) {
        connector.status = .connected
        let now = now ?? monday
        let usage = ClaudeUsageStore(fileURL: usageURL) { now }
        let limits = ClaudeLimitsController(settings: settings, store: usage, connector: connector, poller: FakePoller(), activity: activity)
        let sessions = ClaudeSessionsController(
            settings: settings,
            store: ClaudeSessionStore(directory: directory.appending(path: "sessions"), liveness: liveness) { now },
            hooksConnector: hooksConnector,
            activator: FakeActivator(),
            sleepPreventer: FakeSleepPreventer(),
            frontmostBundleID: { nil },
            home: testTitleHome
        )
        let controller = ClaudeCodeController(
            settings: settings, limits: limits, sessions: sessions, presenter: presenter,
            cameraHousings: { [true] }, clock: { now }
        )
        return (controller, usage)
    }

    private func writeUsage(fiveHour: Double) throws {
        let snapshot = UsageSnapshot(capturedAt: monday, fiveHour: UsageWindow(kind: .fiveHour, usedPercent: fiveHour, resetsAt: monday.addingTimeInterval(3600)), sevenDay: nil)
        try UsageSnapshotFile.write(snapshot, to: usageURL)
    }

    @Test func theDemoShowsTheScriptEvenWhenDisabled() throws {
        settings.isEnabled = false
        let (controller, _) = makeController()
        controller.start()
        controller.demoDidStart()
        controller.demoTick(elapsed: 12, previous: 11)
        let shown = try #require(presenter.shown.last)
        guard case .notch = shown.display else {
            Issue.record("Expected the notch, got \(shown.display)")
            return
        }
        #expect(shown.accounts.map(\.name) == ["main", "personal", "codex"])
        #expect(shown.accounts.map(\.plan) == ["Max 5x", "Pro", "Pro Lite"])
        #expect(Set(shown.sessions.rows.map(\.projectName)) == ["orbit-app", "docs-site"])
        #expect(shown.showsAgentMarks)
        #expect(shown.sessions.rows.first?.agents.map(\.type) == ["Explore"])
    }

    @Test func scriptEventsReachThePresenter() {
        settings.isEnabled = true
        let (controller, _) = makeController()
        controller.start()
        controller.demoDidStart()
        controller.demoTick(elapsed: 0, previous: nil)
        #expect(presenter.expansions == [.seconds(6)])
        controller.demoTick(elapsed: 20, previous: 19)
        #expect(presenter.alerts == [.sessionNeedsYou(project: "orbit-app", sessionID: ClaudeCodeDemoScript.moonsID, title: "Fix moon phase tests", account: "personal")])
        controller.demoDidStop()
        #expect(presenter.expansions.count == 1)
    }

    @Test func startAndStopClearTheOtherSidesAlerts() {
        settings.isEnabled = true
        let (controller, _) = makeController()
        controller.start()
        controller.demoDidStart()
        #expect(presenter.clears == 1)
        controller.demoTick(elapsed: 20, previous: 19)
        controller.demoDidStop()
        #expect(presenter.clears == 2)
    }

    @Test func realAlertsAreDropped() throws {
        settings.isEnabled = true
        try writeUsage(fiveHour: 40)
        let (controller, usage) = makeController()
        controller.start()
        controller.demoDidStart()
        try writeUsage(fiveHour: 85)
        usage.reload()
        controller.sessions.onAlerts?([.sessionNeedsYou(project: "real")])
        controller.demoDidStop()
        usage.reload()
        #expect(!presenter.alerts.contains { if case .threshold(_, 80, _, _) = $0 { true } else { false } })
        #expect(!presenter.alerts.contains(.sessionNeedsYou(project: "real")))
        // The pipeline itself works: the next threshold after the demo shows.
        try writeUsage(fiveHour: 97)
        usage.reload()
        #expect(presenter.alerts.contains { if case .threshold(_, 95, _, _) = $0 { true } else { false } })
    }

    @Test func clicksDoNothingDuringTheDemo() {
        settings.isEnabled = true
        let (controller, _) = makeController()
        let opened = Box(0)
        controller.onOpenChats = { _ in opened.value += 1 }
        controller.start()
        controller.demoDidStart()
        presenter.chatsAction?("main")
        #expect(opened.value == 0)
        controller.demoDidStop()
        presenter.chatsAction?("main")
        #expect(opened.value == 1)
    }
}
