import Foundation
import Testing
@testable import Workdeck

/// The runner with a fake tmux script, a fake app link and a launcher that starts nothing.
@MainActor
struct TmuxRunnerTests {
    let tmux: FakeTmux
    let timeline: TmuxTimeline
    let link: FakeAppLinking
    let launcher: TimelineLauncher
    /// A folder and a command with spaces and quotes: each stays one argument.
    let folder = URL(filePath: "/Users/test/Projects/My 'App'")
    let command = ShellCommand.loginShellArguments(running: "cd '/Users/test/Projects/My '\\''App'\\''' && claude --resume c1")

    init() throws {
        tmux = try FakeTmux()
        timeline = TmuxTimeline(tmux: tmux)
        link = FakeAppLinking(timeline: timeline)
        launcher = TimelineLauncher(timeline: timeline)
    }

    private func runner() -> TmuxRunner {
        TmuxRunner(tmux: tmux.binary, client: link, launcher: launcher, size: (columns: 120, rows: 40)) { [timeline] line in
            timeline.record("output " + line)
        }
    }

    private func attachArguments(_ name: String) -> [String] {
        ["/usr/bin/env", "-u", "TMUX", "-u", "TMUX_TMPDIR", tmux.binary.path, "-N", "-u", "-L", "workdeck",
         "attach-session", "-t", "=" + name]
    }

    @Test func startCreatesTheSessionThenAttaches() {
        tmux.sessions = ["other"]
        #expect(runner().start(name: "c1", directory: folder, command: command) == .success(0))
        #expect(timeline.events == [
            "ensure-app", "start-tmux", "tmux list-sessions", "tmux new-session",
            "output " + TmuxRunner.detachLine, "launch",
        ])
        #expect(tmux.calls.last == ["-N", "-u", "-L", "workdeck", "new-session", "-d", "-s", "c1", "-c", folder.path,
                                    "-x", "120", "-y", "40", "--"] + command)
        #expect(command.prefix(2) == ["/bin/zsh", "-c"])
        #expect(launcher.launched == [attachArguments("c1")])
        #expect(TmuxRunner.detachLine == " Detach with Ctrl-\\ : the chat keeps running and stays in Live.")
    }

    @Test func startAttachesWhenTheSessionRunsAlready() {
        tmux.sessions = ["c1", "other"]
        #expect(runner().start(name: "c1", directory: folder, command: command) == .success(0))
        #expect(timeline.events == ["ensure-app", "start-tmux", "tmux list-sessions", "output " + TmuxRunner.detachLine, "launch"])
        #expect(!tmux.commands.contains("new-session"))
        #expect(launcher.launched == [attachArguments("c1")])
    }

    /// Review focus 1: a launch whose app link fails runs no tmux at all.
    @Test func launchWithoutTheAppRunsNoTmux() {
        tmux.sessions = []
        link.ensured = .failure(.nobodyLoggedIn)
        let result = runner().start(name: "c1", directory: folder, command: command)
        #expect(result == .failure(.app(.nobodyLoggedIn)))
        if case .failure(let error) = result {
            #expect(error.message == "Workdeck's chats need someone logged in at this Mac's screen (or automatic login).")
        }
        #expect(timeline.events == ["ensure-app"])
        #expect(tmux.calls.isEmpty)
        #expect(launcher.launched.isEmpty)
    }

    /// The app answers, but its tmux does not start (or it does not answer): no tmux call either.
    @Test func aServerThatDidNotStartRunsNoTmux() {
        tmux.sessions = []
        link.answer = .success(AppLinkResponse(error: "Couldn't start Workdeck's tmux."))
        #expect(runner().start(name: "c1", directory: folder, command: command) == .failure(.app(.failed("Couldn't start Workdeck's tmux."))))
        link.answer = .failure(.failed("Workdeck didn't answer in time."))
        #expect(runner().start(name: "c1", directory: folder, command: command) == .failure(.app(.failed("Workdeck didn't answer in time."))))
        #expect(timeline.events == ["ensure-app", "start-tmux", "ensure-app", "start-tmux"])
        #expect(launcher.launched.isEmpty)
    }

    @Test func aFailedNewSessionAttachesNothing() {
        tmux.sessions = []
        tmux.failsNewSession = true
        let result = runner().start(name: "c1", directory: folder, command: command)
        #expect(result == .failure(.notStarted))
        #expect(TmuxRunError.notStarted.message == "Couldn't start the chat in Workdeck's tmux.")
        #expect(timeline.events == ["ensure-app", "start-tmux", "tmux list-sessions", "tmux new-session"])
        #expect(launcher.launched.isEmpty)
    }

    @Test func attachNeedsARunningSession() {
        tmux.sessions = ["c1"]
        #expect(runner().attach(name: "c2") == .failure(.noSession("c2")))
        #expect(TmuxRunError.noSession("c2").message == "No chat \"c2\" is in Workdeck's tmux.")
        #expect(launcher.launched.isEmpty)

        launcher.status = 3
        #expect(runner().attach(name: "c1") == .success(3))
        #expect(launcher.launched == [attachArguments("c1")])
        // Attaching never asks the app: a session that runs has its server.
        #expect(timeline.events == ["tmux list-sessions", "tmux list-sessions", "output " + TmuxRunner.detachLine, "launch"])

        tmux.sessions = nil
        #expect(runner().attach(name: "c1") == .failure(.noSession("c1")))
    }

    /// The client that could not be started is not an exit code.
    @Test func aClientThatDidNotStartIsAnError() {
        tmux.sessions = ["c1"]
        launcher.status = nil
        #expect(runner().attach(name: "c1") == .failure(.clientNotStarted))
        #expect(runner().start(name: "c1", directory: folder, command: command) == .failure(.clientNotStarted))
    }

    /// Review focus 2: an ID that is not a safe session name never reaches tmux.
    @Test func unsafeNamesNeverReachTmux() {
        tmux.sessions = ["a.b"]
        #expect(runner().start(name: "a.b", directory: folder, command: command) == .failure(.notStarted))
        #expect(runner().start(name: "a:b", directory: folder, command: command) == .failure(.notStarted))
        #expect(runner().attach(name: "a.b") == .failure(.noSession("a.b")))
        #expect(runner().attach(name: "x; rm -rf ~") == .failure(.noSession("x; rm -rf ~")))
        #expect(TmuxRunError.noSession("x\u{1B}[2J").message == "No chat \"x[2J\" is in Workdeck's tmux.")
        #expect(tmux.calls.isEmpty)
        #expect(timeline.events.isEmpty)
    }

    @Test func sessionsAreTheServersNamesOrNilWithoutOne() {
        tmux.sessions = nil
        #expect(runner().sessions() == nil)
        #expect(TmuxRunner.sessions(tmux: tmux.binary) == nil)
        tmux.sessions = []
        #expect(runner().sessions() == [])
        tmux.sessions = ["c1", "4f1e2d"]
        #expect(TmuxRunner.sessions(tmux: tmux.binary) == ["c1", "4f1e2d"])
        #expect(tmux.calls.allSatisfy { $0 == ["-N", "-u", "-L", "workdeck", "list-sessions", "-F", "#{session_name}"] })
        // A binary that cannot run lists nothing.
        #expect(TmuxRunner.sessions(tmux: tmux.folder.appending(path: "missing")) == nil)
    }
}
