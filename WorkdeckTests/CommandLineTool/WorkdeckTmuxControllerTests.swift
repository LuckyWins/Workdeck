import Foundation
import Synchronization
import Testing
@testable import Workdeck

/// Starts no server: records each start and answers with `status`.
private final class StartRecorder: ProgramRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    let status: Int32?

    init(status: Int32? = 0) { self.status = status }

    var starts: Int { lock.withLock { count } }

    func run(_ arguments: [String], environment: [String: String]) -> Int32? {
        lock.withLock { count += 1 }
        return status
    }
}

@MainActor
final class WorkdeckTmuxControllerTests {
    let folder = makeTemporaryDirectory()
    let tmux: FakeTmux
    let scripts = FakeScriptRunner()
    let workspace = FakeWorkspace()
    /// A space and a quote, so the attach command's quoting shows.
    let workdeck = URL(filePath: "/Users/me/My Apps/Andreu's/Workdeck.app/Contents/Helpers/workdeck")

    init() throws {
        tmux = try FakeTmux()
        workspace.running = [TerminalTabScript.terminal, TerminalTabScript.iTerm]
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    private var scriptFolder: URL { folder.appending(path: "Workdeck-Terminal") }
    private var socket: URL { folder.appending(path: "tmux-socket") }

    /// The server's socket, as when the app has started it.
    private func serverRuns(_ sessions: [String] = []) {
        FileManager.default.createFile(atPath: socket.path, contents: Data())
        tmux.sessions = sessions
    }

    /// `new-session` adds the session it names with a pane running `panePID`, as tmux does.
    private func newSessionsAreListed(panePID: Int32 = 500) {
        tmux.onCall = { [weak tmux] arguments in
            guard let tmux, arguments.count > 4, arguments[4] == "new-session",
                  let flag = arguments.firstIndex(of: "-s"), flag + 1 < arguments.count else { return }
            let name = arguments[flag + 1]
            tmux.sessions = (tmux.sessions ?? []) + [name]
            tmux.panePIDs[name] = panePID
        }
    }

    private func controller(
        installed: Bool = true,
        launcher: FakeTerminalLauncher = FakeTerminalLauncher(),
        starts: StartRecorder = StartRecorder(),
        parentPID: @escaping @Sendable (Int32) -> Int32? = { _ in nil },
        isRunning: @escaping (Int32) -> Bool = { _ in false },
        socket: URL? = nil
    ) -> WorkdeckTmuxController {
        let binary = tmux.binary
        return WorkdeckTmuxController(
            tmux: { installed ? binary : nil },
            // launchd holds no job: the starter never reaches the real launchd or tmux.
            starter: TmuxServerStarter(supportDirectory: folder.appending(path: "Support"), runner: starts,
                                       environment: ["PATH": "/usr/bin"], isExecutable: { _ in true },
                                       call: { _ in TmuxCallResult(status: 113, output: "") }),
            workdeck: workdeck,
            launcher: launcher,
            scripts: scripts,
            scriptFolder: scriptFolder,
            call: tmux.call,
            parentPID: parentPID,
            isRunning: isRunning,
            workspace: workspace,
            socket: socket ?? self.socket
        )
    }

    private func session(pid: Int32?) -> ClaudeSession {
        ClaudeSession(id: "99a83430-b796-4858-b498-b3fa5310f721", cwd: "/p/Workdeck", status: .idle, since: fixedNow,
                      pid: pid, lastEventAt: fixedNow)
    }

    private var scriptFiles: [URL] {
        (try? FileManager.default.contentsOfDirectory(at: scriptFolder, includingPropertiesForKeys: nil)) ?? []
    }

    private let attachABC = "'/Users/me/My Apps/Andreu'\\''s/Workdeck.app/Contents/Helpers/workdeck' attach --session 'abc'"

    @Test func sessionsMatchByPaneProcess() async {
        serverRuns(["abc", "def"])
        tmux.panePIDs = ["abc": 100, "def": 200]
        let workdeckTmux = controller(parentPID: { $0 == 300 ? 200 : nil })
        await workdeckTmux.refresh()
        #expect(workdeckTmux.panes.map(\.name) == ["abc", "def"])
        #expect(workdeckTmux.sessionName(for: session(pid: 100)) == "abc")
        #expect(workdeckTmux.sessionName(for: session(pid: 300)) == "def")
        #expect(workdeckTmux.sessionName(for: session(pid: 400)) == nil)
        #expect(workdeckTmux.sessionName(for: session(pid: nil)) == nil)
    }

    @Test func withoutAServerNothingIsAsked() async {
        tmux.sessions = ["abc"]
        let asked = Mutex<[Int32]>([])
        let workdeckTmux = controller(parentPID: { pid in asked.withLock { $0.append(pid) }; return 1 })
        // No socket: no server runs for sure, so the panes are known to be none.
        #expect(await workdeckTmux.refresh())
        #expect(workdeckTmux.panes.isEmpty)
        // No pane can match, so no process is looked up.
        #expect(workdeckTmux.sessionName(for: session(pid: 300)) == nil)
        #expect(asked.withLock { $0 }.isEmpty)
        #expect(await workdeckTmux.attach(name: "abc") == false)
        #expect(tmux.calls.isEmpty)
    }

    /// A listing tmux does not answer in time, or answers with an error, says nothing of the sessions: the last list
    /// stays.
    @Test func aFailedListingKeepsTheLastPanes() async {
        serverRuns(["abc"])
        tmux.panePIDs = ["abc": 100]
        let workdeckTmux = controller()
        #expect(await workdeckTmux.refresh())
        #expect(workdeckTmux.panes.map(\.name) == ["abc"])
        tmux.listingTimesOut = true
        #expect(await workdeckTmux.refresh() == false)
        #expect(workdeckTmux.panes.map(\.name) == ["abc"], "a timed-out listing emptied the panes")
        tmux.listingTimesOut = false
        tmux.sessions = nil
        #expect(await workdeckTmux.refresh() == false)
        #expect(workdeckTmux.panes.map(\.name) == ["abc"], "a failed listing emptied the panes")
    }

    /// An idle server (no session, which `exit-empty off` lets it be) answers `list-panes -a` with an error and
    /// `list-sessions` with nothing: no panes, and the listing counts. The panes listed before, whose processes are gone,
    /// go with it.
    @Test func anIdleServerListsNoPanes() async {
        serverRuns(["abc"])
        tmux.panePIDs = ["abc": 100]
        let workdeckTmux = controller()
        #expect(await workdeckTmux.refresh())
        tmux.sessions = []
        #expect(await workdeckTmux.refresh(), "an idle server's listing did not count")
        #expect(workdeckTmux.panes.isEmpty)
        #expect(tmux.commands.suffix(2) == ["list-panes", "list-sessions"])
        // A listing that times out is not asked again with `list-sessions`.
        tmux.listingTimesOut = true
        let calls = tmux.commands.count
        #expect(await workdeckTmux.refresh() == false)
        #expect(tmux.commands.dropFirst(calls) == ["list-panes"])
    }

    /// A server that ended leaves its socket's file, where a connection is refused: no panes, and the listing counts, each
    /// time. One that listens and says nothing, or fails, is a server: the last list stays.
    @Test(arguments: [true, false]) func anEndedServersSocketListsNoPanes(isListening: Bool) async throws {
        let server = try PrivateSocket()
        tmux.sessions = ["abc"]
        tmux.panePIDs = ["abc": 100]
        let workdeckTmux = controller(isRunning: { _ in false }, socket: server.url)
        #expect(await workdeckTmux.refresh())
        #expect(workdeckTmux.panes.map(\.name) == ["abc"])
        // tmux's client fails then: "no server running on …".
        tmux.sessions = nil
        if !isListening { server.end() }
        for _ in 0..<2 {
            #expect(await workdeckTmux.refresh() == !isListening)
            #expect(workdeckTmux.panes.map(\.name) == (isListening ? ["abc"] : []))
        }
        // A call that did not end in time says nothing, whoever listens.
        tmux.listingTimesOut = true
        #expect(await workdeckTmux.refresh() == false)
    }

    /// macOS refuses a connection to a server that hangs too, once clients that gave up fill its queue. Its panes run on:
    /// the listing failed, and the last list stays.
    @Test func aHungServersFullQueueIsNoEnd() async throws {
        let server = try PrivateSocket()
        tmux.serverPID = getpid()
        tmux.sessions = ["abc"]
        tmux.panePIDs = ["abc": getpid()]
        let workdeckTmux = controller(isRunning: WorkdeckTmuxController.processRuns, socket: server.url)
        #expect(await workdeckTmux.refresh())
        tmux.sessions = nil
        try server.fill()
        #expect(await workdeckTmux.refresh() == false)
        #expect(workdeckTmux.panes.map(\.name) == ["abc"])
    }

    /// No server is known to tell the two apart by.
    @Test func aRefusalBeforeTheFirstListingTellsNothing() async throws {
        let server = try PrivateSocket()
        server.end()
        let workdeckTmux = controller(socket: server.url)
        #expect(await workdeckTmux.refresh() == false)
        // A server of now, which runs no session.
        tmux.sessions = []
        #expect(await workdeckTmux.refresh())
        tmux.sessions = nil
        #expect(await workdeckTmux.refresh())
    }

    /// The `workdeck` command starts chats without a word to the app: one may run in a server whose last listing had none.
    @Test func anEmptyListingIsNoProofOfAnEnd() async throws {
        let server = try PrivateSocket()
        tmux.sessions = []
        let workdeckTmux = controller(isRunning: { [pid = tmux.serverPID] in $0 == pid }, socket: server.url)
        #expect(await workdeckTmux.refresh())
        tmux.sessions = nil
        try server.fill()
        #expect(await workdeckTmux.refresh() == false)
    }

    /// The server listed last ended, and the one that started since hangs: chats may run there.
    @Test func aServerStartedSinceIsNotTheOneListed() async throws {
        let server = try PrivateSocket()
        tmux.sessions = ["abc"]
        tmux.panePIDs = ["abc": 100]
        let workdeckTmux = controller(isRunning: { _ in false }, socket: server.url)
        #expect(await workdeckTmux.refresh())
        tmux.sessions = nil
        try server.start()
        try server.fill()
        #expect(await workdeckTmux.refresh() == false)
    }

    /// tmux hangs and does not answer about a start, so nothing is known of it: it may come yet. Once the person ends that
    /// tmux nothing does, and a chat that moved may be opened again.
    @Test func aHungServerThePersonEndsHasEnded() async throws {
        let server = try PrivateSocket()
        tmux.sessions = ["abc"]
        let running = LockedValue(true)
        let workdeckTmux = controller(isRunning: { [pid = tmux.serverPID] in $0 == pid && running.value }, socket: server.url)
        #expect(await workdeckTmux.refresh())
        tmux.failsNewSession = true
        #expect(await workdeckTmux.run("claude", baseName: "def", in: folder) == nil)
        tmux.sessions = nil
        try server.fill()
        #expect(await workdeckTmux.refresh() == false)
        running.value = false
        server.end()
        #expect(await workdeckTmux.refresh())
        #expect(workdeckTmux.panes.isEmpty)
    }

    @Test func whetherAProcessRuns() throws {
        #expect(WorkdeckTmuxController.processRuns(getpid()))
        #expect(WorkdeckTmuxController.processRuns(1), "launchd, which is root's")
        // To `kill` these are groups of processes.
        #expect(!WorkdeckTmuxController.processRuns(0) && !WorkdeckTmuxController.processRuns(-1))
        let process = try Process.run(URL(filePath: "/usr/bin/true"), arguments: [])
        process.waitUntilExit()
        #expect(!WorkdeckTmuxController.processRuns(process.processIdentifier))
    }

    @Test func anAttachedTerminalTabComesForward() async {
        serverRuns(["abc", "other"])
        tmux.clients = [TmuxClient(tty: "/dev/ttys001", sessionName: "other"),
                        TmuxClient(tty: "/dev/ttys003", sessionName: "abc")]
        scripts.result = true
        let launcher = FakeTerminalLauncher()
        #expect(await controller(launcher: launcher).attach(name: "abc"))
        #expect(launcher.commands.isEmpty)
        #expect(scripts.sources.count == 1)
        let source = scripts.sources.first ?? ""
        #expect(source.contains(TerminalTabScript.terminal))
        #expect(source.contains("\"/dev/ttys003\""))
        #expect(!source.contains("/dev/ttys001"))
    }

    @Test func withTheWindowOpenAttachShowsInControlRoom() async {
        serverRuns(["abc"])
        let launcher = FakeTerminalLauncher()
        let workdeckTmux = controller(launcher: launcher)
        var asked: [String] = []
        workdeckTmux.showsInControlRoom = { name, isNew in asked.append("\(name) \(isNew)"); return true }
        #expect(await workdeckTmux.attach(name: "abc"))
        #expect(asked == ["abc false"])
        #expect(launcher.commands.isEmpty)
        #expect(scripts.sources.isEmpty)
    }

    @Test func withTheWindowClosedAttachOpensTerminal() async {
        serverRuns(["abc"])
        for hook: ((String, Bool) -> Bool)? in [nil, { _, _ in false }] {
            let launcher = FakeTerminalLauncher()
            let workdeckTmux = controller(launcher: launcher)
            workdeckTmux.showsInControlRoom = hook
            #expect(await workdeckTmux.attach(name: "abc"))
            #expect(launcher.commands == [attachABC])
        }
    }

    /// Control Room was asked about the chat and has no pane for it: asked as for one that is opened, it would answer that
    /// a chat that moves comes to a pane in a moment.
    @Test func openInTerminalAsksControlRoomNothing() async {
        serverRuns(["abc"])
        let launcher = FakeTerminalLauncher()
        let workdeckTmux = controller(launcher: launcher)
        var asked = false
        workdeckTmux.showsInControlRoom = { _, _ in asked = true; return true }
        #expect(await workdeckTmux.openInTerminal(name: "abc"))
        #expect(!asked && launcher.commands == [attachABC])
        #expect(await workdeckTmux.openInTerminal(name: "a b;c") == false)
        #expect(await workdeckTmux.openInTerminal(name: "gone") == false)
        #expect(launcher.commands == [attachABC])
    }

    @Test func anEndedSessionIsNotOfferedToControlRoom() async {
        serverRuns(["other"])
        let launcher = FakeTerminalLauncher()
        let workdeckTmux = controller(launcher: launcher)
        var asked = false
        workdeckTmux.showsInControlRoom = { _, _ in asked = true; return true }
        #expect(await workdeckTmux.attach(name: "abc") == false)
        #expect(!asked)
        #expect(launcher.commands.isEmpty)
    }

    @Test func anInvalidNameIsRefusedBeforeControlRoomIsAsked() async {
        serverRuns(["abc"])
        let workdeckTmux = controller()
        var asked = false
        workdeckTmux.showsInControlRoom = { _, _ in asked = true; return true }
        #expect(await workdeckTmux.attach(name: "a b;c") == false)
        #expect(!asked)
    }

    @Test func aNewChatAsksControlRoomAsNew() async {
        serverRuns()
        newSessionsAreListed()
        let launcher = FakeTerminalLauncher()
        let workdeckTmux = controller(launcher: launcher)
        var asked: [String] = []
        workdeckTmux.showsInControlRoom = { name, isNew in asked.append("\(name) \(isNew)"); return true }
        let name = await workdeckTmux.run("claude", baseName: "abc", in: URL(filePath: "/p"))
        #expect(name == "abc")
        #expect(asked == ["abc true"])
        #expect(launcher.commands.isEmpty)
        #expect(scripts.sources.isEmpty)
        // Not killed.
        #expect(!tmux.calls.contains { $0.contains("kill-session") })
        #expect(tmux.sessions == ["abc"])
    }

    @Test func anSSHClientOpensATerminalWindow() async {
        serverRuns(["abc"])
        tmux.clients = [TmuxClient(tty: "/dev/ttys009", sessionName: "abc")]
        scripts.result = false
        let launcher = FakeTerminalLauncher()
        #expect(await controller(launcher: launcher).attach(name: "abc"))
        // Terminal first, then iTerm2: neither has a tab for the SSH login's terminal.
        #expect(scripts.sources.count == 2)
        #expect(scripts.sources.first?.contains(TerminalTabScript.terminal) == true)
        #expect(scripts.sources.last?.contains(TerminalTabScript.iTerm) == true)
        #expect(launcher.commands == [attachABC])
    }

    @Test func aClosedTerminalAppIsNeverScripted() async {
        serverRuns(["abc"])
        tmux.clients = [TmuxClient(tty: "/dev/ttys003", sessionName: "abc")]
        workspace.running = [TerminalTabScript.iTerm]
        scripts.result = false
        let launcher = FakeTerminalLauncher()
        #expect(await controller(launcher: launcher).attach(name: "abc"))
        #expect(scripts.sources.count == 1)
        #expect(scripts.sources.first?.contains(TerminalTabScript.iTerm) == true)
        #expect(launcher.commands == [attachABC])
    }

    @Test func noClientOpensATerminalWindow() async {
        serverRuns(["abc"])
        let launcher = FakeTerminalLauncher()
        #expect(await controller(launcher: launcher).attach(name: "abc"))
        #expect(scripts.sources.isEmpty)
        #expect(launcher.commands == [attachABC])
    }

    @Test func anEndedSessionOrAFailedTerminalAttachesNothing() async {
        serverRuns(["other"])
        let launcher = FakeTerminalLauncher()
        #expect(await controller(launcher: launcher).attach(name: "abc") == false)
        #expect(launcher.commands.isEmpty)
        #expect(scripts.sources.isEmpty)

        tmux.sessions = ["abc"]
        #expect(await controller(launcher: FakeTerminalLauncher(fails: true)).attach(name: "abc") == false)
        // A name tmux could hold but `workdeck attach` refuses is never put in a command.
        #expect(await controller(launcher: launcher).attach(name: "a;b") == false)
        #expect(launcher.commands.isEmpty)
    }

    @Test func runWritesAPrivateScriptAndOpensUnderAFreeName() async throws {
        serverRuns(["abc"])
        newSessionsAreListed()
        let command = "cd '/p/x' && claude --resume abc -- 'a secret note $HOME'"
        let launcher = FakeTerminalLauncher()
        let starts = StartRecorder()
        let directory = URL(filePath: "/p/x")
        let name = await controller(launcher: launcher, starts: starts).run(command, baseName: "abc", in: directory)
        #expect(name == "abc-2")
        #expect(starts.starts == 1)

        let script = try #require(scriptFiles.first)
        #expect(scriptFiles.count == 1)
        #expect(script.pathExtension == "command")
        #expect(try String(contentsOf: script, encoding: .utf8) == ShellCommand.script(running: command))
        let mode = try FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)

        let create = try #require(tmux.calls.first { $0.count > 4 && $0[4] == "new-session" })
        #expect(create == ["-N", "-u", "-L", "workdeck", "new-session", "-d", "-E", "-s", "abc-2", "-c", "/p/x",
                           "-x", "120", "-y", "36", "--",
                           "/usr/bin/env", "COLORTERM=truecolor", "/bin/zsh",
                           scriptFolder.appending(path: script.lastPathComponent).path])
        for argument in tmux.calls.joined() {
            #expect(!argument.contains("secret"))
            #expect(!argument.contains("claude"))
        }
        #expect(launcher.commands == ["'/Users/me/My Apps/Andreu'\\''s/Workdeck.app/Contents/Helpers/workdeck' attach --session 'abc-2'"])
    }

    /// The panes `run` started, by their process: for the chats nobody else knows of yet.
    @Test func aPaneIsUnreportedUntilItsAgentReportsOrItEnds() async {
        serverRuns(["other"])
        tmux.panePIDs["other"] = 400
        newSessionsAreListed(panePID: 500)
        // The agent runs under the pane's shell.
        let controller = controller(parentPID: { [501: 500, 401: 400][$0] })
        #expect(await controller.run("claude", baseName: "abc", in: URL(filePath: "/p/x")) == "abc")
        await controller.refresh()
        #expect(controller.unreportedPanes == [TmuxSession(name: "abc", panePID: 500)])
        controller.noteReport(from: 401)
        #expect(controller.unreportedPanes.count == 1, "another chat's")
        // The session ended, and another process has its name.
        tmux.panePIDs["abc"] = 600
        await controller.refresh()
        #expect(controller.unreportedPanes.isEmpty)
        tmux.panePIDs["abc"] = 500
        await controller.refresh()
        controller.noteReport(from: 501)
        #expect(controller.unreportedPanes.isEmpty)
    }

    @Test func aFailedRunRemovesTheScript() async {
        let directory = URL(filePath: "/p/x")
        // The server does not start: nothing is written and tmux is not asked.
        serverRuns()
        #expect(await controller(starts: StartRecorder(status: 1)).run("claude", baseName: "abc", in: directory) == nil)
        #expect(await controller(starts: StartRecorder(status: 1)).startServer() == false)
        #expect(scriptFiles.isEmpty)
        #expect(tmux.calls.isEmpty)

        // `new-session` fails.
        tmux.failsNewSession = true
        #expect(await controller().run("claude", baseName: "abc", in: directory) == nil)
        #expect(scriptFiles.isEmpty)
        tmux.failsNewSession = false

        // Terminal does not open: the session is ended, so the chat never runs where nobody sees it.
        newSessionsAreListed()
        #expect(await controller(launcher: FakeTerminalLauncher(fails: true)).run("claude", baseName: "abc", in: directory) == nil)
        #expect(scriptFiles.isEmpty)
        #expect(tmux.calls.last == ["-N", "-u", "-L", "workdeck", "kill-session", "-t", "=abc"])
    }

    @Test func aFailedRunNeverEndsAnotherSessionOfThatName() async {
        serverRuns()
        newSessionsAreListed(panePID: 500)
        let created = tmux.onCall
        // While Terminal is asked to open, the session's process ends and another session takes its name.
        tmux.onCall = { [weak tmux] arguments in
            created?(arguments)
            if arguments.count > 4, arguments[4] == "list-clients" { tmux?.panePIDs["abc"] = 600 }
        }
        let launcher = FakeTerminalLauncher(fails: true)
        #expect(await controller(launcher: launcher).run("claude", baseName: "abc", in: URL(filePath: "/p/x")) == nil)
        #expect(tmux.commands.contains("list-clients"))
        #expect(!tmux.commands.contains("kill-session"))
        #expect(scriptFiles.isEmpty)
    }

    @Test func aFailedRunEndsASessionWhosePaneWasNotListed() async {
        serverRuns()
        // The session is listed without its pane's process.
        tmux.onCall = { [weak tmux] arguments in
            guard let tmux, arguments.count > 4, arguments[4] == "new-session",
                  let flag = arguments.firstIndex(of: "-s"), flag + 1 < arguments.count else { return }
            tmux.sessions = (tmux.sessions ?? []) + [arguments[flag + 1]]
        }
        let launcher = FakeTerminalLauncher(fails: true)
        #expect(await controller(launcher: launcher).run("claude", baseName: "abc", in: URL(filePath: "/p/x")) == nil)
        #expect(tmux.calls.last == ["-N", "-u", "-L", "workdeck", "kill-session", "-t", "=abc"])
        #expect(scriptFiles.isEmpty)
    }

    @Test func endSessionEndsTheNamedSessionOnly() async {
        serverRuns(["abc", "def"])
        tmux.panePIDs = ["abc": 100, "def": 200]
        let workdeckTmux = controller()
        #expect(!workdeckTmux.isListed("abc"))
        await workdeckTmux.refresh()
        #expect(workdeckTmux.isListed("abc") && workdeckTmux.isListed("def"))
        #expect(await workdeckTmux.endSession(name: "abc"))
        // The session's name is the only argument, matched exactly.
        #expect(tmux.calls.last == ["-N", "-u", "-L", "workdeck", "kill-session", "-t", "=abc"])
        // Its panes leave the list at once, before any listing.
        #expect(workdeckTmux.sessionName(for: session(pid: 100)) == nil)
        #expect(workdeckTmux.sessionName(for: session(pid: 200)) == "def")
        #expect(!workdeckTmux.isListed("abc") && workdeckTmux.isListed("def"))
    }

    /// `kill-session` ends every pane of a session: the panes of a split window or another window are counted from the
    /// newest listing, and an ended session has none.
    @Test func paneCountCountsTheListedPanesOfASession() async {
        serverRuns(["abc", "def"])
        tmux.panePIDs = ["abc": 100, "def": 200]
        tmux.morePanes = ["abc": [101, 102]]
        let workdeckTmux = controller()
        #expect(workdeckTmux.paneCount(inSession: "abc") == 0)
        await workdeckTmux.refresh()
        #expect(workdeckTmux.paneCount(inSession: "abc") == 3)
        #expect(workdeckTmux.paneCount(inSession: "def") == 1)
        #expect(workdeckTmux.paneCount(inSession: "ghi") == 0)
        #expect(await workdeckTmux.endSession(name: "abc"))
        #expect(workdeckTmux.paneCount(inSession: "abc") == 0)
        #expect(workdeckTmux.paneCount(inSession: "def") == 1)
    }

    @Test func endSessionNeedsASafeNameAndAServer() async {
        let workdeckTmux = controller()
        // No server: nothing to end.
        #expect(await workdeckTmux.endSession(name: "abc") == false)
        serverRuns(["abc"])
        // tmux would read `=a:b` and `=a.b` as another target, and a leading `-` as an option.
        #expect(await workdeckTmux.endSession(name: "a:b") == false)
        #expect(await workdeckTmux.endSession(name: "a.b") == false)
        #expect(await workdeckTmux.endSession(name: "-abc") == false)
        #expect(await controller(installed: false).endSession(name: "abc") == false)
        #expect(tmux.calls.isEmpty)
    }

    /// A listing that tmux answered before the end, stored after it, would list the ended session again.
    @Test func aListingStartedBeforeAnEndDoesNotBringItsSessionBack() async {
        serverRuns(["abc"])
        tmux.panePIDs = ["abc": 100]
        let workdeckTmux = controller()
        await workdeckTmux.refresh()
        let listing = DispatchSemaphore(value: 0)
        let ended = DispatchSemaphore(value: 0)
        tmux.onCall = { arguments in
            guard arguments.count > 4, arguments[4] == "list-panes" else { return }
            listing.signal()
            ended.wait()
        }
        let refresh = Task { await workdeckTmux.refresh() }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                listing.wait()
                continuation.resume()
            }
        }
        #expect(await workdeckTmux.endSession(name: "abc"))
        ended.signal()
        // Nothing of it was stored: it does not count as a listing (a first read would prune by the older panes).
        #expect(await refresh.value == false)
        #expect(workdeckTmux.sessionName(for: session(pid: 100)) == nil)
        // A listing started after the end is stored.
        tmux.onCall = nil
        tmux.panePIDs = ["abc": 100, "def": 200]
        tmux.sessions = ["def"]
        await workdeckTmux.refresh()
        #expect(workdeckTmux.sessionName(for: session(pid: 200)) == "def")
    }

    /// A listing that a newer one, stored while it ran, superseded still counts as read: the newer list is the
    /// fresher, and the older one is not stored over it. So does one an end superseded once a listing begun after the
    /// end was stored.
    @Test func aListingSupersededByANewerStoredOneCountsAsRead() async {
        serverRuns(["abc"])
        tmux.panePIDs = ["abc": 100, "def": 200]
        let workdeckTmux = controller()
        let held = HeldTmuxListing(tmux)
        let older = Task { await workdeckTmux.refresh() }
        await held.waitUntilHeld()
        tmux.sessions = ["abc", "def"]
        #expect(await workdeckTmux.refresh())
        // The older one, answered now, would list without def.
        tmux.sessions = ["abc"]
        held.release()
        #expect(await older.value)
        #expect(workdeckTmux.isListed("def"))

        let heldAgain = HeldTmuxListing(tmux)
        let beforeTheEnd = Task { await workdeckTmux.refresh() }
        await heldAgain.waitUntilHeld()
        #expect(await workdeckTmux.endSession(name: "def"))
        #expect(await workdeckTmux.refresh())
        heldAgain.release()
        #expect(await beforeTheEnd.value)
        #expect(!workdeckTmux.isListed("def") && workdeckTmux.isListed("abc"))
    }

    @Test func unavailableWithoutTmux() async {
        serverRuns(["abc"])
        tmux.panePIDs = ["abc": 100]
        let launcher = FakeTerminalLauncher()
        let starts = StartRecorder()
        let workdeckTmux = controller(installed: false, launcher: launcher, starts: starts)
        #expect(workdeckTmux.isAvailable == false)
        #expect(controller().isAvailable)
        // Without tmux no session runs in it: the panes are known to be none.
        #expect(await workdeckTmux.refresh())
        #expect(workdeckTmux.panes.isEmpty)
        #expect(workdeckTmux.sessionName(for: session(pid: 100)) == nil)
        #expect(await workdeckTmux.attach(name: "abc") == false)
        #expect(await workdeckTmux.run("claude", baseName: "abc", in: URL(filePath: "/p/x")) == nil)
        #expect(tmux.calls.isEmpty)
        #expect(starts.starts == 0)
        #expect(launcher.commands.isEmpty)
        #expect(scriptFiles.isEmpty)
    }
}

