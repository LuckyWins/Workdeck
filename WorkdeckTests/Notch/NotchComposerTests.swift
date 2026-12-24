import Foundation
import Testing
@testable import Workdeck

@MainActor
final class FakeAgentSource: AgentSource {
    var notchPart: AgentNotchPart
    private(set) var activated: [String] = []
    private(set) var projects: [String] = []
    private(set) var projectSessionIDs: [String?] = []
    private(set) var refreshes = 0

    var recapSample: AgentRecapSample

    init(_ part: AgentNotchPart) {
        notchPart = part
        recapSample = AgentRecapSample(agent: part.agent)
    }

    var agent: AgentKind {
        notchPart.agent
    }

    func activateSession(id: String) { activated.append(id) }
    func activateProject(named name: String, sessionID: String?) { projects.append(name); projectSessionIDs.append(sessionID) }
    func refreshNow() { refreshes += 1 }
}

final class NotchTestClock: @unchecked Sendable {
    var now = fixedNow
}

@MainActor
final class HeldSources {
    var sources: [FakeAgentSource] = []
}

@MainActor
struct NotchComposerTests {
    let presenter = FakePresenter()
    let settings = NotchSettings(defaults: makeTestDefaults())

    /// The composer holds sources weakly; the tests keep theirs alive here.
    let held = HeldSources()

    @discardableResult
    private func add(_ part: AgentNotchPart, to composer: NotchComposer) -> FakeAgentSource {
        let source = FakeAgentSource(part)
        held.sources.append(source)
        composer.register(source)
        return source
    }

    private func makeComposer() -> NotchComposer {
        NotchComposer(settings: settings, presenter: presenter, cameraHousings: { [true] }, clock: { fixedNow })
    }

    private func part(_ agent: AgentKind, enabled: Bool = true, percent: Double = 40, account: String = "main", sessions: [ClaudeSession] = []) -> AgentNotchPart {
        AgentNotchPart(
            agent: agent,
            isEnabled: enabled,
            hasSource: true,
            showsLimits: true,
            accounts: [AccountLimitsViewState(name: account, windows: [window(.fiveHour, percent)], age: 60)],
            compactIndex: 0,
            compactLabel: nil,
            now: fixedNow,
            sessions: sessions,
            sessionsNow: fixedNow,
            showsAccounts: false,
            sessionsConnected: true,
            activeCount: sessions.filter { $0.status != .idle }.count,
            openCount: sessions.count
        )
    }

    private func session(_ id: String, at seconds: TimeInterval) -> ClaudeSession {
        ClaudeSession(id: id, cwd: "/p/\(id)", status: .working, since: fixedNow, lastEventAt: fixedNow.addingTimeInterval(seconds))
    }

    @Test func oneSourceShowsItsLimitsAndSessions() throws {
        let composer = makeComposer()
        add(part(.claudeCode, sessions: [session("a", at: 0)]), to: composer)
        composer.refresh()
        let shown = try #require(presenter.shown.last)
        #expect(shown.display == .notch(.normal))
        #expect(shown.accounts.map(\.name) == ["main"])
        #expect(shown.sessions.rows.map(\.id) == ["a"])
        #expect(shown.windows.first?.usedPercent == 40)
    }

    @Test func theComposerPassesEveryAgentsTitles() throws {
        let composer = makeComposer()
        var claude = part(.claudeCode, sessions: [session("a", at: 0)])
        claude.sessionTitles = ["a": "Fix flash"]
        var codex = part(.codex, account: "codex", sessions: [session("b", at: 5)])
        codex.sessionTitles = ["b": "Add tests"]
        add(claude, to: composer)
        add(codex, to: composer)
        composer.refresh()
        let shown = try #require(presenter.shown.last)
        let titles = Dictionary(uniqueKeysWithValues: shown.sessions.rows.map { ($0.id, $0.title) })
        #expect(titles == ["a": "Fix flash", "b": "Add tests"])
    }

    @Test func noEnabledSourceHidesTheNotch() {
        let composer = makeComposer()
        add(part(.claudeCode, enabled: false), to: composer)
        composer.refresh()
        #expect(composer.state.display == .hidden)
    }

