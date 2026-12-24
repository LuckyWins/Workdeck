import Foundation
import Testing
@testable import Workdeck

/// A runner with a fake tmux (in memory, or the script through real child processes), a fake app link and a launcher
/// that starts nothing, all recording in one timeline.
@MainActor
private struct Rig {
    let tmux: FakeTmux
    let timeline: TmuxTimeline
    let link: FakeAppLinking
    let launcher: TimelineLauncher

    init(script: Bool = false) throws {
        tmux = try FakeTmux(script: script)
        timeline = TmuxTimeline(tmux: tmux)
        link = FakeAppLinking(timeline: timeline)
        launcher = TimelineLauncher(timeline: timeline)
    }

    func runner() -> TmuxRunner {
        TmuxRunner(tmux: tmux.binary, client: link, launcher: launcher, size: (columns: 120, rows: 40),
                   call: tmux.call) { [timeline] line in
            timeline.record("output " + line)
        }
    }

    func attachArguments(_ name: String) -> [String] {
        ["/usr/bin/env", "-u", "TMUX", "-u", "TMUX_TMPDIR", tmux.binary.path, "-N", "-u", "-L", "workdeck",
         "attach-session", "-E", "-t", "=" + name]
    }
}

@MainActor
final class TmuxRunnerTests {
    /// Removed after each test.
    let home = makeTemporaryDirectory()
    /// A folder with spaces, quotes and a `#`: each stays one argument, and tmux gets the `#` doubled.
    let folder: URL
    let id = "4f1e2d3c-1a2b-4c3d-8e9f-0a1b2c3d4e5f"
    var main: ClaudeInstance { .main(home: home) }

