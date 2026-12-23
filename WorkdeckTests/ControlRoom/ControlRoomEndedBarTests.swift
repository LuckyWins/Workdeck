import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// A Claude Code chat that ended goes on from the list and from its feed's bar (past chats spec §3, 0M): the chat `old`,
/// which ended 40 minutes ago, over made-up chats on disk and a fake tmux. One test at a time, as some click and type.
@MainActor
@Suite(.serialized)
final class ControlRoomEndedBarTests {
    private typealias Views = ControlRoomGridViewsTests
    private typealias Content = ControlRoomEndedBar.Content

    private let fixture = ControlRoomFixture()
    private let past = PastChatsFixture()
    private let continuer = FakeChatContinuer()
    private let project = makeTemporaryDirectory()
    private var room: ControlRoomController!
    private var grid: ControlRoomGridController!

    private var tmux: FakeWorkdeckTmux { fixture.tmux }

    init() {
        past.accounts = ["main", "work"]
        past.chats = [PastChatsFixture.chat("old", owner: "work")]
        writeEnded("old", to: fixture.claudeLive)
    }

    deinit { try? FileManager.default.removeItem(at: project) }

    private func writeEnded(_ id: String, to folder: URL) {
        for (name, minutesAgo) in [(HookEventName.userPromptSubmit, 45.0), (.stop, 42), (.sessionEnd, 40)] {
            var event = HookEvent(time: fixture.now.addingTimeInterval(-minutesAgo * 60), name: name, sessionID: id)
            event.cwd = "/p/website"
            event.instance = folder == fixture.claudeLive ? "work" : nil
            writeSessionEvent(event, to: folder)
        }
    }

    private func session(_ id: String) -> ClaudeSession {
        ClaudeSession(id: id, cwd: "/p/website", status: .idle, since: fixture.now, lastEventAt: fixture.now)
    }

