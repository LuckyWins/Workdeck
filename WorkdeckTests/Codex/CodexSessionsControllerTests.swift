import Foundation
import Testing
@testable import Workdeck

@MainActor
struct CodexSessionsControllerTests {
    let directory = makeTemporaryDirectory()
    let hooks = FakeHooksConnector()
    let activator = FakeActivator()
    let sleepPreventer = FakeSleepPreventer()
    let liveness = FakeLiveness()
    let notch = NotchSettings(defaults: makeTestDefaults())

    private func makeController(tmux: (any WorkdeckTmuxing)? = nil, home: URL = testTitleHome) -> CodexSessionsController {
        let store = ClaudeSessionStore(directory: directory, liveness: liveness, agent: .codex, oneSessionPerProcess: false) { fixedNow.addingTimeInterval(30) }
        let controller = CodexSessionsController(store: store, hooksConnector: hooks, activator: activator, tmux: tmux, sleepPreventer: sleepPreventer, notch: notch, frontmostBundleID: { nil }, home: home)
        controller.isEnabled = { true }
        return controller
    }

    private func working(_ id: String, project: String) {
        writeSessionEvent(hookEvent(.sessionStart, at: 0, session: id) { $0.cwd = "/p/\(project)" }, to: directory)
        writeSessionEvent(hookEvent(.userPromptSubmit, at: 1, session: id), to: directory)
    }

