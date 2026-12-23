import AppKit
import Testing
@testable import Workdeck

/// The server starter finds a server that answers; no process is started.
private struct AnsweringServer: ProgramRunning {
    func run(_ arguments: [String], environment: [String: String]) -> Int32? { 0 }
}

/// Continuing a chat that ended (past chats spec §3, "Continuing"): the real grid, window model and guard over fakes for
/// tmux, the processes, the chats on disk and the time. No `claude` runs, and no test waits.
@MainActor
final class ChatContinuerTests {
    private let fixture = ControlRoomFixture()
    private let liveness = FakeLiveness()
    private let chats = FakeChatMoving()
    private let processes = FakeClaudeProcesses()
    private let project = makeTemporaryDirectory()
    private let home = URL(filePath: "/Users/test")
    private var accounts: [ClaudeInstance] = []
    private var withoutHooks: Set<String> = []
    private var room: ControlRoomController!
    private var grid: ControlRoomGridController!
    private var starts: ChatStartGuard!
    /// Shared with `workdeck resume`.
    private lazy var locks = ChatStartLocks(folder: project.appending(path: "Starts"))
    private var log: [String] = []
    /// Between two looks for the new process, which this never ends by itself.
    private var betweenChecks: () async -> Void
    private let forever = TestGate()
    /// The looks for the end of the chat's old process, and what each waits for.
    private var looks = 0
    private var whileItLeaves: () async -> Void = {}

    private var tmux: FakeWorkdeckTmux { fixture.tmux }
    private let id = "c1"
    private let chat = ChatToContinue(sessionID: "c1", account: "work")

    init() {
        betweenChecks = { [forever] in await forever.wait() }
        accounts = [.main(home: home), .extra(named: "work", home: home)]
    }

    deinit { try? FileManager.default.removeItem(at: project) }

    private func session(_ id: String, pid: Int32? = nil) -> ClaudeSession {
        var session = ClaudeSession(id: id, cwd: "/p/gone", status: .idle, since: fixedNow, lastEventAt: fixedNow)
        session.pid = pid
        if let pid { liveness.startTimes[pid] = fixedNow.addingTimeInterval(-60) }
        return session
    }

    /// The chat `c1`, `main`'s and linked into `work`, has ended; the chat `a` runs in the pinned pane 1, and pane 2 is
    /// empty. The window is open and tmux was read. `starter` replaces the fake tmux that starts the chat.
    private func open(starter: (any WorkdeckTmuxing)? = nil) async -> ChatContinuer {
        fixture.lists.claude = [session("a")]
        tmux.names = ["a": "a"]
        chats.summaries = [ChatSummary(id: id, owner: "main", projectDirectoryName: "-p", cwd: project.path, title: "Secret title",
                                       modifiedAt: fixedNow, size: 1, linkedInto: ["work"], projectExists: true)]
        let defaults = makeTestDefaults()
        ControlRoomGridStore(defaults: defaults).save(ControlRoomGrid(layout: .twoByOne, slots: ["a"], pinned: [0]))
        room = fixture.makeController(liveness: liveness)
        grid = fixture.makeGrid(for: room, defaults: defaults)
        tmux.showsInControlRoom = { [unowned self] in grid.show(session: $0, isNew: $1) }
        room.isOpen = true
        await room.settle()
        starts = ChatStartGuard(tmux: starter ?? tmux, controlRoom: room, chats: chats, locks: locks, sleep: { [weak self, forever] _ in
            // A chat that never reports is still looked for when its test is over.
            guard let pause = self?.betweenChecks else { return await forever.wait() }
            await pause()
        })
        return ChatContinuer(
            tmux: starter ?? tmux, controlRoom: room, panes: grid, chats: chats, starts: starts,
            accounts: { [unowned self] in accounts },
            accountsWithoutHooks: { [unowned self] in await readHooks() },
            processes: processes,
            sleep: { [weak self] in
                guard let self, $0 == AccountSwitcher.endCheckInterval else { return }
                looks += 1
                await whileItLeaves()
            },
            log: { [unowned self] in log.append($0) }
        )
    }

    private func readHooks() async -> Set<String> { withoutHooks }

