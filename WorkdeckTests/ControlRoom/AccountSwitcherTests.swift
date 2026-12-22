import Foundation
import Testing
@testable import Workdeck

/// Continuing a chat on another account (dialogs spec §5, "Continue, in this order"): the real grid and window model over
/// fakes for tmux, the processes, the link and the time. No `claude` runs, and no test waits.
@MainActor
final class AccountSwitcherTests {
    private let fixture = ControlRoomFixture()
    private let liveness = FakeLiveness()
    private let chats = FakeChatMoving()
    private let project = makeTemporaryDirectory()
    private var accounts: [ClaudeInstance] = []
    private var room: ControlRoomController!
    private var grid: ControlRoomGridController!
    private var steps: [String] = []
    private var log: [String] = []
    private var waited: Duration = .zero
    /// How many checks after its terminal ended the chat's process is still there.
    private var leavesAfter = 2
    /// Runs in each wait, before the process may leave.
    private var whileWaiting: () async -> Void = {}
    /// The switcher's other waits: between two looks for a chat tmux did not answer about, and between two looks for the
    /// new process of a chat that moved, which this never ends by itself.
    private var betweenLooks: () async -> Void = {}
    private var betweenChecks: () async -> Void
    private let forever = TestGate()

    private var tmux: FakeWorkdeckTmux { fixture.tmux }
    private let id = "c1"
    private let pid: Int32 = 101

    init() {
        let home = URL(filePath: "/Users/test")
        betweenChecks = { [forever] in await forever.wait() }
        accounts = [.main(home: home), .extra(named: "work", home: home), .extra(named: "dev", home: home)]
    }

    deinit { try? FileManager.default.removeItem(at: project) }

    private func session(_ id: String, _ status: SessionStatus = .idle, pid: Int32? = nil, instance: String? = nil) -> ClaudeSession {
        var session = ClaudeSession(id: id, cwd: "/p/gone", status: status, since: fixedNow, lastEventAt: fixedNow)
        session.pid = pid
        session.instance = instance
        if let pid { liveness.startTimes[pid] = fixedNow.addingTimeInterval(-60) }
        return session
    }

    /// The chat `c1` of `main` runs as process 101 in the tmux session `c1`; `others` run in sessions of their names. The
    /// window is open and tmux was read, so the automatic panes are filled.
    @discardableResult
    private func open(
        _ saved: ControlRoomGrid = ControlRoomGrid(layout: .twoByOne, slots: ["a", "c1"], pinned: [0, 1]),
        others: [String: SessionStatus] = ["a": .idle], status: SessionStatus = .working
    ) async -> AccountSwitcher {
        fixture.lists.claude = [session(id, status, pid: pid)] + others.keys.sorted().map { session($0, others[$0] ?? .idle) }
        tmux.names = Dictionary(uniqueKeysWithValues: fixture.lists.claude.map { ($0.id, $0.id) })
        chats.summaries = [ChatSummary(id: id, owner: "main", projectDirectoryName: "-p", cwd: project.path, title: "Secret title",
                                       modifiedAt: fixedNow, size: 1, projectExists: true)]
        chats.onStep = { [unowned self] in steps.append($0) }
        tmux.endGate = { [unowned self] in
            steps.append("end")
            if leavesAfter == 0 { liveness.startTimes[pid] = nil }
        }
        tmux.runGate = { [unowned self] in
            #expect(liveness.startTimes[pid] == nil, "two processes would write one transcript")
            steps.append("resume")
        }
        let defaults = makeTestDefaults()
        ControlRoomGridStore(defaults: defaults).save(saved)
        room = fixture.makeController(liveness: liveness)
        grid = fixture.makeGrid(for: room, defaults: defaults)
        tmux.showsInControlRoom = { [unowned self] in grid.show(session: $0, isNew: $1) }
        room.isOpen = true
        await room.settle()
        let sleep: (Duration) async -> Void = { [weak self, forever] in
            guard $0 == AccountSwitcher.endCheckInterval else {
                // A chat that never reports is still looked for when its test is over.
                guard let pause = $0 < .seconds(1) ? self?.betweenLooks : self?.betweenChecks else { return await forever.wait() }
                return await pause()
            }
            guard let self else { return }
            steps.append("wait")
            waited += $0
            await whileWaiting()
            leavesAfter -= 1
            if leavesAfter == 0 { liveness.startTimes[pid] = nil }
        }
        return AccountSwitcher(
            tmux: tmux, controlRoom: room, grid: grid, chats: chats,
            starts: ChatStartGuard(tmux: tmux, controlRoom: room, chats: chats, sleep: sleep),
            accounts: { [unowned self] in accounts }, sleep: sleep, log: { [unowned self] in log.append($0) }
        )
    }