    @Test func aListedChatsNameReachesTheRowsAndRedraws() async throws {
        let home = makeTemporaryDirectory()
        try FileManager.default.createDirectory(at: home.appending(path: ".codex"), withIntermediateDirectories: true)
        try (#"{"id":"c1","thread_name":"Add tests"}"# + "\n").write(to: home.appending(path: ".codex/session_index.jsonl"), atomically: true, encoding: .utf8)
        hooks.status = .connected
        working("c1", project: "docs")
        let controller = makeController(home: home)
        var redraws = 0
        controller.onChange = { redraws += 1 }
        controller.start()
        let before = redraws
        await controller.titles.settle()
        #expect(controller.titles.titles == ["c1": "Add tests"])
        #expect(SessionsPresentation.viewState(sessions: controller.listedSessions, now: fixedNow, titles: controller.titles.titles).rows.first?.title == "Add tests")
        #expect(redraws > before)
    }

    @Test func disconnectingDropsTheTitlesFromMemory() async throws {
        let home = makeTemporaryDirectory()
        try FileManager.default.createDirectory(at: home.appending(path: ".codex"), withIntermediateDirectories: true)
        try (#"{"id":"c1","thread_name":"Add tests"}"# + "\n").write(to: home.appending(path: ".codex/session_index.jsonl"), atomically: true, encoding: .utf8)
        hooks.status = .connected
        working("c1", project: "docs")
        let controller = makeController(home: home)
        controller.start()
        await controller.titles.settle()
        #expect(!controller.titles.titles.isEmpty)
        hooks.status = .notConnected
        controller.start()
        #expect(controller.titles.titles.isEmpty)
    }

    @Test func listsCodexSessionsOnceConnected() {
        working("c1", project: "docs")
        let controller = makeController()
        controller.start()
        #expect(controller.listedSessions.isEmpty)
        hooks.status = .connected
        controller.start()
        #expect(controller.listedSessions.map(\.projectName) == ["docs"])
        #expect(controller.listedSessions.first?.agent == .codex)
    }

    @Test func aPermissionRequestRaisesNeedsYou() async {
        hooks.status = .connected
        notch.notifyWhenNeedsYou = true
        working("c1", project: "docs")
        let controller = makeController()
        let alerts = Box<[LimitsAlert]>([])
        controller.onAlerts = { alerts.value += $0 }
        controller.start()
        writeSessionEvent(hookEvent(.permissionRequest, at: 2, session: "c1"), to: directory)
        controller.store.reload()
        for _ in 0..<200 where alerts.value.isEmpty { try? await Task.sleep(for: .milliseconds(25)) }
        #expect(alerts.value == [.sessionNeedsYou(project: "docs", agent: .codex, sessionID: "c1")])
    }

    @Test func anAlertClickOpensItsOwnChatByID() {
        hooks.status = .connected
        working("c1", project: "docs")
        working("c2", project: "docs")
        let controller = makeController()
        controller.start()
        controller.activateProject(named: "docs", sessionID: "c2")
        #expect(activator.activated == ["c2"])
        controller.activateProject(named: "docs", sessionID: "gone")
        #expect(activator.activated == ["c2", "c1"])
    }

    @Test func clicksActivateOnlyItsOwnSessions() {
        hooks.status = .connected
        working("c1", project: "docs")
        let controller = makeController()
        controller.start()
        controller.activateSession(id: "c1")
        controller.activateProject(named: "elsewhere", sessionID: nil)
        #expect(activator.activated == ["c1"])
    }

    /// Control Room shows a chat before its first prompt; the notch does not.
    @Test func aChatOpensBeforeItsFirstPrompt() {
        hooks.status = .connected
        working("c1", project: "docs")
        writeSessionEvent(hookEvent(.sessionStart, at: 2, session: "fresh") {
            $0.cwd = "/p/docs"
            $0.source = "startup"
        }, to: directory)
        let controller = makeController()
        controller.start()
        #expect(controller.listedSessions.map(\.id) == ["c1"])
        controller.activateSession(id: "fresh")
        controller.activateProject(named: "docs", sessionID: "fresh")
        controller.activateProject(named: "docs", sessionID: nil)
        #expect(activator.activated == ["fresh", "fresh", "c1"])
    }

    @Test func aCodexSessionInTmuxAttaches() async {
        hooks.status = .connected
        working("c1", project: "docs")
        let tmux = FakeWorkdeckTmux()
        tmux.names = ["c1": "workdeck-c1"]
        let controller = makeController(tmux: tmux)
        controller.start()
        controller.activateSession(id: "c1")
        await controller.openTask?.value
        #expect(tmux.refreshes == 1)
        #expect(tmux.attached == ["workdeck-c1"])
        #expect(activator.activated.isEmpty)
        controller.activateProject(named: "docs", sessionID: nil)
        await controller.openTask?.value
        #expect(tmux.attached == ["workdeck-c1", "workdeck-c1"])
        #expect(activator.activated.isEmpty)
    }

    @Test func aCodexSessionOutsideTmuxOrWithAGoneOneActivatesItsWindow() async {
        hooks.status = .connected
        working("c1", project: "docs")
        let tmux = FakeWorkdeckTmux()
        let controller = makeController(tmux: tmux)
        controller.start()
        controller.activateSession(id: "c1")
        await controller.openTask?.value
        #expect(tmux.attached.isEmpty)
        tmux.names = ["c1": "workdeck-c1"]
        tmux.attachResult = false
        controller.activateSession(id: "c1")
        await controller.openTask?.value
        #expect(tmux.attached == ["workdeck-c1"])
        #expect(activator.activated == ["c1", "c1"])
    }

    @Test func keepAwakeFollowsTheSharedSetting() {
        hooks.status = .connected
        working("c1", project: "docs")
        let controller = makeController()
        controller.start()
        notch.keepAwakeWhileWorking = true
        controller.updateKeepAwake()
        #expect(sleepPreventer.isPreventing)
        notch.keepAwakeWhileWorking = false
        controller.updateKeepAwake()
        #expect(!sleepPreventer.isPreventing)
    }

    @Test func theReviewShowsTheHooksDiff() {
        hooks.plan = sampleChange("codex")
        let controller = makeController()
        controller.reviewHooksConnect()
        #expect(controller.hooksReview?.changes.map(\.account) == ["codex"])
        controller.confirmHooksReview()
        #expect(hooks.reviewedConnects.count == 1)
        #expect(controller.hooksReview == nil)
    }
}