    private func makeSwitcher(sleep: @escaping (Duration) async -> Void = { _ in }) -> AccountSwitcher {
        AccountSwitcher(tmux: tmux, controlRoom: room, grid: grid, chats: chats, starts: starts,
                        accounts: { [unowned self] in accounts }, sleep: sleep, log: { _ in })
    }

    private var scripts: URL { project.appending(path: "Scripts") }

    private func makeTmux(over fake: FakeTmux, now: @escaping () -> ContinuousClock.Instant = { .now }) -> WorkdeckTmuxController {
        let socket = project.appending(path: "socket")
        FileManager.default.createFile(atPath: socket.path, contents: Data())
        fake.sessions = []
        let tmux = WorkdeckTmuxController(
            tmux: { fake.binary },
            starter: TmuxServerStarter(supportDirectory: project.appending(path: "Support"), runner: AnsweringServer(),
                                       environment: ["PATH": "/usr/bin"], isExecutable: { _ in true }, call: { _ in nil }),
            workdeck: URL(filePath: "/Applications/Workdeck.app/Contents/Helpers/workdeck"),
            launcher: FakeTerminalLauncher(), scripts: FakeScriptRunner(), scriptFolder: scripts,
            call: fake.call, parentPID: { _ in nil }, workspace: FakeWorkspace(), socket: socket, now: now
        )
        tmux.showsInControlRoom = { [unowned self] in grid.show(session: $0, isNew: $1) }
        return tmux
    }

    private func moved(slot: Int?) -> ChatToMove {
        ChatToMove(sessionID: id, tmuxSession: id, slot: slot, account: "work", isMidTask: false, project: "", title: nil)
    }

    /// The chat told of its end a moment ago, and its process 77 still runs.
    private func endedJustNow() {
        liveness.startTimes[77] = fixture.now.addingTimeInterval(-3600)
        room.receive([(HookEventName.stop, 5.0), (.sessionEnd, 1)].map { name, secondsAgo in
            var event = HookEvent(time: fixture.now.addingTimeInterval(-secondsAgo), name: name, sessionID: id)
            event.pid = 77
            return event
        }, from: .claudeCode)
    }

    /// The hook of `claude --resume`, once it runs: a chat with nothing new in it.
    private func reports(pid: Int32 = 201) {
        var resumed = session(id, pid: pid)
        resumed.instance = "work"
        resumed.isBlank = true
        fixture.lists.claude.append(resumed)
        tmux.names[id] = tmux.started.last ?? id
    }

    /// The chat is nobody's: pane 2 takes any chat, and the Chats window may open this one.
    private func isGivenBack() -> Bool {
        grid.pane(for: .free) == 1 && chats.moving.isEmpty && !starts.isStarting(id)
    }

    private func refusal(of continuer: ChatContinuer, in target: PaneTarget = .open) async -> ChatContinueError? {
        await continuer.continueChat(chat, in: target, takesKeyboard: false).failure
    }

    // MARK: The start

