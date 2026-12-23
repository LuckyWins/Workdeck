import Foundation
import Testing
@testable import Workdeck

/// `workdeck end ID [--yes]` (end chat spec), on a made-up tmux.
@MainActor
struct CLIEndTests {
    private var environment = CLIEnvironment.test()
    private let tmux: FakeTmux
    private let always = "Text typed in it and not sent is lost. The chat stays in Chats, and you can continue it.\n"

    init() throws {
        tmux = try FakeTmux()
        environment.tmux = tmux.binary
        environment.tmuxCall = tmux.call
        environment.parentPID = { [21: 20, 20: 1, 31: 30, 30: 1][$0] }
        tmux.sessions = ["c1", "other"]
        tmux.panePIDs = ["c1": 20, "other": 40]
        try writeTranscript("c1")
    }

    private func writeTranscript(_ id: String) throws {
        let url = ClaudeInstance.main(home: environment.home).projectsDirectory.appending(path: "-project/\(id).jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (#"{"type":"user","cwd":"/made-up/project"}"# + "\n" + #"{"type":"ai-title","aiTitle":"Secret plan"}"# + "\n")
            .write(to: url, atomically: true, encoding: .utf8)
    }

    private func open(_ id: String = "c1", pid: Int32 = 21, in program: String? = nil) {
        writeSessionEvent(hookEvent(.sessionStart, at: -60, session: id) {
            $0.pid = pid
            $0.termProgram = program
        }, to: environment.sessionsDirectory)
        writeSessionEvent(hookEvent(.userPromptSubmit, at: -50, session: id) { $0.pid = pid }, to: environment.sessionsDirectory)
        (environment.liveness as! FakeLiveness).startTimes[pid] = fixedNow.addingTimeInterval(-3600)
    }

    private func end(_ arguments: String...) async -> CLIResult {
        await CLIRunner.run(["end"] + arguments, environment: environment)
    }

    private var killed: [[String]] { tmux.calls.filter { $0.contains("kill-session") }.map { Array($0.dropFirst(4)) } }

    @Test mutating func withoutYesItOnlyTells() async {
        open()
        let piped = await end("c1")
        #expect(piped == CLIResult(out: "", err: "End this chat?\nIt is working. What it is doing stops. \(always)Run workdeck end c1 --yes to end it.\n", code: 1))
        environment.isErrorTerminal = true
        #expect(await end("c1").err.hasPrefix("End this chat?\nSecret plan\nIt is working."))
        #expect(killed.isEmpty)
        // Nothing is kept from starting it.
        #expect(ChatStartLocks(supportDirectory: environment.paths.supportDirectory).take("c1").lock != nil)
    }

    @Test func withYesItEndsTheChatsSession() async {
        // `/clear` left another name.
        tmux.sessions = ["old", "c1"]
        tmux.panePIDs = ["old": 20, "c1": 40]
        open()
        #expect(await end("c1", "--yes") == CLIResult(out: "", err: "", code: 0))
        #expect(killed == [["kill-session", "-t", "=old"]])
        #expect(ChatStartLocks(supportDirectory: environment.paths.supportDirectory).take("c1").lock != nil)
    }

    @Test mutating func aChatInTerminalIsNamedNotEnded() async {
        open(pid: 31, in: "Apple_Terminal")
        let elsewhere = CLIResult(out: "", err: "This chat is open in Terminal on this Mac. End it there.\n", code: 1)
        #expect(await end("c1", "--yes") == elsewhere)
        #expect(await end("c1") == elsewhere)
        // In a tmux of the user's own, whether Workdeck's runs something or nothing.
        open(pid: 31, in: "tmux")
        for sessions in [["other"], []] {
            tmux.sessions = sessions
            #expect(await end("c1", "--yes") == CLIResult(out: "", err: "This chat is open in another tmux on this Mac. End it there.\n", code: 1))
        }
        // No server, or one that hangs and refuses the call: it could be there.
        tmux.sessions = nil
        #expect(await end("c1", "--yes") == CLIResult(
            out: "", err: "This chat is open in tmux on this Mac. Workdeck's own did not answer, so it cannot tell which one. End it there.\n", code: 1
        ))
        open(pid: 31, in: "Apple_Terminal")
        // No server runs, or tmux is not installed.
        tmux.sessions = nil
        #expect(await end("c1", "--yes") == elsewhere)
        environment.tmux = nil
        #expect(await end("c1", "--yes") == elsewhere)
        #expect(killed.isEmpty)
    }

    @Test func aLockedChatIsLeftAlone() async throws {
        open()
        let lock = try #require(ChatStartLocks(supportDirectory: environment.paths.supportDirectory).take("c1").lock)
        let starting = CLIResult(out: "", err: "It is just starting. Try again in a moment.\n", code: 1)
        #expect(await end("c1", "--yes") == starting)
        #expect(killed.isEmpty)
        lock.release()
        #expect(await end("c1", "--yes").code == 0)
    }

    /// Its session runs, and its `claude` has not told of itself: not "ended already".
    @Test func aChatThatHasNotReportedIsJustStarting() async {
        let liveness = environment.liveness as! FakeLiveness
        liveness.startTimes[20] = fixedNow.addingTimeInterval(-29)
        #expect(await end("c1", "--yes") == CLIResult(out: "", err: "It is just starting. Try again in a moment.\n", code: 1))
        // A pane split beside it outlived the chat, or its account has no session hooks: neither is a start.
        for age: Date? in [fixedNow.addingTimeInterval(-31), nil] {
            liveness.startTimes[20] = age
            #expect(await end("c1", "--yes") == CLIResult(out: "", err: """
                Something still runs in the chat's terminal, and Workdeck cannot tell whether it is the chat. \
                Look there: workdeck attach --session c1

                """, code: 1))
        }
        // After `/clear` its session runs another chat, and it has ended.
        open("c2")
        #expect(await end("c1", "--yes").code == 0)
        #expect(killed.isEmpty)
    }

    @Test func anEndedChatIsNoFailure() async {
        tmux.sessions = ["other"]
        for arguments in [["c1"], ["c1", "--yes"]] {
            #expect(await CLIRunner.run(["end"] + arguments, environment: environment) == CLIResult(out: "", err: "", code: 0))
        }
        for id in ["c9", "../c1"] {
            #expect(await end(id, "--yes") == CLIResult(out: "", err: "No chat with ID \"\(id)\".\n", code: 1))
        }
        #expect(killed.isEmpty)
    }

    @Test func aTmuxThatHangsEndsNothing() async throws {
        open(in: "tmux")
        tmux.listingTimesOut = true
        #expect(await end("c1", "--yes") == CLIResult(out: "", err: "tmux could not end the chat.\n", code: 1))
        // It ended, or started and has not told of itself.
        try writeTranscript("c3")
        #expect(await end("c3", "--yes") == CLIResult(out: "", err: "tmux did not answer, so it is not known whether the chat runs.\n", code: 1))
        #expect(killed.isEmpty)
    }
}

/// On a tmux server of the test's own, never Workdeck's.
@MainActor
@Suite(.serialized, .enabled(if: RealTmuxAvailability.installed, "tmux is not installed"))
struct CLIEndRealTmuxTests {
    /// `goesFirst`: the session ends between the listing and the end. Without the exact name tmux would take "t-2" then.
    @Test(.hangGuard, arguments: [false, true]) func itEndsOnlyThatSession(goesFirst: Bool) async throws {
        let tmux = ChatTerminalRealTmuxTests.RealTmux()
        defer { tmux.finish() }
        // Its session "t", and one whose name begins with it.
        _ = try tmux.start("sleep 60")
        try #require(tmux.call(["new-session", "-d", "-s", "t-2", "sleep 60"])?.status == 0)
        let panes = WorkdeckTmux.sessions(fromList: try #require(tmux.call(WorkdeckTmux.listPanes)).output)
        let process = try #require(panes.first { $0.name == "t" }?.panePID)

        var environment = CLIEnvironment.test()
        environment.tmux = tmux.tmux
        environment.parentPID = CodexProcess.parentPID
        let socket = tmux.socket
        environment.tmuxCall = { arguments in
            guard let index = arguments.firstIndex(of: WorkdeckTmux.socketName), arguments[index - 1] == "-L" else { return nil }
            var arguments = arguments
            arguments[index] = socket
            if goesFirst, let kill = arguments.firstIndex(of: "kill-session") {
                _ = TmuxSessions.runProcess(arguments[..<kill] + ["kill-session", "-t", "=t"])
            }
            return TmuxSessions.runProcess(arguments)
        }
        writeSessionEvent(hookEvent(.sessionStart, at: -60, session: "chat") { $0.pid = process }, to: environment.sessionsDirectory)
        (environment.liveness as! FakeLiveness).startTimes[process] = fixedNow.addingTimeInterval(-3600)

        #expect(await CLIRunner.run(["end", "chat"], environment: environment).code == 1)
        #expect(tmux.call(WorkdeckTmux.listSessions)?.output == "t\nt-2\n")
        let ended = await CLIRunner.run(["end", "chat", "--yes"], environment: environment)
        #expect(ended == CLIResult(out: "", err: goesFirst ? "tmux could not end the chat.\n" : "", code: goesFirst ? 1 : 0))
        #expect(tmux.call(WorkdeckTmux.listSessions)?.output == "t-2\n")
    }
}