    init() throws {
        folder = home.appending(path: "My 'App' #1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: home)
    }

    /// `Result<Void, _>` is not `Equatable`: its error, `nil` on success.
    private func failure(_ result: Result<Void, TmuxRunError>) -> TmuxRunError? {
        if case .failure(let error) = result { error } else { nil }
    }

    private func command() throws -> [String] {
        ShellCommand.loginShellArguments(running: try #require(ShellCommand.claude(main, in: folder, sessionID: id,
                                                                                    trueColorInTmux: true)))
    }

    /// The order every launch keeps: the app's server, the session, then the detach line and the client.
    @Test(arguments: [false, true])
    func startCreatesTheSessionThenAttaches(script: Bool) throws {
        let rig = try Rig(script: script)
        rig.tmux.sessions = ["other"]
        let runner = rig.runner()
        #expect(runner.openNewChat(id: id, in: folder, target: main) == .success(id))
        #expect(runner.attach(name: id) == .success(0))
        #expect(rig.timeline.events == [
            "ensure-app", "start-tmux", "tmux list-panes", "tmux new-session",
            "output " + TmuxRunner.detachLine, "launch",
        ])
        let escaped = folder.path.replacingOccurrences(of: "#", with: "##")
        #expect(rig.tmux.calls.last == ["-N", "-u", "-L", "workdeck", "new-session", "-d", "-E", "-s", id, "-c", escaped,
                                        "-x", "120", "-y", "40", "--", "/usr/bin/env", "COLORTERM=truecolor"] + (try command()))
        #expect(rig.launcher.launched == [rig.attachArguments(id)])
        #expect(TmuxRunner.detachLine == " Detach with Ctrl-\\ : the chat keeps running and stays in Live.")
    }

    /// `claude` in tmux gets `CLAUDE_CODE_TMUX_TRUECOLOR=1` in its own command, after the login shell drops `CLAUDE*`.
    @Test func claudeInTmuxIsToldToUseTrueColor() throws {
        let rig = try Rig()
        rig.tmux.sessions = []
        #expect(rig.runner().openNewChat(id: id, in: folder, target: main) == .success(id))
        let created = try #require(rig.tmux.calls.last)
        let inner = try #require(created.last)
        #expect(inner.contains("CLAUDE_CODE_TMUX_TRUECOLOR=1 claude --session-id " + id))
        #expect(inner.hasPrefix("unset -m 'CLAUDE*'\n"))
    }

    /// A sign-in (settings spec §5.4): the app's server, then a session named by a fresh lowercased UUID, in the home
    /// folder, running the window's sign-in command for the account (`claude` with its `CLAUDE_CONFIG_DIR`, no
    /// prompt) through the login shell, in true color as every `claude` in Workdeck's tmux.
    @Test func openSignInUsesAFreshNameAndTheAccountsCommand() throws {
        let rig = try Rig()
        rig.tmux.sessions = []
        let work = ClaudeInstance.extra(named: "work", home: home)
        let runner = rig.runner()
        let name = try runner.openSignIn(work, home: home).get()
        #expect(UUID(uuidString: name) != nil)
        #expect(name == name.lowercased())
        #expect(rig.timeline.events == ["ensure-app", "start-tmux", "tmux list-panes", "tmux new-session"])
        let claude = try #require(ShellCommand.claude(work, in: home, trueColorInTmux: true))
        #expect(claude == "cd " + ShellCommand.quoted(home.path) + " && CLAUDE_CONFIG_DIR="
            + ShellCommand.quoted(work.directory.path) + " CLAUDE_CODE_TMUX_TRUECOLOR=1 claude")
        let command = ShellCommand.loginShellArguments(running: claude)
        #expect(rig.tmux.calls.last == ["-N", "-u", "-L", "workdeck", "new-session", "-d", "-E", "-s", name, "-c", home.path,
                                        "-x", "120", "-y", "40", "--", "/usr/bin/env", "COLORTERM=truecolor"] + command)
        #expect(rig.launcher.launched.isEmpty)
        // Its own detach line.
        #expect(runner.attach(name: name, detachLine: TmuxRunner.signInDetachLine) == .success(0))
        #expect(Array(rig.timeline.events.suffix(2)) == ["output " + TmuxRunner.signInDetachLine, "launch"])
        // Each sign-in gets a name of its own.
        let second = try runner.openSignIn(work, home: home).get()
        #expect(second != name)
        #expect(UUID(uuidString: second) != nil)
        // A session that does not start says sign-in, not chat.
        rig.tmux.failsNewSession = true
        #expect(runner.openSignIn(work, home: home) == .failure(.signInNotStarted))
        #expect(TmuxRunError.signInNotStarted.message == "Couldn't start the sign-in in Workdeck's tmux.")
        #expect(TmuxRunError.notStarted.message == "Couldn't start the chat in Workdeck's tmux.")

        // Without the app, no tmux runs.
        let refused = try Rig()
        refused.link.ensured = .failure(.appDidNotStart)
        #expect(refused.runner().openSignIn(work, home: home) == .failure(.app(.appDidNotStart)))
        #expect(refused.tmux.calls.isEmpty)
    }

    /// Opening never joins a session that runs: a taken name gives the first free `<id>-N`.
    @Test func aTakenNameGetsTheNextFreeOne() throws {
        let rig = try Rig()
        rig.tmux.sessions = [id, id + "-2", "other"]
        let runner = rig.runner()
        #expect(runner.openNewChat(id: id, in: folder, target: main) == .success(id + "-3"))
        #expect(runner.attach(name: id + "-3") == .success(0))
        #expect(rig.timeline.events == [
            "ensure-app", "start-tmux", "tmux list-panes", "tmux new-session", "output " + TmuxRunner.detachLine, "launch",
        ])
        #expect(Array(try #require(rig.tmux.calls.last).prefix(9)) == ["-N", "-u", "-L", "workdeck", "new-session", "-d", "-E", "-s", id + "-3"])
        #expect(rig.launcher.launched == [rig.attachArguments(id + "-3")])
    }

    /// What a launch waits for, in order: the app only when it has to be started, then the chat; nothing while
    /// attaching.
    @Test func theWaitsAreSaid() throws {
        let rig = try Rig()
        rig.tmux.sessions = []
        var waits: [TmuxRunner.Wait] = []
        let runner = TmuxRunner(tmux: rig.tmux.binary, client: rig.link, launcher: rig.launcher, size: (columns: 80, rows: 24),
                                call: rig.tmux.call, onWait: { waits.append($0) }) { _ in }
        _ = runner.openNewChat(id: id, in: folder, target: main)
        #expect(waits == [.chat])
        rig.link.startsApp = true
        waits = []
        _ = runner.openNewChat(id: id, in: folder, target: main)
        #expect(waits == [.app, .chat])
        waits = []
        _ = runner.checkSession(id)
        _ = runner.attach(name: id)
        #expect(waits.isEmpty)
        rig.link.ensured = .failure(.appDidNotStart)
        _ = runner.openNewChat(id: id, in: folder, target: main)
        #expect(waits == [.app])
    }

    /// Review focus 1: a launch whose app link fails runs no tmux at all.
    @Test func launchWithoutTheAppRunsNoTmux() throws {
        let rig = try Rig()
        rig.tmux.sessions = []
        rig.link.ensured = .failure(.nobodyLoggedIn)
        let result = rig.runner().openNewChat(id: id, in: folder, target: main)
        #expect(result == .failure(.app(.nobodyLoggedIn)))
        if case .failure(let error) = result {
            #expect(error.message == "Workdeck's chats need someone logged in at this Mac's screen (or automatic login).")
        }
        #expect(rig.timeline.events == ["ensure-app"])
        #expect(rig.tmux.calls.isEmpty)
        #expect(rig.launcher.launched.isEmpty)
    }

    /// The app answers, but its tmux does not start (or it does not answer): no tmux call either.
    @Test func aServerThatDidNotStartRunsNoTmux() throws {
        let rig = try Rig()
        rig.tmux.sessions = []
        // The client turns an answer carrying an error into this failure.
        rig.link.answer = .failure(.failed("Couldn't start Workdeck's tmux."))
        #expect(rig.runner().openNewChat(id: id, in: folder, target: main) == .failure(.app(.failed("Couldn't start Workdeck's tmux."))))
        rig.link.answer = .failure(.failed("Workdeck didn't answer in time."))
        #expect(failure(rig.runner().ensureServer()) == .app(.failed("Workdeck didn't answer in time.")))
        #expect(rig.timeline.events == ["ensure-app", "start-tmux", "ensure-app", "start-tmux"])
        #expect(rig.launcher.launched.isEmpty)
    }

    /// An app older than the command does not know `start-tmux` as JSON: the chat's error says so, and no tmux runs.
    @Test func anOlderAppIsSaid() throws {
        let rig = try Rig()
        rig.tmux.sessions = []
        rig.link.answer = .failure(.failed(AppLink.unknownRequest))
        let result = rig.runner().openNewChat(id: id, in: folder, target: main)
        #expect(result == .failure(.app(.failed(AppLink.unknownRequest))))
        if case .failure(let error) = result {
            #expect(error.message == AppLinkError.olderApp)
        }
        #expect(rig.tmux.calls.isEmpty)
    }

    /// A folder that is gone is said before the app is asked.
    @Test func aMissingFolderAsksNothing() throws {
        let rig = try Rig()
        let gone = folder.appending(path: "gone")
        #expect(rig.runner().openNewChat(id: id, in: gone, target: main) == .failure(.launch(.folderMissing)))
        #expect(rig.timeline.events.isEmpty)
    }

    @Test(arguments: [false, true])
    func aFailedNewSessionAttachesNothing(script: Bool) throws {
        let rig = try Rig(script: script)
        rig.tmux.sessions = []
        rig.tmux.failsNewSession = true
        #expect(rig.runner().openNewChat(id: id, in: folder, target: main) == .failure(.notStarted))
        #expect(TmuxRunError.notStarted.message == "Couldn't start the chat in Workdeck's tmux.")
        #expect(rig.timeline.events == ["ensure-app", "start-tmux", "tmux list-panes", "tmux new-session"])
        #expect(rig.launcher.launched.isEmpty)
    }

    /// Attaching never asks the app: a session that runs has its server.
    @Test func checkSessionNeedsARunningSession() throws {
        let rig = try Rig()
        rig.tmux.sessions = ["c1"]
        let runner = rig.runner()
        #expect(failure(runner.checkSession("c2")) == .noSession("c2"))
        #expect(TmuxRunError.noSession("c2").message == "No chat \"c2\" is in Workdeck's tmux.")
        #expect(failure(runner.checkSession("c1")) == nil)
        rig.launcher.status = 3
        #expect(runner.attach(name: "c1") == .success(3))
        #expect(rig.launcher.launched == [rig.attachArguments("c1")])
        #expect(rig.timeline.events == ["tmux list-panes", "tmux list-panes", "output " + TmuxRunner.detachLine, "launch"])

        rig.tmux.sessions = nil
        #expect(failure(runner.checkSession("c1")) == .noSession("c1"))
    }

    /// The client that could not be started is not an exit code.
    @Test func aClientThatDidNotStartIsAnError() throws {
        let rig = try Rig()
        rig.launcher.status = nil
        #expect(rig.runner().attach(name: "c1") == .failure(.clientNotStarted))
        #expect(TmuxRunError.clientNotStarted.message == "Couldn't start tmux.")
    }

    /// Review focus 2: an ID that is not a safe session name never reaches tmux.
    @Test func unsafeNamesNeverReachTmux() throws {
        let rig = try Rig()
        rig.tmux.sessions = ["a.b"]
        let runner = rig.runner()
        #expect(runner.open(chatID: "a.b", directory: folder, command: ["/bin/zsh"]) == .failure(.notStarted))
        #expect(runner.open(chatID: "a:b", directory: folder, command: ["/bin/zsh"]) == .failure(.notStarted))
        #expect(runner.openNewChat(id: "a b", in: folder, target: main) == .failure(.launch(.unsafeID)))
        #expect(failure(runner.checkSession("a.b")) == .noSession("a.b"))
        #expect(failure(runner.checkSession("x; rm -rf ~")) == .noSession("x; rm -rf ~"))
        #expect(runner.attach(name: "a.b") == .failure(.noSession("a.b")))
        #expect(TmuxRunError.noSession("x\u{1B}[2J").message == "No chat \"x[2J\" is in Workdeck's tmux.")
        #expect(rig.tmux.calls.isEmpty)
        #expect(rig.timeline.events.isEmpty)
    }

    /// `workdeck attach X`: the session running the live session with chat ID X (after `/clear` its tmux name is the
    /// old ID), else the session named X, else none.
    @Test func attachFindsAChatIDOrASessionName() throws {
        let rig = try Rig()
        rig.tmux.sessions = ["old-id", "c2"]
        rig.tmux.panePIDs = ["old-id": 500, "c2": 600]
        let runner = rig.runner()
        var cleared = ClaudeSession(id: "new-id", status: .idle, since: fixedNow, lastEventAt: fixedNow)
        cleared.pid = 501
        let parents: [Int32: Int32] = [501: 500]
        func target(_ value: String) -> Result<String, TmuxRunError> {
            runner.session(for: value, live: [cleared], parentPID: { parents[$0] })
        }
        #expect(target("new-id") == .success("old-id"))
        #expect(target("c2") == .success("c2"))
        #expect(target("old-id") == .success("old-id"))
        #expect(target("c3") == .failure(.noSession("c3")))
        #expect(target("a.b") == .failure(.noSession("a.b")))

        // The old chat continued in Terminal: its ID names the tmux session that now runs the cleared conversation,
        // so the name is no answer while the chat is live; the Live note is.
        var inTerminal = ClaudeSession(id: "old-id", status: .idle, since: fixedNow, lastEventAt: fixedNow)
        inTerminal.pid = 900
        inTerminal.cwd = "/Users/x/api-server"
        inTerminal.termProgram = "Apple_Terminal"
        let note = "api-server runs in Terminal on this Mac and can't be attached from here.\n"
            + "Its chat can be continued, but not while it is open there."
        #expect(runner.session(for: "old-id", live: [cleared, inTerminal], parentPID: { parents[$0] })
            == .failure(.runsElsewhere(note)))
        #expect(TmuxRunError.runsElsewhere(note).message == note)
        // Live in tmux and elsewhere at once: the tmux session running it.
        var inTmux = inTerminal
        inTmux.pid = 600
        #expect(runner.session(for: "old-id", live: [inTerminal, inTmux], parentPID: { parents[$0] }) == .success("c2"))

        // No server: a chat live elsewhere still gets the Live note, a name nothing.
        rig.tmux.sessions = nil
        #expect(runner.session(for: "old-id", live: [inTerminal], parentPID: { parents[$0] }) == .failure(.runsElsewhere(note)))
        #expect(target("new-id") == .failure(.runsElsewhere(InteractiveModel.note(for: cleared))))
        #expect(target("c2") == .failure(.noSession("c2")))
    }

    /// A chat's pane split from tmux's mouse menu: the chat is found in its pane whichever pane is active.
    @Test func attachFindsAChatInASplitSession() throws {
        let rig = try Rig()
        rig.tmux.sessions = ["chat", "other"]
        rig.tmux.panePIDs = ["chat": 500, "other": 600]
        rig.tmux.morePanes = ["chat": [510]]
        var live = ClaudeSession(id: "chat-id", status: .idle, since: fixedNow, lastEventAt: fixedNow)
        live.pid = 511
        let parents: [Int32: Int32] = [511: 510]
        #expect(rig.runner().session(for: "chat-id", live: [live], parentPID: { parents[$0] }) == .success("chat"))
        #expect(rig.runner().sessions() == [
            TmuxSession(name: "chat", panePID: 500), TmuxSession(name: "chat", panePID: 510),
            TmuxSession(name: "other", panePID: 600),
        ])
    }

    /// Through real child processes: the sessions with their panes' processes, or `nil` without a server or a binary
    /// that runs. An idle server (tmux 3.8a answers `list-panes -a` with "no current target") lists `nil` too: the
    /// command finds no session there either way.
    @Test func sessionsAreTheServersOrNilWithoutOne() throws {
        let rig = try Rig(script: true)
        rig.tmux.sessions = nil
        #expect(rig.runner().sessions() == nil)
        #expect(TmuxSessions.panes(tmux: rig.tmux.binary) == nil)
        rig.tmux.sessions = []
        #expect(rig.runner().sessions() == nil)
        rig.tmux.sessions = ["c1", "4f1e2d"]
        rig.tmux.panePIDs = ["c1": 4242]
        rig.tmux.morePanes = ["c1": [4343]]
        #expect(TmuxSessions.panes(tmux: rig.tmux.binary) == [
            TmuxSession(name: "c1", panePID: 4242), TmuxSession(name: "c1", panePID: 4343), TmuxSession(name: "4f1e2d"),
        ])
        #expect(rig.tmux.calls.allSatisfy { $0 == ["-N", "-u", "-L", "workdeck", "list-panes", "-a", "-F", "#{session_name}\t#{pane_pid}"] })
        #expect(TmuxSessions.panes(tmux: rig.tmux.binary.deletingLastPathComponent().appending(path: "missing")) == nil)
    }

    /// The session is found by the chat's process on a listing made then, and ended by its exact name.
    @Test func endingLooksAgainFirst() async throws {
        let rig = try Rig()
        let end = ChatEnd(chat: "chat", session: "chat", process: 501, state: .idle, isShared: false)
        var session = ClaudeSession(id: "chat", status: .idle, since: fixedNow, lastEventAt: fixedNow)
        session.pid = 501
        var live = [session]
        func result() async -> TmuxRunner.EndResult {
            await rig.runner().end(end, live: { live }, parentPID: { [501: 500, 500: 1][$0] })
        }
        rig.tmux.sessions = ["renamed", "chat"]
        rig.tmux.panePIDs = ["renamed": 500, "chat": 600]
        #expect(await result() == .ended(session: "renamed"))
        #expect(rig.tmux.calls.last == ["-N", "-u", "-L", "workdeck", "kill-session", "-t", "=renamed"])
        let ends = rig.tmux.commands.count { $0 == "kill-session" }
        // tmux would read this name as a window of another session.
        rig.tmux.sessions = ["chat:1"]
        rig.tmux.panePIDs = ["chat:1": 500]
        #expect(await result() == .notEnded("tmux could not end the chat."))
        rig.tmux.listingTimesOut = true
        #expect(await result() == .notEnded("tmux could not end the chat."))
        rig.tmux.listingTimesOut = false
        rig.tmux.sessions = ["chat"]
        #expect(await result() == .notEnded("The chat is no longer in that terminal."))
        live = []
        #expect(await result() == .hadEnded)
        #expect(rig.tmux.commands.count { $0 == "kill-session" } == ends && rig.timeline.events.allSatisfy { $0.hasPrefix("tmux") })
    }
}