    private func chat(slot: Int? = 1, isMidTask: Bool = false) -> ChatToMove {
        ChatToMove(sessionID: id, tmuxSession: id, slot: slot, account: "main", isMidTask: isMidTask, project: "Secret project", title: "Secret title")
    }

    private func command(prompt: String = "") -> String {
        "cd '\(project.path)' && CLAUDE_CONFIG_DIR='/Users/test/.claude-work' CLAUDE_CODE_TMUX_TRUECOLOR=1 claude --resume c1" + prompt
    }

    private var commandForAShell: String {
        "cd '\(project.path)' && CLAUDE_CONFIG_DIR='/Users/test/.claude-work' claude --resume c1"
    }

    /// The pane is one like any other again, and the Chats window may open the chat.
    private func isGivenBack(_ slot: Int) -> Bool {
        grid.accepts(["a"], in: slot) && chats.moving.isEmpty
    }

    /// The hook of `claude --resume` on `account`, once it runs: a chat with nothing new in it.
    private func reports(on account: String = "work", pid: Int32 = 201) {
        var resumed = session(id, pid: pid, instance: account)
        resumed.isBlank = true
        fixture.lists.claude.removeAll { $0.id == id }
        fixture.lists.claude.insert(resumed, at: 0)
        tmux.names[id] = tmux.started.last ?? id
    }

    // MARK: The order

    @Test func theOrderIsLinkEndResume() async throws {
        let switcher = await open()
        try await switcher.move(chat(), to: "work").get()
        #expect(steps == ["find", "link", "end", "wait", "wait", "resume"])
        #expect(chats.linked == ["work/c1"])
        #expect(tmux.endRequests == ["c1"])
        #expect(tmux.runs.map(\.baseName) == ["c1"])
        #expect(log == ["moved a chat to another account"])
        room.isOpen = false
    }

    @Test(arguments: [true, false]) func midTaskSaysContinueAndIdleSaysNothing(isMidTask: Bool) async throws {
        let switcher = await open(status: isMidTask ? .working : .idle)
        try await switcher.move(chat(isMidTask: isMidTask), to: "work").get()
        #expect(tmux.runs.map(\.command) == [command(prompt: isMidTask ? " -- 'Continue.'" : "")])
        #expect(tmux.runs.map(\.directory) == [project])
        room.isOpen = false
    }

    /// Back on `main`, which has the chat itself: no `CLAUDE_CONFIG_DIR`.
    @Test func aChatGoesBackToItsOwnersAccount() async throws {
        let switcher = await open()
        fixture.lists.claude[0].instance = "work"
        chats.summaries[0].linkedInto = ["work"]
        var chat = chat()
        chat.account = "work"
        try await switcher.move(chat, to: "main").get()
        #expect(tmux.runs.map(\.command) == ["cd '\(project.path)' && CLAUDE_CODE_TMUX_TRUECOLOR=1 claude --resume c1"])
        room.isOpen = false
    }

    /// The folder is the transcript's, never the one the chat went to; a worktree's has its branch's name, which tmux's
    /// arguments do not hold.
    @Test func aWorktreesChatResumesThere() async throws {
        let worktree = project.appending(path: ".claude/worktrees/secret-branch")
        let switcher = await open()
        chats.summaries[0].cwd = worktree.path
        try await switcher.move(chat(), to: "work").get()
        #expect(tmux.runs.map(\.directory) == [project])
        #expect(tmux.runs.first?.command.hasPrefix("cd '\(worktree.path)' && ") == true)
        room.isOpen = false
    }

    // MARK: Where it stops

    @Test func aFailedLinkEndsNothing() async {
        let switcher = await open()
        chats.failure = .conflict(target: "work")
        #expect(await switcher.move(chat(), to: "work").failure == .notLinked("work already has its own chat with this ID."))
        chats.failure = .chatFolderMissing
        #expect(await switcher.move(chat(), to: "work").failure == .notLinked("This chat's project folder no longer exists."))
        chats.summaries = []
        #expect(await switcher.move(chat(), to: "work").failure == .notLinked("This chat's transcript was not found."))
        accounts.remove(at: 1)
        #expect(await switcher.move(chat(), to: "work").failure == .notLinked("The account work is turned off or removed."))
        tmux.isAvailable = false
        #expect(await switcher.move(chat(), to: "dev").failure == .notLinked("Needs tmux: brew install tmux"))
        #expect(tmux.endRequests.isEmpty && tmux.runs.isEmpty)
        #expect(grid.grid.session(in: 1) == "c1")
        #expect(isGivenBack(1))
        #expect(log.allSatisfy { $0 == "moving a chat to another account stopped: notLinked" } && log.count == 5)
        room.isOpen = false
    }