/// What `WorkdeckTmuxController` asks a server, asked of a real one on a socket of the test's own.
@Suite(.serialized, .enabled(if: RealTmuxAvailability.installed, "tmux is not installed"))
@MainActor
struct WorkdeckTmuxServerProcessTests {
    @Test func aRealTmuxTellsItsProcessWithEachListing() async throws {
        let tmux = ChatTerminalRealTmuxTests.RealTmux()
        defer { tmux.finish() }
        _ = try tmux.start("sleep 60")
        func ask(_ listing: [String]) -> (status: Int32, listing: String, process: Int32?)? {
            tmux.call(WorkdeckTmux.withServerProcess(listing)).map { answer in
                let (listing, process) = WorkdeckTmux.serverProcess(after: answer.output)
                return (answer.status, listing, process)
            }
        }
        let listed = try #require(ask(WorkdeckTmux.listPanes))
        let pane = try #require(WorkdeckTmux.sessions(fromList: listed.listing).first)
        let server = try #require(listed.process)
        #expect(listed.status == 0 && pane.name == "t")
        // The pane's process is the server's child.
        #expect(CodexProcess.parentPID(try #require(pane.panePID)) == server)

        // Its last chat gone, the server runs on: `list-panes` fails, and `list-sessions` lists none.
        #expect(tmux.call(WorkdeckTmux.killSession(name: "t"))?.status == 0)
        let failed = try #require(ask(WorkdeckTmux.listPanes))
        #expect(failed.status != 0 && failed.process == nil)
        let idle = try #require(ask(WorkdeckTmux.listSessions))
        #expect(idle.status == 0 && idle.listing.isEmpty && idle.process == server)

        #expect(WorkdeckTmuxController.processRuns(server))
        _ = tmux.call(["kill-server"])
        for _ in 0..<100 where WorkdeckTmuxController.processRuns(server) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!WorkdeckTmuxController.processRuns(server))
        let ended = try #require(ask(WorkdeckTmux.listSessions))
        #expect(ended.status != 0 && ended.process == nil)
    }
}