    @Test func twoSourcesMergeInRegistrationOrder() throws {
        let composer = makeComposer()
        add(part(.claudeCode, sessions: [session("a", at: 0)]), to: composer)
        add(part(.codex, percent: 10, account: "codex", sessions: [session("b", at: 5)]), to: composer)
        composer.refresh()
        let shown = try #require(presenter.shown.last)
        #expect(shown.accounts.map(\.name) == ["main", "codex"])
        #expect(Set(shown.sessions.rows.map(\.id)) == ["a", "b"])
        // The compact notch follows the latest session: b (Codex) at 10 %.
        #expect(shown.windows.first?.usedPercent == 10)
    }

    @Test func aDisabledSourceAddsNothing() throws {
        let composer = makeComposer()
        add(part(.claudeCode, sessions: [session("a", at: 0)]), to: composer)
        add(part(.codex, enabled: false, percent: 10, account: "codex", sessions: [session("b", at: 5)]), to: composer)
        composer.refresh()
        let shown = try #require(presenter.shown.last)
        #expect(shown.accounts.map(\.name) == ["main"])
        #expect(shown.sessions.rows.map(\.id) == ["a"])
        #expect(shown.windows.first?.usedPercent == 40)
    }

    @Test func aDisabledSourceNeitherHoldsNorPeeks() {
        settings.mode = .withSessions
        let composer = makeComposer()
        let off = part(.claudeCode, enabled: false)
        var on = part(.codex, account: "codex")
        on.hasSource = false
        add(off, to: composer)
        add(on, to: composer)
        composer.refresh()
        #expect(composer.state.display == .hidden)
        #expect(!composer.state.isPeekable)
    }

    @Test func aSourceWithoutBlocksDoesNotTakeTheCompactNotch() throws {
        let composer = makeComposer()
        var hooksOnly = part(.codex, account: "codex", sessions: [session("b", at: 5)])
        hooksOnly.accounts = []
        add(part(.claudeCode, sessions: [session("a", at: 0)]), to: composer)
        add(hooksOnly, to: composer)
        composer.refresh()
        let shown = try #require(presenter.shown.last)
        #expect(shown.windows.first?.usedPercent == 40)
        #expect(shown.accounts.map(\.name) == ["main"])
        #expect(Set(shown.sessions.rows.map(\.id)) == ["a", "b"])
    }

    @Test func aLoneSourceWithoutBlocksShowsNoLimits() throws {
        let composer = makeComposer()
        var hooksOnly = part(.codex, account: "codex", sessions: [session("b", at: 5)])
        hooksOnly.accounts = []
        add(hooksOnly, to: composer)
        composer.refresh()
        let shown = try #require(presenter.shown.last)
        #expect(shown.windows.isEmpty)
        #expect(shown.age == nil)
        #expect(shown.sessions.rows.map(\.id) == ["b"])
    }

    @Test func sourcesAreHeldWeakly() {
        let composer = makeComposer()
        weak var released: FakeAgentSource?
        do {
            let source = FakeAgentSource(part(.claudeCode))
            released = source
            composer.register(source)
        }
        #expect(released == nil)
        composer.refresh()
        #expect(presenter.shown.isEmpty)
    }

    /// Every source hears a click; only the one that knows the session acts on it.
    @Test func aSessionClickIsOfferedToEverySource() {
        let composer = makeComposer()
        let first = FakeAgentSource(part(.claudeCode))
        let second = FakeAgentSource(part(.codex, account: "codex"))
        composer.register(first)
        composer.register(second)
        composer.start()
        presenter.sessionAction?("s1")
        presenter.refreshAction?()
        #expect(first.activated == ["s1"])
        #expect(second.activated == ["s1"])
        #expect(first.refreshes == 1)
        #expect(second.refreshes == 1)
    }

    @Test func aPendingRecapHoldsAWithSessionsNotch() {
        settings.mode = .withSessions
        let composer = makeComposer()
        let source = FakeAgentSource(part(.claudeCode))
        composer.register(source)
        composer.refresh()
        #expect(composer.state.display == .hidden)
        composer.recapKeepsVisible = true
        composer.refresh()
        #expect(composer.state.display == .notch(.normal))
    }

    @Test func withSessionsShowsWhileASessionIsOpenEvenIdle() {
        settings.mode = .withSessions
        let composer = makeComposer()
        var idle = part(.claudeCode, percent: 10)
        idle.openCount = 1
        add(idle, to: composer)
        composer.refresh()
        #expect(composer.state.display == .notch(.normal))
    }

    @Test func withSessionsIsEmptyWithoutAnOpenSessionAtAnyPercent() {
        settings.mode = .withSessions
        let composer = makeComposer()
        add(part(.claudeCode, percent: 90), to: composer)
        composer.refresh()
        #expect(composer.state.display == .hidden)
    }

