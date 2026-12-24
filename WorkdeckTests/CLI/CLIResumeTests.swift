import Foundation
import Testing
@testable import Workdeck

@MainActor
private final class RecordingLauncher: ClaudeLaunching {
    var launched: [[String]] = []
    var status: Int32? = 0

    func run(_ arguments: [String]) -> Int32? {
        launched.append(arguments)
        return status
    }
}

@MainActor
struct CLIResumeTests {
    let environment = CLIEnvironment.test()
    private let launcher = RecordingLauncher()
    var home: URL { environment.home }
    var project: URL { home.appending(path: "project") }
    var work: ClaudeInstance { .extra(named: "work", home: home) }

    init() throws {
        _ = try ClaudeInstanceStore(defaults: environment.appDefaults, home: home).add("work")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try writeTranscript("c1", in: .main(home: home))
    }

    private func writeTranscript(_ id: String, in instance: ClaudeInstance, age: TimeInterval = 60) throws {
        let url = instance.projectsDirectory.appending(path: "-project/\(id).jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let user = String(data: try JSONSerialization.data(withJSONObject: ["type": "user", "cwd": project.path]), encoding: .utf8)!
        try (user + "\n" + #"{"type":"ai-title","aiTitle":"Secret plan"}"# + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: fixedNow.addingTimeInterval(-age)], ofItemAtPath: url.path)
    }

    /// A live session of the chat `id` whose `claude` is the process `pid`.
    /// `resumed`: it has had no prompt since.
    private func openElsewhere(_ id: String = "c1", pid: Int32 = 21, resumed: Bool = false) {
        let liveness = environment.liveness as! FakeLiveness
        writeSessionEvent(hookEvent(.sessionStart, at: -60, session: id) {
            $0.pid = pid
            $0.cwd = project.path
            if resumed { $0.source = "resume" }
        }, to: environment.sessionsDirectory)
        liveness.startTimes[pid] = fixedNow.addingTimeInterval(-3600)
    }

    private func resume(_ id: String, as account: String? = nil, force: Bool = false) async -> CLIResult {
        await CLIResume.resume(id: id, account: account, force: force, environment: environment, launcher: launcher)
    }

    @Test func unknownChat() async {
        let result = await resume("x")
        #expect(result.err == "No chat with ID \"x\".\n")
        #expect(result.code == 1)
        #expect(launcher.launched.isEmpty)
    }

    @Test func unknownAccount() async {
        let result = await resume("c1", as: "nope")
        #expect(result.err == "No account named \"nope\". Accounts: main, work.\n")
        #expect(result.code == 1)
    }

    /// Every refusal naming an account goes through one helper: sanitized, with the accounts there are.
    @Test func noAccountIsSanitizedAndListsTheAccounts() {
        let instances = ClaudeInstanceStore(defaults: environment.appDefaults, home: home).instances
        #expect(CLIResult.noAccount("bad\u{1B}[2J\u{202E}name", in: instances)
            == CLIResult(out: "", err: "No account named \"bad[2Jname\". Accounts: main, work.\n", code: 1))
        #expect(CLIResult.unknownAccount("work", in: instances) == nil)
    }

    @Test func resumesWithTheOwnerAndReturnsClaudesStatus() async {
        launcher.status = 7
        let result = await resume("c1")
        #expect(result.code == 7)
        #expect(launcher.launched.count == 1)
        #expect(launcher.launched[0].last?.contains("c1") == true)
    }

    @Test func defaultAccountIsTheProjectsDefault() async throws {
        environment.appDefaults.set(["-project": "work"], forKey: ChatDefaultAccounts.key)
        let result = await resume("c1")
        #expect(result.code == 0)
        #expect(FileManager.default.fileExists(atPath: work.projectsDirectory.appending(path: "-project/c1.jsonl").path))
        #expect(ChatLinkStore(defaults: environment.appDefaults).links.count == 1)
    }

    @Test func asLinksIntoThatAccount() async {
        _ = await resume("c1", as: "work")
        #expect(FileManager.default.fileExists(atPath: work.projectsDirectory.appending(path: "-project/c1.jsonl").path))
    }

    /// Account names are lowercase, so `--as Work` is `work`; a refusal names the account as it was typed.
    @Test func asIgnoresCaseAndRefusalsKeepTheTypedName() async {
        _ = await resume("c1", as: "Work")
        #expect(FileManager.default.fileExists(atPath: work.projectsDirectory.appending(path: "-project/c1.jsonl").path))
        let result = await resume("c1", as: "Wrok")
        #expect(result.err == "No account named \"Wrok\". Accounts: main, work.\n")
    }

    @Test func linkConflictPrintsTheWindowsMessage() async throws {
        try writeTranscript("c1", in: work, age: 3600)
        let result = await resume("c1", as: "work")
        #expect(result.err == "work already has its own chat with this ID.\n")
        #expect(result.code == 1)
        #expect(launcher.launched.isEmpty)
    }

    @Test func missingFolderIsRefused() async throws {
        try FileManager.default.removeItem(at: project)
        let result = await resume("c1")
        #expect(result.err == "This chat's project folder no longer exists.\n")
        #expect(result.code == 1)
    }

    @Test func openChatIsRefusedWithTheIDWhenStderrIsNotATerminal() async {
        openElsewhere()
        let result = await resume("c1")
        #expect(result.err == "\"c1\" is open in another window on this Mac. Writing to it from two places corrupts it. Use --force to continue anyway.\n")
        #expect(result.code == 1)
        #expect(launcher.launched.isEmpty)
    }

    /// Continued a moment ago, here or by Control Room, and idle: it is not among the live sessions, and open all the same.
    @Test func aResumedChatWithoutAPromptIsOpen() async throws {
        openElsewhere(resumed: true)
        #expect(CLISessions.live(in: environment).isEmpty, "the list stays as it is")
        let refused = await resume("c1")
        #expect(refused.code == 1 && refused.err.hasSuffix("Use --force to continue anyway.\n"))
        #expect(launcher.launched.isEmpty)

        let run = try InTmux(environment)
        run.tmux.sessions = ["c1-2"]
        run.tmux.panePIDs = ["c1-2": 21]
        #expect(await run.resume("c1") == CLIResult(out: "", err: "", code: 0))
        let attached = await CLIRunner.run(["attach", "c1"], environment: run.environment, launcher: run.launcher,
                                           appLink: run.link, streams: run.timeline.streams)
        #expect(attached.code == 0)
        #expect(run.launcher.launched == [run.attachArguments("c1-2"), run.attachArguments("c1-2")])
        #expect(!run.tmux.commands.contains("new-session"))
    }

    @Test func openChatShowsTheTitleOnATerminal() async {
        var terminal = environment
        terminal.isErrorTerminal = true
        openElsewhere()
        let result = await CLIResume.resume(id: "c1", account: nil, force: false, environment: terminal, launcher: launcher)
        #expect(result.err.hasPrefix("\"Secret plan\" is open in "))
    }

    @Test func forceLaunchesAnOpenChat() async {
        openElsewhere()
        let result = await resume("c1", force: true)
        #expect(result.code == 0)
        #expect(launcher.launched.count == 1)
    }

    /// Not 127, which is `claude` missing from the login shell's `PATH`.
    @Test func aShellThatCouldNotStartExitsWithOne() async {
        launcher.status = nil
        let resumed = await resume("c1")
        #expect(resumed == CLIResult(out: "", err: "Could not start your login shell.\n", code: 1))
        let started = await CLIResume.new(folder: project.path, account: nil, environment: environment, launcher: launcher)
        #expect(started == CLIResult(out: "", err: "Could not start your login shell.\n", code: 1))
        #expect(launcher.launched.count == 2)
    }

    @Test func newWithAMissingFolder() async {
        let result = await CLIResume.new(folder: "/nowhere/here", account: nil, environment: environment, launcher: launcher)
        #expect(result.err == "No folder at \"/nowhere/here\".\n")
        #expect(result.code == 1)
        #expect(launcher.launched.isEmpty)
    }

    @Test func newUsesMainWithoutHistory() async throws {
        let empty = home.appending(path: "empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let result = await CLIResume.new(folder: empty.path, account: nil, environment: environment, launcher: launcher)
        #expect(result.code == 0)
        #expect(launcher.launched.count == 1)
        #expect(!launcher.launched[0].joined(separator: " ").contains("CLAUDE_CONFIG_DIR"))
    }

    @Test func newUsesTheProjectsDefaultAccount() async {
        environment.appDefaults.set(["-project": "work"], forKey: ChatDefaultAccounts.key)
        let result = await CLIResume.new(folder: project.path, account: nil, environment: environment, launcher: launcher)
        #expect(result.code == 0)
        #expect(launcher.launched[0].joined(separator: " ").contains(work.directory.path))
    }

    /// The folder given through a symbolic link finds the project's chats, recorded with the real path.
    @Test func newFindsTheDefaultAccountThroughASymbolicLink() async throws {
        environment.appDefaults.set(["-project": "work"], forKey: ChatDefaultAccounts.key)
        let link = home.appending(path: "shortcut")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: project)
        let result = await CLIResume.new(folder: link.path, account: nil, environment: environment, launcher: launcher)
        #expect(result.code == 0)
        #expect(launcher.launched[0].joined(separator: " ").contains(work.directory.path))
    }

    /// Set in Control Room for a repository no chat ran in yet: kept by the name Claude Code will give it.
    @Test func newFindsTheDefaultAccountOfAFolderNoChatRanIn() async throws {
        let folder = home.appending(path: "other")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        environment.appDefaults.set([ChatDefaultAccounts.projectDirectoryName(of: folder, in: []): "work"], forKey: ChatDefaultAccounts.key)
        let result = await CLIResume.new(folder: folder.path, account: nil, environment: environment, launcher: launcher)
        #expect(result.code == 0)
        #expect(launcher.launched[0].joined(separator: " ").contains(work.directory.path))
    }

    @Test func resumeOverSSHWithoutTmuxRefuses() async {
        var ssh = environment
        ssh.isSSH = true
        let message = "tmux is not installed. Over SSH a chat needs Workdeck's tmux to reach Claude Code's login: brew install tmux, or pass --here after security unlock-keychain.\n"
        let resumed = await CLIResume.resume(id: "c1", account: nil, force: false, environment: ssh, launcher: launcher)
        #expect(resumed == CLIResult(out: "", err: message, code: 1))
        let started = await CLIResume.new(folder: project.path, account: nil, environment: ssh, launcher: launcher)
        #expect(started == CLIResult(out: "", err: message, code: 1))
        #expect(launcher.launched.isEmpty)

        // `--here` goes on, with the warning.
        var errors = ""
        let streams = CLIStreams(out: { _ in }, err: { errors += $0 })
        let here = await CLIResume.resume(id: "c1", account: nil, force: false, here: true, environment: ssh,
                                          launcher: launcher, streams: streams)
        #expect(here.code == 0)
        #expect(errors == CLIResume.sshWarning + "\n")
        #expect(launcher.launched.count == 1)
    }

    @Test func resumeAtTheMacWithoutTmuxRunsHere() async {
        let resumed = await resume("c1")
        #expect(resumed.code == 0)
        let started = await CLIResume.new(folder: project.path, account: nil, environment: environment, launcher: launcher)
        #expect(started.code == 0)
        #expect(launcher.launched.count == 2)
    }

    // MARK: Workdeck's tmux

    /// Runs `resume`, `new` or `attach` with the fake tmux installed, a fake app link and a launcher in the timeline.
    @MainActor
    struct InTmux {
        let tmux: FakeTmux
        let timeline: TmuxTimeline
        let link: FakeAppLinking
        let launcher: TimelineLauncher
        var environment: CLIEnvironment

        init(_ environment: CLIEnvironment) throws {
            tmux = try FakeTmux()
            timeline = TmuxTimeline(tmux: tmux)
            link = FakeAppLinking(timeline: timeline)
            launcher = TimelineLauncher(timeline: timeline)
            self.environment = environment
            self.environment.tmux = tmux.binary
            self.environment.tmuxCall = tmux.call
        }

        func resume(_ id: String, as account: String? = nil, force: Bool = false, here: Bool = false) async -> CLIResult {
            await CLIResume.resume(id: id, account: account, force: force, here: here, environment: environment,
                                   launcher: launcher, appLink: link, streams: timeline.streams)
        }

        func new(_ folder: URL) async -> CLIResult {
            await CLIResume.new(folder: folder.path, account: nil, environment: environment, launcher: launcher,
                                appLink: link, streams: timeline.streams)
        }

        func attachArguments(_ name: String) -> [String] {
            WorkdeckTmux.clientArguments(tmux.binary, WorkdeckTmux.attach(name: name))
        }
    }

    @Test func resumeInTmuxByDefault() async throws {
        let run = try InTmux(environment)
        run.tmux.sessions = []
        run.launcher.status = 0
        let result = await run.resume("c1")
        #expect(result == CLIResult(out: "", err: "", code: 0))
        // No live session: tmux is listed only to name the new session.
        #expect(run.timeline.events == [
            "ensure-app", "start-tmux", "tmux list-panes", "tmux new-session",
            "out " + TmuxRunner.detachLine + "\n", "launch",
        ])
        let command = ShellCommand.loginShellArguments(running: try #require(ShellCommand.claude(.main(home: home), in: project,
                                                                                                  resuming: "c1", trueColorInTmux: true)))
        // The size is this terminal's, whatever runs the tests.
        let created = try #require(run.tmux.calls.last)
        #expect(Array(created.prefix(11)) == ["-N", "-u", "-L", "workdeck", "new-session", "-d", "-E", "-s", "c1", "-c", project.path])
        #expect(Array(created.drop(while: { $0 != "--" }).dropFirst()) == ["/usr/bin/env", "COLORTERM=truecolor"] + command)
        #expect(run.launcher.launched == [run.attachArguments("c1")])
    }

    // MARK: A chat Workdeck starts at this moment

    private var locks: ChatStartLocks { ChatStartLocks(supportDirectory: environment.paths.supportDirectory) }

    private func isStarted(_ id: String = "c1") -> Bool { locks.take(id).isBusy }

    /// Control Room continues the chat, and its `claude` has not told of itself: a second one beside it would write the same
    /// transcript. Once it has, the terminal goes to that one.
    @Test func resumeWaitsForTheChatWorkdeckStarts() async throws {
        var run = try InTmux(environment)
        run.tmux.sessions = ["c1"]
        run.tmux.panePIDs = ["c1": 21]
        let lock = try #require(locks.take("c1").lock)
        var waits = 0
        run.environment.sleep = { _ in
            waits += 1
            if waits == 3 {
                openElsewhere(resumed: true)
                lock.release()
            }
        }
        #expect(await run.resume("c1") == CLIResult(out: "", err: "", code: 0))
        #expect(waits == 3)
        #expect(run.launcher.launched == [run.attachArguments("c1")])
        #expect(!run.tmux.calls.contains { $0.contains("new-session") })
        #expect(!isStarted())
    }

    /// On a terminal, once.
    @Test func resumeSaysThatItWaits() async throws {
        var run = try InTmux(environment)
        run.tmux.sessions = []
        for isTerminal in [true, false] {
            run.environment.isErrorTerminal = isTerminal
            let lock = try #require(locks.take("c1").lock)
            var waits = 0
            run.environment.sleep = { _ in
                waits += 1
                if waits == 2 { lock.release() }
            }
            let before = run.timeline.events.count
            #expect(await run.resume("c1").code == 0)
            let said = run.timeline.events.dropFirst(before).filter { $0 == "err Workdeck is opening this chat…\n" }
            #expect(said.count == (isTerminal ? 1 : 0))
        }
    }

    /// It never started, or its hooks report nothing: `resume` gives up, unless it is told to go on anyway.
    @Test func resumeDoesNotWaitForEver() async throws {
        var run = try InTmux(environment)
        run.tmux.sessions = []
        let lock = try #require(locks.take("c1").lock)
        defer { lock.release() }
        var waited = Duration.zero
        run.environment.sleep = { waited += $0 }
        let refused = await run.resume("c1")
        #expect(refused.code == 1)
        #expect(refused.err == "\"c1\" is still being opened in Workdeck. Try again in a moment, or use --force to continue anyway.\n")
        #expect(waited == ChatStartTurn.longestWait && run.launcher.launched.isEmpty)

        waited = .zero
        #expect(await run.resume("c1", force: true).code == 0)
        #expect(waited == .zero && run.launcher.launched.count == 1)
        #expect(isStarted(), "the other's lock is not taken away")
    }

    /// In tmux the chat's session shows Control Room that it may run, so the lock goes before the terminal is handed over, for
    /// hours perhaps; `claude` in this terminal shows only once it has told of itself.
    @Test func resumeHoldsTheChatWhileItStartsIt() async throws {
        let run = try InTmux(environment)
        run.tmux.sessions = []
        var held: [Bool] = []
        run.tmux.onCall = { [locks] arguments in
            guard arguments.contains("new-session") else { return }
            MainActor.assumeIsolated { held.append(locks.take("c1").isBusy) }
        }
        run.launcher.whileRunning = { held.append(isStarted()) }
        #expect(await run.resume("c1").code == 0)
        #expect(held == [true, false])
        #expect(await run.resume("c1", here: true).code == 0)
        #expect(held == [true, false, true])
        #expect(!isStarted(), "`claude` ended")
    }

    /// `resume` and `new` in Workdeck's tmux tell `claude` to use true color; with `--here` they do not.
    @Test func resumeAndNewInTmuxUseTrueColorAndHereDoesNot() async throws {
        let run = try InTmux(environment)
        run.tmux.sessions = []
        #expect(await run.resume("c1").code == 0)
        let resumed = try #require(run.tmux.calls.last)
        #expect(try #require(resumed.last).contains("CLAUDE_CODE_TMUX_TRUECOLOR=1 claude --resume c1"))
        #expect(await run.new(project).code == 0)
        let started = try #require(run.tmux.calls.last)
        #expect(Array(started.drop(while: { $0 != "--" }).dropFirst().prefix(3)) == ["/usr/bin/env", "COLORTERM=truecolor", "/bin/zsh"])
        #expect(try #require(started.last).contains("CLAUDE_CODE_TMUX_TRUECOLOR=1 claude --session-id "))

        let calls = run.tmux.calls.count
        _ = await run.resume("c1", here: true)
        _ = await CLIResume.new(folder: project.path, account: nil, here: true, environment: run.environment,
                                launcher: run.launcher, appLink: run.link, streams: run.timeline.streams)
        #expect(run.tmux.calls.count == calls)
        let here = Array(run.launcher.launched.suffix(2))
        #expect(here.count == 2 && here.allSatisfy { $0[0] == "/bin/zsh" && !$0[2].contains("CLAUDE_CODE_TMUX_TRUECOLOR") })
    }

    /// `--here` with `SSH_CONNECTION` set: the warning on stderr first, then `claude` here, tmux untouched.
    @Test func resumeHereOverSSHWarnsFirst() async throws {
        var run = try InTmux(environment)
        run.environment.isSSH = true
        run.launcher.status = 4
        let result = await run.resume("c1", here: true)
        #expect(result.code == 4)
        #expect(run.timeline.events == ["err Over SSH, Claude Code can't reach its login unless you run security unlock-keychain first.\n", "launch"])
        let command = ShellCommand.loginShellArguments(running: try #require(ShellCommand.claude(.main(home: home), in: project, resuming: "c1")))
        #expect(run.launcher.launched == [command])

        // At the Mac, no warning.
        run.environment.isSSH = false
        _ = await run.resume("c1", here: true)
        #expect(run.timeline.events.filter { $0.hasPrefix("err ") }.count == 1)
    }

    /// A chat with a live session that runs in Workdeck's tmux is attached to: no new session, no `--force`.
    @Test func resumeAttachesWhenTheChatIsInWorkdecksTmux() async throws {
        openElsewhere()
        let run = try InTmux(environment)
        run.tmux.sessions = ["c1"]
        run.tmux.panePIDs = ["c1": 21]
        run.launcher.status = 0
        let result = await run.resume("c1")
        #expect(result == CLIResult(out: "", err: "", code: 0))
        // Listed once.
        #expect(run.timeline.events == ["tmux list-panes", "out " + TmuxRunner.detachLine + "\n", "launch"])
        #expect(run.launcher.launched == [run.attachArguments("c1")])
        #expect(!run.tmux.commands.contains("new-session"))
    }

    /// Live in Terminal and in Workdeck's tmux at once, the Terminal one listed first: resume attaches to the tmux one.
    /// The session store keeps one session per ID, so the second comes from the Codex folder, which is read too.
    @Test func resumeAttachesWhenAnyLiveSessionOfTheChatIsInTmux() async throws {
        let liveness = environment.liveness as! FakeLiveness
        writeSessionEvent(hookEvent(.sessionStart, at: -30, session: "c1") { $0.pid = 21; $0.cwd = project.path },
                          to: environment.sessionsDirectory)
        writeSessionEvent(hookEvent(.sessionStart, at: -60, session: "c1") { $0.pid = 30; $0.cwd = project.path },
                          to: environment.codexSessionsDirectory)
        liveness.startTimes[21] = fixedNow.addingTimeInterval(-3600)
        liveness.startTimes[30] = fixedNow.addingTimeInterval(-3600)
        #expect(CLISessions.live(in: environment).map(\.pid) == [21, 30])
        let run = try InTmux(environment)
        run.tmux.sessions = ["c1"]
        run.tmux.panePIDs = ["c1": 30]
        #expect(await run.resume("c1") == CLIResult(out: "", err: "", code: 0))
        #expect(run.launcher.launched == [run.attachArguments("c1")])
        #expect(!run.tmux.commands.contains("new-session"))

        // Not in tmux after all: refused without `--force`.
        run.tmux.panePIDs = ["c1": 40]
        let refused = await run.resume("c1")
        #expect(refused.code == 1)
        #expect(refused.err.contains("Use --force to continue anyway."))
        #expect(run.launcher.launched.count == 1)
    }

    /// After `/clear` the live session has a new ID while its tmux session keeps the old name: resuming the new ID
    /// attaches there, its `claude` being a child of the pane's shell.
    @Test func resumeAttachesByProcessAfterClear() async throws {
        openElsewhere("c2", pid: 31)
        var run = try InTmux(environment)
        run.environment.parentPID = { $0 == 31 ? 30 : nil }
        run.tmux.sessions = ["c1"]
        run.tmux.panePIDs = ["c1": 30]
        let result = await run.resume("c2")
        #expect(result == CLIResult(out: "", err: "", code: 0))
        #expect(run.launcher.launched == [run.attachArguments("c1")])
        #expect(!run.tmux.commands.contains("new-session"))
    }

    /// A session named by the chat's ID that runs another conversation (after `/clear`) is never joined: the chat
    /// gets `<id>-2`.
    @Test func resumeStartsANewSessionWhenTheNameRunsAnotherChat() async throws {
        let run = try InTmux(environment)
        run.tmux.sessions = ["c1"]
        run.tmux.panePIDs = ["c1": 30]
        let result = await run.resume("c1")
        #expect(result == CLIResult(out: "", err: "", code: 0))
        #expect(Array(try #require(run.tmux.calls.last).prefix(9)) == ["-N", "-u", "-L", "workdeck", "new-session", "-d", "-E", "-s", "c1-2"])
        #expect(run.launcher.launched == [run.attachArguments("c1-2")])

        // Open in another window: still refused without `--force`, then a session of its own.
        openElsewhere()
        #expect(await run.resume("c1").code == 1)
        _ = await run.resume("c1", force: true)
        #expect(run.launcher.launched.last == run.attachArguments("c1-2"))
    }

    /// Open elsewhere, `--force`: a session of its own in Workdeck's tmux, attached.
    @Test func forceStartsAnOpenChatInTmux() async throws {
        openElsewhere()
        let run = try InTmux(environment)
        run.tmux.sessions = ["other"]
        let result = await run.resume("c1", force: true)
        #expect(result == CLIResult(out: "", err: "", code: 0))
        #expect(run.tmux.commands == ["list-panes", "list-panes", "new-session"])
        #expect(run.launcher.launched == [run.attachArguments("c1")])
    }

    /// While the app starts, stderr says so whatever it is; the chat's start only on a terminal.
    @Test func resumeAndNewSayWhatTheyWaitFor() async throws {
        var run = try InTmux(environment)
        run.tmux.sessions = []
        run.link.startsApp = true
        _ = await run.resume("c1")
        #expect(run.timeline.events.prefix(3) == ["ensure-app", "err Starting Workdeck on this Mac…\n", "start-tmux"])

        run.environment.isErrorTerminal = true
        run.link.startsApp = false
        _ = await run.new(project)
        let events = run.timeline.events
        let start = try #require(events.lastIndex(of: "ensure-app"))
        #expect(Array(events[start...].prefix(3)) == ["ensure-app", "err Starting the chat in Workdeck's tmux…\n", "start-tmux"])
    }

    /// The tmux client's status is the exit code, an error's too.
    @Test func theTmuxClientsStatusIsTheExitCode() async throws {
        openElsewhere()
        let run = try InTmux(environment)
        run.tmux.sessions = ["c1"]
        run.tmux.panePIDs = ["c1": 21]
        run.launcher.status = 1
        #expect(await run.resume("c1") == CLIResult(out: "", err: "", code: 1))
        run.launcher.status = nil
        #expect(await run.resume("c1") == CLIResult(out: "", err: "Couldn't start tmux.\n", code: 1))
    }

    /// Open elsewhere and not in Workdeck's tmux: still refused without `--force`.
    @Test func openChatOutsideWorkdecksTmuxIsStillRefused() async throws {
        openElsewhere()
        let run = try InTmux(environment)
        run.tmux.sessions = ["other"]
        let result = await run.resume("c1")
        #expect(result.code == 1)
        #expect(result.err.hasSuffix("Use --force to continue anyway.\n"))
        #expect(run.launcher.launched.isEmpty)
    }

    @Test func newRunsInTmuxWithItsSessionID() async throws {
        let run = try InTmux(environment)
        run.tmux.sessions = []
        let result = await run.new(project)
        #expect(result.code == 0)
        let created = try #require(run.tmux.calls.last)
        #expect(created[4] == "new-session")
        let id = created[8]
        #expect(UUID(uuidString: id) != nil && id == id.lowercased())
        #expect(created.last?.contains("--session-id " + id) == true)
        #expect(run.launcher.launched == [run.attachArguments(id)])
    }

    /// The app refusing comes before the link into another account: nothing is linked or started.
    @Test func aFailedAppLinkExitsWithOneAndStartsNothing() async throws {
        let run = try InTmux(environment)
        run.tmux.sessions = []
        run.link.ensured = .failure(.nobodyLoggedIn)
        let result = await run.resume("c1", as: "work")
        #expect(result == CLIResult(out: "", err: "Workdeck's chats need someone logged in at this Mac's screen (or automatic login).\n", code: 1))
        #expect(run.timeline.events == ["ensure-app"])
        #expect(run.launcher.launched.isEmpty)
        #expect(ChatLinkStore(defaults: environment.appDefaults).links.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: work.projectsDirectory.appending(path: "-project/c1.jsonl").path))
    }

    @Test func attachCommand() async throws {
        let run = try InTmux(environment)
        run.tmux.sessions = ["c1"]
        run.launcher.status = 0
        let attached = await CLIRunner.run(["attach", "c1"], environment: run.environment, launcher: run.launcher,
                                           appLink: run.link, streams: run.timeline.streams)
        #expect(attached == CLIResult(out: "", err: "", code: 0))
        #expect(run.launcher.launched == [run.attachArguments("c1")])
        #expect(run.timeline.events.contains("out " + TmuxRunner.detachLine + "\n"))

        let unknown = await CLIRunner.run(["attach", "nope"], environment: run.environment, launcher: run.launcher,
                                          appLink: run.link, streams: run.timeline.streams)
        #expect(unknown == CLIResult(out: "", err: "No chat \"nope\" is in Workdeck's tmux.\n", code: 1))
        #expect(run.launcher.launched.count == 1)
    }

    /// By chat ID: the tmux session its live session runs in, whatever that session's name.
    @Test func attachByChatID() async throws {
        openElsewhere("c2", pid: 31)
        let run = try InTmux(environment)
        run.tmux.sessions = ["c1"]
        run.tmux.panePIDs = ["c1": 31]
        let attached = await CLIRunner.run(["attach", "c2"], environment: run.environment, launcher: run.launcher,
                                           appLink: run.link, streams: run.timeline.streams)
        #expect(attached.code == 0)
        #expect(run.launcher.launched == [run.attachArguments("c1")])
    }

    /// `--session`: that exact session, even while a live session with that chat ID runs outside tmux (the app's
    /// window after Continue Anyway, before the new `claude` has reported); a name not listed is refused.
    @Test func attachSessionTakesTheExactName() async throws {
        openElsewhere("c1", pid: 21)
        let run = try InTmux(environment)
        run.tmux.sessions = ["c1"]
        run.tmux.panePIDs = ["c1": 500]
        run.launcher.status = 0
        let byID = await CLIRunner.run(["attach", "c1"], environment: run.environment, launcher: run.launcher,
                                       appLink: run.link, streams: run.timeline.streams)
        #expect(byID.code == 1)
        #expect(run.launcher.launched.isEmpty)

        let attached = await CLIRunner.run(["attach", "--session", "c1"], environment: run.environment,
                                           launcher: run.launcher, appLink: run.link, streams: run.timeline.streams)
        #expect(attached == CLIResult(out: "", err: "", code: 0))
        #expect(run.launcher.launched == [run.attachArguments("c1")])

        for name in ["c1-2", "a.b"] {
            let refused = await CLIRunner.run(["attach", "--session", name], environment: run.environment,
                                              launcher: run.launcher, appLink: run.link, streams: run.timeline.streams)
            #expect(refused == CLIResult(out: "", err: "No chat \"\(name)\" is in Workdeck's tmux.\n", code: 1))
        }
        #expect(run.launcher.launched.count == 1)
        #expect(!run.timeline.events.contains("ensure-app"))
    }

    @Test func attachWithoutTmuxSaysSo() async {
        let result = await CLIRunner.run(["attach", "c1"], environment: environment, launcher: launcher, streams: CLIStreams(out: { _ in }, err: { _ in }))
        #expect(result == CLIResult(out: "", err: "tmux is not installed on this Mac.\n", code: 1))
        #expect(launcher.launched.isEmpty)
    }

    @Test func newAsOverridesAndChecksTheAccount() async {
        let unknown = await CLIResume.new(folder: project.path, account: "nope", environment: environment, launcher: launcher)
        #expect(unknown.err == "No account named \"nope\". Accounts: main, work.\n")
        let result = await CLIResume.new(folder: project.path, account: "work", environment: environment, launcher: launcher)
        #expect(result.code == 0)
        #expect(launcher.launched[0].joined(separator: " ").contains(work.directory.path))
    }

    // MARK: accounts turned off

    private func turnOffWork() throws {
        try ClaudeInstanceStore(defaults: environment.appDefaults, home: home).setOn("work", false)
    }

    @Test func resumeAsAnAccountOffFails() async throws {
        try turnOffWork()
        let result = await resume("c1", as: "work")
        #expect(result == CLIResult(out: "", err: "work is turned off. Turn it on in Workdeck's Settings or workdeck /settings.\n", code: 1))
        #expect(launcher.launched.isEmpty)
        // The name is matched without case.
        #expect(await resume("c1", as: "WORK").err == "work is turned off. Turn it on in Workdeck's Settings or workdeck /settings.\n")
    }

    /// An explicit account that is on is how a chat that only accounts off hold is continued; without it, it fails.
    @Test func resumeAsAnAccountOnContinuesAChatOnlyInAnAccountOff() async throws {
        try writeTranscript("c2", in: work)
        try turnOffWork()
        #expect(await resume("c2").code == 1)
        let result = await resume("c2", as: "main")
        #expect(result.code == 0)
        #expect(launcher.launched.count == 1)
    }

    @Test func newAsAnAccountOffFails() async throws {
        try turnOffWork()
        let result = await CLIResume.new(folder: project.path, account: "work", here: true, environment: environment, launcher: launcher)
        #expect(result == CLIResult(out: "", err: "work is turned off. Turn it on in Workdeck's Settings or workdeck /settings.\n", code: 1))
        #expect(launcher.launched.isEmpty)
    }

    @Test func resumeOfAChatOnlyInAnAccountOffFails() async throws {
        try writeTranscript("c2", in: work)
        try turnOffWork()
        let result = await resume("c2")
        #expect(result == CLIResult(out: "", err: "work is turned off. Turn it on in Workdeck's Settings or workdeck /settings.\n", code: 1))
        #expect(launcher.launched.isEmpty)
    }

    @Test func newWithoutAnAccountSkipsADefaultAccountThatIsOff() async throws {
        try writeTranscript("c3", in: work)
        environment.appDefaults.set(["-project": "work"], forKey: ChatDefaultAccounts.key)
        try turnOffWork()
        let result = await CLIResume.new(folder: project.path, account: nil, here: true, environment: environment, launcher: launcher)
        #expect(result.code == 0)
        #expect(launcher.launched.count == 1)
        #expect(!launcher.launched[0].joined(separator: " ").contains(".claude-work"))
    }
}