    /// tmux refuses and still lists the session: the chat goes on where it was. The card says so, not the × path's.
    @Test func aSessionThatStaysStartsNothing() async {
        let switcher = await open()
        tmux.endSucceeds = false
        leavesAfter = .max
        #expect(await switcher.move(chat(), to: "work").failure == .notEnded)
        #expect(steps.prefix(3) == ["find", "link", "end"] && !steps.contains("resume"))
        #expect(waited == .seconds(2), "its process is asked too, not for long")
        #expect(tmux.runs.isEmpty)
        #expect(!grid.closeFailed && grid.grid.session(in: 1) == "c1")
        #expect(room.tmuxChats["c1"] != nil)
        #expect(isGivenBack(1))
        room.isOpen = false
    }

    /// The session ended by itself a moment before: that is as good, once its process is gone.
    @Test func aSessionGoneAlreadyIsNoFailure() async throws {
        let switcher = await open()
        tmux.endGate = { [unowned self] in tmux.names["c1"] = nil }
        try await switcher.move(chat(), to: "work").get()
        #expect(tmux.runs.count == 1)
        room.isOpen = false
    }

    /// tmux ended the session, and neither its answer nor the listing after it came: what counts is the process.
    @Test(arguments: [true, false]) func anEndTmuxDidNotAnswerForIsNoFailure(closesWindow: Bool) async throws {
        let switcher = await open()
        tmux.endGate = { [unowned self] in
            steps.append("end")
            tmux.names["c1"] = nil
            tmux.refreshSucceeds = false
            if closesWindow { room.isOpen = false }
        }
        whileWaiting = { [unowned self] in tmux.refreshSucceeds = true }
        try await switcher.move(chat(), to: "work").get()
        #expect(steps == ["find", "link", "end", "wait", "wait", "resume"])
        #expect(tmux.endRequests == ["c1"], "asked once")
        #expect(tmux.started == ["c1"])
        room.isOpen = false
    }

    @Test func aProcessThatOutlivesItsSessionStartsNothing() async {
        let switcher = await open()
        leavesAfter = .max
        #expect(await switcher.move(chat(isMidTask: true), to: "work").failure == .stillRunning(command: commandForAShell))
        #expect(waited == .seconds(10))
        #expect(tmux.runs.isEmpty)
        #expect(tmux.endRequests == ["c1"], "asked once")
        #expect(isGivenBack(1))
        #expect(log == ["moving a chat to another account stopped: stillRunning"])
        room.isOpen = false
    }

    @Test func aProcessThatLeavesAtTheLastMomentIsGone() async throws {
        let switcher = await open()
        leavesAfter = 100
        try await switcher.move(chat(), to: "work").get()
        #expect(waited == .seconds(10))
        room.isOpen = false
    }

    /// Another process that got the PID started at another time: the chat's own is gone.
    @Test func aPIDTakenByAnotherProcessIsNotTheChat() async throws {
        let switcher = await open()
        tmux.runGate = nil
        tmux.endGate = { [unowned self] in liveness.startTimes[pid] = fixedNow.addingTimeInterval(300) }
        leavesAfter = .max
        try await switcher.move(chat(), to: "work").get()
        #expect(waited == .zero && tmux.runs.count == 1)
        room.isOpen = false
    }

    @Test func aChatWithoutAProcessCannotBeMoved() async {
        let switcher = await open()
        fixture.lists.claude[0].pid = nil
        #expect(await switcher.move(chat(), to: "work").failure == .notLinked("Workdeck cannot tell which process runs this chat."))
        // One that is gone, or is another program's by now.
        let refused = SwitchError.notLinked("This chat no longer runs in Workdeck's tmux.")
        fixture.lists.claude[0].pid = 102
        #expect(await switcher.move(chat(), to: "work").failure == refused)
        liveness.startTimes[102] = fixedNow.addingTimeInterval(60)
        #expect(await switcher.move(chat(), to: "work").failure == refused)
        // One in another terminal: ending this one would not end the chat.
        fixture.lists.claude[0].pid = pid
        tmux.names["c1"] = "elsewhere"
        #expect(await switcher.move(chat(), to: "work").failure == refused)
        // It ended while the card read its terminal, and has left the list.
        fixture.lists.claude.removeFirst()
        #expect(await switcher.move(chat(), to: "work").failure == refused)
        #expect(steps.isEmpty && tmux.endRequests.isEmpty)
        room.isOpen = false
    }

    /// `/clear` while the chats were read: the terminal runs another chat now, which is not ended.
    @Test func aTerminalThatRunsAnotherChatIsNotEnded() async {
        let switcher = await open()
        chats.onStep = { [unowned self] step in
            if step == "link" { fixture.lists.claude[0] = session("cleared", pid: pid) }
        }
        #expect(await switcher.move(chat(), to: "work").failure == .notLinked("This chat no longer runs in Workdeck's tmux."))
        #expect(tmux.endRequests.isEmpty && tmux.runs.isEmpty)
        #expect(isGivenBack(1))
        room.isOpen = false
    }