    /// The window is open, and the chats of `names` run in the tmux sessions given; `slots` are pinned.
    private func open(
        _ names: [String: String] = ["a": "a"], slots: [String?] = ["a"], layout: ControlRoomGridLayout = .twoByOne,
        clock: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }, activate: @escaping (String) -> Void = { _ in }
    ) async {
        fixture.lists.claude = names.keys.sorted().map(session)
        tmux.names = names
        let defaults = makeTestDefaults()
        let pinned = Set(slots.indices.filter { slots[$0] != nil })
        ControlRoomGridStore(defaults: defaults).save(ControlRoomGrid(layout: layout, slots: slots, pinned: pinned))
        room = fixture.makeController(activate: activate)
        grid = fixture.makeGrid(for: room, defaults: defaults, clock: clock)
        grid.pastChats = past.past
        grid.continuer = continuer
        room.isOpen = true
        await room.settle()
    }

    /// The chat `id` leaves its terminal, and the pane its session was in says so.
    private func end(_ id: String) async {
        let name = tmux.names.removeValue(forKey: id)
        fixture.lists.claude.removeAll { $0.id == id }
        room.receive([HookEvent(time: fixture.now, name: .sessionEnd, sessionID: id)], from: .claudeCode)
        await room.settle()
        if let name { grid.clientEnded(name) }
    }

    private func ended(_ id: String = "old") throws -> ControlRoomChat {
        try #require(room.ended.first { $0.id == id })
    }

    private func bar(_ id: String = "old") throws -> Content? {
        grid.endedBar(for: try ended(id))
    }

    /// What continues chats in the app, over the fake tmux: the grid's, which this makes its own. `report` holds the look for
    /// the new process, `start` what comes before the chat's tmux session. Each test that calls it defers `endStarts`.
    @discardableResult
    private func continueForReal(report: TestGate, start: TestGate? = nil) -> ChatStartGuard {
        held = [report, start].compactMap(\.self)
        let chats = FakeChatMoving()
        chats.summaries = [ChatSummary(id: "old", owner: "work", projectDirectoryName: "-p", cwd: project.path, title: nil,
                                       modifiedAt: fixture.now, size: 1, projectExists: true)]
        let starts = ChatStartGuard(tmux: tmux, controlRoom: room, chats: chats, sleep: { _ in
            await report.wait()
            // A sleep that did not would keep the main actor for as long as the chat does not report.
            try? await Task.sleep(for: .milliseconds(1))
        })
        let home = URL(filePath: "/Users/test")
        let real = ChatContinuer(tmux: tmux, controlRoom: room, panes: grid, chats: chats, starts: starts,
                                 accounts: { [.main(home: home), .extra(named: "work", home: home)] },
                                 accountsWithoutHooks: { [past] in
                                     await start?.wait()
                                     return await past.readHooks()
                                 }, processes: FakeClaudeProcesses(), sleep: { _ in }, log: { _ in })
        tmux.showsInControlRoom = { [unowned self] in grid.show(session: $0, isNew: $1) }
        realContinuer = real
        grid.continuer = real
        past.starts = starts
        return starts
    }

    /// The grid does not keep its continuer from the test's end.
    private var realContinuer: ChatContinuer?
    private var held: [TestGate] = []

    /// Whatever failed before: no session is left to look for a report from, and none starts any more.
    private func endStarts() {
        (tmux.names, tmux.starting, tmux.runSucceeds) = ([:], [], false)
        held.forEach { $0.open() }
        room.isOpen = false
    }

    /// The chat's new process tells of itself: nothing said in it yet.
    private func report(in name: String) {
        var resumed = session("old")
        resumed.instance = "work"
        resumed.isBlank = true
        fixture.lists.claude.append(resumed)
        tmux.names["old"] = name
    }

    // MARK: The list

    @Test func returnAndADoubleClickContinueAnEndedChat() async throws {
        await open()
        await past.past.refresh()?.value
        let sidebar = ControlRoomSidebar(controller: room, state: .constant(ControlRoomWindowState(showsEnded: true)), grid: grid)
        try await Views.show(sidebar, size: CGSize(width: 280, height: 560)) { window in
            let content = try #require(window.contentView)
            await Views.expectSoon { Views.views(NSTableView.self, in: content).first.map { $0.numberOfRows >= 5 } ?? false }
            let table = try #require(Views.views(NSTableView.self, in: content).first)
            let row = table.convert(table.rect(ofRow: table.numberOfRows - 1), to: content)
            let point = CGPoint(x: row.midX, y: row.midY)
            Views.click(at: point, in: window)
            await Views.expectSoon { room.filter.chat == "old" }
            await ControlRoomHosting.poll(timeout: .milliseconds(400)) { false }
            #expect(continuer.asked.isEmpty, "one click shows its feed only")

            Self.doubleClick(at: point, in: window)
            await Views.expectSoon { continuer.asked.count == 1 }
            #expect(continuer.asked.first?.chat == ChatToContinue(sessionID: "old", account: "work"))
            #expect(continuer.asked.first?.target == .open && continuer.asked.first?.takesKeyboard == true)
            await Views.expectSoon { !grid.isContinuing("old") }

            window.makeFirstResponder(table)
            Views.press("\r", characters: "\r", modifiers: [], keyCode: 36, in: window)
            await Views.expectSoon { continuer.asked.count == 2 }
        }
    }

    /// End Chat's Return pressed twice: the second finds the chat it ended picked in the list, and must not start it again.
    @Test func returnDoesNothingOnAChatThatJustEnded() async throws {
        await open(["old": "old"], slots: ["old"])
        await past.past.refresh()?.value
        let sidebar = ControlRoomSidebar(controller: room, state: .constant(ControlRoomWindowState(showsEnded: true)), grid: grid)
        try await Views.show(sidebar, size: CGSize(width: 280, height: 560)) { window in
            let content = try #require(window.contentView)
            await Views.expectSoon { Views.views(NSTableView.self, in: content).first != nil }
            window.makeFirstResponder(Views.views(NSTableView.self, in: content).first)
            room.filter.chat = "old"
            await end("old")
            let chat = try ended()
            @MainActor func pressReturn() async {
                Views.press("\r", characters: "\r", modifiers: [], keyCode: 36, in: window)
                await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            }
            await pressReturn()
            fixture.now += 0.4
            await pressReturn()
            #expect(continuer.asked.isEmpty)
            // Continue, clicked, does not wait.
            grid.continueEnded(chat)
            await Views.expectSoon { continuer.asked.count == 1 && !grid.isContinuing("old") }
            fixture.now += 0.1
            await pressReturn()
            #expect(continuer.asked.count == 2)
        }
        room.isOpen = false
    }

    private static func doubleClick(at point: CGPoint, in window: NSWindow) {
        guard let location = window.contentView?.convert(point, to: nil) else { return }
        for (type, count) in [(NSEvent.EventType.leftMouseDown, 1), (.leftMouseUp, 1), (.leftMouseDown, 2), (.leftMouseUp, 2)] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0
            ) else { continue }
            window.sendEvent(event)
        }
    }

    /// The index has Claude Code's chats only: Codex's keep their row and their field.
    @Test func anEndedCodexChatDoesNothing() async throws {
        writeEnded("cx", to: fixture.codexLive)
        past.chats.append(PastChatsFixture.chat("cx"))
        await open()
        await past.past.refresh()?.value
        #expect(try ended("cx").chat.agent == .codex)
        #expect(try bar("cx") == nil)
        grid.continueEnded(try ended("cx"))
        #expect(continuer.asked.isEmpty && grid.continueFailure == nil)
        room.isOpen = false
    }

    // MARK: What the bar says

    @Test func theBarNamesThePaneAndTheAccount() async throws {
        await open()
        // Nothing was read: no account is guessed.
        #expect(try bar() == Content(note: "Goes on in pane 2", isStarting: false, isEnabled: true))
        await past.past.refresh()?.value
        #expect(try bar()?.note == "Goes on in pane 2, on work")
        // The one it ran on is off now, and another has it.
        past.accounts = ["main", "home"]
        past.chats[0].linkedInto = ["home"]
        await past.past.refresh()?.value
        #expect(try bar()?.note == "Goes on in pane 2, on home")
        past.accounts = ["work"]
        #expect(try bar()?.note == "Goes on in pane 2", "one account is not named")
        fixture.lists.claude.append(session("b"))
        tmux.names["b"] = "b"
        #expect(await room.readTmuxNow())
        await room.settle()
        grid.place("b", in: 1)
        #expect(try bar()?.note == "Goes on in Terminal")
        room.isOpen = false
    }

    /// Without tmux nothing goes on in a pane; without session hooks Workdeck cannot tell what still runs. The list's double
    /// click says so in the card.
    @Test(arguments: [(false, "Needs tmux: brew install tmux"), (true, "Needs session hooks: connect them in Settings")])
    func withoutTmuxTheBarSaysHowToInstallIt(hasTmux: Bool, note: String) async throws {
        await open()
        (past.hasTmux, past.hasHooks) = (hasTmux, false)
        #expect(try bar() == Content(note: note, isStarting: false, isEnabled: false))
        grid.continueEnded(try ended())
        #expect(continuer.asked.isEmpty && grid.continueFailure?.error.message == note)
        room.isOpen = false
    }

    /// What runs on an account without session hooks reports nothing: the chat may run there now. The bar and the card name
    /// the account. Connected meanwhile, the chat goes on.
    @Test func aChatThatMayRunUnseenDoesNotGoOn() async throws {
        await open()
        past.chats[0].linkedInto = ["home"]
        past.withoutHooks = ["home"]
        let chat = try ended()
        let error = ChatContinueError.hooksMissing("home")
        // Before the chats were read nobody knows, and Continue waits for that.
        #expect(grid.endedBar(for: chat)?.isEnabled == true)
        grid.continueEnded(chat)
        #expect(await yields { grid.continueFailure?.error == error })
        #expect(grid.endedBar(for: chat) == Content(note: error.message, isStarting: false, isEnabled: false))
        grid.dismissCloseFailure()
        // The list's double click, with the window closed during the read too.
        grid.continueEnded(chat)
        #expect(await yields { grid.continueFailure?.error == error })
        grid.dismissCloseFailure()
        let read = TestGate()
        past.gate = read
        grid.continueEnded(chat)
        room.isOpen = false
        read.open()
        #expect(!(await yields { !continuer.asked.isEmpty }))

        room.isOpen = true
        past.withoutHooks = []
        grid.continueEnded(chat)
        #expect(await yields { continuer.asked.count == 1 })
        #expect(grid.endedBar(for: chat)?.isEnabled == true && grid.continueFailure == nil)
        room.isOpen = false
    }

    /// It may come long after the click, with another chat's feed picked: it names the chat as the list and the picker do, a
    /// chat that ended before the list's 7 days too.
    @Test func aFailureNamesItsChat() async throws {
        await fixture.source.setTitle("Secret plan", for: "old")
        await open()
        past.chats.append(PastChatsFixture.chat("older", in: "/p/api-server/.claude/worktrees/keys", title: "Rotate the keys"))
        await past.past.refresh()?.value
        continuer.results = [.failure(.notStarted), .failure(.startUnknown)]
        grid.continueEnded(try ended())
        #expect(await yields { grid.continueFailure != nil })
        #expect(grid.continueFailure == ControlRoomContinueFailure(error: .notStarted, chat: PastChatName(project: "website", title: "Secret plan")))
        #expect(!"\(grid.continueFailure as Any) \(String(reflecting: grid.continueFailure))".contains("Secret"))
        var dumped = ""
        dump(grid.continueFailure, to: &dumped)
        #expect(!dumped.contains("Secret") && !dumped.contains("website"))
        grid.dismissCloseFailure()
        #expect(grid.continueFailure == nil)

        grid.openPicker(for: 1)
        grid.choose(.past(try #require(past.past.rows(query: "keys").rows.first).id))
        #expect(await yields { grid.continueFailure != nil })
        #expect(grid.continueFailure?.chat == PastChatName(project: "api-server", title: "Rotate the keys"))
        room.isOpen = false
        #expect(grid.continueFailure == nil)
    }

    /// Shown by itself after the read, it takes no key meant for something else.
    @Test func aFailureOfContinueIgnoresKeysAtFirst() async throws {
        var time = ContinuousClock.now
        await open(clock: { time })
        past.chats = []
        grid.continueEnded(try ended())
        #expect(await yields { grid.showsCloseFailure })
        grid.answerCloseCardByKey(.confirm)
        grid.answerCloseCardByKey(.cancel)
        #expect(grid.continueFailure?.error == .chatMissing)
        time += .milliseconds(500)
        grid.answerCloseCardByKey(.confirm)
        #expect(grid.continueFailure == nil)
        room.isOpen = false
    }

    enum Place: CaseIterable { case itsPane, itsPaneWithAnotherName, clearedPane, paneKeptForAnother, freePane, terminal }

    /// The pane it ended in while that still shows it, else the one Open would take, else Terminal; and there it goes. A pane
    /// whose session went on with another chat after `/clear`, or that is kept for a new chat, is not its own.
    @Test(arguments: Place.allCases) func itGoesOnWhereTheBarSays(place: Place) async throws {
        let said: String
        switch place {
        case .itsPane, .paneKeptForAnother:
            await open(["old": "old"], slots: ["old"])
            await end("old")
            if place == .paneKeptForAnother { grid.reserve(.slot(0), for: "n") }
            #expect(grid.pane(for: .open) == 1)
            said = place == .itsPane ? "pane 1" : "pane 2"
        case .itsPaneWithAnotherName:
            await open(["old": "old-2"], slots: ["old-2"])
            await end("old")
            said = "pane 1"
        case .clearedPane:
            await open(["next": "old"], slots: ["old"])
            said = "pane 2"
        case .freePane:
            await open()
            said = "pane 2"
        case .terminal:
            await open(["a": "a", "b": "b"], slots: ["a", "b"])
            said = "Terminal"
        }
        let look = TestGate()
        let starts = continueForReal(report: look)
        defer { endStarts() }
        await past.past.refresh()?.value
        let chat = try ended()
        let note = "Goes on in \(said), on work"
        #expect(grid.endedBar(for: chat) == Content(note: note, isStarting: false, isEnabled: true))

        grid.continueEnded(chat)
        #expect(grid.endedBar(for: chat) == Content(note: note, isStarting: true, isEnabled: true))
        #expect(await yields { !tmux.started.isEmpty && !grid.isContinuing("old") })
        let name = try #require(tmux.started.first)
        #expect(name == (place == .clearedPane ? "old-2" : "old"))
        #expect(grid.grid.slot(of: name).map { "pane \($0 + 1)" } ?? "Terminal" == said)
        #expect(tmux.openedInTerminal == (place == .terminal ? ["old"] : []))
        #expect(grid.endedBar(for: chat) == Content(note: note, isStarting: true, isEnabled: true), "it has not reported")
        if place == .paneKeptForAnother {
            #expect(grid.show(session: "n", isNew: true))
            #expect(grid.grid.onScreen == ["n", "old"])
        }
        look.open()
        tmux.starting = []
        #expect(await yields { !starts.isStarting("old") })
    }

    enum LaterPick: CaseIterable { case live, empty, past, newChat }

    /// Its pane is given something else by hand while it starts, and so is the next one: the bar and "Continuing…" name the
    /// pane it comes to, and no chat takes another's.
    @Test(arguments: LaterPick.allCases, [PaneTarget.open, .picked(0)])
    func theBarFollowsAChatSentElsewhere(later: LaterPick, target: PaneTarget) async throws {
        await open(["old": "old", "a": "a"], slots: ["old", "a"], layout: .twoByTwo)
        await end("old")
        let (look, start) = (TestGate(), TestGate())
        continueForReal(report: look, start: start)
        defer { endStarts() }
        await past.past.refresh()?.value
        let chat = try ended()
        grid.continueChat(ChatToContinue(sessionID: "old", account: "work"), in: target, takesKeyboard: false)
        #expect(grid.endedBar(for: chat)?.note == "Goes on in pane 1, on work" && grid.isContinuing(in: 0))
        switch later {
        case .live: #expect(grid.drop(["a"], in: 0))
        case .empty:
            grid.openPicker(for: 0)
            grid.choose(.leaveEmpty)
        case .past: grid.reserve(.picked(0), for: "n")
        case .newChat: grid.reserve(.slot(0), for: "n")
        }
        let next = try #require((1..<4).first { grid.isContinuing(in: $0) })
        #expect(grid.endedBar(for: chat)?.note == "Goes on in pane \(next + 1), on work" && !grid.isContinuing(in: 0))
        grid.reserve(.slot(next), for: "m")
        let last = try #require((1..<4).first { grid.isContinuing(in: $0) })
        #expect(last != next && grid.endedBar(for: chat)?.note == "Goes on in pane \(last + 1), on work")

        start.open()
        #expect(await yields { !tmux.started.isEmpty })
        #expect(grid.grid.slot(of: "old") == last && tmux.openedInTerminal.isEmpty)
        #expect(grid.show(session: "m", isNew: true) && grid.grid.slot(of: "m") == next)
        if [.past, .newChat].contains(later) {
            #expect(grid.show(session: "n", isNew: true) && grid.grid.slot(of: "n") == 0)
        }
        #expect(grid.grid.slot(of: "old") == last)
    }

    // MARK: Continue

    /// The read takes a moment, and the start may be over the moment it begins.
    @Test func pressedAgainDuringTheReadItIsStartedOnce() async throws {
        await open()
        let read = TestGate()
        past.gate = read
        grid.continueEnded(try ended())
        grid.continueEnded(try ended())
        read.open()
        #expect(await yields { !continuer.asked.isEmpty })
        #expect(!(await yields { continuer.asked.count > 1 }))
        room.isOpen = false
    }

    /// While the grid is at work on it, whatever the guard says.
    @Test func pressedAgainDuringTheStartItIsStartedOnce() async throws {
        await open()
        await past.past.refresh()?.value
        let start = TestGate()
        continuer.gate = { await start.wait() }
        let chat = try ended()
        grid.continueEnded(chat)
        grid.continueEnded(chat)
        #expect(continuer.asked.count == 1 && grid.endedBar(for: chat)?.isStarting == true)
        start.open()
        #expect(await yields { !grid.isContinuing("old") })
        #expect(continuer.asked.count == 1)
        room.isOpen = false
    }

    /// Pressed again and again, also in the moment between the end of the start and the chat's first report: the views hear
    /// of the end of that.
    @Test func theButtonShowsProgressAndStartsOnce() async throws {
        await open()
        let look = TestGate()
        let starts = continueForReal(report: look)
        defer { endStarts() }
        let chat = try ended()
        let read = TestGate()
        past.gate = read
        grid.continueEnded(chat)
        grid.continueEnded(chat)
        #expect(try bar() == Content(note: "Goes on in pane 2", isStarting: true, isEnabled: true), "its account is being read")
        read.open()
        #expect(await yields { !tmux.started.isEmpty && !grid.isContinuing("old") })
        #expect(starts.isStarting("old"))
        grid.continueEnded(chat)
        #expect(try bar()?.isStarting == true)
        #expect(tmux.runs.count == 1 && grid.continueFailure == nil)

        let told = OpenedChats()
        withObservationTracking { _ = grid.endedBar(for: chat) } onChange: { MainActor.assumeIsolated { told.ids.append("bar") } }
        report(in: "old")
        look.open()
        #expect(await yields { !starts.isStarting("old") })
        #expect(told.ids == ["bar"])
        await room.settle()
        #expect(room.live.contains { $0.id == "old" } && !room.ended.contains { $0.id == "old" })
    }

    /// Continue before the chats were read waits for them; no account that is on has this one.
    @Test func anUnknownTranscriptIsNoGuess() async throws {
        await open()
        past.chats = []
        let read = TestGate()
        past.gate = read
        grid.continueEnded(try ended())
        #expect(grid.continueFailure == nil)
        read.open()
        #expect(await yields { grid.continueFailure?.error == .chatMissing })
        #expect(continuer.asked.isEmpty)
        #expect(try bar() == Content(note: "Goes on in pane 2", isStarting: false, isEnabled: true))
        room.isOpen = false
    }

    enum Meanwhile: CaseIterable { case nothing, keyboardMoved, keyPressed, windowClosed }

    /// While the chats are read the keyboard may move, or the window close: the chat goes on, and what is typed elsewhere does
    /// not reach it.
    @Test(arguments: Meanwhile.allCases) func theChatGoesOnWhateverHappensMeanwhile(meanwhile: Meanwhile) async throws {
        await open()
        let (list, field) = (OpenedChats(), OpenedChats())
        var owner = ObjectIdentifier(list)
        grid.keyboardOwner = { owner }
        let read = TestGate()
        past.gate = read
        grid.continueEnded(try ended())
        switch meanwhile {
        case .nothing: break
        case .keyboardMoved: owner = ObjectIdentifier(field)
        case .keyPressed: grid.keyWasPressed()
        case .windowClosed: room.isOpen = false
        }
        read.open()
        #expect(await yields { !continuer.asked.isEmpty })
        #expect(continuer.asked.map(\.chat) == [ChatToContinue(sessionID: "old", account: "work")])
        #expect(continuer.asked.first?.takesKeyboard == (meanwhile == .nothing))
        room.isOpen = false
    }

    enum Typing: CaseIterable { case inThePane, inTheField, inTheList, heldReturn, nothing }

    /// Continue takes no focus: who types on, wherever that is, keeps the keyboard, since the rest of the sentence with its
    /// Return would go to another agent. The chat comes to its pane all the same.
    @Test(arguments: Typing.allCases) func whoTypesOnKeepsTheKeyboard(typing: Typing) async throws {
        await open()
        let (look, start) = (TestGate(), TestGate())
        continueForReal(report: look, start: start)
        defer { endStarts() }
        await past.past.refresh()?.value
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Views.sleepingClient)
        let size = CGSize(width: 1400, height: 900)
        try await Views.show(view, size: size) { window in
            let content = try #require(window.contentView)
            @MainActor func press(_ key: String, _ code: UInt16, isARepeat: Bool = false) {
                Views.press(key, characters: key, modifiers: [], keyCode: code, isARepeat: isARepeat, in: window)
            }
            await Views.expectSoon { Views.terminals(in: window).count == 1 }
            switch typing {
            case .inThePane:
                grid.focus(0)
                await Views.expectSoon { grid.keyboardSlot == 0 }
                room.filter.chat = "old"
                await Views.expectSoon { ControlRoomComposerViewTests.field(in: window) == nil }
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
                // The bar's button, at its trailing edge, over the Mac's load.
                let up = ControlRoomLoadMetrics.height + 32
                let y = content.isFlipped ? size.height - up : up
                Views.click(at: CGPoint(x: size.width - 45, y: y), in: window)
                await Views.expectSoon("the button did nothing") { grid.isContinuing("old") }
            case .inTheField, .nothing:
                let field = try #require(ControlRoomComposerViewTests.field(in: window))
                window.makeFirstResponder(field)
                grid.continueEnded(try ended())
            case .inTheList, .heldReturn:
                window.makeFirstResponder(Views.views(NSTableView.self, in: content).first)
                room.filter.chat = "old"
                press("\r", 36)
            }
            #expect(grid.isContinuing("old"))
            let holder = window.firstResponder
            switch typing {
            case .inThePane, .inTheField, .inTheList: press("x", 7)
            case .heldReturn: for _ in 1...3 { press("\r", 36, isARepeat: true) }
            case .nothing: break
            }
            start.open()
            await Views.expectSoon("the chat did not come") { grid.grid.slot(of: "old") == 1 }
            if [.heldReturn, .nothing].contains(typing) {
                await Views.expectSoon("the chat's pane has no keyboard") { grid.keyboardSlot == 1 }
            } else {
                await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
                #expect(window.firstResponder === holder && grid.focusRequest == nil)
                #expect(grid.keyboardSlot == (typing == .inThePane ? 0 : nil))
            }
        }
    }

    /// The limit card ends the chat and starts it on another account: it reads as ended meanwhile, and its bar would name the
    /// account it leaves.
    @Test func aChatThatMovesHasNoBar() async throws {
        await open(["old": "old"], slots: ["old"])
        await end("old")
        let chat = try ended()
        grid.continueEnded(chat)
        #expect(await yields { continuer.asked.count == 1 && !grid.isContinuing("old") })
        past.starting = ["old"]
        #expect(grid.endedBar(for: chat)?.isStarting == true)
        #expect(grid.beginMove(of: "old", in: 0, as: "old") == nil)
        #expect(grid.endedBar(for: chat) == nil)
        room.isOpen = false
    }

    // MARK: Dropped on a pane

    /// What a row's drag carries: `nil`, nothing.
    private func dragged(_ id: String = "old") throws -> String? {
        let chat = try #require((room.ended + room.live).first { $0.id == id })
        return ControlRoomSidebar.dragPayload(for: chat, continues: grid.canContinueEnded(chat))
    }

    /// The chat's ID only, marked so no tmux session's name reads as one: those have no colon.
    @Test func anEndedRowCarriesItsID() async throws {
        #expect(ControlRoomDragPayload("ended-chat:old") == .ended("old"))
        #expect(ControlRoomDragPayload("old") == .session("old"))
        #expect(ControlRoomDragPayload.ended("old").text == "ended-chat:old" && ControlRoomDragPayload.session("old").text == "old")
        writeEnded("cx", to: fixture.codexLive)
        await open()
        #expect(try dragged() == "ended-chat:old")
        #expect(try dragged("a") == "a", "a live chat carries its session's name as before")
        #expect(try dragged("cx") == nil)
        let start = TestGate()
        continuer.gate = { await start.wait() }
        await past.past.refresh()?.value
        grid.continueEnded(try ended())
        #expect(try dragged() == nil, "it goes on already")
        start.open()
        #expect(await yields { !grid.isContinuing("old") })
        past.starting = ["old"]
        #expect(try dragged() == nil, "it starts or moves")
        room.isOpen = false
    }

    /// As picked in that pane's picker: there, pinned, the keyboard where it was, and the chat it showed goes to a free pane.
    @Test func aDroppedChatGoesOnInThatPane() async throws {
        await open(["a": "a", "b": "b"], slots: ["a", "b"], layout: .twoByTwo)
        let look = TestGate()
        let starts = continueForReal(report: look)
        defer { endStarts() }
        grid.keyboardSlot = 0
        let text = try #require(try dragged())
        #expect(grid.accepts([text], in: 1) && grid.accepts([text], in: 3))
        #expect(grid.drop([text], in: 1))
        #expect(await yields { !tmux.started.isEmpty && !grid.isContinuing("old") })
        #expect(grid.grid.slot(of: "old") == 1 && grid.isPinned(1))
        #expect(grid.grid.onScreen.contains("b") && tmux.openedInTerminal.isEmpty)
        #expect(grid.keyboardSlot == 0 && grid.focusRequest == nil && grid.continueFailure == nil)
        look.open()
        tmux.starting = []
        #expect(await yields { !starts.isStarting("old") })
    }

    @Test func aPaneTakesOnlyAnEndedChatOfTheList() async throws {
        await open(["a": "a", "b": "b"], slots: ["a", "b"], layout: .twoByTwo)
        for items in [["ended-chat:gone"], ["ended-chat:"], ["old"], ["website"], ["ended-chat:old", "ended-chat:old"]] {
            #expect(!grid.accepts(items, in: 2) && !grid.drop(items, in: 2), "\(items)")
        }
        let text = "ended-chat:old"
        #expect(grid.accepts([text], in: 2))
        #expect(!grid.accepts([text], in: 4), "the layout hides it")
        grid.reserve(.slot(2), for: "n")
        #expect(!grid.accepts([text], in: 2), "kept for a chat that is coming")
        #expect(grid.beginMove(of: "a", in: 0, as: "a") == nil)
        #expect(!grid.accepts([text], in: 0) && !grid.drop([text], in: 0), "its chat moves")
        #expect(continuer.asked.isEmpty)
        room.isOpen = false
    }

    enum Given: CaseIterable { case nothing, liveChat, empty }

    /// Its account takes a moment to read: the pane is kept meanwhile, and what is dropped again is not started twice. A pane
    /// given something else by then is not taken from it: the chat goes to a free one.
    @Test(arguments: Given.allCases) func aDropWaitsForTheAccountInItsPane(given: Given) async throws {
        await open(["a": "a"], slots: ["a"], layout: .twoByTwo)
        let read = TestGate()
        past.gate = read
        let text = try #require(try dragged())
        #expect(grid.drop([text], in: 1))
        #expect(!grid.drop([text], in: 1) && !grid.drop([text], in: 2))
        let shown = try bar()
        #expect(grid.isContinuing(in: 1) && shown == Content(note: "Goes on in pane 2", isStarting: true, isEnabled: true))
        switch given {
        case .nothing: break
        case .liveChat: #expect(grid.drop(["a"], in: 1))
        case .empty:
            grid.openPicker(for: 1)
            grid.choose(.leaveEmpty)
        }
        #expect(grid.isContinuing(in: 1) == (given == .nothing))
        read.open()
        #expect(await yields { !continuer.asked.isEmpty })
        #expect(!(await yields { continuer.asked.count > 1 }))
        #expect(continuer.asked.first?.chat == ChatToContinue(sessionID: "old", account: "work"))
        #expect(continuer.asked.first?.target == (given == .nothing ? .picked(1) : .free) && continuer.asked.first?.takesKeyboard == false)
        room.isOpen = false
    }

    /// It goes on already, in the pane it was dropped on.
    @Test func aPickOfAChatThatWasJustDroppedDoesNothing() async throws {
        await open(["a": "a"], slots: ["a"], layout: .twoByTwo)
        await past.past.refresh()?.value
        let row = try #require(past.past.rows(query: "").rows.first { past.past.chat(ofRow: $0.id)?.sessionID == "old" })
        let read = TestGate()
        past.gate = read
        // The picker offers what was read before, while it is read again.
        _ = past.past.refresh()
        #expect(grid.drop(["ended-chat:old"], in: 1))
        grid.openPicker(for: 2)
        grid.choose(.past(row.id))
        #expect(grid.pickerSlot == nil && continuer.asked.isEmpty && grid.isContinuing(in: 1) && !grid.isContinuing(in: 2))
        read.open()
        #expect(await yields { !continuer.asked.isEmpty })
        #expect(continuer.asked.map(\.target) == [.picked(1)])
        room.isOpen = false
    }

    /// Should another start of it be under way all the same, the pane kept for that one is not the drop's to give back.
    @Test func theReadOfADropTakesNoOthersPane() async throws {
        await open(["a": "a"], slots: ["a"], layout: .twoByTwo)
        let (read, start) = (TestGate(), TestGate())
        past.gate = read
        continuer.gate = { await start.wait() }
        #expect(grid.drop(["ended-chat:old"], in: 1))
        grid.continueChat(ChatToContinue(sessionID: "old", account: "work"), in: .picked(2), takesKeyboard: false)
        grid.reserve(.picked(2), for: "old", takesKeyboard: false)
        read.open()
        #expect(!(await yields { continuer.asked.count > 1 }))
        grid.reserve(.free, for: "n", takesKeyboard: false)
        #expect(grid.pane(for: .free) == 3, "pane 3 is kept no longer")
        start.open()
        #expect(await yields { !grid.isContinuing("old") })
        room.isOpen = false
    }

    /// The card says why, and the pane is free again.
    @Test func aDropThatCannotGoOnSaysWhy() async throws {
        await open()
        past.chats = []
        #expect(grid.drop(["ended-chat:old"], in: 1))
        #expect(await yields { grid.continueFailure?.error == .chatMissing })
        #expect(!grid.isContinuing(in: 1) && grid.pane(for: .free) == 1)
        #expect(continuer.asked.isEmpty)
        room.isOpen = false
    }

    /// Continued elsewhere while it was dragged: it is opened, not started.
    @Test func aDroppedChatThatRunsIsOpened() async throws {
        let opened = OpenedChats()
        await open(activate: { opened.ids.append($0) })
        fixture.lists.claude.append(session("old"))
        #expect(grid.drop(["ended-chat:old"], in: 1))
        #expect(opened.ids == ["old"] && continuer.asked.isEmpty)
        await room.settle()
        #expect(!grid.isContinuing(in: 1) && grid.continueFailure == nil)
        room.isOpen = false
    }

    // MARK: The feed

    /// The chat in the feed ends, and the bar that takes the field's place is taller: the feed stays on its end. More than
    /// once, as now and then SwiftUI leaves the bar out of what it reports of the scroll view.
    @Test(arguments: 1...8) func theBarCoversNoWords(time: Int) async throws {
        past.chats = [PastChatsFixture.chat("a", owner: "work")]
        past.withoutHooks = ["work"]
        for turn in 0..<15 {
            let at = fixture.now.addingTimeInterval(Double(turn - 20) * 120)
            await fixture.source.scriptPrompt("Prompt \(turn)", at: at)
            await fixture.source.script("Answer \(turn)", at: at.addingTimeInterval(60))
            for (name, later) in [(HookEventName.userPromptSubmit, 0.0), (.stop, 60)] {
                var event = HookEvent(time: at.addingTimeInterval(later), name: name, sessionID: "a")
                event.cwd = "/p/website"
                event.instance = "work"
                writeSessionEvent(event, to: fixture.claudeLive)
            }
        }
        await open()
        room.filter.chat = "a"
        await room.settle()
        let view = ControlRoomFeedView(controller: room).environment(\.controlRoomEndedChats, ControlRoomEndedChats(grid))
        try await Views.show(view, size: CGSize(width: ControlRoomChatPanelWidth.minimum, height: 500)) { window in
            await Views.expectSoon { Views.feedScrollView(in: window) != nil }
            let scroll = try #require(Views.feedScrollView(in: window))
            var hidden: CGFloat { (scroll.documentView?.frame.height ?? 0) + scroll.contentInsets.bottom - scroll.contentView.bounds.maxY }
            await Views.expectSoon("the feed did not open on its bottom") { scroll.contentView.bounds.height > 0 && hidden < 1 }
            let field = scroll.contentInsets.bottom
            await end("a")
            await Views.expectSoon("the bar did not come") { scroll.contentInsets.bottom > field + 40 }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(hidden < 1, "\(hidden) pt of the feed lie under the bar")
        }
        room.isOpen = false
    }

    /// The bar stands in the message field's place only while the chat is over, and has the past chats read as it comes.
    @Test func aLiveChatHasItsFieldAndItsDraftBack() async throws {
        await open(["old": "old"], slots: ["old"])
        room.filter.chat = "old"
        room.composer.edit("And the staging key?", caret: 0, in: .chat("old"))
        let feed = ControlRoomFeedView(controller: room).environment(\.controlRoomEndedChats, ControlRoomEndedChats(grid))
        let size = CGSize(width: ControlRoomWindow.feedWidth, height: 500)
        try await Views.show(feed, size: size) { window in
            typealias Composer = ControlRoomComposerViewTests
            await Views.expectSoon { Composer.field(in: window)?.string == "And the staging key?" }
            await end("old")
            await Views.expectSoon("the field stayed") { Composer.field(in: window) == nil }
            await Views.expectSoon { (try? bar())??.note == "Goes on in pane 1, on work" }

            // The button, at the bar's trailing edge.
            let fromBottom: CGFloat = 32
            let height = try #require(window.contentView).bounds.height
            let y = window.contentView?.isFlipped == true ? height - fromBottom : fromBottom
            Views.click(at: CGPoint(x: size.width - 45, y: y), in: window)
            await Views.expectSoon("the button did nothing") { continuer.asked.count == 1 }

            fixture.lists.claude = [session("old")]
            tmux.names["old"] = "old"
            room.receive([HookEvent(time: fixture.now, name: .userPromptSubmit, sessionID: "old")], from: .claudeCode)
            await room.settle()
            await Views.expectSoon("the draft is gone") { Composer.field(in: window)?.string == "And the staging key?" }
        }
        room.isOpen = false
    }
}
