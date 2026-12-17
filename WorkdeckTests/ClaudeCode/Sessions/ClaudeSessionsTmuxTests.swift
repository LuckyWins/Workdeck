import Foundation
import Testing
@testable import Workdeck

@MainActor
struct ClaudeSessionsTmuxTests {
    let directory = makeTemporaryDirectory().appending(path: "sessions")
    let liveness = FakeLiveness()
    let hooks = FakeHooksConnector()
    let activator = FakeActivator()
    let tmux = FakeWorkdeckTmux()

    private func makeController(tmux: (any WorkdeckTmuxing)?) -> ClaudeSessionsController {
        liveness.startTimes[42] = fixedNow.addingTimeInterval(-60)
        writeSessionEvent(hookEvent(.sessionStart, at: 0, session: "s1") { $0.pid = 42; $0.cwd = "/p/Workdeck" }, to: directory)
        hooks.status = .connected
        let controller = ClaudeSessionsController(
            settings: ClaudeCodeSettings(defaults: makeTestDefaults()),
            store: ClaudeSessionStore(directory: directory, liveness: liveness) { fixedNow },
            hooksConnector: hooks,
            activator: activator,
            tmux: tmux,
            sleepPreventer: FakeSleepPreventer(),
            frontmostBundleID: { nil },
            home: testTitleHome
        )
        controller.start()
        return controller
    }

    @Test func aSessionInTmuxAttaches() async {
        tmux.names = ["s1": "workdeck-s1"]
        let controller = makeController(tmux: tmux)
        controller.activateSession(id: "s1")
        await controller.openTask?.value
        #expect(tmux.refreshes == 1)
        #expect(tmux.attached == ["workdeck-s1"])
        #expect(activator.activated.isEmpty)
    }

    @Test func aGoneTmuxSessionFallsBackToTheWindow() async {
        let controller = makeController(tmux: tmux)
        controller.activateSession(id: "s1")
        await controller.openTask?.value
        #expect(tmux.attached.isEmpty)
        #expect(activator.activated == ["s1"])
        tmux.names = ["s1": "workdeck-s1"]
        tmux.attachResult = false
        controller.activateSession(id: "s1")
        await controller.openTask?.value
        #expect(tmux.attached == ["workdeck-s1"])
        #expect(activator.activated == ["s1", "s1"])
    }

    @Test func anAlertsProjectTakesTheSamePath() async {
        tmux.names = ["s1": "workdeck-s1"]
        let controller = makeController(tmux: tmux)
        controller.activateProject(named: "Workdeck", sessionID: nil)
        await controller.openTask?.value
        #expect(tmux.attached == ["workdeck-s1"])
        #expect(activator.activated.isEmpty)
    }

    @Test func withoutTmuxTheWindowIsActivatedAtOnce() {
        let controller = makeController(tmux: nil)
        controller.activateSession(id: "s1")
        #expect(activator.activated == ["s1"])
    }

    @Test func aClickWhileOneIsOpeningIsIgnored() async {
        tmux.names = ["s1": "workdeck-s1"]
        let gate = AsyncStream<Void>.makeStream()
        tmux.attachGate = { for await _ in gate.stream { break } }
        let controller = makeController(tmux: tmux)
        controller.activateSession(id: "s1")
        await Task.yield()
        controller.activateSession(id: "s1")
        controller.activateProject(named: "Workdeck", sessionID: nil)
        gate.continuation.yield()
        await controller.openTask?.value
        #expect(tmux.attached == ["workdeck-s1"])
        #expect(controller.openTask == nil)
        controller.activateSession(id: "s1")
        gate.continuation.yield()
        await controller.openTask?.value
        #expect(tmux.attached.count == 2)
    }

    @Test func withTmuxUnavailableTheWindowIsActivatedAtOnce() {
        tmux.isAvailable = false
        let controller = makeController(tmux: tmux)
        controller.activateSession(id: "s1")
        #expect(activator.activated == ["s1"])
        #expect(tmux.refreshes == 0)
    }
}