    /// It ended by itself then: nothing is left to end, and it does not "stay" anywhere.
    @Test func aChatThatEndedWhileItWasReadIsSaidToHave() async {
        let switcher = await open()
        chats.onStep = { [unowned self] step in
            if step == "link" { liveness.startTimes[pid] = nil }
        }
        #expect(await switcher.move(chat(), to: "work").failure == .notLinked("This chat no longer runs in Workdeck's tmux."))
        #expect(tmux.endRequests.isEmpty && tmux.runs.isEmpty)
        room.isOpen = false
    }

    /// Continued by hand, in a terminal of the person's own, before the old process had left.
    @Test func aChatTakenUpElsewhereIsNotStartedToo() async {
        let switcher = await open()
        whileWaiting = { [unowned self] in fixture.lists.claude[0] = session(id, pid: 301) }
        #expect(await switcher.move(chat(), to: "work").failure == .stillRunning(command: commandForAShell))
        #expect(tmux.runs.isEmpty)
        room.isOpen = false
    }

    /// The command is the one Workdeck ran, for the person's own shell: no prompt, nothing for tmux.
    @Test func aFailedResumeOffersTheCommand() async {
        let switcher = await open()
        tmux.runSucceeds = false
        let failure = await switcher.move(chat(isMidTask: true), to: "work").failure
        #expect(failure == .notStarted(command: commandForAShell))
        #expect(failure?.command == commandForAShell)
        #expect(steps.last == "resume")
        #expect(isGivenBack(1))
        #expect(log == ["moving a chat to another account stopped: notStarted"])
        room.isOpen = false
    }

    // MARK: A start tmux does not answer for

    /// The session is there all the same: the command offered then would be a second writer. It shows in the pane kept
    /// for it.
    @Test func aStartThatCameWithoutAnAnswerCounts() async throws {
        let switcher = await open()
        (tmux.runSucceeds, tmux.startsUnanswered) = (false, true)
        whileWaiting = { [unowned self] in grid.clientEnded("c1") }
        try await switcher.move(chat(), to: "work").get()
        #expect(tmux.runs.count == 1)
        #expect(grid.grid.onScreen == ["a", "c1"] && grid.attaches["c1"] == 1 && grid.endedClients.isEmpty)
        #expect(tmux.attached.isEmpty && tmux.openedInTerminal.isEmpty)
        #expect(log == ["moved a chat to another account"])
        room.isOpen = false
    }

    /// No pane showed it and none can take it: it opens in Terminal, as the card said, answered or not. Opened as any chat
    /// it would open nowhere: the grid says of one that moves that its pane comes in a moment.
    @Test(arguments: [true, false]) func aChatWithoutAPaneOpensInTerminal(isAnswered: Bool) async throws {
        let switcher = await open(ControlRoomGrid(layout: .twoByOne, slots: ["a", "b"], pinned: [0, 1]), others: ["a": .idle, "b": .idle])
        #expect(grid.newChatPane(for: .open) == nil)
        (tmux.runSucceeds, tmux.startsUnanswered) = (isAnswered, !isAnswered)
        try await switcher.move(chat(slot: nil), to: "work").get()
        #expect(tmux.openedInTerminal == ["c1"] && tmux.attached.isEmpty)
        #expect(grid.grid.onScreen == ["a", "b"])
        room.isOpen = false
    }

    /// After `/clear` a session of the chat's name runs another chat: it was there before, so it is not the chat's.
    @Test func aSessionThatWasThereBeforeIsNotTheStart() async {
        let switcher = await open(others: ["a": .idle, "cleared": .idle])
        tmux.names = ["a": "a", "cleared": "c1", "c1": "c1-2"]
        #expect(await room.readTmuxNow())
        // One more since that listing.
        whileWaiting = { [unowned self] in tmux.names["another"] = "c1-3" }
        tmux.runSucceeds = false
        var chat = chat(slot: nil)
        chat.tmuxSession = "c1-2"
        #expect(await switcher.move(chat, to: "work").failure == .notStarted(command: commandForAShell))
        #expect(tmux.endRequests == ["c1-2"])
        room.isOpen = false
    }

    /// Its script was gone when it came: the session ended at once, and nothing runs the chat.
    @Test func aStartThatEndsAtOnceIsNone() async {
        let switcher = await open()
        (tmux.runSucceeds, tmux.startsUnanswered) = (false, true)
        betweenLooks = { [unowned self] in tmux.starting = [] }
        #expect(await switcher.move(chat(), to: "work").failure == .notStarted(command: commandForAShell))
        room.isOpen = false
    }