    /// The app's own tmux controller over a fake tmux: the script holds the command, and tmux gets neither the title nor a
    /// worktree's folder, which has its branch's name.
    @Test func itResumesWithoutAPromptOnItsAccount() async throws {
        let fake = try FakeTmux()
        let real = makeTmux(over: fake)
        let continuer = await open(starter: real)
        let worktree = project.appending(path: ".claude/worktrees/secret-branch")
        chats.summaries[0].cwd = worktree.path

        try await continuer.continueChat(chat, in: .open, takesKeyboard: false).get()

        let create = try #require(fake.calls.first { $0.contains("new-session") })
        #expect(create.contains("c1") && create.contains(project.path))
        for argument in fake.calls.joined() { #expect(!argument.lowercased().contains("secret"), "\(argument)") }
        let script = try #require(try FileManager.default.contentsOfDirectory(at: scripts, includingPropertiesForKeys: nil).first)
        let command = "cd '\(worktree.path)' && CLAUDE_CONFIG_DIR='/Users/test/.claude-work' CLAUDE_CODE_TMUX_TRUECOLOR=1 claude --resume c1"
        #expect(try String(contentsOf: script, encoding: .utf8) == ShellCommand.script(running: command))
        #expect(grid.grid.onScreen == ["a", "c1"])
        room.isOpen = false
    }

    @Test(arguments: [PaneTarget.open, .picked(1)]) func itsPaneIsKeptFirstAndPinned(target: PaneTarget) async throws {
        let continuer = await open()
        var steps: [String] = []
        chats.onStep = { [unowned self] in
            steps.append($0)
            #expect(grid.pane(for: .free) == nil && !grid.show(session: "n", isNew: true), "a new chat takes its pane")
        }
        try await continuer.continueChat(chat, in: target, takesKeyboard: false).get()
        #expect(steps == ["find", "link"])
        #expect(grid.grid.onScreen == ["a", "c1"] && grid.isPinned(1))
        #expect(tmux.openedInTerminal.isEmpty)
        room.isOpen = false
    }

    // MARK: Never twice

    /// Pressed twice, and once more while `claude` has not told of itself: the chat reads as ended still.
    @Test func aSecondContinueIsRefused() async throws {
        let continuer = await open()
        let (start, look) = (TestGate(), TestGate())
        betweenChecks = { await look.wait() }
        tmux.runGate = { await start.wait() }
        let first = Task { await continuer.continueChat(chat, in: .open, takesKeyboard: false) }
        try #require(await yields { !tmux.runs.isEmpty })
        // A second start would not wait for the first.
        tmux.runGate = nil
        #expect(await refusal(of: continuer, in: .picked(0)) == .beingOpened)
        #expect(chats.moving == ["c1"], "the first still starts it")
        start.open()
        try await first.value.get()
        #expect(grid.grid.onScreen == ["a", "c1"])
        #expect(!room.isRunning(chat: id) && starts.isStarting(id))
        #expect(await refusal(of: continuer) == .beingOpened)
        #expect(chats.moving == ["c1"] && tmux.runs.count == 1)

        reports()
        look.open()
        #expect(await yields { !starts.isStarting(id) && chats.moving.isEmpty })
        // It ended again, and may go on again.
        fixture.lists.claude.removeAll { $0.id == id }
        (tmux.names[id], tmux.starting) = (nil, [])
        #expect(await refusal(of: continuer) == nil)
        #expect(tmux.runs.count == 2)
        room.isOpen = false
    }

    /// `workdeck resume` is starting the chat, and its `claude` has not told of itself.
    @Test func aChatTheCommandStartsIsNotStartedToo() async throws {
        let continuer = await open()
        let lock = try #require(locks.take(id).lock)
        #expect(await refusal(of: continuer) == .beingOpened)
        #expect(tmux.runs.isEmpty && isGivenBack())
        lock.release()
        #expect(await refusal(of: continuer) == nil)
        room.isOpen = false
    }

    /// The command waits until the chat's new process has told of itself, through a move that takes the start over too, and
    /// no longer than that.
    @Test func theCommandIsKeptOffUntilTheChatReports() async throws {
        let continuer = await open()
        chats.summaries = []
        #expect(await refusal(of: continuer) == .chatMissing)
        #expect(locks.take(id).lock != nil, "nothing was started")

        let next = await open()
        let look = TestGate()
        betweenChecks = { await look.wait() }
        #expect(await refusal(of: next) == nil)
        #expect(locks.take(id).isBusy && starts.begin(id, takesOver: true))
        starts.cancel(id)
        #expect(locks.take(id).isBusy, "the first start has not reported")
        reports()
        look.open()
        #expect(await yields { !starts.isStarting(id) })
        #expect(locks.take(id).lock != nil)
        room.isOpen = false
    }

    /// Continued, then moved to another account before the look for its process saw it: the chat stays the move's, and is
    /// not given back by that look.
    @Test func aMoveTakesOverAStartThatHasNotReported() async throws {
        let continuer = await open()
        let look = TestGate()
        betweenChecks = { await look.wait() }
        #expect(await refusal(of: continuer) == nil)
        for _ in 0..<20 { await Task.yield() }
        reports()
        #expect(await room.readTmuxNow())
        #expect(starts.isStarting(id))
        let switcher = makeSwitcher { [unowned self] _ in
            // Its terminal has ended and its process is about to: the first start's look is over now either way, and would
            // give the chat back.
            guard liveness.startTimes[201] != nil else { return }
            betweenChecks = { [forever] in await forever.wait() }
            look.open()
            for _ in 0..<20 { await Task.yield() }
            #expect(chats.moving == ["c1"] && starts.isStarting(id))
            #expect(await refusal(of: continuer) == .beingOpened)
            liveness.startTimes[201] = nil
        }
        try await switcher.move(moved(slot: 1), to: "main").get()
        for _ in 0..<20 { await Task.yield() }
        #expect(tmux.runs.count == 2)
        #expect(chats.moving == ["c1"] && starts.isStarting(id), "its new process has not reported")
        #expect(await refusal(of: continuer) == .beingOpened)
        room.isOpen = false
    }

    /// It has reported from its new session, and tmux has not answered yet.
    @Test func aMoveDuringAStartIsRefused() async throws {
        let continuer = await open()
        let start = TestGate()
        tmux.runGate = { await start.wait() }
        let first = Task { await continuer.continueChat(chat, in: .open, takesKeyboard: false) }
        try #require(await yields { !tmux.runs.isEmpty })
        reports()
        #expect(await makeSwitcher().move(moved(slot: nil), to: "main").failure == .notLinked("This chat is being closed or moved already."))
        #expect(!starts.begin(id, takesOver: true))
        #expect(tmux.endRequests.isEmpty && chats.moving == ["c1"], "the first still starts it")
        start.open()
        try await first.value.get()
        #expect(tmux.runs.count == 1)
        room.isOpen = false
    }

    /// The process a move saw may be another one of the chat, gone by the time the move stops: the start it took over has not
    /// reported still, and is looked for as before.
    @Test func aMoveThatFailsLeavesTheStartHeld() async {
        let continuer = await open()
        let (look, nextLook) = (TestGate(), TestGate())
        betweenChecks = { await look.wait() }
        #expect(await refusal(of: continuer) == nil)
        for _ in 0..<20 { await Task.yield() }
        reports(pid: 301)
        chats.failure = .chatFolderMissing
        #expect(await makeSwitcher().move(moved(slot: nil), to: "main").failure == .notLinked("This chat's project folder no longer exists."))
        fixture.lists.claude.removeAll { $0.id == id }
        tmux.names[id] = nil
        #expect(chats.moving == ["c1"] && starts.isStarting(id))
        #expect(await refusal(of: continuer) == .beingOpened)

        betweenChecks = { await nextLook.wait() }
        look.open()
        for _ in 0..<20 { await Task.yield() }
        #expect(chats.moving == ["c1"] && starts.isStarting(id), "tmux lists its session")
        tmux.starting = []
        nextLook.open()
        #expect(await yields { chats.moving.isEmpty && !starts.isStarting(id) })
        #expect(tmux.runs.count == 1)
        room.isOpen = false
    }

    /// Resumed in a terminal of the person's own while its transcript was looked for, or while tmux was listed.
    @Test(arguments: [true, false]) func aChatTakenUpElsewhereIsNotStartedToo(whileListed: Bool) async {
        let continuer = await open()
        let takeUp = { [unowned self] in fixture.lists.claude.append(session(id, pid: 301)) }
        if whileListed {
            tmux.refreshGate = takeUp
        } else {
            chats.onStep = { if $0 == "link" { takeUp() } }
        }
        #expect(await refusal(of: continuer) == .beingOpened)
        #expect(tmux.runs.isEmpty && processes.asked.isEmpty && isGivenBack())
        room.isOpen = false
    }

    /// One that runs since before its hooks were connected is in no store. Asked last: tmux was listed, and nothing started.
    @Test func aClaudeNobodyKnowsStartsNothing() async {
        let continuer = await open()
        var blank = session("b", pid: 402)
        blank.isBlank = true
        let reused = session("r", pid: 403)
        liveness.startTimes[403] = fixture.now.addingTimeInterval(3600)
        fixture.lists.claude += [session("k", pid: 401), blank, reused]
        let listings = tmux.refreshes
        processes.mayRun = { [unowned self] in
            #expect(tmux.refreshes == listings + 1 && tmux.runs.isEmpty)
            return true
        }
        let failure = await refusal(of: continuer)
        #expect(failure == .unknownProcess)
        #expect(failure?.message == """
            A Claude Code that Workdeck does not know runs in this chat's folder and may be this chat. \
            Quit it there, then try again.
            """)
        #expect(processes.asked.first?.id == id && processes.asked.first?.folder == project.path)
        #expect(processes.asked.first?.known == [401, 402], "the store's, and none that took a PID since")
        #expect(looks == 30, "3 s")
        #expect(tmux.runs.isEmpty && isGivenBack())
        #expect(log == ["continuing a chat on work stopped: unknownProcess"])
        room.isOpen = false
    }

    /// One in the folder just ended, or is about to report. The wait takes time: tmux is listed once more after it, and not when
    /// there was nothing to wait for.
    @Test(arguments: [0, 2]) func aClaudeThatComesOrGoesIsWaitedFor(waits: Int) async {
        let continuer = await open()
        let listings = tmux.refreshes
        var listed = 0
        tmux.runGate = { [unowned self] in listed = tmux.refreshes - listings }
        processes.mayRun = { [unowned self] in
            #expect(tmux.runs.isEmpty)
            return looks < waits
        }
        #expect(await refusal(of: continuer) == nil)
        #expect(looks == waits && tmux.runs.count == 1)
        #expect(listed == (waits == 0 ? 2 : 3), "the last one is the start's own")
        room.isOpen = false
    }

    /// `workdeck resume` begun during the wait has its session, and no `claude` yet; or tmux answers no more.
    @Test(arguments: [true, false]) func whatCameDuringTheWaitStartsNothing(isListed: Bool) async {
        let continuer = await open()
        processes.mayRun = { [unowned self] in looks == 0 }
        whileItLeaves = { [unowned self] in
            tmux.starting = ["c1"]
            tmux.refreshSucceeds = isListed
        }
        #expect(await refusal(of: continuer) == (isListed ? .alreadyInTmux("c1") : .notStarted))
        #expect(tmux.runs.isEmpty && isGivenBack())
        room.isOpen = false
    }

    /// A chat Workdeck started in the folder, which may wait there at a question before its hooks tell of it, is no `claude`
    /// nobody knows. Once it reported it is the store's to know: it may run any chat by then.
    @Test func whatWorkdeckStartedIsKnownUntilItReports() async {
        let continuer = await open()
        _ = await tmux.run("claude", baseName: "n1", in: project)
        processes.mayRun = { true }
        #expect(await refusal(of: continuer) == .unknownProcess)
        #expect(processes.asked.last?.panes == [TmuxSession(name: "n1", panePID: 9001)])
        var event = HookEvent(time: fixture.now, name: .sessionStart, sessionID: "n1")
        event.pid = 9001
        room.isOpen = false
        room.receive([event], from: .claudeCode)
        #expect(await refusal(of: continuer) == .unknownProcess)
        #expect(processes.asked.last?.panes == [])
    }

    /// It was this chat, resumed in a terminal, and is known by now.
    @Test func aClaudeThatReportsAsTheChatStartsNothing() async {
        let continuer = await open()
        processes.mayRun = { [unowned self] in looks == 0 }
        whileItLeaves = { [unowned self] in reports() }
        #expect(await refusal(of: continuer) == .beingOpened)
        #expect(tmux.runs.isEmpty && isGivenBack())
        room.isOpen = false
    }

    enum Excuse: CaseIterable { case holds, hooksConnectedSince, twoMinutes }

    /// Another chat started in the folder may be slow to report, or wait at a question: this one goes on meanwhile. One without
    /// hooks never reports, and a person may have resumed this chat in it (`/resume`): so it is no excuse for long, nor once
    /// hooks were connected, as past chats go on only then.
    @Test(arguments: Excuse.allCases) func aChatJustStartedIsExcusedForAMomentOnly(excuse: Excuse) async throws {
        let fake = try FakeTmux()
        var now = ContinuousClock.now
        let real = makeTmux(over: fake) { now }
        fake.onCall = { [weak fake] in
            guard let fake, $0.contains("new-session"), let flag = $0.firstIndex(of: "-s") else { return }
            fake.panePIDs[$0[flag + 1]] = 500
            fake.sessions?.append($0[flag + 1])
        }
        let sessions = ClaudeSessionsController(
            settings: ClaudeCodeSettings(defaults: makeTestDefaults()),
            store: ClaudeSessionStore(directory: project.appending(path: "sessions"), liveness: liveness) { fixedNow },
            hooksConnector: FakeHooksConnector(), activator: FakeActivator(), tmux: real, sleepPreventer: FakeSleepPreventer(),
            frontmostBundleID: { nil }, home: testTitleHome
        )
        let continuer = await open(starter: real)
        // It works in the folder: only its pane tells that it is another.
        processes.mayRun = { [unowned self] in processes.asked.last?.panes != [TmuxSession(name: "n1", panePID: 500)] }
        if excuse != .hooksConnectedSince { sessions.connectHooks() }
        #expect(await real.run("claude", baseName: "n1", in: project) == "n1")
        if excuse == .hooksConnectedSince { sessions.connectHooks() }
        now += .seconds(excuse == .twoMinutes ? 120 : 119)
        #expect(await refusal(of: continuer) == (excuse == .holds ? nil : .unknownProcess))
        #expect(fake.sessions == (excuse == .holds ? ["n1", "c1"] : ["n1"]))
        room.isOpen = false
    }

    /// tmux outlives Workdeck, which knows of no chat there that has no hooks or has not reported: a session with the chat's
    /// name, listed just now, may be its.
    @Test(arguments: ["c1", "c1-2"]) func aSessionOfItsNameWithNoKnownChatStartsNothing(name: String) async {
        let continuer = await open()
        tmux.starting = [name]
        let failure = await refusal(of: continuer)
        #expect(failure == .alreadyInTmux(name))
        #expect(failure?.message == """
            This chat may still run in Workdeck's tmux, so it was not started again. \
            To see it: workdeck attach --session \(name)
            """)
        #expect(tmux.runs.isEmpty && processes.asked.isEmpty && isGivenBack())
        #expect(log == ["continuing a chat on work stopped: alreadyInTmux"])
        room.isOpen = false
    }

    /// The server does not start, or does and cannot be listed.
    @Test(arguments: [true, false]) func withoutAListingNothingStarts(serverStarts: Bool) async {
        let continuer = await open()
        tmux.serverStart = { serverStarts }
        tmux.refreshSucceeds = !serverStarts
        #expect(await refusal(of: continuer) == .notStarted)
        #expect(tmux.serverStarts == 1 && tmux.runs.isEmpty && isGivenBack())
        room.isOpen = false
    }

    /// The server a logout ended left its socket, and reads as one that hangs until another is started.
    @Test func theServerIsStartedBeforeItIsListed() async {
        let continuer = await open()
        tmux.refreshSucceeds = false
        tmux.serverStart = { [unowned self] in
            tmux.refreshSucceeds = true
            return true
        }
        #expect(await refusal(of: continuer) == nil)
        #expect(tmux.runs.count == 1)
        room.isOpen = false
    }

    /// With its socket's file gone a server reads as none, which runs nothing: the start brings it back with its chats.
    @Test func aSessionTheServersStartBringsBackStartsNothing() async {
        let continuer = await open()
        tmux.serverStart = { [unowned self] in
            tmux.starting = ["c1"]
            return true
        }
        #expect(await refusal(of: continuer) == .alreadyInTmux("c1"))
        #expect(tmux.runs.isEmpty && isGivenBack())
        room.isOpen = false
    }

    /// `claude` tells of its end before it has left, and may still write the last of the transcript.
    @Test func aProcessThatIsLeavingIsWaitedFor() async {
        let continuer = await open()
        endedJustNow()
        whileItLeaves = { [unowned self] in
            #expect(tmux.runs.isEmpty)
            if looks == 3 { liveness.startTimes[77] = nil }
        }
        #expect(await refusal(of: continuer) == nil)
        #expect(looks == 3 && tmux.runs.count == 1)
        room.isOpen = false
    }

    @Test func aProcessThatStaysStartsNothing() async {
        let continuer = await open()
        endedJustNow()
        #expect(await refusal(of: continuer) == .beingOpened)
        #expect(looks == 100, "10 s")
        #expect(tmux.runs.isEmpty && isGivenBack())
        room.isOpen = false
    }

    enum NotLeaving: CaseIterable { case cleared, clearedJustNow, reused }

    /// After `/clear` the process runs another chat, which may report a moment later, and the tmux session named for this one
    /// is that chat's. A process that took the PID since is neither's.
    @Test(arguments: NotLeaving.allCases) func aProcessThatIsNoLongerTheChatsIsNotWaitedFor(which: NotLeaving) async {
        let continuer = await open()
        endedJustNow()
        let clear = { [unowned self] in
            var next = session("c2")
            next.pid = 77
            fixture.lists.claude.append(next)
            tmux.names["c2"] = "c1"
        }
        switch which {
        case .cleared: clear()
        case .clearedJustNow: whileItLeaves = clear
        case .reused: liveness.startTimes[77] = fixture.now.addingTimeInterval(60)
        }
        #expect(await refusal(of: continuer) == nil)
        #expect(looks == (which == .clearedJustNow ? 1 : 0))
        #expect(tmux.started == [which == .reused ? "c1" : "c1-2"])
        room.isOpen = false
    }

    /// tmux neither answers nor lists its sessions: the chat may run, so nothing starts it until tmux tells. It did start:
    /// the list the card sends to has it.
    @Test func anUnknownStartKeepsTheChatHeld() async {
        await fixture.source.setTitle("Review screen", for: id)
        let continuer = await open()
        let look = TestGate()
        betweenChecks = { await look.wait() }
        (tmux.runSucceeds, tmux.startsUnanswered) = (false, true)
        tmux.runGate = { [unowned self] in tmux.refreshSucceeds = false }
        #expect(await refusal(of: continuer) == .startUnknown)
        #expect(grid.pane(for: .free) == 1, "its pane is free")
        for _ in 0..<20 { await Task.yield() }
        #expect(chats.moving == ["c1"] && starts.isStarting(id))
        #expect(await refusal(of: continuer) == .beingOpened)
        #expect(tmux.runs.count == 1)

        tmux.refreshSucceeds = true
        reports()
        look.open()
        #expect(await yields { chats.moving.isEmpty })
        #expect(await room.readTmuxNow())
        await room.settle()
        #expect(room.live.first { $0.id == id }?.title == "Review screen")
        room.isOpen = false
    }

    /// What runs on an account without hooks reports nothing, so the chat may run there, whichever account it was to go on
    /// on. One that does not have it does not matter.
    @Test(arguments: ["main", "work"]) func aChatThatMayRunUnseenIsNotStarted(name: String) async {
        let continuer = await open()
        withoutHooks = [name, "home"]
        let failure = await refusal(of: continuer)
        #expect(failure == .hooksMissing(name))
        #expect(failure?.message == """
            Workdeck cannot tell whether this chat runs on \(name): its session hooks are not connected. \
            You can continue it from the Chats window.
            """)
        #expect(tmux.runs.isEmpty && isGivenBack())
        #expect(log == ["continuing a chat on work stopped: hooksMissing"])
        withoutHooks = ["home"]
        #expect(await refusal(of: continuer) == nil)
        room.isOpen = false
    }

    // MARK: Where it stops

    @Test func aGoneFolderStartsNothing() async {
        let continuer = await open()
        chats.failure = .chatFolderMissing
        let failure = await refusal(of: continuer)
        #expect(failure == .notPrepared(.chatFolderMissing) && failure?.message == "This chat's project folder no longer exists.")
        #expect(tmux.runs.isEmpty && isGivenBack())
        room.isOpen = false
    }

    /// What is missing, each with its sentence. The Chats window opening the chat is no different.
    @Test func whatIsMissingStartsNothing() async {
        let continuer = await open()
        var failures: [ChatContinueError?] = []
        chats.isOpening = true
        failures.append(await refusal(of: continuer))
        chats.isOpening = false
        chats.summaries = []
        failures.append(await refusal(of: continuer))
        accounts.removeLast()
        failures.append(await refusal(of: continuer))
        tmux.isAvailable = false
        failures.append(await refusal(of: continuer))
        #expect(failures == [.beingOpened, .chatMissing, .accountMissing("work"), .tmuxMissing])
        #expect(failures.map { $0?.message } == [
            "This chat is being opened already.", "This chat's transcript was not found.", "The account work is turned off or removed.",
            "Needs tmux: brew install tmux",
        ])
        #expect(tmux.runs.isEmpty && isGivenBack())
        room.isOpen = false
    }

    // MARK: The list, the keyboard, the window

    /// Resumed, the chat has nothing new in it, and such a chat has no row until its first prompt.
    @Test func itIsListedBeforeItsFirstPrompt() async throws {
        await fixture.source.setTitle("Review screen", for: id)
        let continuer = await open()
        #expect(await refusal(of: continuer) == nil)
        reports()
        await room.settle()
        let row = try #require(room.live.first { $0.id == id })
        #expect(row.title == "Review screen" && row.chat.account == "work" && row.tmuxSession == "c1")
        room.isOpen = false
    }

    private let list = NSObject(), field = NSObject()

    @Test func itsPaneTakesTheKeyboard() async throws {
        let continuer = await open()
        grid.isKeyWindow = { true }
        grid.keyboardOwner = { [list] in ObjectIdentifier(list) }
        try await continuer.continueChat(chat, in: .open, takesKeyboard: true).get()
        #expect(grid.focusRequest == 1)
        room.isOpen = false
    }

    enum Keyboard: CaseIterable { case inAField, inAnotherWindow, onItsWayToAPane, inThePicker, inTheNextOpening, notAskedFor }

    /// What is typed elsewhere while the chat starts, with its Return, must not reach the agent. In a window opened again
    /// another view may be where the one that had the keyboard was.
    @Test(arguments: Keyboard.allCases) func theKeyboardThatMovedStaysThere(keyboard: Keyboard) async throws {
        let continuer = await open()
        var (owner, isKey) = (list, true)
        grid.isKeyWindow = { isKey }
        grid.keyboardOwner = { ObjectIdentifier(owner) }
        tmux.runGate = { [unowned self] in
            switch keyboard {
            case .inAField: owner = field
            case .inAnotherWindow: isKey = false
            case .onItsWayToAPane: grid.focus(0)
            case .inThePicker: grid.openPicker(for: 0)
            case .inTheNextOpening:
                room.isOpen = false
                room.isOpen = true
                await room.settle()
            case .notAskedFor: break
            }
        }
        try await continuer.continueChat(chat, in: .open, takesKeyboard: keyboard != .notAskedFor).get()
        #expect(grid.grid.onScreen == ["a", "c1"])
        #expect(grid.focusRequest == (keyboard == .onItsWayToAPane ? 0 : nil))
        #expect(grid.pickerSlot == (keyboard == .inThePicker ? 0 : nil))
        room.isOpen = false
    }

    /// The window's one editor types in all its fields: from one field to another the keyboard has moved.
    @Test func anotherFieldIsAnotherOwner() {
        let window = OffscreenWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 200, height: 100), styleMask: [.titled],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let keys = ControlRoomWindowKeys.KeyView(), fields = [NSTextField(), NSTextField()]
        #expect(keys.keyboardOwner == nil)
        for view in [keys] + fields { window.contentView?.addSubview(view) }
        let owners = [fields[0], fields[1], fields[0]].map { field in
            #expect(window.makeFirstResponder(field) && window.firstResponder is NSTextView)
            return keys.keyboardOwner
        }
        #expect(owners[0] != nil && owners[0] == owners[2] && owners[0] != owners[1])
        window.close()
    }

    /// Closed as the chat starts: it waits in its pane for the window, and no Terminal window comes up for it.
    @Test func withTheWindowClosedItWaitsInItsPane() async throws {
        let continuer = await open()
        tmux.runGate = { [unowned self] in room.isOpen = false }
        try await continuer.continueChat(chat, in: .open, takesKeyboard: true).get()
        #expect(tmux.openedInTerminal.isEmpty && tmux.attached.isEmpty)
        room.isOpen = true
        await room.settle()
        #expect(grid.grid.onScreen == ["a", "c1"] && grid.isPinned(1) && grid.focusRequest == nil)
        room.isOpen = false
    }

    // MARK: Privacy

    @Test func logsNameTheAccountOnly() async {
        let continuer = await open()
        chats.failure = .conflict(target: "Secret account")
        _ = await refusal(of: continuer)
        chats.failure = nil
        tmux.runSucceeds = false
        #expect(await refusal(of: continuer)?.message == "The chat did not start in Workdeck's tmux.")
        tmux.runSucceeds = true
        #expect(await refusal(of: continuer) == nil)
        #expect(log == [
            "continuing a chat on work stopped: notPrepared", "continuing a chat on work stopped: notStarted", "continued a chat on work",
        ])
        for error in [ChatContinueError.accountMissing("Secret"), .notPrepared(.conflict(target: "Secret"))] {
            #expect(!"\(error) \(String(reflecting: error))".contains("Secret") && Mirror(reflecting: error).children.isEmpty)
        }
        room.isOpen = false
    }
}

private extension Result {
    var failure: Failure? {
        guard case .failure(let error) = self else { return nil }
        return error
    }
}
