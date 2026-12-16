import AppKit
import SwiftTerm
import SwiftUI
import Testing
@testable import Workdeck

/// The window with the terminal grid (control room terminals spec §3–§5, §8, §11). No tmux runs: a pane's client is
/// `/usr/bin/true`, which ends at once, so a placed pane over a live chat shows "Detached".
@MainActor
struct ControlRoomGridViewsTests {
    private let defaults = makeTestDefaults()

    private func tmuxChat(
        _ name: String = "s1", project: String = "Workdeck", title: String? = "Review screen", status: SessionStatus = .working,
        minutesAgo: TimeInterval = 22, account: String? = nil, agent: AgentKind = .claudeCode, isBlank: Bool = false
    ) -> ControlRoomTmuxChat {
        let since = fixedNow.addingTimeInterval(-minutesAgo * 60)
        return ControlRoomTmuxChat(
            sessionName: name, chat: FeedChat(sessionID: name, agent: agent, project: project, account: account), title: title,
            status: status, since: since, lastActivity: since, isBlank: isBlank
        )
    }

    // MARK: Pure

    @Test func aPaneLookReadsAsDrawn() {
        func look(_ chat: ControlRoomTmuxChat?, keyboard: Bool = false, running: Bool = true) -> ControlRoomPaneLook {
            ControlRoomPaneLook.make(slot: 1, chat: chat, hasKeyboard: keyboard, isRunning: running, now: fixedNow)
        }
        #expect(look(tmuxChat()) == ControlRoomPaneLook(
            slot: 1, project: "Workdeck", title: "Review screen", account: "main", state: "working 22 min", stateTint: .blue,
            border: .plain, isEnded: false
        ))
        #expect(look(tmuxChat()).number == 2)
        #expect(look(tmuxChat(minutesAgo: 130)).state == "working 2 h")
        #expect(look(tmuxChat(status: .compacting)).state == "working 22 min")
        #expect(look(tmuxChat(account: "work")).account == "work")
        #expect(look(tmuxChat(agent: .codex)).account == "codex")

        let waiting = look(tmuxChat(status: .waiting))
        #expect((waiting.state, waiting.stateTint, waiting.border) == ("needs you", .orange, .needsYou))
        // The keyboard's blue wins over needs you.
        #expect(look(tmuxChat(status: .waiting), keyboard: true).border == .keyboard)
        let idle = look(tmuxChat(status: .idle))
        #expect((idle.state, idle.stateTint, idle.border) == ("idle", .secondary, .plain))

        // A chat with no title yet, or a blank one, is a new chat.
        #expect(look(tmuxChat(title: nil)).title == ControlRoomText.pickerNewChat)
        #expect(look(tmuxChat(title: "Old", isBlank: true)).title == "new chat")

        // The session ended: the last chat it ran stays in the header, with "ended".
        let ended = look(tmuxChat(status: .waiting), running: false)
        #expect((ended.project, ended.title, ended.state, ended.stateTint, ended.isEnded) == ("Workdeck", "Review screen", "ended", .secondary, true))
        #expect(ended.border == .plain)
        #expect(look(tmuxChat(), keyboard: true, running: false).border == .keyboard)

        // What VoiceOver reads for the pane.
        #expect(look(tmuxChat()).spoken(isDetached: false) == "Pane 2, Workdeck, Review screen, working 22 min")
        #expect(look(tmuxChat()).spoken(isDetached: true) == "Pane 2, Workdeck, Review screen, working 22 min, Detached — click to attach again")
    }

    @Test func aWorkingPaneCountsMinutesThenHours() {
        func text(_ minutes: TimeInterval) -> String {
            ControlRoomText.paneWorking(since: fixedNow.addingTimeInterval(-minutes * 60), now: fixedNow)
        }
        #expect(text(0.5) == "working")
        #expect(text(1) == "working 1 min")
        #expect(text(59.9) == "working 59 min")
        #expect(text(60) == "working 1 h")
        #expect(text(179) == "working 2 h")
    }

    @Test func theGridHeaderCounts() {
        #expect(ControlRoomText.onScreen(2, of: 5) == "2 of 5 on screen")
        #expect(ControlRoomText.onScreen(0, of: 0) == "0 of 0 on screen")
        #expect(ControlRoomText.waitingOffScreen(1) == "· +1 waiting off screen")
        #expect(ControlRoomText.waitingOffScreen(3) == "· +3 waiting off screen")
        #expect(ControlRoomText.waitingOffScreen(0) == nil)
    }

    @Test func theShortcutsLineFollowsTheLayout() {
        #expect(ControlRoomText.shortcutsLine(for: .twoByTwo) == "⌥1–4 focus a pane · ⌥Z zoom · ⌥N next that needs you · ⌘0 chat list")
        #expect(ControlRoomText.shortcutsLine(for: .threeByTwo) == "⌥1–6 focus a pane · ⌥Z zoom · ⌥N next that needs you · ⌘0 chat list")
        #expect(ControlRoomText.shortcutsLine(for: .oneAndTwo) == "⌥1–3 focus a pane · ⌥Z zoom · ⌥N next that needs you · ⌘0 chat list")
        #expect(ControlRoomText.shortcuts(for: .twoByTwo).map(\.keys) == ["⌥1–4", "⌥Z", "⌥N", "⌘0"])
    }

    @Test func thePanesSitAsTheLayoutsDraw() {
        let bounds = CGRect(x: 0, y: 0, width: 808, height: 608)
        func frames(_ layout: ControlRoomGridLayout) -> [CGRect] {
            (0..<layout.slotCount).map { ControlRoomPaneArrangement.frame(of: $0, layout: layout, in: bounds) }
        }
        // 2×2, 8 pt apart.
        #expect(frames(.twoByTwo) == [
            CGRect(x: 0, y: 0, width: 400, height: 300), CGRect(x: 408, y: 0, width: 400, height: 300),
            CGRect(x: 0, y: 308, width: 400, height: 300), CGRect(x: 408, y: 308, width: 400, height: 300),
        ])
        // 1 + 2: pane 1 tall on the left, 2 and 3 stacked on the right.
        #expect(frames(.oneAndTwo) == [
            CGRect(x: 0, y: 0, width: 400, height: 608), CGRect(x: 408, y: 0, width: 400, height: 300),
            CGRect(x: 408, y: 308, width: 400, height: 300),
        ])
        // 3×2: three across, two down.
        let six = frames(.threeByTwo)
        #expect(six.map(\.minX) == [0, 272, 544, 0, 272, 544])
        #expect(six.map(\.minY) == [0, 0, 0, 308, 308, 308])
        #expect(six.allSatisfy { $0.width == 264 && $0.height == 300 })
    }

    @Test func theListGoesToItsRailWhileTheWindowIsNarrow() {
        var state = ControlRoomWindowState()
        state.widthChanged(isNarrow: true)
        #expect(state.isRail)
        state.widthChanged(isNarrow: false)
        #expect(!state.isRail)

        // A rail the user chose stays one.
        state.toggleRail()
        state.widthChanged(isNarrow: true)
        state.widthChanged(isNarrow: false)
        #expect(state.isRail)

        // What the user picks while narrow is what they have when it widens again.
        state = ControlRoomWindowState()
        state.widthChanged(isNarrow: true)
        state.toggleRail()
        #expect(!state.isRail)
        state.widthChanged(isNarrow: false)
        #expect(!state.isRail)
        state.widthChanged(isNarrow: true)
        #expect(state.isRail)
        state.toggleRail()
        state.toggleRail()
        state.widthChanged(isNarrow: false)
        #expect(state.isRail)
    }

    @Test func emptyPanesPointAtTheSettingOnlyWhenNoChatRunsInTmux() {
        #expect(ControlRoomEmptyPane.content(hasReadTmux: true, tmuxChats: 0) == .startInTmux)
        #expect(ControlRoomEmptyPane.content(hasReadTmux: true, tmuxChats: 2) == .empty)
        // Before tmux is read nothing is known to be missing.
        #expect(ControlRoomEmptyPane.content(hasReadTmux: false, tmuxChats: 0) == .empty)
        #expect(ControlRoomText.startInTmux == "Start chats in Workdeck's tmux: Settings → Run Terminal chats in tmux")
    }

    @Test func zoomingAPaneGivesItTheKeyboard() async {
        let fixture = ControlRoomFixture()
        let (room, grid) = await make(fixture, chats: ["a": .idle, "b": .idle])
        grid.place("a", in: 0)
        grid.place("b", in: 1)
        grid.keyboardSlot = 0
        // The pane's ⤢: that pane, not the keyboard's.
        grid.toggleZoom(of: 1)
        #expect(grid.zoomedSlot == 1)
        #expect(grid.focusRequest == 1)
        grid.toggleZoom(of: 1)
        #expect(grid.zoomedSlot == nil)
        room.isOpen = false
    }

    @Test func theKeyboardMovesWithItsChatWhenTwoPanesSwap() async {
        let fixture = ControlRoomFixture()
        let (room, grid) = await make(fixture, chats: ["a": .idle, "b": .idle, "c": .idle])
        grid.place("a", in: 0)
        grid.place("b", in: 2)
        grid.keyboardSlot = 0
        grid.place("a", in: 2)
        #expect(grid.keyboardSlot == 2)
        grid.place("a", in: 0)
        #expect(grid.keyboardSlot == 0)
        // The pane that had the keyboard gets the other chat: the keyboard goes with its own.
        grid.place("b", in: 0)
        #expect(grid.keyboardSlot == 2)
        // A chat from off screen takes a pane's place: no terminal moves.
        grid.keyboardSlot = 1
        grid.place("c", in: 0)
        #expect(grid.keyboardSlot == 1)
        room.isOpen = false
    }

    /// ⌘C and ⌘V are the Edit menu's, which sends `copy:` and `paste:` to the first responder: a pane's terminal.
    @Test func theEditMenusCopyAndPasteReachAPane() throws {
        let items = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] } ?? []
        let copy = try #require(items.first { $0.action == #selector(NSText.copy(_:)) }, "no Copy in the main menu")
        let paste = try #require(items.first { $0.action == #selector(NSText.paste(_:)) }, "no Paste in the main menu")
        #expect((copy.keyEquivalent, copy.keyEquivalentModifierMask) == ("c", .command))
        #expect((paste.keyEquivalent, paste.keyEquivalentModifierMask) == ("v", .command))
        let terminal = ControlRoomTerminal()
        #expect(terminal.responds(to: #selector(NSText.copy(_:))))
        #expect(terminal.responds(to: #selector(NSText.paste(_:))))
    }

    // MARK: Hosted

    @Test func aChatThatMovesToAnotherPaneKeepsItsTerminal() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.tmux.names = ["review": "review", "migrate": "migrate"]
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        grid.place("migrate", in: 1)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 2 }
            await room.settle()
            let review = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            let migrate = try #require(Self.terminal(in: window, slot: 1, grid: grid))
            grid.place("review", in: 1)
            // The same two terminals, their clients still running, in each other's place.
            await Self.expectSoon("the panes did not swap") { Self.terminal(in: window, slot: 0, grid: grid) === migrate }
            #expect(Self.terminal(in: window, slot: 1, grid: grid) === review)
            #expect(Set(Self.terminals(in: window).map(ObjectIdentifier.init)) == [ObjectIdentifier(review), ObjectIdentifier(migrate)])
            #expect(review.process.running && migrate.process.running)
        }
    }

    @Test func aListPickNeverGivesAPaneTheKeyboard() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            // The window opens with no pane holding the keyboard.
            #expect(!(window.firstResponder is ControlRoomTerminal))
            for pick in ["review", "migrate", nil, "review"] as [String?] {
                room.filter.chat = pick
                await room.settle()
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
                #expect(grid.keyboardSlot == nil)
                #expect(grid.focusRequest == nil)
                #expect(!(window.firstResponder is ControlRoomTerminal))
            }
        }
    }

    @Test func theFeedIsBesideTheGridAndANarrowWindowRailsTheList() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let content = try #require(window.contentView)
            let feed = try #require(Self.feedScrollView(in: window), "no feed beside the grid")
            let feedFrame = feed.convert(feed.bounds, to: content)
            #expect(abs(feedFrame.width - ControlRoomWindow.feedWidth) < 1, "the feed is \(feedFrame.width) pt wide")
            #expect(abs(feedFrame.maxX - content.bounds.width) < 1)
            let terminal = try #require(Self.terminals(in: window).first)
            let paneFrame = terminal.convert(terminal.bounds, to: content)
            #expect(paneFrame.maxX < feedFrame.minX, "the grid is not left of the feed")
            #expect(paneFrame.minX > Self.sidebarWidth(in: window))
            #expect(Self.sidebarWidth(in: window) > ControlRoomWindow.railWidth + 1)

            // Narrower than 1130 pt: the list goes to its rail; wider again, it comes back.
            window.setContentSize(CGSize(width: 1100, height: 900))
            await Self.expectSoon("the list is not a rail at 1100 pt") { abs(Self.sidebarWidth(in: window) - ControlRoomWindow.railWidth) < 1 }
            window.setContentSize(CGSize(width: 1400, height: 900))
            await Self.expectSoon { Self.sidebarWidth(in: window) > ControlRoomWindow.railWidth + 1 }
        }
    }

    @Test func withoutTmuxTheGridSaysSo() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.tmux.isAvailable = false
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        #expect(ControlRoomGridView.content(tmuxAvailable: false, binary: URL(filePath: "/usr/bin/true")) == .caption(TmuxSettingText.caption(tmuxAvailable: false)))
        #expect(ControlRoomGridView.content(tmuxAvailable: true, binary: nil) == .caption(TmuxSettingText.caption(tmuxAvailable: false)))
        #expect(ControlRoomGridView.content(tmuxAvailable: true, binary: URL(filePath: "/usr/bin/true")) == .panes(URL(filePath: "/usr/bin/true")))
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen }
            await room.settle()
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(Self.terminals(in: window).isEmpty, "a pane runs without tmux")
        }
    }

    @Test func withNoTmuxChatsAnEmptyPanePointsAtTheSetting() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.tmux.names = [:]
        let (room, grid) = await make(fixture, chats: nil, open: false)
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && room.hasReadTmux }
            await room.settle()
            // What the empty panes and the header are drawn from.
            #expect(ControlRoomEmptyPane.content(hasReadTmux: room.hasReadTmux, tmuxChats: room.tmuxChats.count) == .startInTmux)
            let counts = grid.counts
            #expect(ControlRoomText.onScreen(counts.onScreen, of: counts.total) == "0 of 0 on screen")
            #expect(Self.terminals(in: window).isEmpty)
        }
    }

    @Test func aClickInAPaneGivesItTheKeyboardAndTheWindowsKeysComeFirst() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        // Both chats in Workdeck's tmux; their clients keep running, so the panes stay live.
        fixture.tmux.names = ["review": "review", "migrate": "migrate"]
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        grid.place("migrate", in: 1)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 2 }
            await room.settle()
            let second = try #require(Self.terminal(in: window, slot: 1, grid: grid))
            #expect(Self.reaches(second, in: window), "the mouse does not reach a live pane")
            #expect(Self.dimming(of: second, in: window) == 1)
            Self.click(second, in: window)
            await Self.expectSoon("a click did not give pane 2 the keyboard") { grid.keyboardSlot == 1 }
            #expect(window.firstResponder === second)

            // ⌥1 is the window's: pane 1 takes the keyboard, the feed stays as it was.
            let filter = room.filter
            Self.press("1", characters: "¡", modifiers: .option, keyCode: 18, in: window)
            await Self.expectSoon("⌥1 did not move the keyboard to pane 1") { grid.keyboardSlot == 0 }
            #expect(grid.focusRequest == nil)
            #expect(room.filter == filter)
            // ⌥N: the next pane whose chat needs you, migrate's.
            Self.press("n", characters: "", modifiers: .option, keyCode: 45, in: window)
            await Self.expectSoon("⌥N did not move the keyboard to pane 2") { grid.keyboardSlot == 1 }
            // ⌥Z zooms the pane with the keyboard, and again leaves the zoom.
            Self.press("z", characters: "Ω", modifiers: .option, keyCode: 6, in: window)
            await Self.expectSoon { grid.zoomedSlot == 1 }
            let first = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            await Self.expectSoon("the zoomed pane does not fill the grid") { second.frame.width > first.frame.width * 1.5 }
            Self.press("z", characters: "Ω", modifiers: .option, keyCode: 6, in: window)
            await Self.expectSoon { grid.zoomedSlot == nil }
            // ⌘0 puts the list on its rail and back.
            let listWidth = Self.sidebarWidth(in: window)
            Self.press("0", characters: "0", modifiers: .command, keyCode: 29, in: window)
            await Self.expectSoon { abs(Self.sidebarWidth(in: window) - ControlRoomWindow.railWidth) < 1 }
            Self.press("0", characters: "0", modifiers: .command, keyCode: 29, in: window)
            await Self.expectSoon { abs(Self.sidebarWidth(in: window) - listWidth) < 1 }
        }
    }

    @Test func aDetachedPaneAttachesAgainOnAClick() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let terminal = try #require(Self.terminals(in: window).first)
            #expect(room.tmuxChats["review"] != nil)
            // `/usr/bin/true` ends at once while the chat runs: detached, and the overlay takes the mouse, so nothing
            // reaches the ended client's terminal.
            await Self.expectSoon("the detached pane's overlay does not take the mouse") { !Self.reaches(terminal, in: window) }
            #expect(Self.dimming(of: terminal, in: window) == 1, "a detached pane is dimmed")
            let content = try #require(window.contentView)
            Self.click(at: terminal.convert(CGPoint(x: terminal.bounds.midX, y: terminal.bounds.midY), to: content), in: window)
            // A new terminal attaches.
            await Self.expectSoon("a click did not attach again") { Self.terminals(in: window).first.map { $0 !== terminal } ?? false }
        }
    }

    @Test func anEndedPaneKeepsItsScreenDimmed() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let terminal = try #require(Self.terminals(in: window).first)
            // The chat ends: its session leaves Workdeck's tmux.
            fixture.lists.claude.removeAll { $0.id == "review" }
            fixture.tmux.names = [:]
            room.receive([HookEvent(time: fixture.now, name: .sessionEnd, sessionID: "review")], from: .claudeCode)
            await room.settle()
            await Self.expectSoon { room.tmuxChats["review"] == nil }
            // The same terminal: its last screen stays, dimmed, and the mouse no longer reaches it.
            await Self.expectSoon("the ended pane is not dimmed") { Self.dimming(of: terminal, in: window) < 0.5 }
            #expect(Self.terminals(in: window).first === terminal)
            #expect(!Self.reaches(terminal, in: window), "the mouse reaches an ended pane's terminal")
            #expect(ControlRoomPaneLook.make(slot: 0, chat: nil, hasKeyboard: false, isRunning: false, now: fixture.now).state == ControlRoomText.paneEnded)
        }
    }

    // MARK: Helpers

    /// Lets layout and tasks run until `condition` holds, at most 5 s, and expects it to.
    static func expectSoon(
        _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool
    ) async {
        let held = await ControlRoomHosting.poll(until: condition)
        #expect(held, comment, sourceLocation: sourceLocation)
    }

    /// A pane client that stays: a script in a temporary folder stands for tmux, ignores the attach arguments and
    /// sleeps until the pane ends it.
    static let sleepingClient: ControlRoomPaneTmux = {
        let script = makeTemporaryDirectory().appending(path: "tmux")
        try? "#!/bin/sh\nexec /bin/sleep 60\n".write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return ControlRoomPaneTmux(binary: { script }, socketName: "workdeck-test-none")
    }()
    /// A client that ends at once.
    static let endingClient = ControlRoomPaneTmux(binary: { URL(filePath: "/usr/bin/true") }, socketName: "workdeck-test-none")

    /// The fixture's controller and a grid over test defaults, wired as the app wires them. `chats`: sessions of those
    /// names and statuses in tmux under the same names, replacing the fixture's lists; `nil` keeps the fixture's.
    private func make(
        _ fixture: ControlRoomFixture, chats: [String: SessionStatus]?, open: Bool = true
    ) async -> (ControlRoomController, ControlRoomGridController) {
        if let chats {
            fixture.lists.claude = chats.keys.sorted().map {
                ClaudeSession(id: $0, cwd: "/p/Workdeck", status: chats[$0] ?? .idle, since: fixedNow, lastEventAt: fixedNow)
            }
            fixture.tmux.names = Dictionary(uniqueKeysWithValues: chats.keys.map { ($0, $0) })
        }
        let room = fixture.makeController()
        let grid = fixture.makeGrid(for: room, defaults: defaults)
        if open {
            room.isOpen = true
            await room.settle()
        }
        return (room, grid)
    }

    /// Shows `view` in a titled window that takes the keyboard, with panes whose client ends at once unless the view
    /// sets its own, runs `body`, then closes the window as a closed scene does.
    static func show(
        _ view: some View, size: CGSize, _ body: (NSWindow) async throws -> Void
    ) async throws {
        let host = NSHostingView(rootView: view.environment(\.controlRoomPaneTmux, endingClient)
            .transaction { $0.disablesAnimations = true })
        host.sceneBridgingOptions = [.toolbars, .title]
        host.sizingOptions = []
        let window = GridWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.title = ControlRoomText.title
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()
        defer {
            window.close()
            window.contentView = nil
        }
        try await body(window)
    }

    /// Reports itself key, so focus and shortcuts are live in a test host that is never the active app.
    private final class GridWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
    }

    static func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    static func terminals(in window: NSWindow) -> [ControlRoomTerminal] {
        window.contentView.map { views(ControlRoomTerminal.self, in: $0) } ?? []
    }

    /// The terminal drawn where `slot`'s pane is: panes left to right, top to bottom.
    static func terminal(in window: NSWindow, slot: Int, grid: ControlRoomGridController) -> ControlRoomTerminal? {
        guard let content = window.contentView else { return nil }
        let sorted = terminals(in: window).sorted {
            let a = $0.convert($0.bounds, to: content), b = $1.convert($1.bounds, to: content)
            return (a.minY, a.minX) < (b.minY, b.minX)
        }
        let placed = grid.grid.visibleSlots.filter { grid.grid.session(in: $0) != nil }
        guard let index = placed.firstIndex(of: slot), sorted.indices.contains(index) else { return nil }
        return sorted[index]
    }

    /// The width of the split view's first item, the list.
    static func sidebarWidth(in window: NSWindow) -> CGFloat {
        guard let content = window.contentView, let split = views(NSSplitView.self, in: content).first,
              let first = split.arrangedSubviews.first ?? split.subviews.first else { return 0 }
        return first.frame.width
    }

    /// The feed's scroll view: the one whose right edge is the window's.
    static func feedScrollView(in window: NSWindow) -> NSScrollView? {
        guard let content = window.contentView else { return nil }
        return views(NSScrollView.self, in: content).first {
            let frame = $0.convert($0.bounds, to: content)
            return abs(frame.maxX - content.bounds.width) < 1 && frame.width > 100 && !(($0.documentView) is NSTableView)
        }
    }

    /// Whether a click at the middle of `view` lands in it, as AppKit hit-tests the window.
    static func reaches(_ view: NSView, in window: NSWindow) -> Bool {
        guard let frame = window.contentView?.superview else { return false }
        let center = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: frame)
        return frame.hitTest(center)?.isDescendant(of: view) ?? false
    }

    /// The opacity `view` is drawn with: its own and its ancestors' up to the window's.
    static func dimming(of view: NSView, in window: NSWindow) -> CGFloat {
        var opacity: CGFloat = 1
        var current: NSView? = view
        while let shown = current {
            opacity *= shown.alphaValue * CGFloat(shown.layer?.opacity ?? 1)
            current = shown.superview
        }
        return opacity
    }

    static func click(_ view: NSView, in window: NSWindow) {
        guard let content = window.contentView else { return }
        click(at: view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: content), in: window)
    }

    /// A left click at `point` in the content view's coordinates. The test host is never the active app, so AppKit
    /// skips its first step of a click, making the view under it first responder when it accepts that: done here.
    static func click(at point: CGPoint, in window: NSWindow) {
        guard let content = window.contentView, let frame = content.superview else { return }
        let location = content.convert(point, to: nil)
        if let hit = frame.hitTest(frame.convert(location, from: nil)), hit.acceptsFirstResponder {
            window.makeFirstResponder(hit)
        }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            ) else { continue }
            window.sendEvent(event)
        }
    }

    /// A key as the app hands it on: key equivalents first, then the first responder. `characters` is what the key
    /// types with its modifiers on a US layout (⌥1 types "¡", ⌥N is a dead key and types nothing).
    static func press(
        _ key: String, characters: String, modifiers: NSEvent.ModifierFlags, keyCode: UInt16, in window: NSWindow
    ) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: key,
            isARepeat: false, keyCode: keyCode
        ) else { return }
        if !window.performKeyEquivalent(with: event) {
            window.sendEvent(event)
        }
    }
}