    /// tmux does not list its sessions either, or takes too long to: no command, and the Chats window leaves the chat
    /// alone until tmux tells.
    @Test(arguments: [true, false]) func aStartNobodyKnowsOfOffersNoCommand(hangs: Bool) async throws {
        let switcher = await open()
        tmux.runSucceeds = false
        let answers = TestGate()
        tmux.runGate = { [unowned self] in
            if hangs { tmux.refreshGate = { await answers.wait() } } else { tmux.refreshSucceeds = false }
        }
        betweenChecks = { [unowned self] in
            await answers.wait()
            tmux.refreshSucceeds = true
        }
        let failure = await switcher.move(chat(isMidTask: true), to: "work").failure
        #expect(failure == .startUnknown && failure?.command == nil)
        #expect(grid.accepts(["a"], in: 1), "its pane is free")
        #expect(log == ["moving a chat to another account stopped: startUnknown"])
        for _ in 0..<20 { await Task.yield() }
        #expect(chats.moving == ["c1"])
        answers.open()
        #expect(await yields { chats.moving.isEmpty })
        room.isOpen = false
    }

    // MARK: Until the new process reports

    /// The new `claude` tells of itself only once it runs, and until then the chat reads as not open: one click in the
    /// Chats window would run it twice.
    @Test func theChatsWindowWaitsForTheNewProcess() async throws {
        let switcher = await open(status: .idle)
        var checks = 0
        betweenChecks = { [unowned self] in
            checks += 1
            #expect(chats.moving == ["c1"], "check \(checks)")
            // A listing that fails says nothing of the session.
            tmux.refreshSucceeds = checks != 1
            if checks == 3 { reports() }
        }
        try await switcher.move(chat(), to: "work").get()
        #expect(grid.accepts(["a"], in: 1), "the pane does not wait")
        #expect(await yields { chats.moving.isEmpty })
        #expect(checks == 3)
        room.isOpen = false
    }

    /// `claude` could not start there (no login, a bad folder): the chat is free again.
    @Test func aChatWhoseNewSessionIsGoneMayBeOpened() async throws {
        let switcher = await open()
        var checks = 0
        betweenChecks = { [unowned self] in
            checks += 1
            if checks == 2 { tmux.starting = [] }
        }
        try await switcher.move(chat(), to: "work").get()
        #expect(await yields { chats.moving.isEmpty })
        #expect(checks == 2)
        room.isOpen = false
    }

    /// Moved on while the last move still looks for its process: the chat stays the second move's.
    @Test func theNextMoveTakesTheChatOver() async throws {
        let switcher = await open()
        let gate = TestGate()
        betweenChecks = { await gate.wait() }
        try await switcher.move(chat(), to: "work").get()
        for _ in 0..<20 { await Task.yield() }
        reports()
        #expect(await room.readTmuxNow())
        leavesAfter = .max
        betweenChecks = { [forever] in await forever.wait() }
        whileWaiting = { [unowned self] in
            gate.open()
            for _ in 0..<20 { await Task.yield() }
            #expect(chats.moving == ["c1"])
            liveness.startTimes[201] = nil
        }
        var next = chat()
        next.account = "work"
        chats.summaries[0].linkedInto = ["work"]
        try await switcher.move(next, to: "dev").get()
        for _ in 0..<20 { await Task.yield() }
        #expect(chats.moving == ["c1"])
        #expect(tmux.runs.count == 2)
        room.isOpen = false
    }

    // MARK: The pane

    @Test(arguments: [true, false]) func theChatReturnsToItsPaneAndPin(isPinned: Bool) async throws {
        let switcher = await open(ControlRoomGrid(layout: .twoByOne, slots: ["a", isPinned ? "c1" : nil], pinned: isPinned ? [0, 1] : [0]))
        #expect(grid.grid.session(in: 1) == "c1" && grid.isPinned(1) == isPinned)
        // As the pane's client tells it, once tmux ended the session.
        whileWaiting = { [unowned self] in
            grid.clientEnded("c1")
            #expect(grid.grid.session(in: 1) == "c1", "its last screen stays meanwhile")
        }
        try await switcher.move(chat(), to: "work").get()
        #expect(grid.grid.onScreen == ["a", "c1"] && grid.isPinned(1) == isPinned && grid.isPinned(0))
        // The same name: a new terminal attaches to the new session.
        #expect(grid.attaches["c1"] == 1 && grid.endedClients.isEmpty)
        #expect(grid.focusRequest == nil, "no card waits for it")
        #expect(tmux.openedInTerminal.isEmpty)
        #expect(grid.accepts(["a"], in: 1))
        room.isOpen = false
    }

    /// The new session has the old one's name, and the pane's client has not told its end yet: the pane attaches again all
    /// the same, or it would keep the old screen.
    @Test func aPaneWhoseClientHasNotToldItsEndAttachesAgain() async throws {
        let switcher = await open()
        try await switcher.move(chat(), to: "work").get()
        #expect(tmux.started == ["c1"])
        #expect(grid.attaches["c1"] == 1 && grid.endedClients.isEmpty)
        room.isOpen = false
    }