    @Test func withSessionsLingersAMinuteAfterTheLastSessionCloses() {
        settings.mode = .withSessions
        let clock = NotchTestClock()
        let composer = NotchComposer(settings: settings, presenter: presenter, cameraHousings: { [true] }, clock: { clock.now }, linger: 60)
        var open = part(.claudeCode, percent: 90)
        open.openCount = 1
        let source = add(open, to: composer)
        composer.refresh()
        source.notchPart.openCount = 0
        composer.refresh()
        clock.now = fixedNow.addingTimeInterval(59)
        composer.refresh()
        #expect(composer.state.display == .notch(.warning))
        clock.now = fixedNow.addingTimeInterval(61)
        composer.refresh()
        #expect(composer.state.display == .hidden)
    }

    @Test func alwaysWithoutLimitsStillFollowsWorkingSessions() {
        settings.mode = .always
        let composer = makeComposer()
        var idle = part(.claudeCode)
        idle.showsLimits = false
        idle.openCount = 1
        add(idle, to: composer)
        composer.refresh()
        #expect(composer.state.display == .hidden)
    }

    @Test func theDemoShowsTheNotchWhateverTheMode() {
        settings.mode = .withSessions
        let composer = makeComposer()
        var demo = part(.claudeCode, enabled: false)
        demo.isDemo = true
        add(demo, to: composer)
        composer.refresh()
        #expect(composer.state.display == .notch(.normal))
        #expect(!composer.state.isPeekable)
    }

    // MARK: Other Macs (other Macs spec §9)

    private static let mini = MacNames(name: "mini", fullName: "Mac mini")

    private func there(_ statuses: SessionStatus...) -> OtherMacsPart {
        let sessions = statuses.enumerated().map { index, status in
            ClaudeSession(id: "\(MacID.mini.text)/chat-\(index)", cwd: "/api-server", status: status, since: fixedNow, lastEventAt: fixedNow + 60)
        }
        return OtherMacsPart(sessions: sessions, names: [.mini: Self.mini])
    }

    @Test func keepAwakeAndRecapCountOnlyHere() throws {
        let composer = makeComposer()
        let source = add(part(.claudeCode, sessions: [session("a", at: 0)]), to: composer)
        source.recapSample.sessions = source.notchPart.sessions
        composer.otherMacs = { there(.working, .waiting) }
        composer.refresh()
        let shown = try #require(presenter.shown.last)
        // The counter takes them in; what the recap records and what keeps this Mac awake come from the sources alone.
        #expect(shown.sessions.activeCount == 3 && shown.sessions.waitingCount == 1 && shown.sessions.level == .waiting)
        #expect(composer.recapSamples.flatMap(\.sessions).map(\.id) == ["a"] && composer.recapSamples.count == 1)
        #expect(source.notchPart.sessions.map(\.id) == ["a"] && source.activated.isEmpty)
    }

    @Test func theCompactPercentIsThisMacs() throws {
        settings.mode = .always
        let composer = makeComposer()
        add(part(.claudeCode, percent: 85), to: composer)
        add(part(.codex, percent: 10, account: "codex"), to: composer)
        composer.refresh()
        let before = try #require(presenter.shown.last)
        composer.otherMacs = {
            var part = there(.working)
            part.sessions[0].agent = .codex
            return part
        }
        composer.refresh()
        var after = try #require(presenter.shown.last)
        #expect(after.sessions.rows.count == 1)
        after.sessions = before.sessions
        #expect(after == before)
    }

    @Test func withSessionsStaysForAChatThere() {
        settings.mode = .withSessions
        let composer = makeComposer()
        add(part(.claudeCode), to: composer)
        composer.refresh()
        #expect(composer.state.display == .hidden)
        composer.otherMacs = { there(.idle) }
        composer.refresh()
        #expect(composer.state.display == .notch(.normal) && composer.state.sessions.rows.map(\.mac) == [Self.mini])
        // Every agent off here: the notch is.
        held.sources[0].notchPart.isEnabled = false
        composer.refresh()
        #expect(composer.state.display == .hidden && composer.state.sessions.rows.isEmpty)
    }

