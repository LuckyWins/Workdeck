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
            makeHooksConnector: { _ in FakeHooksConnector() },
            home: testTitleHome
        )
        controller.start()
        return controller
    }

    /// Whichever way they come to be connected: a chat started without them never reports, and may run any other by now.
    @Test(arguments: ["Connect", "found in the file", "a new account's"])
    func aChatStartedBeforeHooksWereConnectedIsKnownNoMore(how: String) async throws {
        let controller = makeController(tmux: tmux)
        _ = await tmux.run("claude", baseName: "n1", in: directory)
        #expect(tmux.unreportedPanes.count == 1)
        switch how {
        case "Connect": controller.connectHooks()
        case "found in the file": controller.settleNothingToWrite(.connect)
        default:
            let work = ClaudeInstance.extra(named: "work", home: directory)
            try FileManager.default.createDirectory(at: work.directory, withIntermediateDirectories: true)
            controller.addInstance(work)
        }
        #expect(tmux.unreportedPanes.isEmpty)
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

    /// A chat just resumed, as a move to another account does it, has nothing new in it: no list has it until its first
    /// prompt, and Control Room, which shows it, opens it all the same. So does an alert from before; the project's first
    /// chat is not it, nor does an alert without a chat open one that is not listed.
    @Test func aResumedChatOpensBeforeItsFirstPrompt() async {
        liveness.startTimes[43] = fixedNow.addingTimeInterval(-60)
        writeSessionEvent(hookEvent(.sessionStart, at: 1, session: "moved") {
            $0.pid = 43
            $0.cwd = "/p/landing"
            $0.source = "resume"
        }, to: directory)
        tmux.names = ["s1": "workdeck-s1", "moved": "moved"]
        let controller = makeController(tmux: tmux)
        #expect(controller.store.sessions.map(\.id) == ["s1"] && controller.store.blankSessions.map(\.id) == ["moved"])
        controller.activateSession(id: "moved")
        await controller.openTask?.value
        #expect(tmux.attached == ["moved"])
        controller.activateProject(named: "Workdeck", sessionID: "moved")
        await controller.openTask?.value
        #expect(tmux.attached == ["moved", "moved"])
        controller.activateProject(named: "landing", sessionID: nil)
        #expect(controller.openTask == nil)
        controller.activateProject(named: "Workdeck", sessionID: "gone")
        await controller.openTask?.value
        #expect(tmux.attached == ["moved", "moved", "workdeck-s1"])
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