    /// No pane shows it and it waits, as a chat does that asked something before its limit: the fill does not bring it on
    /// screen as it goes.
    @Test func aWaitingChatIsNotFilledInWhileItMoves() async throws {
        let switcher = await open(ControlRoomGrid(layout: .twoByOne, slots: ["a", "b"], pinned: [0, 1]), others: ["a": .idle, "b": .idle], status: .waiting)
        #expect(grid.grid.onScreen == ["a", "b"])
        chats.onStep = { [unowned self] step in
            guard step == "link" else { return }
            grid.togglePin(1)
            #expect(grid.grid.onScreen == ["a", "b"])
        }
        try await switcher.move(chat(slot: nil), to: "work").get()
        #expect(grid.grid.onScreen == ["a", "c1"])
        room.isOpen = false
    }

    /// The pane shows a session of another name, a quick note's: the chat's new one is named by its ID.
    @Test func aSessionOfAnotherNameGivesWayInItsPane() async throws {
        let switcher = await open()
        grid.clear(1)
        tmux.names["c1"] = "note"
        #expect(await room.readTmuxNow())
        grid.place("note", in: 1)
        var chat = chat()
        chat.tmuxSession = "note"
        try await switcher.move(chat, to: "work").get()
        #expect(tmux.endRequests == ["note"])
        #expect(grid.grid.onScreen == ["a", "c1"] && grid.isPinned(1))
        room.isOpen = false
    }

    /// From the end of its terminal to the chat's return the pane is in nobody's reach, and neither is the chat.
    @Test func theFillLeavesThePaneAlone() async throws {
        let switcher = await open(ControlRoomGrid(layout: .twoByOne, slots: ["a"], pinned: [0]))
        #expect(grid.grid.session(in: 1) == "c1")
        whileWaiting = { [unowned self] in
            grid.clientEnded("c1")
            if fixture.lists.claude.allSatisfy({ $0.id != "w" }) {
                fixture.lists.claude.append(session("w", .waiting))
                tmux.names["w"] = "w"
            }
            await room.settle()
            #expect(await room.readTmuxNow())
            #expect(room.tmuxChats["w"] != nil && grid.isEnded("c1"))
            #expect(grid.grid.session(in: 1) == "c1", "the fill")
            #expect(!grid.accepts(["w"], in: 1) && !grid.drop(["w"], in: 1), "a drop")
            #expect(!grid.show(session: "w", isNew: false), "Open")
            #expect(!grid.show(session: "n", isNew: true), "a new chat")
            grid.openPicker(for: 1)
            #expect(grid.pickerSlot == nil, "a pick")
            await grid.close(1, session: "c1")
            #expect(grid.grid.session(in: 1) == "c1" && grid.closeConfirmation == nil, "its ×")
        }
        try await switcher.move(chat(), to: "work").get()
        #expect(waited == .milliseconds(200))
        #expect(grid.grid.onScreen == ["a", "c1"])
        #expect(tmux.endRequests == ["c1"])
        room.isOpen = false
    }

    /// Before its terminal ends the chat is not put elsewhere either.
    @Test func theChatStaysInItsPaneUntilItEnds() async throws {
        let switcher = await open()
        chats.onStep = { [unowned self] _ in
            #expect(!grid.accepts(["c1"], in: 0))
            grid.openPicker(for: 0)
            grid.choose(.chat("c1"))
            #expect(grid.grid.onScreen == ["a", "c1"])
            // The notch's click finds it where it is.
            #expect(grid.show(session: "c1", isNew: false))
            #expect(grid.grid.onScreen == ["a", "c1"])
        }
        try await switcher.move(chat(), to: "work").get()
        #expect(grid.grid.onScreen == ["a", "c1"])
        room.isOpen = false
    }

    /// A click on the chat in the notch, or Return on its row, while it moves: its pane is not attached to the session that
    /// is gone, and a chat without one is not placed in its old session.
    @Test func openingAChatThatMovesLeavesItWhereItIs() async throws {
        let switcher = await open()
        whileWaiting = { [unowned self] in
            grid.clientEnded("c1")
            #expect(grid.show(session: "c1", isNew: false))
            #expect(grid.attaches["c1"] == nil && grid.endedClients == ["c1"])
        }
        try await switcher.move(chat(), to: "work").get()
        #expect(grid.attaches["c1"] == 1)
        room.isOpen = false
    }

    @Test func openingAChatThatMovesWithoutAPaneDoesNotPlaceIt() async throws {
        let switcher = await open(ControlRoomGrid(layout: .twoByOne, slots: ["a"], pinned: [0]), others: ["a": .idle, "b": .working], status: .idle)
        grid.place("b", in: 1)
        grid.togglePin(1)
        chats.onStep = { [unowned self] _ in
            #expect(grid.show(session: "c1", isNew: false))
            #expect(grid.grid.onScreen == ["a", "b"] && grid.focusRequest == nil)
        }
        try await switcher.move(chat(slot: nil), to: "work").get()
        #expect(grid.grid.onScreen == ["a", "c1"])
        room.isOpen = false
    }