    /// The marks tell two agents' rows apart; the limits here are still one agent's.
    @Test func anotherAgentThereMarksTheRowsAlone() {
        let composer = makeComposer()
        add(part(.claudeCode, sessions: [session("a", at: 0)]), to: composer)
        composer.otherMacs = { there(.working) }
        composer.refresh()
        #expect(!composer.state.sessions.showsAgentMarks)
        composer.otherMacs = {
            var part = there(.working)
            part.sessions[0].agent = .codex
            return part
        }
        composer.refresh()
        #expect(composer.state.sessions.showsAgentMarks && !composer.state.showsAgentMarks && composer.state.compactAgent == nil)
    }

    @Test func theDemoHidesOtherMacs() {
        let composer = makeComposer()
        var demo = part(.claudeCode, sessions: [session("a", at: 0)])
        demo.isDemo = true
        let source = add(demo, to: composer)
        composer.otherMacs = { there(.waiting) }
        composer.refresh(alerts: [.macIsBack(mac: Self.mini, waiting: 2)])
        #expect(composer.state.sessions.rows.map(\.id) == ["a"] && composer.state.sessions.totalCount == 1 && presenter.flashes.isEmpty)
        source.notchPart.isDemo = false
        composer.refresh()
        #expect(composer.state.sessions.totalCount == 2 && presenter.flashes.isEmpty)
    }

    @Test func alertsFlashAfterTheNotchShows() {
        let composer = makeComposer()
        add(part(.claudeCode), to: composer)
        composer.refresh(alerts: [.sessionNeedsYou(project: "a")])
        #expect(presenter.shown.count == 1)
        #expect(presenter.flashes == [[.sessionNeedsYou(project: "a")]])
    }

    @Test func alertsReachTheListenerOnceWhenTheyCome() {
        let composer = makeComposer()
        add(part(.claudeCode), to: composer)
        var heard: [(LimitsAlert, Date)] = []
        composer.onAlert = { heard.append(($0, $1)) }
        composer.refresh(alerts: [.sessionNeedsYou(project: "a")])
        composer.setSuspended(true)
        composer.flash([.updateAvailable(version: "9.9")])
        composer.setSuspended(false)
        #expect(heard.map(\.0) == [.sessionNeedsYou(project: "a"), .updateAvailable(version: "9.9")])
        #expect(heard.allSatisfy { $0.1 == fixedNow })
    }

    @Test func theDemosDroppedAlertsReachNoListener() {
        let composer = makeComposer()
        var demo = part(.claudeCode)
        demo.isDemo = true
        add(demo, to: composer)
        var heard = 0
        composer.onAlert = { _, _ in heard += 1 }
        composer.refresh(alerts: [.sessionNeedsYou(project: "a")])
        #expect(heard == 0)
    }

    /// It is told once: the demo would swallow it.
    @Test func aNewMacsAlertWaitsForTheDemosEnd() {
        let composer = makeComposer()
        var demo = part(.claudeCode)
        demo.isDemo = true
        let source = add(demo, to: composer)
        var heard: [LimitsAlert] = []
        composer.onAlert = { alert, _ in heard.append(alert) }
        composer.refresh(alerts: [.macConnected(name: "Studio"), .sessionNeedsYou(project: "a")])
        composer.refresh()
        #expect(heard.isEmpty && presenter.flashes.isEmpty)
        source.notchPart = part(.claudeCode)
        composer.refresh(alerts: [.sessionNeedsYou(project: "b")])
        composer.refresh()
        #expect(heard == [.macConnected(name: "Studio"), .sessionNeedsYou(project: "b")] && presenter.flashes == [heard])
    }

    /// One that was removed meanwhile is not told of.
    @Test func aMacRemovedDuringTheDemoHasNoAlert() {
        let composer = makeComposer()
        var demo = part(.claudeCode)
        demo.isDemo = true
        let source = add(demo, to: composer)
        var listed: Set = ["Studio", "Mini"]
        composer.isMacListed = { listed.contains($0) }
        composer.refresh(alerts: [.macConnected(name: "Studio"), .macConnected(name: "Mini")])
        listed.remove("Studio")
        source.notchPart = part(.claudeCode)
        composer.refresh()
        #expect(presenter.flashes == [[.macConnected(name: "Mini")]])
    }