    /// Ended and not started again: an automatic pane is one whose chat ended, and fills.
    @Test func aPaneWhoseChatDidNotComeBackFills() async {
        let switcher = await open(ControlRoomGrid(layout: .twoByOne, slots: ["a"], pinned: [0]))
        whileWaiting = { [unowned self] in
            grid.clientEnded("c1")
            fixture.lists.claude = [session("a"), session("w", .waiting)]
            tmux.names["w"] = "w"
            await room.settle()
        }
        tmux.runSucceeds = false
        #expect(await switcher.move(chat(), to: "work").failure == .notStarted(command: commandForAShell))
        #expect(grid.grid.onScreen == ["a", "w"])
        room.isOpen = false
    }

    /// Offered from the list: no pane shows the chat. It goes where Open would put it, pinned as Open pins it, which is the
    /// pane the card named, whatever waits meanwhile.
    @Test func aChatWithoutAPaneIsPlacedAsOpenWould() async throws {
        let switcher = await open(ControlRoomGrid(layout: .twoByOne, slots: ["a"], pinned: [0]), others: ["a": .idle, "b": .waiting], status: .idle)
        #expect(grid.grid.onScreen == ["a", "b"])
        #expect(await switcher.move(chat(slot: 1), to: "work").failure == .notLinked("This chat's pane changed just now."))
        #expect(steps.isEmpty && isGivenBack(1))
        fixture.lists.claude[2].status = .idle
        await room.settle()
        #expect(grid.newChatPane(for: .open) == NewChatPane(number: 2, replaces: "gone › new chat"))
        whileWaiting = { [unowned self] in
            if fixture.lists.claude.allSatisfy({ $0.id != "w" }) {
                fixture.lists.claude.append(session("w", .waiting))
                tmux.names["w"] = "w"
            }
            await room.settle()
            #expect(grid.grid.onScreen == ["a", "b"])
        }
        try await switcher.move(chat(slot: nil), to: "work").get()
        #expect(tmux.endRequests == ["c1"])
        #expect(grid.grid.onScreen == ["a", "c1"] && grid.isPinned(1))
        #expect(room.tmuxChats["b"] != nil)
        room.isOpen = false
    }

    // MARK: One at a time, to its end

    @Test func twoMovesOfOneChatDoNotOverlap() async throws {
        let switcher = await open()
        let gate = TestGate()
        tmux.endGate = { [unowned self] in
            steps.append("end")
            await gate.wait()
        }
        let first = Task { await switcher.move(chat(), to: "work") }
        try #require(await yields { !tmux.endRequests.isEmpty })
        #expect(await switcher.move(chat(), to: "dev").failure == .notLinked("This chat is being closed or moved already."))
        #expect(chats.moving == ["c1"], "the first still moves it")
        gate.open()
        try await first.value.get()
        #expect(tmux.endRequests == ["c1"] && tmux.runs.count == 1 && chats.linked == ["work/c1"])
        room.isOpen = false
    }

    @Test func aMoveDuringACloseDoesNothing() async {
        let switcher = await open(status: .idle)
        let gate = TestGate()
        tmux.refreshGate = { await gate.wait() }
        let closing = Task { await grid.close(1, session: "c1") }
        for _ in 0..<20 { await Task.yield() }
        #expect(await switcher.move(chat(), to: "work").failure == .notLinked("This chat is being closed or moved already."))
        #expect(steps.isEmpty)
        gate.open()
        await closing.value
        #expect(tmux.endRequests.isEmpty && grid.closeConfirmation != nil, "its × asks as ever")
        room.isOpen = false
    }

    @Test func aChatWhosePaneIsKeptForAnotherIsNotMoved() async {
        let switcher = await open()
        grid.reserve(.slot(1), for: "n")
        #expect(await switcher.move(chat(), to: "work").failure == .notLinked("This chat's pane is kept for another chat that is starting."))
        #expect(steps.isEmpty && tmux.endRequests.isEmpty)
        room.isOpen = false
    }

    /// "Continue Anyway" in the Chats window, still starting its own `claude`.
    @Test func aChatTheChatsWindowIsOpeningIsNotMoved() async {
        let switcher = await open()
        chats.isOpening = true
        #expect(await switcher.move(chat(), to: "work").failure == .notLinked("The Chats window is opening this chat."))
        #expect(steps.isEmpty && tmux.endRequests.isEmpty && tmux.runs.isEmpty)
        #expect(isGivenBack(1))
        room.isOpen = false
    }

    enum End: CaseIterable { case ended, unanswered, refused }