    @Test func suspendingHidesTheNotchAndHoldsAlerts() throws {
        let composer = makeComposer()
        add(part(.claudeCode, sessions: [session("a", at: 0)]), to: composer)
        composer.refresh()

        composer.setSuspended(true)
        #expect(try #require(presenter.shown.last).display == .hidden)
        #expect(composer.state.display == .notch(.normal))

        composer.refresh(alerts: [.sessionNeedsYou(project: "a")])
        #expect(try #require(presenter.shown.last).display == .hidden)
        #expect(presenter.flashes.isEmpty)

        composer.setSuspended(false)
        #expect(try #require(presenter.shown.last).display == .notch(.normal))
        #expect(presenter.flashes == [[.sessionNeedsYou(project: "a")]])
    }

    @Test func everyAgentOffIsInTheState() {
        let composer = makeComposer()
        add(part(.claudeCode, enabled: false), to: composer)
        composer.refresh()
        #expect(!composer.state.hasEnabledAgent)
        let on = makeComposer()
        add(part(.claudeCode), to: on)
        on.refresh()
        #expect(on.state.hasEnabledAgent)
    }

    @Test func aSuspendedAlertIsReported() {
        let composer = makeComposer()
        add(part(.claudeCode), to: composer)
        var reported = 0
        composer.onSuspendedAlert = { reported += 1 }
        composer.setSuspended(true)
        composer.flash([.updateAvailable(version: "9.9")])
        #expect(reported == 1)
        #expect(presenter.flashes.isEmpty)
        composer.setSuspended(false)
        #expect(presenter.flashes.last == [.updateAvailable(version: "9.9")])
    }

    @Test func openNotesReachesTheComposer() {
        let composer = makeComposer()
        var opened = 0
        composer.onOpenNotes = { opened += 1 }
        composer.start()
        presenter.openNotesAction?()
        #expect(opened == 1)
    }

    @Test func suspendingCollapsesAnExpandedAlertAndShowsItAgainAfter() throws {
        let composer = makeComposer()
        add(part(.claudeCode), to: composer)
        composer.refresh(alerts: [.sessionFinished(project: "a", worked: 60)])
        #expect(presenter.onScreen == [.sessionFinished(project: "a", worked: 60)])

        composer.setSuspended(true)
        #expect(presenter.onScreen.isEmpty)
        composer.refresh(alerts: [.sessionNeedsYou(project: "b")])
        #expect(presenter.flashes.count == 1)

        composer.setSuspended(false)
        #expect(presenter.flashes.last == [.sessionFinished(project: "a", worked: 60), .sessionNeedsYou(project: "b")])
    }

    @Test func withoutSuspensionAlertsAreNotTaken() {
        let composer = makeComposer()
        add(part(.claudeCode), to: composer)
        composer.refresh(alerts: [.sessionNeedsYou(project: "a")])
        composer.refresh()
        #expect(presenter.takes == 0)
        #expect(presenter.onScreen == [.sessionNeedsYou(project: "a")])
    }

    @Test func claudeCodeIsASource() {
        let settings = ClaudeCodeSettings(defaults: makeTestDefaults())
        let directory = makeTemporaryDirectory()
        let limits = ClaudeLimitsController(
            settings: settings,
            store: ClaudeUsageStore(fileURL: directory.appending(path: "claude-usage.json")) { fixedNow },
            connector: FakeConnector(),
            poller: FakePoller(),
            activity: FakeActivity()
        )
        let sessions = ClaudeSessionsController(
            settings: settings,
            store: ClaudeSessionStore(directory: directory.appending(path: "sessions"), liveness: FakeLiveness()) { fixedNow },
            hooksConnector: FakeHooksConnector(),
            activator: FakeActivator(),
            sleepPreventer: FakeSleepPreventer(),
            frontmostBundleID: { nil },
            home: testTitleHome
        )
        let composer = NotchComposer(settings: settings.notch, presenter: presenter, cameraHousings: { [true] }, clock: { fixedNow })
        let controller = ClaudeCodeController(settings: settings, limits: limits, sessions: sessions, composer: composer, clock: { fixedNow })
        #expect(controller.notchPart.agent == .claudeCode)
        #expect(controller.notchPart.accounts.map(\.name) == ["main"])
        #expect(controller.composer === composer)
    }

    @Test func twoEnabledAgentsShowMarks() throws {
        let composer = makeComposer()
        add(part(.claudeCode, sessions: [session("a", at: 0)]), to: composer)
        add(part(.codex, percent: 10, account: "codex", sessions: [session("b", at: 5)]), to: composer)
        composer.refresh()
        let shown = try #require(presenter.shown.last)
        #expect(shown.showsAgentMarks)
        #expect(shown.sessions.showsAgentMarks)
        #expect(shown.compactAgent == .codex)
        #expect(shown.compactLabel == nil)
    }

    @Test func oneAgentDrawsNoCompactIcon() throws {
        let composer = makeComposer()
        add(part(.claudeCode, sessions: [session("a", at: 0)]), to: composer)
        composer.refresh()
        #expect(try #require(presenter.shown.last).compactAgent == nil)
    }

    @Test func oneEnabledAgentShowsNoMarks() throws {
        let composer = makeComposer()
        add(part(.claudeCode), to: composer)
        add(part(.codex, enabled: false, account: "codex"), to: composer)
        composer.refresh()
        let shown = try #require(presenter.shown.last)
        #expect(!shown.showsAgentMarks)
        #expect(shown.compactLabel == nil)
    }

    @Test func withoutSessionsTheLatestLimitsTakeTheCompactNotch() throws {
        let composer = makeComposer()
        var claude = part(.claudeCode, percent: 40)
        claude.limitsChangedAt = fixedNow.addingTimeInterval(-600)
        var codex = part(.codex, percent: 10, account: "codex")
        codex.limitsChangedAt = fixedNow.addingTimeInterval(-60)
        codex.accounts[0].isActive = false
        add(claude, to: composer)
        add(codex, to: composer)
        composer.refresh()
        let shown = try #require(presenter.shown.last)
        #expect(shown.windows.first?.usedPercent == 10)
        // Without sessions only the compact block is full; the other is a dim line.
        #expect(shown.fullBlocks.map(\.name) == ["codex"])
        #expect(shown.quietBlocks.map(\.name) == ["main"])
    }

    @Test func aMarkPrecedesAnAccountLetter() throws {
        let composer = makeComposer()
        var claude = part(.claudeCode, account: "personal", sessions: [session("a", at: 5)])
        claude.compactLabel = "p"
        add(claude, to: composer)
        add(part(.codex, account: "codex"), to: composer)
        composer.refresh()
        let shown = try #require(presenter.shown.last)
        #expect(shown.compactAgent == .claudeCode)
        #expect(shown.compactLabel == "p")
    }

    @Test func theDemoShowsOnlyItself() throws {
        let composer = makeComposer()
        var demo = part(.claudeCode)
        demo.isDemo = true
        add(demo, to: composer)
        add(part(.codex, percent: 10, account: "codex", sessions: [session("b", at: 5)]), to: composer)
        composer.refresh(alerts: [LimitsAlert.threshold(window(.sevenDay, 85), threshold: 80).forAgent(.codex)])
        let shown = try #require(presenter.shown.last)
        #expect(shown.accounts.map(\.name) == ["main"])
        #expect(!shown.showsAgentMarks)
        #expect(presenter.flashes.isEmpty)
    }

    @Test func anAgentWithNothingToShowAddsNoMarks() throws {
        let composer = makeComposer()
        add(part(.claudeCode), to: composer)
        var empty = part(.codex, account: "codex")
        empty.accounts = []
        empty.hasSource = false
        add(empty, to: composer)
        composer.refresh()
        #expect(!(try #require(presenter.shown.last).showsAgentMarks))
    }

    @Test func aProjectClickReachesOnlyItsAgent() {
        let composer = makeComposer()
        let claude = add(part(.claudeCode), to: composer)
        let codex = add(part(.codex, account: "codex"), to: composer)
        composer.start()
        presenter.projectAction?("Workdeck", nil, .codex)
        #expect(claude.projects.isEmpty)
        #expect(codex.projects == ["Workdeck"])
    }

    @Test func anAlertClickForwardsItsSessionID() {
        let composer = makeComposer()
        let claude = add(part(.claudeCode), to: composer)
        composer.start()
        presenter.projectAction?("Workdeck", "b", .claudeCode)
        presenter.projectAction?("Workdeck", "gone", .claudeCode)
        #expect(claude.projects == ["Workdeck", "Workdeck"])
        #expect(claude.projectSessionIDs == ["b", "gone"])
    }

    @Test func theDemoMarksAgentsByWhatItShows() throws {
        let composer = makeComposer()
        var demo = part(.claudeCode, sessions: [session("a", at: 0)])
        demo.isDemo = true
        var codexSession = session("b", at: 5)
        codexSession.agent = .codex
        demo.sessions.append(codexSession)
        add(demo, to: composer)
        composer.refresh()
        #expect(try #require(presenter.shown.last).showsAgentMarks)
    }
}