    /// A × clicked just before the card opened asks once the card is gone: not about a chat that has moved.
    @Test(arguments: End.allCases) func aQuestionAboutTheChatGoesWithIt(end: End) async {
        let switcher = await open()
        #expect(grid.dialogs.show(.welcome(WelcomeModel())))
        await grid.close(1, session: "c1")
        #expect(grid.closeConfirmation?.session == "c1")
        tmux.endSucceeds = end == .ended
        if end == .refused { leavesAfter = .max }
        // tmux ended it, and neither says so nor lists it: the chat comes back under the same name.
        if end == .unanswered {
            tmux.endGate = { [unowned self] in
                tmux.names["c1"] = nil
                tmux.refreshSucceeds = false
            }
            whileWaiting = { [unowned self] in tmux.refreshSucceeds = true }
        }
        let failure = await switcher.move(chat(), to: "work").failure
        #expect(failure == (end == .refused ? .notEnded : nil))
        grid.dialogs.close()
        #expect(grid.showsCloseCard == (end == .refused))
        room.isOpen = false
    }

    /// The window closes as the terminal ends: the chat still goes on on the other account, and waits in its pane for the
    /// window. Nothing else comes up for it.
    @Test(arguments: [true, false]) func aMoveRunsToItsEndWithoutTheWindow(isPinned: Bool) async throws {
        let switcher = await open(ControlRoomGrid(layout: .twoByOne, slots: ["a", isPinned ? "c1" : nil], pinned: isPinned ? [0, 1] : [0]))
        tmux.endGate = { [unowned self] in
            steps.append("end")
            room.isOpen = false
        }
        try await switcher.move(chat(), to: "work").get()
        #expect(steps == ["find", "link", "end", "wait", "wait", "resume"])
        #expect(tmux.openedInTerminal.isEmpty && tmux.attached.isEmpty)
        fixture.lists.claude.removeAll { $0.id == "c1" }
        tmux.names["c1"] = nil
        room.isOpen = true
        await room.settle()
        #expect(grid.grid.onScreen == ["a", "c1"] && grid.isPinned(1) == isPinned && grid.focusRequest == nil)
        room.isOpen = false
        reports()
    }

    /// Closed and opened again meanwhile: the pane is still the chat's, and as pinned as it was.
    @Test(arguments: [true, false]) func aMoveFindsItsPaneInAWindowOpenedAgain(isPinned: Bool) async throws {
        let switcher = await open(ControlRoomGrid(layout: .twoByOne, slots: ["a", isPinned ? "c1" : nil], pinned: isPinned ? [0, 1] : [0]))
        whileWaiting = { [unowned self] in
            guard waited == .milliseconds(100) else { return }
            room.isOpen = false
            fixture.lists.claude.append(session("w", .waiting))
            tmux.names["w"] = "w"
            room.isOpen = true
            await room.settle()
            #expect(room.tmuxChats["w"] != nil)
            #expect(grid.grid.session(in: 1) != "w", "the fill")
        }
        try await switcher.move(chat(), to: "work").get()
        #expect(grid.grid.onScreen == ["a", "c1"] && grid.isPinned(1) == isPinned)
        room.isOpen = false
    }

    /// The caller's task is cancelled: the move goes on, and waits as long as it would.
    @Test func aCancelledCallerDoesNotCutItShort() async {
        let switcher = await open()
        // A cancelled task's sleeps end at once: 10 s would pass in no time.
        whileWaiting = { #expect(!Task.isCancelled) }
        let task = Task { await switcher.move(chat(), to: "work") }
        task.cancel()
        #expect(await task.value.failure == nil)
        #expect(tmux.runs.count == 1)
        room.isOpen = false
    }

    // MARK: The list and privacy

    /// Resumed, the chat has nothing new in it: a resumed chat is not listed until its first prompt, a moved one is, under
    /// its title, in its pane's header too.
    @Test func aMovedIdleChatStaysListed() async throws {
        await fixture.source.setTitle("Review screen", for: "c1")
        let switcher = await open(status: .idle)
        try await switcher.move(chat(), to: "work").get()
        reports()
        await room.settle()
        let row = try #require(room.live.first { $0.id == "c1" })
        #expect(row.title == "Review screen" && row.chat.account == "work" && row.tmuxSession == "c1")
        #expect(room.tmuxChats["c1"]?.isBlank == false && room.tmuxChats["c1"]?.title == "Review screen")
        room.isOpen = false
    }

    @Test func nothingPrivateIsLoggedOrDescribed() async {
        let switcher = await open()
        tmux.runSucceeds = false
        let failure = await switcher.move(chat(), to: "work").failure
        let texts = [String(describing: chat()), String(reflecting: chat()), "\(chat())", String(describing: failure as Any)]
            + log + [SwitchError.notLinked("Secret reason"), .stillRunning(command: "Secret command")].map { String(reflecting: $0) }
            + Mirror(reflecting: chat()).children.map { "\($0)" }
        for text in texts {
            #expect(!text.contains("Secret") && !text.contains(project.path) && !text.contains("claude --resume"), "\(text)")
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
