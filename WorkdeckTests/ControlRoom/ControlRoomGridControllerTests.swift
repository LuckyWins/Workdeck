import Foundation
import Observation
import SwiftUI
import Testing
@testable import Workdeck

@MainActor
struct ControlRoomGridControllerTests {
    private let fixture = ControlRoomFixture()
    private let defaults = makeTestDefaults()
    private let forwarded = Counter()

    @MainActor final class Counter { var count = 0 }

    private typealias Screens = ChatScreenFixtures

    private func session(_ id: String, status: SessionStatus = .idle, minutesAgo: TimeInterval = 0) -> ClaudeSession {
        let time = fixedNow.addingTimeInterval(-minutesAgo * 60)
        return ClaudeSession(id: id, cwd: "/p/Workdeck", status: status, since: time, lastEventAt: time)
    }

    /// `id`'s chat ends: it leaves the store and Workdeck's tmux.
    private func endChat(_ id: String, in room: ControlRoomController) {
        fixture.lists.claude.removeAll { $0.id == id }
        fixture.tmux.names[id] = nil
        room.receive([HookEvent(time: fixture.now, name: .sessionEnd, sessionID: id)], from: .claudeCode)
    }

    /// Chats `names` run in tmux sessions of the same names; the window is open and tmux has been read, so the
    /// opening's fill has run. A setup grid is stored first. With `terminal`, the chats in
    /// name order have processes 101, 102… of their own, each in its pane `%<pid>` of `terminal`, showing
    /// `screens[name]` (an empty prompt box when not given).
    private func make(
        chats: [String: SessionStatus] = [:], grid: ControlRoomGrid? = nil, open: Bool = true,
        terminal: FakeChatTerminal? = nil, screens: [String: [String]] = [:],
        clock: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) async -> (ControlRoomGridController, ControlRoomController) {
        let liveness = FakeLiveness()
        fixture.lists.claude = chats.keys.sorted().enumerated().map { index, name in
            var chat = session(name, status: chats[name] ?? .idle)
            if let terminal {
                let pid = Int32(101 + index)
                chat.pid = pid
                liveness.startTimes[pid] = fixedNow.addingTimeInterval(-3600)
                terminal.add(pid: pid, pane: "%\(pid)", screens: [screens[name] ?? Screens.empty])
            }
            return chat
        }
        fixture.tmux.names = Dictionary(uniqueKeysWithValues: chats.keys.map { ($0, $0) })
        if let grid { ControlRoomGridStore(defaults: defaults).save(grid) }
        let room = fixture.makeController(terminal: terminal, liveness: liveness)
        let counter = forwarded
        let controller = ControlRoomGridController(
            controlRoom: room, store: ControlRoomGridStore(defaults: defaults), bringForward: { counter.count += 1 }, clock: clock
        )
        room.onOpenChange = { controller.windowOpenChanged($0) }
        if open {
            room.isOpen = true
            await room.settle()
        }
        return (controller, room)
    }

    private func stored() -> ControlRoomGrid { ControlRoomGridStore(defaults: defaults).load() }

    @Test func theChatPanelHidesAndIsRemembered() async {
        let (controller, room) = await make()
        #expect(!controller.isChatPanelHidden)
        controller.toggleChatPanel()
        #expect(controller.isChatPanelHidden)
        #expect(ControlRoomGridStore(defaults: defaults).loadChatPanelHidden())
        room.isOpen = false
    }

    @Test func theChatPanelsWidthFollowsADragAndIsStoredWhenItEnds() async {
        let (controller, room) = await make()
        #expect(controller.chatPanelWidth == 368)
        controller.resizeChatPanel(to: 500)
        #expect(controller.chatPanelWidth == 500)
        // Live only until the drag ends.
        #expect(ControlRoomGridStore(defaults: defaults).loadChatPanelWidth() == 368)
        controller.resizeChatPanel(to: 2000)
        #expect(controller.chatPanelWidth == 640)
        controller.chatPanelResizeEnded()
        #expect(ControlRoomGridStore(defaults: defaults).loadChatPanelWidth() == 640)
        room.isOpen = false
    }

    @Test func theWidthOutlivesHidingThePanel() async {
        let (controller, room) = await make()
        controller.resizeChatPanel(to: 480)
        controller.chatPanelResizeEnded()
        controller.toggleChatPanel()
        controller.toggleChatPanel()
        #expect(controller.chatPanelWidth == 480)
        room.isOpen = false
        let next = ControlRoomGridController(controlRoom: fixture.makeController(), store: ControlRoomGridStore(defaults: defaults), bringForward: {})
        #expect(next.chatPanelWidth == 480)
    }

    @Test func goneSessionsLeaveEmptySlotsOnOpening() async {
        let saved = ControlRoomGrid(layout: .twoByTwo, slots: ["s1", "gone", nil, nil], pinned: [0, 1])
        let (controller, room) = await make(chats: ["s1": .idle], grid: saved)
        #expect(room.hasReadTmux)
        #expect(controller.grid.session(in: 0) == "s1")
        #expect(controller.grid.session(in: 1) == nil)
        #expect(stored().session(in: 1) == nil)
        room.isOpen = false
    }

    @Test func aSessionPlacedDuringTheOpeningSurvivesTheFirstPrune() async {
        // s1 is pinned in pane 4: no chat is left to fill the pane the prune empties.
        let saved = ControlRoomGrid(layout: .twoByTwo, slots: ["old", nil, nil, "s1"], pinned: [0, 3])
        let (controller, room) = await make(chats: ["s1": .idle], grid: saved, open: false)
        room.isOpen = true
        // Placed before the first tmux read lists it: its agent has not reported yet.
        controller.place("fresh", in: 1)
        await room.settle()
        #expect(room.hasReadTmux)
        #expect(controller.grid.session(in: 1) == "fresh")
        #expect(controller.grid.session(in: 0) == nil)
        #expect(stored().session(in: 1) == "fresh")
        room.isOpen = false
    }

    @Test func aPlacementPinsItsPaneOnly() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "c": .idle])
        controller.place("a", in: 0)
        #expect(controller.grid.pinned == [0])
        controller.place("b", in: 2)
        controller.place("c", in: 1)
        controller.place("c", in: 2)   // swaps c and b: slot 1 now holds b
        #expect(controller.grid.session(in: 1) == "b" && controller.grid.session(in: 2) == "c")
        #expect(controller.grid.pinned == [0, 1, 2])
        #expect(stored().pinned == [0, 1, 2])
        #expect(stored().session(in: 1) == "b" && stored().session(in: 2) == "c")
        room.isOpen = false
    }

    @Test func aSwapLeavesTheOtherPanesPinAlone() async {
        let saved = ControlRoomGrid(layout: .twoByTwo, slots: ["a", "b"], pinned: [0])
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle], grid: saved)
        #expect(controller.grid.pinned == [0] && controller.grid.session(in: 1) == "b")
        controller.place("b", in: 0)
        #expect(controller.grid.session(in: 0) == "b" && controller.grid.session(in: 1) == "a")
        #expect(controller.grid.isPinned(0) && !controller.grid.isPinned(1))
        #expect(stored().pinned == [0])
        #expect(stored().session(in: 0) == "b" && stored().session(in: 1) == "a")
        room.isOpen = false
    }

    @Test func countsAreOnScreenTotalAndWaitingOffScreen() async {
        // Every pane kept empty: nothing fills them.
        let kept = ControlRoomGrid(layout: .twoByTwo, slots: [], pinned: [0, 1, 2, 3])
        let (controller, room) = await make(chats: ["a": .idle, "b": .waiting, "c": .idle], grid: kept)
        controller.place("a", in: 0)
        let counts = controller.counts
        #expect((counts.onScreen, counts.total, counts.waitingOffScreen) == (1, 3, 1))
        room.isOpen = false
    }

    @Test func nextNeedingYouGoesToTheNextWaitingPaneAfterTheKeyboard() async {
        let (controller, room) = await make(chats: ["a": .waiting, "b": .idle, "c": .waiting, "d": .waiting])
        for (slot, name) in ["a", "b", "c", "d"].enumerated() { controller.place(name, in: slot) }
        controller.keyboardSlot = 0
        controller.nextNeedingYou()
        #expect(controller.focusRequest == 2)
        controller.keyboardSlot = 2
        controller.nextNeedingYou()
        #expect(controller.focusRequest == 3)
        controller.keyboardSlot = 3
        controller.nextNeedingYou()
        #expect(controller.focusRequest == 0)
        controller.keyboardSlot = nil
        controller.nextNeedingYou()
        #expect(controller.focusRequest == 0)
        room.isOpen = false
    }

    @Test func nextNeedingYouOpensThePickerWhenOnlyAnOffScreenChatWaits() async {
        // Every pane kept empty: b stays off screen.
        let kept = ControlRoomGrid(layout: .twoByTwo, slots: [], pinned: [0, 1, 2, 3])
        let (controller, room) = await make(chats: ["a": .idle, "b": .waiting], grid: kept)
        controller.place("a", in: 0)
        controller.keyboardSlot = 1
        controller.nextNeedingYou()
        #expect(controller.pickerSlot == 1)
        controller.closePicker()
        controller.keyboardSlot = nil
        controller.nextNeedingYou()
        #expect(controller.pickerSlot == 0)
        room.isOpen = false
    }

    @Test func nextNeedingYouDoesNothingWhenNothingWaits() async {
        let (controller, room) = await make(chats: ["a": .idle])
        controller.place("a", in: 0)
        controller.nextNeedingYou()
        #expect(controller.focusRequest == nil)
        #expect(controller.pickerSlot == nil)
        room.isOpen = false
    }

    @Test func showFocusesAChatOnScreen() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle])
        controller.place("a", in: 0)
        controller.place("b", in: 2)
        #expect(controller.show(session: "b", isNew: false))
        #expect(controller.focusRequest == 2)
        #expect(forwarded.count == 1)
        controller.focusHandled()
        #expect(controller.focusRequest == nil)
        room.isOpen = false
    }

    /// A new chat (its agent has not reported yet, so tmux lists no chat for it) takes the first empty automatic pane,
    /// which stays automatic (part 2b spec §6).
    @Test func showPlacesAChatInTheFirstEmptyPane() async {
        let (controller, room) = await make(chats: ["a": .idle])
        controller.place("a", in: 0)
        #expect(controller.show(session: "b", isNew: true))
        #expect(controller.grid.session(in: 1) == "b")
        #expect(!controller.grid.isPinned(1))
        #expect(controller.focusRequest == 1)
        #expect(stored().session(in: 1) == "b" && !stored().isPinned(1))
        #expect(forwarded.count == 1)
        room.isOpen = false
    }

    /// Every pane pinned with a live chat: Open finds no pane, so the grid does not show the chat and says so; the
    /// caller opens it in Terminal as with the window closed. Nothing changes in the window.
    @Test func openWithNoPaneForItIsNotShown() async {
        let names = ["a", "b", "c", "d", "e"]
        let (controller, room) = await make(chats: Dictionary(uniqueKeysWithValues: names.map { ($0, SessionStatus.idle) }))
        for (slot, name) in names.prefix(4).enumerated() { controller.place(name, in: slot) }
        controller.keyboardSlot = 3
        let before = controller.grid
        #expect(!controller.show(session: "e", isNew: false))
        #expect(controller.grid == before)
        #expect(controller.pickerSlot == nil && controller.focusRequest == nil)
        #expect(forwarded.count == 0)
        room.isOpen = false
    }

    @Test func aNewChatWithNoPaneForItIsNotShown() async {
        let names = ["a", "b", "c", "d", "e"]
        let (controller, room) = await make(chats: Dictionary(uniqueKeysWithValues: names.map { ($0, SessionStatus.idle) }))
        for (slot, name) in names.prefix(4).enumerated() { controller.place(name, in: slot) }
        let before = controller.grid
        #expect(!controller.show(session: "e", isNew: true))
        #expect(controller.grid == before)
        #expect(controller.pickerSlot == nil)
        #expect(forwarded.count == 0)
        room.isOpen = false
    }

    @Test func showWithTheWindowClosedReturnsFalse() async {
        let (controller, _) = await make(chats: ["a": .idle], open: false)
        #expect(!controller.show(session: "a", isNew: false))
        #expect(controller.grid.onScreen.isEmpty)
        #expect(forwarded.count == 0)
    }

    @Test func closingTheWindowDropsKeyboardZoomAndPicker() async {
        let (controller, room) = await make(chats: ["a": .idle])
        controller.place("a", in: 0)
        controller.keyboardSlot = 0
        controller.toggleZoom()
        controller.openPicker(for: 1)
        room.isOpen = false
        #expect(controller.keyboardSlot == nil)
        #expect(controller.zoomedSlot == nil)
        #expect(controller.pickerSlot == nil)
        #expect(controller.grid.session(in: 0) == "a")
    }

    // MARK: One click in the list (other Macs clarity spec §8)

    @Test func aClickUnderTheZoomShowsTheChatThere() async {
        let (controller, room) = await make(chats: ["a": .working, "b": .idle, "c": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a", "b"], pinned: [0, 1]))
        controller.toggleZoom(of: 0)
        controller.focusHandled()
        // In no pane: it takes the zoomed one, and the chat there runs on.
        controller.clicked("c")
        #expect(controller.grid.session(in: 0) == "c" && controller.isPinned(0) && controller.zoomedSlot == 0 && controller.focusRequest == 0)
        #expect(room.tmuxChats["a"] != nil && controller.grid.session(in: 1) == "b")
        // In another pane: the zoom goes there, and nothing moves.
        controller.focusHandled()
        controller.clicked("b")
        #expect(controller.zoomedSlot == 1 && controller.focusRequest == 1 && controller.grid.session(in: 0) == "c")
        #expect(forwarded.count == 0, "the click was in the window")
        room.isOpen = false
    }

    @Test func aClickInTheGridPushesNoChatOut() async {
        let (controller, room) = await make(chats: ["a": .working, "b": .idle, "c": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a", "b"], pinned: [0, 1]))
        let before = controller.grid
        controller.clicked("c")
        #expect(controller.grid == before && controller.focusRequest == nil)
        controller.clicked("b")
        #expect(controller.grid == before && controller.focusRequest == 1 && controller.zoomedSlot == nil)
        room.isOpen = false
    }

    @Test func aClickTakesNoPaneKeptForAnotherChat() async {
        let (controller, room) = await make(chats: ["a": .idle, "c": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a", nil], pinned: [0, 1]))
        controller.toggleZoom(of: 1)
        controller.focusHandled()
        controller.reserve(.picked(1), for: "n")
        let before = controller.grid
        controller.clicked("c")
        #expect(controller.grid == before && controller.focusRequest == nil)
        room.isOpen = false
    }

    @Test func aClickAttachesADetachedPaneAgain() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a", "b"], pinned: [0, 1]))
        controller.clientEnded("b")
        #expect(controller.endedClients == ["b"])
        controller.clicked("b")
        #expect(controller.endedClients.isEmpty && controller.focusRequest == 1 && controller.grid.session(in: 1) == "b")
        // One that moves to another account has no terminal to attach to for a moment.
        #expect(controller.beginMove(of: "a", in: 0, as: "a") == nil)
        controller.clientEnded("a")
        controller.clicked("a")
        #expect(controller.endedClients == ["a"])
        room.isOpen = false
    }

    @Test func whatIsFoldedIsKept() async {
        let (controller, room) = await make()
        #expect(controller.foldedMacs.isEmpty)
        controller.toggleFold(MacID.mini.text)
        controller.toggleFold("")
        controller.toggleFold("")
        #expect(controller.foldedMacs == [MacID.mini.text])
        #expect(ControlRoomGridStore(defaults: defaults).loadFoldedMacs() == [MacID.mini.text])
        controller.unfold(MacID.mini.text)
        #expect(controller.foldedMacs.isEmpty && ControlRoomGridStore(defaults: defaults).loadFoldedMacs().isEmpty)
        defaults.set("damaged", forKey: "controlRoom.list.folded")
        #expect(ControlRoomGridStore(defaults: defaults).loadFoldedMacs().isEmpty)
        room.isOpen = false
    }

    @Test func zoomTogglesTheKeyboardPane() async {
        let (controller, room) = await make(chats: ["a": .idle])
        controller.toggleZoom()
        #expect(controller.zoomedSlot == 0)
        controller.toggleZoom()
        #expect(controller.zoomedSlot == nil)
        controller.keyboardSlot = 2
        controller.toggleZoom()
        #expect(controller.zoomedSlot == 2)
        controller.setLayout(.threeByTwo)
        #expect(controller.zoomedSlot == nil)
        controller.keyboardSlot = 1
        controller.toggleZoom()
        controller.clear(1)
        #expect(controller.zoomedSlot == nil)
        room.isOpen = false
    }

    @Test func everyChangeIsSaved() async {
        let (controller, room) = await make(chats: ["a": .idle])
        controller.setLayout(.oneAndTwo)
        #expect(stored().layout == .oneAndTwo)
        controller.place("a", in: 2)
        #expect(stored().session(in: 2) == "a")
        controller.clear(2)
        #expect(stored().session(in: 2) == nil)
        room.isOpen = false
    }

    @Test func aGridIsNotPrunedWithoutATmuxRead() async {
        fixture.tmux.isAvailable = false
        let saved = ControlRoomGrid(layout: .twoByTwo, slots: ["gone", nil, nil, nil], pinned: [0])
        let (controller, room) = await make(grid: saved, open: false)
        room.isOpen = true
        #expect(controller.grid.session(in: 0) == "gone")
        await room.settle()
        #expect(!room.hasReadTmux)
        #expect(controller.grid.session(in: 0) == "gone")
        #expect(stored().session(in: 0) == "gone")
        room.isOpen = false
    }

    /// The app's tmux controller over `FakeTmux` (never a real tmux), its socket in `folder`: the server runs while the
    /// socket file is there. With `serverAnswers` its starter finds a server that answers (no process is started), so
    /// `run` goes on; without, it starts none. `isRunning`: whether the server's process runs.
    private func workdeckTmux(
        _ fake: FakeTmux, folder: URL, launcher: FakeTerminalLauncher = FakeTerminalLauncher(), serverAnswers: Bool = false,
        socket: URL? = nil, isRunning: @escaping (Int32) -> Bool = { _ in false }
    ) -> WorkdeckTmuxController {
        WorkdeckTmuxController(
            tmux: { fake.binary },
            starter: TmuxServerStarter(supportDirectory: folder.appending(path: "Support"),
                                       runner: serverAnswers ? AnsweringServer() as ProgramRunning : NoServerStart(),
                                       environment: ["PATH": "/usr/bin"], isExecutable: { _ in serverAnswers },
                                       call: { _ in nil }),
            workdeck: URL(filePath: "/Applications/Workdeck.app/Contents/Helpers/workdeck"),
            launcher: launcher,
            scripts: FakeScriptRunner(),
            scriptFolder: folder.appending(path: "Scripts"),
            call: fake.call,
            parentPID: { _ in nil },
            isRunning: isRunning,
            workspace: FakeWorkspace(),
            socket: socket ?? folder.appending(path: "socket")
        )
    }

    /// The grid over a real `ControlRoomController` and the app's tmux controller over `fake`; chat `a` runs in the
    /// session `s1` (its pane's process), and the saved grid holds `s1` and `gone`.
    private func makeOverTmux(
        _ fake: FakeTmux, folder: URL, socket: URL? = nil, isRunning: @escaping (Int32) -> Bool = { _ in false }
    ) -> (ControlRoomGridController, ControlRoomController) {
        fake.panePIDs = ["s1": 100]
        fixture.lists.claude = [ClaudeSession(id: "a", cwd: "/p/Workdeck", status: .idle, since: fixedNow, pid: 100, lastEventAt: fixedNow)]
        ControlRoomGridStore(defaults: defaults).save(ControlRoomGrid(layout: .twoByTwo, slots: ["s1", "gone"], pinned: [0, 1]))
        let room = fixture.makeController(tmux: workdeckTmux(fake, folder: folder, socket: socket, isRunning: isRunning))
        let controller = ControlRoomGridController(controlRoom: room, store: ControlRoomGridStore(defaults: defaults), bringForward: {})
        room.onOpenChange = { controller.windowOpenChanged($0) }
        return (controller, room)
    }

    /// A tmux listing that fails (tmux does not answer in time) is no read: the saved grid stays as it is; tmux is
    /// asked again, and a listing that succeeds prunes.
    @Test func aFailedTmuxListingLeavesTheGridAlone() async throws {
        let folder = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = try FakeTmux()
        FileManager.default.createFile(atPath: folder.appending(path: "socket").path, contents: Data())
        fake.sessions = ["s1"]
        fake.listingTimesOut = true
        let (controller, room) = makeOverTmux(fake, folder: folder)
        room.isOpen = true
        await room.settle()
        #expect(!room.hasReadTmux)
        #expect(controller.grid.session(in: 0) == "s1")
        #expect(controller.grid.session(in: 1) == "gone")
        #expect(stored().session(in: 0) == "s1" && stored().session(in: 1) == "gone")

        // A chat that starts reads tmux again at once.
        fake.listingTimesOut = false
        fixture.lists.claude.append(ClaudeSession(id: "b", cwd: "/p/Workdeck", status: .idle, since: fixedNow, lastEventAt: fixedNow))
        room.receive([HookEvent(time: fixture.now, name: .sessionStart, sessionID: "b")], from: .claudeCode)
        await room.settle()
        #expect(room.hasReadTmux)
        #expect(controller.grid.session(in: 0) == "s1")
        #expect(controller.grid.session(in: 1) == nil)
        room.isOpen = false
    }

    /// A tmux that hangs so long that its socket refuses a connection has the chat running all the same: × says that it
    /// could not end it and leaves it in its pane, and the next opening drops no pin. Once the server is gone, that is a read,
    /// which prunes.
    @Test func aHungTmuxKeepsThePanesAndTheirPins() async throws {
        let folder = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = try FakeTmux()
        let server = try PrivateSocket()
        fake.sessions = ["s1"]
        let running = LockedValue(true)
        let (controller, room) = makeOverTmux(fake, folder: folder, socket: server.url, isRunning: { $0 == fake.serverPID && running.value })
        room.isOpen = true
        await room.settle()
        #expect(room.hasReadTmux && controller.grid.session(in: 0) == "s1")

        fake.sessions = nil
        try server.fill()
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation != nil)
        await controller.confirmClose()
        #expect(controller.closeFailed, "it was said to be gone")
        controller.dismissCloseFailure()
        #expect(controller.grid.session(in: 0) == "s1" && controller.isPinned(0))

        room.isOpen = false
        room.isOpen = true
        await room.settle()
        #expect(!room.hasReadTmux)
        #expect(controller.grid.session(in: 0) == "s1" && controller.isPinned(0))
        #expect(stored().session(in: 0) == "s1" && stored().isPinned(0))

        running.value = false
        room.isOpen = false
        room.isOpen = true
        await room.settle()
        #expect(room.hasReadTmux && controller.grid.onScreen.isEmpty && stored().onScreen.isEmpty)
        room.isOpen = false
    }

    /// An idle server (running, with no session, as `exit-empty off` keeps it after its last chat) is a read: the
    /// restored sessions go, and the empty panes point at the setting.
    @Test func anIdleTmuxServerIsAReadThatPrunes() async throws {
        let folder = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = try FakeTmux()
        FileManager.default.createFile(atPath: folder.appending(path: "socket").path, contents: Data())
        fake.sessions = []
        let (controller, room) = makeOverTmux(fake, folder: folder)
        room.isOpen = true
        await room.settle()
        #expect(room.hasReadTmux)
        #expect(controller.grid.onScreen.isEmpty)
        #expect(stored().onScreen.isEmpty)
        #expect(ControlRoomEmptyPane.content(hasReadTmux: room.hasReadTmux, tmuxChats: room.tmuxChats.count) == .startInTmux)
        room.isOpen = false
    }

    /// A placement belongs to its opening: the window's closing forgets it, so the next opening's first pass waits
    /// for tmux before its pane attaches.
    @Test func closingTheWindowForgetsItsPlacements() async {
        let (controller, room) = await make(chats: ["a": .idle])
        controller.place("x", in: 1)
        #expect(controller.mayAttach("x"))
        room.isOpen = false
        #expect(!controller.mayAttach("x"), "a placement outlived its opening")
    }

    /// With no server (no socket) tmux runs no session for sure: that is a read, and it prunes.
    @Test func noTmuxServerIsAReadThatPrunes() async throws {
        let folder = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = try FakeTmux()
        let (controller, room) = makeOverTmux(fake, folder: folder)
        room.isOpen = true
        await room.settle()
        #expect(room.hasReadTmux)
        #expect(controller.grid.onScreen.isEmpty)
        #expect(stored().onScreen.isEmpty)
        #expect(fake.calls.isEmpty)
        room.isOpen = false
    }

    /// The server's socket in `folder` and the sessions `fake` lists; each `new-session` adds its session, as tmux does.
    private func serverRuns(_ fake: FakeTmux, sessions: [String], folder: URL) {
        FileManager.default.createFile(atPath: folder.appending(path: "socket").path, contents: Data())
        fake.sessions = sessions
        fake.onCall = { [weak fake] arguments in
            guard let fake, arguments.count > 4, arguments[4] == "new-session",
                  let flag = arguments.firstIndex(of: "-s"), flag + 1 < arguments.count else { return }
            fake.sessions = (fake.sessions ?? []) + [arguments[flag + 1]]
        }
    }

    private let attachCommand = "'/Applications/Workdeck.app/Contents/Helpers/workdeck' attach --session "

    /// End to end, wired as the app wires them (AppDelegate): with no pane for it, a chat started in Workdeck's tmux and
    /// one opened there open in a Terminal window, as with the window closed (found in real use on 2026-12-18: the grid
    /// said it showed the chat, and nothing did). A pinned pane whose chat ended then takes the next new chat, and no
    /// window opens.
    @Test func aChatTheGridCannotShowOpensInTerminal() async throws {
        let folder = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = try FakeTmux()
        serverRuns(fake, sessions: ["p", "q"], folder: folder)
        let saved = ControlRoomGrid(layout: .twoByOne, slots: ["p", "q"], pinned: [0, 1])
        let (controller, room) = await make(chats: ["p": .idle, "q": .idle], grid: saved)
        let launcher = FakeTerminalLauncher()
        let tmux = workdeckTmux(fake, folder: folder, launcher: launcher, serverAnswers: true)
        tmux.showsInControlRoom = { controller.show(session: $0, isNew: $1) }

        #expect(await tmux.run("claude", baseName: "n", in: URL(filePath: "/p")) == "n")
        #expect(launcher.commands == [attachCommand + "'n'"])
        #expect(controller.grid.onScreen == ["p", "q"])
        #expect(await tmux.attach(name: "n"))
        #expect(launcher.commands == [attachCommand + "'n'", attachCommand + "'n'"])
        #expect(controller.pickerSlot == nil)

        controller.clientEnded("q")
        endChat("q", in: room)
        await room.settle()
        #expect(await tmux.run("claude", baseName: "m", in: URL(filePath: "/p")) == "m")
        #expect(controller.grid.session(in: 1) == "m" && controller.isPinned(1))
        #expect(launcher.commands.count == 2)
        room.isOpen = false
    }

    /// The grid of the report (2026-12-18): 2×1, every pane pinned and stored empty by an older Workdeck. It opens with
    /// its panes automatic, so a new chat goes into the first one and no Terminal window opens.
    @Test func theReportedGridShowsANewChat() async throws {
        defaults.set("2x1", forKey: "controlRoom.grid.layout")
        defaults.set(["", "", "", "", "", ""], forKey: "controlRoom.grid.slots")
        defaults.set([0, 1, 2], forKey: "controlRoom.grid.pinned")
        let folder = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = try FakeTmux()
        serverRuns(fake, sessions: [], folder: folder)
        let (controller, room) = await make()
        let launcher = FakeTerminalLauncher()
        let tmux = workdeckTmux(fake, folder: folder, launcher: launcher, serverAnswers: true)
        tmux.showsInControlRoom = { controller.show(session: $0, isNew: $1) }

        #expect(await tmux.run("claude", baseName: "n", in: URL(filePath: "/p")) == "n")
        #expect(controller.grid.session(in: 0) == "n" && !controller.isPinned(0))
        #expect(launcher.commands.isEmpty)
        room.isOpen = false
    }

    @Test func nextNeedingYouKeepsTheFocusOnTheOnlyWaitingPane() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .waiting])
        controller.place("a", in: 0)
        controller.place("b", in: 1)
        controller.keyboardSlot = 1
        controller.nextNeedingYou()
        #expect(controller.focusRequest == 1)
        #expect(controller.pickerSlot == nil)
        room.isOpen = false
    }

    @Test func showTreatsAChatInAHiddenSlotAsOffScreen() async {
        let saved = ControlRoomGrid(layout: .twoByTwo, slots: [nil, "a", "b", nil, "e", nil], pinned: [1, 2, 4])
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "e": .idle], grid: saved)
        #expect(controller.counts.onScreen == 2)
        #expect(controller.show(session: "e", isNew: false))
        #expect(controller.grid.session(in: 0) == "e")
        // e left its hidden slot, which ends empty and unpinned: nothing was swapped into it.
        #expect(controller.grid.session(in: 4) == nil && !controller.grid.isPinned(4))
        #expect(controller.grid.slots.filter { $0 == "e" }.count == 1)
        #expect(controller.focusRequest == 0)

        // With the visible panes full the grid does not show it, and the hidden copy stays alone.
        controller.clear(0)
        controller.place("d", in: 0)
        controller.place("f", in: 3)
        controller.place("e", in: 4)
        #expect(controller.grid.onScreen.count == 4)
        #expect(!controller.show(session: "e", isNew: false))
        #expect(controller.pickerSlot == nil)
        #expect(controller.grid.session(in: 4) == "e" && controller.grid.slots.filter { $0 == "e" }.count == 1)
        room.isOpen = false
    }

    /// R25: Open on a chat whose pane is detached attaches it again (a new terminal) and focuses it.
    @Test func showAttachesADetachedPaneAgain() async {
        let (controller, room) = await make(chats: ["a": .idle])
        controller.place("a", in: 0)
        controller.clientEnded("a")
        #expect(controller.isDetached("a") && !controller.isEnded("a"))
        #expect(controller.show(session: "a", isNew: false))
        #expect(controller.attaches["a"] == 1)
        #expect(!controller.isDetached("a"))
        #expect(controller.focusRequest == 0)
        #expect(forwarded.count == 1)
        // A live pane is only focused.
        #expect(controller.show(session: "a", isNew: false))
        #expect(controller.attaches["a"] == 1)
        room.isOpen = false
    }

    /// R25, now for automatic panes first (part 2b spec §6): with no empty automatic pane a new chat takes the first
    /// automatic pane whose chat ended; a detached pane, whose chat may still run, is not taken, and the grid does not
    /// show the chat. A pane that leaves the screen, or the window's closing, forgets its client.
    @Test func showTakesTheFirstEndedPaneWhenNoneIsEmpty() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "c": .idle, "d": .idle])
        // The opening filled the four automatic panes.
        #expect(controller.grid.onScreen == ["a", "b", "c", "d"] && controller.grid.pinned.isEmpty)
        controller.clientEnded("c")
        controller.clientEnded("d")
        let before = controller.grid
        #expect(!controller.show(session: "e", isNew: true))
        #expect(controller.grid == before, "a detached pane was taken")
        // d's chat leaves tmux: its pane has ended.
        endChat("d", in: room)
        await room.settle()
        #expect(controller.isEnded("d"))
        #expect(controller.show(session: "e", isNew: true))
        #expect(controller.grid.session(in: 3) == "e" && !controller.grid.isPinned(3))
        #expect(controller.focusRequest == 3)
        #expect(controller.endedClients == ["c"])
        // None ended now: Open takes the idlest automatic pane that is not the keyboard's (a tie: the first) and pins it.
        controller.focusHandled()
        controller.keyboardSlot = 3
        #expect(controller.show(session: "f", isNew: false))
        #expect(controller.grid.session(in: 0) == "f" && controller.grid.isPinned(0))
        #expect(controller.pickerSlot == nil && controller.focusRequest == 0)
        controller.clear(2)
        #expect(controller.endedClients.isEmpty)
        controller.clientEnded("b")
        room.isOpen = false
        #expect(controller.endedClients.isEmpty)
    }

    /// A layout that hides the pane a focus request waits for ends the request: no pane is left to take it later.
    @Test func aLayoutThatHidesARequestedPaneDropsTheRequest() async {
        let (controller, room) = await make(chats: ["a": .idle, "e": .idle])
        controller.setLayout(.threeByTwo)
        controller.place("a", in: 0)
        controller.place("e", in: 4)
        controller.focus(4)
        #expect(controller.focusRequest == 4)
        controller.setLayout(.twoByTwo)
        #expect(controller.focusRequest == nil)
        // A request for a pane the layout keeps stays.
        controller.focus(0)
        controller.setLayout(.oneAndTwo)
        #expect(controller.focusRequest == 0)
        room.isOpen = false
    }

    @Test func showMovesTheZoomToAChatOnScreen() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle])
        controller.place("a", in: 0)
        controller.place("b", in: 2)
        controller.toggleZoom()
        #expect(controller.zoomedSlot == 0)
        #expect(controller.show(session: "b", isNew: false))
        #expect(controller.zoomedSlot == 2)
        #expect(controller.focusRequest == 2)
        room.isOpen = false
    }

    // MARK: The fill (part 2b spec §3, §4, §6)

    @Test func openingFillsEmptyPanesWithLiveChats() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .waiting])
        #expect(controller.grid.session(in: 0) == "b")
        #expect(controller.grid.session(in: 1) == "a")
        #expect(controller.grid.pinned.isEmpty)
        room.isOpen = false
    }

    /// The panes' numbers (⌥1–6) mean the same chats after a restart of Workdeck and after the window was closed, though
    /// others came first in the fill's order by then. The panes stay automatic.
    @Test func automaticPanesKeepTheirChats() async {
        let (_, room) = await make(chats: ["c": .idle])
        room.isOpen = false
        // Workdeck starts again: a and b come before c.
        let (controller, next) = await make(chats: ["a": .idle, "b": .idle, "c": .idle])
        #expect(controller.grid.onScreen == ["c", "a", "b"])
        #expect(controller.grid.pinned.isEmpty)
        #expect(stored() == controller.grid)
        next.isOpen = false
        next.isOpen = true
        #expect(controller.grid.onScreen == ["c", "a", "b"], "in their places before tmux was read")
        await next.settle()
        #expect(controller.grid.onScreen == ["c", "a", "b"])
        next.isOpen = false
    }

    /// Only a chat that still runs has its place back: another takes the pane of one that ended meanwhile, those that wait
    /// first, and a chat that waits still takes an idle automatic pane.
    @Test func anAutomaticPaneWhoseChatIsGoneFillsAgain() async {
        let ended = ControlRoomGrid(layout: .twoByOne, slots: ["gone", "b"])
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "w": .waiting], grid: ended)
        #expect(controller.grid.onScreen == ["w", "b"])
        #expect(stored() == controller.grid)
        room.isOpen = false

        let idle = ControlRoomGrid(layout: .twoByOne, slots: ["b", "a"], pinned: [0])
        let (full, next) = await make(chats: ["a": .idle, "b": .idle, "w": .waiting], grid: idle)
        #expect(full.grid.onScreen == ["b", "w"])
        #expect(stored() == full.grid)
        next.isOpen = false
    }

    @Test func aPickAndADropPinTheirPaneOnly() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "c": .idle])
        controller.openPicker(for: 3)
        // The opening filled a, b, c into panes 1–3 (same activity: by name); pane 4 is empty.
        controller.choose(.chat("a"))                        // a swaps into pane 4
        #expect(controller.grid.session(in: 3) == "a" && controller.grid.pinned == [3])
        #expect(controller.drop(["b"], in: 2))               // b and c swap
        #expect(controller.grid.session(in: 2) == "b" && controller.grid.session(in: 1) == "c")
        #expect(controller.grid.pinned == [2, 3])
        room.isOpen = false
    }

    @Test func leavingAPaneEmptyPinsItEmpty() async {
        let (controller, room) = await make(chats: ["a": .idle])
        controller.openPicker(for: 0)
        controller.choose(.leaveEmpty)
        #expect(controller.grid.session(in: 0) == nil && controller.grid.isPinned(0))
        #expect(controller.grid.session(in: 1) == "a")       // the fill went on to the next automatic pane
        room.isOpen = false
    }

    @Test func unpinningAnEmptyPaneLetsItFill() async {
        let saved = ControlRoomGrid(layout: .twoByOne, slots: [], pinned: [0, 1])
        let (controller, room) = await make(chats: ["a": .idle], grid: saved)
        #expect(controller.grid.session(in: 0) == nil)
        controller.togglePin(0)
        #expect(controller.grid.session(in: 0) == "a" && !controller.grid.isPinned(0))
        room.isOpen = false
    }

    @Test func aChatThatComesToWaitTakesAnIdlePaneAsItsStateChanges() async {
        let saved = ControlRoomGrid(layout: .twoByOne, slots: ["p"], pinned: [0])
        let (controller, room) = await make(chats: ["p": .idle, "i": .idle, "w": .working], grid: saved)
        // Same activity, so by name: i is shown, w waits in the list.
        #expect(controller.grid.session(in: 1) == "i")
        fixture.lists.claude = fixture.lists.claude.map { $0.id == "w" ? session("w", status: .waiting) : $0 }
        await room.settle()
        #expect(controller.grid.session(in: 1) == "w")       // i, idle, gave way
        room.isOpen = false
    }

    @Test func openPinsThePaneItTakes() async {
        let saved = ControlRoomGrid(layout: .twoByOne, slots: ["p"], pinned: [0])
        let (controller, room) = await make(chats: ["p": .idle, "a": .idle, "b": .idle], grid: saved)
        #expect(controller.grid.session(in: 1) == "a")
        #expect(controller.show(session: "b", isNew: false))
        #expect(controller.grid.session(in: 1) == "b" && controller.grid.isPinned(1))
        #expect(controller.focusRequest == 1)
        room.isOpen = false
    }

    @Test func openWithEveryAutomaticPaneWaitingIsNotShown() async {
        let saved = ControlRoomGrid(layout: .twoByOne, slots: ["p"], pinned: [0])
        let (controller, room) = await make(chats: ["p": .idle, "w": .waiting, "x": .idle], grid: saved)
        #expect(controller.grid.session(in: 1) == "w")
        #expect(!controller.show(session: "x", isNew: false))
        #expect(controller.pickerSlot == nil)
        #expect(controller.grid.session(in: 0) == "p" && controller.grid.session(in: 1) == "w")
        room.isOpen = false
    }

    /// A new chat takes an automatic pane that is empty or ended, which stays automatic; only when there is none does it
    /// take a pinned pane whose chat ended, which stays pinned with it.
    @Test func aNewChatTakesAPinnedEndedPaneOnlyWhenNoAutomaticOneIsFree() async {
        let saved = ControlRoomGrid(layout: .twoByOne, slots: ["p"], pinned: [0])
        let (controller, room) = await make(chats: ["p": .idle, "a": .idle], grid: saved)
        #expect(controller.grid.session(in: 1) == "a")
        // a's client ends and its chat leaves tmux: its automatic pane takes the new chat and stays automatic.
        controller.clientEnded("a")
        endChat("a", in: room)
        await room.settle()
        #expect(controller.isEnded("a"))
        #expect(controller.show(session: "n", isNew: true))
        #expect(controller.grid.session(in: 1) == "n" && !controller.isPinned(1))
        #expect(controller.grid.session(in: 0) == "p")
        #expect(controller.focusRequest == 1)
        #expect(forwarded.count == 1)
        controller.focusHandled()
        // p's chat ends too: with n in the automatic pane, the next new chat takes p's pinned pane, which stays pinned.
        controller.clientEnded("p")
        endChat("p", in: room)
        await room.settle()
        #expect(controller.isEnded("p"))
        #expect(controller.show(session: "m", isNew: true))
        #expect(controller.grid.session(in: 0) == "m" && controller.isPinned(0))
        #expect(controller.focusRequest == 0)
        #expect(forwarded.count == 2)
        #expect(stored().session(in: 0) == "m" && stored().isPinned(0))
        // A pinned pane showing a live chat is never taken.
        #expect(!controller.show(session: "o", isNew: true))
        #expect(controller.grid.session(in: 0) == "m" && controller.grid.session(in: 1) == "n")
        room.isOpen = false
    }

    /// A chat continued in the session a pane still shows ended (its chat left with `/exit`, its client ended, then the
    /// chat was continued from Chats under the same session name): the pane attaches again, so the new chat shows.
    @Test func aNewChatInAnEndedPanesSessionAttachesItAgain() async {
        let saved = ControlRoomGrid(layout: .twoByOne, slots: ["x"], pinned: [0])
        let (controller, room) = await make(chats: ["x": .idle, "a": .idle], grid: saved)
        controller.clientEnded("x")
        endChat("x", in: room)
        await room.settle()
        #expect(controller.isEnded("x"))
        #expect(controller.show(session: "x", isNew: true))
        #expect(controller.attaches["x"] == 1)
        #expect(!controller.endedClients.contains("x"))
        #expect(controller.focusRequest == 0)
        #expect(controller.grid.session(in: 0) == "x" && controller.isPinned(0))
        room.isOpen = false
    }

    /// Every pane left empty ("Leave pane N empty"): Open and a new chat take them, in order, and the panes stay pinned.
    @Test func panesLeftEmptyTakeOpenAndANewChatWhenNothingElseCan() async {
        let kept = ControlRoomGrid(layout: .twoByOne, slots: [], pinned: [0, 1, 2])
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle], grid: kept)
        #expect(controller.grid.onScreen.isEmpty)
        #expect(controller.show(session: "n", isNew: true))
        #expect(controller.grid.session(in: 0) == "n" && controller.isPinned(0))
        #expect(controller.show(session: "a", isNew: false))
        #expect(controller.grid.session(in: 1) == "a" && controller.isPinned(1))
        #expect(!controller.show(session: "b", isNew: false))
        #expect(stored().session(in: 0) == "n" && stored().session(in: 1) == "a")
        room.isOpen = false
    }

    // MARK: Panes kept for a new chat (dialogs spec §4)

    /// The New chat card opened from a pane: its chat goes there, whatever the pane shows, and the pane keeps its pin or
    /// stays automatic. The chat it showed runs on.
    @Test(arguments: [true, false]) func aNewChatGoesIntoThePaneKeptForIt(isPinned: Bool) async {
        let saved = ControlRoomGrid(layout: .twoByTwo, slots: ["a", nil, "c"], pinned: isPinned ? [0, 2] : [0])
        let (controller, room) = await make(chats: ["a": .idle, "c": .working], grid: saved)
        controller.reserve(.slot(2), for: "n")
        #expect(controller.show(session: "n", isNew: true))
        #expect(controller.grid.session(in: 2) == "n")
        #expect(controller.isPinned(2) == isPinned)
        #expect(fixture.tmux.endRequests.isEmpty)
        #expect(room.tmuxChats["c"] != nil)
        room.isOpen = false
    }

    /// A past chat picked for a pane goes there and pins it, and the keyboard stays where the picker gave it back to: in that
    /// pane, now on its new chat, or in another. The chat it showed runs on.
    @Test(arguments: [true, false]) func aPickedPaneTakesItsChatAndKeepsTheKeyboardItHad(hadKeyboard: Bool) async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle], grid: ControlRoomGrid(layout: .twoByTwo, slots: ["a"], pinned: [0]))
        #expect(controller.grid.session(in: 1) == "b" && !controller.isPinned(1))
        var toList = 0
        controller.giveListKeyboard = { toList += 1 }
        controller.isKeyWindow = { true }
        let keyboard = hadKeyboard ? 1 : 0
        controller.keyboardSlot = keyboard
        controller.openPicker(for: 1)
        controller.reserve(.picked(1), for: "n")
        controller.finishPicker()
        #expect(controller.focusRequest == keyboard)
        controller.focusHandled()
        controller.keyboardSlot = keyboard
        #expect(controller.show(session: "n", isNew: true))
        #expect(controller.grid.onScreen == ["a", "n", "b"])
        #expect(controller.isPinned(1) && stored().session(in: 1) == "n")
        // The chat's terminal is a new one, which has to take the keyboard.
        #expect(controller.keyboardSlot == keyboard && controller.focusRequest == (hadKeyboard ? 1 : nil))
        #expect(toList == 0)
        room.isOpen = false
    }

    enum LaterPick: CaseIterable { case live, drop, empty, past, newChat }

    /// The last pick of a pane counts: a past chat whose old process takes its time to leave comes to a free one when its pane
    /// was given something else by hand meanwhile.
    @Test(arguments: LaterPick.allCases) func aLaterPickOfItsPaneSendsAPastChatElsewhere(later: LaterPick) async {
        let saved = ControlRoomGrid(layout: .twoByTwo, slots: ["a", nil, nil, "c"], pinned: [0, 3])
        let (controller, room) = await make(chats: ["a": .idle, "c": .idle], grid: saved)
        controller.reserve(.picked(1), for: "n")
        controller.openPicker(for: 1)
        switch later {
        case .live: controller.choose(.chat("c"))
        case .drop: #expect(controller.drop(["c"], in: 1))
        case .empty: controller.choose(.leaveEmpty)
        case .past: controller.reserve(.picked(1), for: "m")
        case .newChat: controller.reserve(.slot(1), for: "m")
        }
        controller.finishPicker()
        #expect(controller.show(session: "n", isNew: true))
        #expect(controller.grid.slot(of: "n") == 2 && !controller.isPinned(2))
        switch later {
        case .live, .drop: #expect(controller.grid.session(in: 1) == "c")
        case .empty: #expect(controller.grid.session(in: 1) == nil && controller.isPinned(1))
        case .past, .newChat:
            #expect(controller.show(session: "m", isNew: true))
            #expect(controller.grid.session(in: 1) == "m")
        }
        room.isOpen = false
    }

    /// A new chat that was to get the pane a past chat was picked for since: whichever comes first, both are on screen.
    @Test(arguments: [true, false]) func aPaneKeptForOneChatIsGivenToNoOther(comesFirst: Bool) async {
        let (controller, room) = await make(chats: ["a": .idle], grid: ControlRoomGrid(layout: .twoByTwo, slots: ["a"], pinned: [0]))
        controller.reserve(.free, for: "n")
        controller.reserve(.picked(1), for: "m")
        for name in comesFirst ? ["n", "m"] : ["m", "n"] { #expect(controller.show(session: name, isNew: true)) }
        #expect(controller.grid.session(in: 1) == "m" && controller.grid.session(in: 2) == "n")
        room.isOpen = false
    }

    /// The later pick's chat came first.
    @Test func aPastChatPushesOutNoneThatWasPickedAfterIt() async {
        let (controller, room) = await make(chats: ["a": .idle], grid: ControlRoomGrid(layout: .twoByTwo, slots: ["a"], pinned: [0]))
        controller.reserve(.picked(1), for: "n")
        controller.reserve(.picked(1), for: "m")
        #expect(controller.show(session: "m", isNew: true) && controller.show(session: "n", isNew: true))
        #expect(controller.grid.session(in: 1) == "m" && controller.grid.session(in: 2) == "n")
        room.isOpen = false
    }

    /// The pane still shows the chat that ended, and its client has not told so yet: the chat goes on there under the same
    /// name, picked for that pane or not, so the pane attaches again, pinned.
    @Test(arguments: [PaneTarget.picked(1), .open]) func aChatThatGoesOnInThePaneItEndedInAttachesAgain(target: PaneTarget) async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a"], pinned: [0]))
        endChat("b", in: room)
        controller.reserve(target, for: "b")
        #expect(controller.show(session: "b", isNew: true))
        #expect(controller.grid.onScreen == ["a", "b"] && controller.isPinned(1) && stored().session(in: 1) == "b")
        #expect(controller.attaches["b"] == 1 && controller.endedClients.isEmpty)
        room.isOpen = false
    }

    /// Its agent reports before tmux answers, so the fill has it in a pane first: its terminal there is its own, and who
    /// types in it goes on, also when it moves to the pane kept for it.
    @Test(arguments: [PaneTarget.free, .slot(1)]) func aNewChatTheFillWasQuickerWithKeepsItsTerminal(target: PaneTarget) async {
        let (controller, room) = await make(chats: ["a": .idle], grid: ControlRoomGrid(layout: .twoByTwo, slots: ["a"], pinned: [0]))
        var toList = 0
        controller.giveListKeyboard = { toList += 1 }
        controller.isKeyWindow = { true }
        controller.reserve(target, for: "n")
        fixture.lists.claude.append(session("n"))
        fixture.tmux.names["n"] = "n"
        await room.settle()
        #expect(controller.grid.session(in: 2) == "n")
        controller.keyboardSlot = 2
        #expect(controller.show(session: "n", isNew: true))
        let slot = target == .free ? 2 : 1
        #expect(controller.grid.slot(of: "n") == slot && controller.keyboardSlot == slot)
        #expect(controller.attaches["n"] == nil && toList == 0)
        room.isOpen = false
    }

    /// The chat's session runs before its start is over, and its pane was attached to it by hand, or left the screen and came
    /// back: its terminal is the new chat's, and who types in it goes on.
    @Test(arguments: [true, false]) func aPaneThatAttachedMeanwhileKeepsItsTerminal(byHand: Bool) async {
        let grid = ControlRoomGrid(layout: .twoByOne, slots: ["a", "b"], pinned: [0, 1])
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle], grid: grid)
        controller.isKeyWindow = { true }
        controller.reserve(.picked(1), for: "b")
        if byHand {
            controller.clientEnded("b")
            controller.attachAgain("b")
        } else {
            controller.clear(1)
            controller.place("b", in: 1)
        }
        controller.focusHandled()
        controller.keyboardSlot = 1
        // Another chat is picked for the pane, so this one's is found anew.
        controller.reserve(.picked(1), for: "m")
        controller.release("m")
        let attaches = controller.attaches["b"]
        #expect(controller.show(session: "b", isNew: true))
        #expect(controller.attaches["b"] == attaches && controller.keyboardSlot == 1)
        room.isOpen = false
    }

    /// The fill had the new chat in a pane first, and a card came up over it: the keyboard goes back to the chat it was in,
    /// where that is by then; one picked for its pane leaves it in that pane, as without a card.
    @Test(arguments: [(PaneTarget.slot(1), 2, 1), (.picked(1), 2, 1), (.picked(1), 1, 1)])
    func theCardsKeyboardGoesWithItsChat(target: PaneTarget, had: Int, gets: Int) async {
        let (controller, room) = await make(chats: ["a": .working, "c": .idle], grid: ControlRoomGrid(layout: .twoByTwo, slots: ["a", "c"], pinned: [0, 1]))
        controller.reserve(target, for: "n")
        fixture.lists.claude.append(session("n"))
        fixture.tmux.names["n"] = "n"
        await room.settle()
        #expect(controller.grid.session(in: 2) == "n")
        controller.keyboardSlot = had
        await controller.close(0, session: "a")
        #expect(controller.closeConfirmation != nil && controller.keyboardSlot == nil)
        #expect(controller.show(session: "n", isNew: true))
        #expect(controller.grid.session(in: 1) == "n")
        controller.cancelClose()
        #expect(controller.focusRequest == gets)
        room.isOpen = false
    }

    /// Its pane is kept for a chat that starts: moved, it would come back to that one too.
    @Test func aChatInAPaneKeptForAnotherIsNotMoved() async {
        let (controller, room) = await make(chats: ["a": .idle, "c": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a", "c"], pinned: [0, 1]))
        controller.reserve(.picked(1), for: "n")
        #expect(controller.beginMove(of: "c", in: 1, as: "c") == .paneKept)
        #expect(controller.beginMove(of: "a", in: 0, as: "a") == nil)
        controller.release("n")
        #expect(controller.beginMove(of: "c", in: 1, as: "c") == nil)
        room.isOpen = false
    }

    enum Card: CaseIterable { case own, moving, another, none }

    /// A checkout can take minutes and a move seconds, and what is typed elsewhere meanwhile, with its Return, must not go
    /// to the agent (ruling F1): a chat that comes by itself never brings the window forward, and has the keyboard only
    /// while its own card shows in the key window. Whoever has it else keeps it.
    @Test(arguments: Card.allCases, [true, false]) func aChatThatStartedTakesTheKeyboardOnlyUnderItsCard(card: Card, isKey: Bool) async throws {
        let (controller, room) = await make(chats: ["a": .idle, "c": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a", "c"], pinned: [0, 1]))
        controller.isKeyWindow = { isKey }
        controller.keyboardSlot = 0
        let gate = TestGate()
        if card == .moving {
            #expect(controller.beginMove(of: "c", in: 1, as: "c") == nil)
            try await showMovingCard(of: "c", in: controller, until: gate)
        } else {
            controller.reserve(.slot(1), for: "n")
            if card != .none { try await showStartingCard(of: card == .own ? "n" : "m", in: controller, until: gate) }
        }
        let session = card == .moving ? "c" : "n-2"
        #expect(controller.show(session: session, isNew: true))
        #expect(controller.grid.session(in: 1) == session)
        #expect(forwarded.count == 0)
        #expect(controller.focusRequest == nil, "over a card")
        controller.dialogs.close()
        let takes = isKey && (card == .own || card == .moving)
        #expect(controller.keyboardSlot == (card == .none ? 0 : nil))
        #expect(controller.focusRequest == (card == .none ? nil : takes ? 1 : 0))
        gate.open()
        room.isOpen = false
    }

    /// The pane it comes to had the keyboard, and another chat then: the keyboard does not pass on to it, and goes to the
    /// list. A terminal that moved is a new one as well.
    @Test(arguments: [true, false]) func aChatThatComesByItselfLeavesNoKeyboardInItsPane(moves: Bool) async throws {
        let (controller, room) = await make(chats: ["a": .idle, "c": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a", "c"], pinned: [0, 1]))
        var taken = 0
        controller.takeKeyboardForCard = { ControlRoomPickerKeyboard(release: { taken += 1 }, giveBack: {}) }
        var toList = 0
        controller.giveListKeyboard = { toList += 1 }
        controller.isKeyWindow = { true }
        if moves {
            #expect(controller.beginMove(of: "c", in: 1, as: "c") == nil)
        } else {
            controller.reserve(.slot(1), for: "n")
        }
        controller.keyboardSlot = 1
        #expect(controller.show(session: moves ? "c" : "n", isNew: true))
        // No other pane can take a new chat here: the one it was kept is the only one.
        #expect(controller.grid.onScreen == ["a", moves ? "c" : "n"] && controller.attaches["c"] == (moves ? 1 : nil))
        #expect(controller.keyboardSlot == nil && controller.focusRequest == nil)
        #expect(taken == 1 && toList == 1)

        // The card shows, and another window has the keyboard: the pane that had it before the card is the chat's.
        if moves { controller.finishMove(of: "c") }
        controller.isKeyWindow = { false }
        controller.keyboardSlot = 0
        let gate = TestGate()
        controller.reserve(.slot(0), for: "own")
        try await showStartingCard(of: "own", in: controller, until: gate)
        #expect(controller.show(session: "own", isNew: true))
        #expect(controller.grid.session(in: 0) == "own")
        controller.dialogs.close()
        #expect(controller.keyboardSlot == nil && controller.focusRequest == nil)
        #expect(toList == 2)
        gate.open()
        room.isOpen = false
    }

    /// The window closed and opened again while the chat started, and the pane it was asked for is typed in now: another
    /// takes it, as Open would, and the keyboard stays.
    @Test func aPaneTypedInIsLeftAlone() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a"], pinned: [0]))
        controller.reserve(.slot(0), for: "n")
        room.isOpen = false
        room.isOpen = true
        await room.settle()
        controller.keyboardSlot = 0
        #expect(controller.show(session: "n", isNew: true))
        #expect(controller.grid.onScreen == ["a", "n"] && controller.keyboardSlot == 0 && controller.focusRequest == nil)
        room.isOpen = false
    }

    /// ⌘W while the chat starts: it waits in its pane, which keeps its pin or stays automatic, for the next opening, and no
    /// window comes up for it, a Terminal one neither.
    @Test(arguments: [true, false]) func aChatThatStartsAfterItsWindowClosedWaitsInItsPane(isPinned: Bool) async {
        let saved = ControlRoomGrid(layout: .twoByTwo, slots: ["a", nil, "c"], pinned: isPinned ? [0, 2] : [0])
        let (controller, room) = await make(chats: ["a": .idle, "b": .working, "c": .working, "d": .working], grid: saved)
        controller.isKeyWindow = { true }
        controller.reserve(.slot(2), for: "n")
        room.isOpen = false
        #expect(controller.show(session: "n", isNew: true))
        fixture.tmux.starting = ["n"]
        #expect(!controller.show(session: "other", isNew: true), "one that no pane was kept for opens in Terminal")
        #expect(!controller.show(session: "a", isNew: false))
        // Its agent has not reported when the window opens, and tmux lists its session.
        room.isOpen = true
        #expect(controller.grid.session(in: 2) == "n")
        #expect(!controller.mayAttach("n"), "tmux has not been read")
        await room.settle()
        #expect(controller.grid.session(in: 2) == "n" && controller.isPinned(2) == isPinned && controller.mayAttach("n"))
        #expect(controller.grid.onScreen.count == 4)
        #expect(controller.focusRequest == nil && controller.keyboardSlot == nil && forwarded.count == 0)
        // Told once: gone from tmux, it leaves its pane at the next opening as any chat does, and another takes that.
        fixture.tmux.starting = []
        room.isOpen = false
        room.isOpen = true
        #expect(controller.grid.session(in: 2) == "n")
        await room.settle()
        #expect(controller.grid.session(in: 2) != "n" && controller.grid.onScreen.count == 4)
        room.isOpen = false
    }

    /// A chat that moved is back in its pane before a window opened again has read tmux: the first reading, which has no
    /// chat there until its agent reports, leaves it.
    @Test func aChatThatMovedBeforeTmuxWasReadStaysInItsPane() async {
        let (controller, room) = await make(chats: ["a": .idle, "c": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a", "c"], pinned: [0, 1]))
        #expect(controller.beginMove(of: "c", in: 1, as: "c") == nil)
        room.isOpen = false
        endChat("c", in: room)
        room.isOpen = true
        #expect(controller.show(session: "c", isNew: true))
        controller.finishMove(of: "c")
        await room.settle()
        #expect(room.tmuxChats["c"] == nil)
        #expect(controller.grid.onScreen == ["a", "c"])
        room.isOpen = false
    }

    /// It ended before the window opened again: its pane fills as any whose chat is gone.
    @Test func aChatThatCameAndWentInAClosedWindowLeavesNoPane() async {
        let (controller, room) = await make(chats: ["a": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a"], pinned: [0]))
        controller.reserve(.slot(1), for: "n")
        room.isOpen = false
        #expect(controller.show(session: "n", isNew: true))
        room.isOpen = true
        await room.settle()
        #expect(controller.grid.onScreen == ["a"])
        room.isOpen = false
    }

    /// tmux gives a session `<name>-2` when the name is taken; the pane was kept for the name. Another chat's name that
    /// only starts alike is not it, nor is a chat opened, not started.
    @Test func aKeptPaneIsForItsSessionOnly() async {
        let (controller, room) = await make(chats: ["a": .idle], grid: ControlRoomGrid(layout: .twoByTwo, slots: ["a"], pinned: [0]))
        controller.reserve(.slot(2), for: "chat")
        #expect(controller.show(session: "chat-x", isNew: true))
        #expect(controller.grid.session(in: 1) == "chat-x")
        #expect(controller.show(session: "chatty-2", isNew: true))
        #expect(controller.grid.session(in: 3) == "chatty-2")
        #expect(controller.grid.session(in: 2) == nil)
        #expect(controller.show(session: "chat-2", isNew: true))
        #expect(controller.grid.session(in: 2) == "chat-2")
        // Used once.
        #expect(!controller.show(session: "chat-3", isNew: true))
        room.isOpen = false
    }

    /// Meanwhile neither the fill, nor Open, nor another new chat takes it; let go, it is a pane like any other.
    @Test func aKeptPaneIsLeftAloneUntilItIsLetGo() async {
        let (controller, room) = await make(chats: ["a": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a"], pinned: [0]))
        controller.reserve(.slot(1), for: "n")
        fixture.lists.claude.append(session("w", status: .waiting))
        fixture.tmux.names["w"] = "w"
        await room.settle()
        #expect(room.tmuxChats["w"] != nil)
        #expect(controller.grid.session(in: 1) == nil)
        #expect(!controller.show(session: "w", isNew: false))
        #expect(!controller.show(session: "other", isNew: true))
        #expect(controller.grid.session(in: 1) == nil)
        controller.release("n")
        #expect(controller.grid.session(in: 1) == "w")
        // The chat that comes after all is a new chat like any other.
        #expect(!controller.show(session: "n", isNew: true))
        controller.release("n")
        room.isOpen = false
    }

    /// The card opened from no pane: a free one, as any new chat takes. It is the pane told before, whatever comes to
    /// wait meanwhile.
    @Test func aNewChatWithoutAPaneOfItsOwnTakesAFreeOne() async {
        let (controller, room) = await make(chats: ["a": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a"], pinned: [0]))
        #expect(controller.pane(for: .free) == 1)
        controller.reserve(.free, for: "n")
        fixture.lists.claude.append(session("w", status: .waiting))
        fixture.tmux.names["w"] = "w"
        await room.settle()
        #expect(controller.grid.session(in: 1) == nil)
        #expect(controller.show(session: "n", isNew: true))
        #expect(controller.grid.session(in: 1) == "n" && !controller.isPinned(1))
        room.isOpen = false
    }

    /// With none free, unlike other new chats, the pane Open would take, which it does not pin.
    @Test func aNewChatWithoutAFreePaneTakesTheOneOpenWould() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a"], pinned: [0]))
        #expect(controller.grid.session(in: 1) == "b")
        #expect(!controller.show(session: "x", isNew: true))
        #expect(controller.pane(for: .free) == 1)
        controller.reserve(.free, for: "n")
        fixture.lists.claude.append(session("w", status: .waiting))
        fixture.tmux.names["w"] = "w"
        await room.settle()
        #expect(controller.grid.session(in: 1) == "b", "the pane told before was given away")
        #expect(controller.show(session: "n", isNew: true))
        #expect(controller.grid.session(in: 1) == "n" && !controller.isPinned(1))
        #expect(fixture.tmux.endRequests.isEmpty)
        room.isOpen = false
    }

    /// The card said which chat gives way: another that turns idler while the chat starts is not taken instead. A pane the
    /// person put another chat into meanwhile is not taken from them.
    @Test func thePaneToldBeforeIsTheOneTaken() async throws {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "c": .working],
                                            grid: ControlRoomGrid(layout: .oneAndTwo, slots: ["a"], pinned: [0]))
        let told = controller.pane(for: .free)
        #expect(told.flatMap { controller.grid.session(in: $0) } == "b")
        controller.reserve(.free, for: "n")
        controller.reserve(.free, for: "m")
        fixture.lists.claude = fixture.lists.claude.map { session($0.id, status: $0.id == "b" ? .working : .idle) }
        await room.settle()
        #expect(controller.show(session: "n", isNew: true))
        #expect(controller.grid.slot(of: "n") == told)

        // The other start was told the last pane left; the chat put there since stays.
        let other = try #require(controller.grid.slot(of: "c"))
        controller.place("z", in: other)
        #expect(!controller.show(session: "m", isNew: true))
        #expect(controller.grid.slot(of: "z") == other && controller.grid.slot(of: "n") == told)
        room.isOpen = false
    }

    @Test func withoutAPaneANewChatOpensInTerminal() async {
        let saved = ControlRoomGrid(layout: .twoByOne, slots: ["a", "b"], pinned: [0, 1])
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle], grid: saved)
        #expect(controller.pane(for: .free) == nil)
        controller.reserve(.free, for: "n")
        #expect(!controller.show(session: "n", isNew: true))
        #expect(controller.grid.onScreen == ["a", "b"])
        // A pane the layout no longer shows is none.
        controller.reserve(.slot(4), for: "m")
        #expect(!controller.show(session: "m", isNew: true))
        #expect(controller.grid.session(in: 4) == nil)
        room.isOpen = false
    }

    /// The New chat card while the chat `baseName` starts, until `gate` opens.
    private func showStartingCard(of baseName: String, in controller: ControlRoomGridController, until gate: TestGate) async throws {
        let card = NewChatFixture()
        card.live = [try card.folder("Workdeck", minutesAgo: 1)]
        card.starter.steps = [.paneKept(baseName: baseName)]
        card.starter.gate = { await gate.wait() }
        controller.newChatSources = { card.sources }
        try #require(controller.openNewChat())
        guard case let .newChat(model) = controller.dialogs.open else { return }
        await model.settle()
        Task.immediate { await model.start() }
        for _ in 0..<1000 where card.starter.requests.isEmpty { await Task.yield() }
        #expect(model.isStarting && model.startingChat == baseName)
    }

    /// The limit card while it moves the chat `id`, until `gate` opens.
    private func showMovingCard(of id: String, in controller: ControlRoomGridController, until gate: TestGate) async throws {
        let chat = try #require(controller.chatToMove(id))
        let limit = ChatLimit(account: "main", stoppedMidTask: true)
        let switcher = FakeAccountSwitcher()
        switcher.gate = { await gate.wait() }
        let model = LimitSwitchModel(
            sources: LimitSwitchSources(
                chat: { chat }, limit: { limit }, accounts: { ["main", "work"].map { AccountUsage(name: $0, windows: []) } }, now: { fixedNow },
                pane: { nil }, caution: { _ in nil }, switcher: switcher, setDefaultAccount: { _, _ in }
            ),
            chat: chat, limit: limit
        )
        try #require(controller.dialogs.show(.limit(model)))
        Task.immediate { await model.continue() }
        #expect(model.isMoving)
    }

    /// The pane still shows the session's name, ended: the chat started again under it attaches there.
    @Test func aNewChatUnderThePanesOldNameAttachesAgain() async {
        let saved = ControlRoomGrid(layout: .twoByOne, slots: ["a", "b"], pinned: [0, 1])
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle], grid: saved)
        controller.clientEnded("b")
        controller.reserve(.slot(0), for: "b")
        #expect(controller.show(session: "b", isNew: true))
        #expect(controller.grid.session(in: 0) == "b" && controller.grid.session(in: 1) == "a")
        #expect(controller.attaches["b"] == 1 && !controller.endedClients.contains("b"))
        #expect(controller.focusRequest == nil)
        room.isOpen = false
    }

    /// A pinned pane whose chat ends keeps showing it, ended, while the window stays open; the next opening finds its
    /// session gone and makes the pane automatic, so it fills.
    @Test func aPinnedPaneWhoseChatEndedIsAutomaticAtTheNextOpening() async {
        let saved = ControlRoomGrid(layout: .twoByOne, slots: ["p", "q"], pinned: [0, 1])
        let (controller, room) = await make(chats: ["p": .idle, "q": .idle, "r": .idle], grid: saved)
        controller.clientEnded("p")
        endChat("p", in: room)
        await room.settle()
        #expect(controller.isEnded("p") && controller.grid.session(in: 0) == "p" && controller.isPinned(0))
        room.isOpen = false
        room.isOpen = true
        await room.settle()
        #expect(!controller.isPinned(0) && !stored().isPinned(0))
        #expect(controller.grid.session(in: 0) == "r")
        room.isOpen = false
    }

    /// The fill never gives away the pane with the keyboard (part 2b spec §4): another idle pane gives way, and the
    /// keyboard stays where it is.
    @Test func theFillLeavesTheKeyboardWhereItIs() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "w": .working], grid: ControlRoomGrid(layout: .twoByOne))
        #expect(controller.grid.session(in: 0) == "a" && controller.grid.session(in: 1) == "b")
        controller.keyboardSlot = 0
        // w comes to wait; a, with the keyboard, has been idle the longest.
        fixture.lists.claude = [session("a", minutesAgo: 30), session("b", minutesAgo: 5), session("w", status: .waiting)]
        await room.settle()
        #expect(controller.grid.session(in: 0) == "a")
        #expect(controller.grid.session(in: 1) == "w")       // b gave way
        #expect(controller.keyboardSlot == 0)
        #expect(controller.focusRequest == nil && controller.zoomedSlot == nil)
        #expect(controller.grid.pinned.isEmpty)
        room.isOpen = false
    }

    /// While the picker holds the keyboard, neither the picker's own pane nor the one it gives the keyboard back to
    /// gives way; after the pick, the pane the keyboard goes back to keeps its chat, through the focus request and after
    /// its terminal takes the keyboard.
    @Test func theFillLeavesThePickersPaneAndTheOneItGivesTheKeyboardBackTo() async {
        let (controller, room) = await make(
            chats: ["a": .idle, "b": .idle, "w": .working, "x": .working], grid: ControlRoomGrid(layout: .twoByOne)
        )
        #expect(controller.grid.session(in: 0) == "a" && controller.grid.session(in: 1) == "b")
        controller.keyboardSlot = 0
        controller.openPicker(for: 1)
        // w comes to wait; a and b are idle, a the longest.
        fixture.lists.claude = [
            session("a", minutesAgo: 30), session("b", minutesAgo: 5), session("w", status: .waiting), session("x", status: .working),
        ]
        await room.settle()
        #expect(controller.grid.session(in: 0) == "a" && controller.grid.session(in: 1) == "b")   // neither gave way
        #expect(controller.counts.waitingOffScreen == 1)
        #expect(controller.pickerSlot == 1)
        // "Leave pane 2 empty": b goes back to the list, and pane 1, which the keyboard goes back to, keeps a.
        controller.choose(.leaveEmpty)
        #expect(controller.grid.session(in: 1) == nil && controller.grid.isPinned(1))
        #expect(controller.grid.session(in: 0) == "a")
        #expect(controller.focusRequest == 0 && controller.pickerSlot == nil)
        // Its terminal takes the keyboard, then the request ends: a stays.
        controller.keyboardSlot = 0
        controller.focusHandled()
        #expect(controller.grid.session(in: 0) == "a")
        #expect(controller.counts.waitingOffScreen == 1)
        room.isOpen = false
    }

    /// The pane the picker gives the keyboard back to is never filled, even when its chat ends meanwhile (ruling R2b):
    /// not while the picker is open, not while the focus request is pending. Once the protection lifts, the fill runs.
    @Test func aProtectedPaneWhoseChatEndedIsNotFilledUntilTheProtectionLifts() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .working, "w": .working], grid: ControlRoomGrid(layout: .twoByOne))
        // b works, so it never gives way to w: only the ended pane 0 can take it.
        #expect(controller.grid.session(in: 0) == "a" && controller.grid.session(in: 1) == "b")
        controller.keyboardSlot = 0
        controller.openPicker(for: 1)      // pane 0 is now keyboardBeforePicker; the keyboard is nobody's
        #expect(controller.keyboardSlot == nil)
        // a ends (its session is gone, then its client), and w waits.
        endChat("a", in: room)
        fixture.lists.claude = fixture.lists.claude.map { $0.id == "w" ? session("w", status: .waiting) : $0 }
        await room.settle()
        controller.clientEnded("a")
        #expect(controller.isEnded("a"))
        #expect(controller.counts.waitingOffScreen == 1)
        #expect(controller.grid.session(in: 0) == "a")        // protected: not filled
        controller.finishPicker()
        #expect(controller.focusRequest == 0 && controller.pickerSlot == nil)
        #expect(controller.grid.session(in: 0) == "a")        // the focus request is pending on it
        // The pane's terminal does not take the keyboard (its client ended): the request ends, and the fill runs.
        controller.focusHandled()
        #expect(controller.keyboardSlot == nil && controller.focusRequest == nil)
        #expect(controller.grid.session(in: 0) == "w")
        #expect(controller.grid.session(in: 1) == "b")
        room.isOpen = false
    }

    /// A pane in use is protected only while it is (part 2b spec §4): when the keyboard leaves it, a chat that waits
    /// takes it.
    @Test func aPaneTheKeyboardLeavesGivesWayToAWaitingChat() async {
        let saved = ControlRoomGrid(layout: .twoByOne, slots: ["p"], pinned: [0])
        let (controller, room) = await make(chats: ["p": .idle, "i": .idle, "w": .working], grid: saved)
        #expect(controller.grid.session(in: 1) == "i")
        controller.keyboardSlot = 1
        fixture.lists.claude = fixture.lists.claude.map { $0.id == "w" ? session("w", status: .waiting) : $0 }
        await room.settle()
        // i is the only idle automatic pane, and it has the keyboard: nothing gives way.
        #expect(controller.grid.session(in: 1) == "i")
        #expect(controller.counts.waitingOffScreen == 1)
        controller.keyboardSlot = nil
        #expect(controller.grid.session(in: 1) == "w")
        #expect(controller.counts.waitingOffScreen == 0)
        room.isOpen = false
    }

    /// Leaving the zoom lifts its protection too: the pane that was zoomed gives way to a chat that waits.
    @Test func leavingTheZoomLetsItsPaneGiveWay() async {
        let saved = ControlRoomGrid(layout: .twoByOne, slots: ["p"], pinned: [0])
        let (controller, room) = await make(chats: ["p": .idle, "i": .idle, "w": .working], grid: saved)
        controller.toggleZoom(of: 1)
        controller.focusHandled()
        #expect(controller.zoomedSlot == 1 && controller.keyboardSlot == nil)
        fixture.lists.claude = fixture.lists.claude.map { $0.id == "w" ? session("w", status: .waiting) : $0 }
        await room.settle()
        #expect(controller.grid.session(in: 1) == "i")       // zoomed: it does not give way
        controller.toggleZoom()
        #expect(controller.zoomedSlot == nil)
        #expect(controller.grid.session(in: 1) == "w")
        room.isOpen = false
    }

    /// Clearing the zoomed pane leaves the zoom, and the fill takes the pane at once when a chat waits for one.
    @Test func clearingTheZoomedPaneLeavesTheZoomAndItFillsAgain() async {
        let saved = ControlRoomGrid(layout: .twoByOne, slots: ["p"], pinned: [0])
        let (controller, room) = await make(chats: ["p": .idle, "a": .idle, "w": .working], grid: saved)
        #expect(controller.grid.session(in: 1) == "a")
        controller.toggleZoom(of: 1)
        controller.focusHandled()
        fixture.lists.claude = fixture.lists.claude.map { $0.id == "w" ? session("w", status: .waiting) : $0 }
        await room.settle()
        #expect(controller.grid.session(in: 1) == "a" && controller.counts.waitingOffScreen == 1)   // zoomed: kept
        controller.clear(1)
        #expect(controller.zoomedSlot == nil)
        #expect(controller.grid.session(in: 1) == "w" && !controller.grid.isPinned(1))
        room.isOpen = false
    }

    /// A focus under the zoom moves the zoom to the focused pane: the pane it left is no longer protected, and while the
    /// zoom hides it, an idle chat there gives way to one that waits.
    @Test func aZoomThatMovesLetsThePaneItLeftGiveWay() async {
        let (controller, room) = await make(
            chats: ["a": .idle, "b": .working, "w": .working], grid: ControlRoomGrid(layout: .twoByOne)
        )
        #expect(controller.grid.onScreen == ["a", "b"])
        // The list has the keyboard; pane 1 is zoomed.
        controller.toggleZoom(of: 0)
        controller.focusHandled()
        #expect(controller.zoomedSlot == 0 && controller.keyboardSlot == nil)
        fixture.lists.claude = fixture.lists.claude.map { $0.id == "w" ? session("w", status: .waiting) : $0 }
        await room.settle()
        #expect(controller.grid.session(in: 0) == "a")       // zoomed: it does not give way; b works
        controller.focus(1)
        #expect(controller.zoomedSlot == 1 && controller.focusRequest == 1)
        #expect(controller.grid.session(in: 0) == "w")       // a, idle and no longer zoomed, gave way
        #expect(controller.grid.session(in: 1) == "b")
        #expect(controller.grid.pinned.isEmpty)
        room.isOpen = false
    }

    /// An automatic pane whose chat ended (its client ended and its session is gone) takes the next chat; one that had
    /// the keyboard gives it up first (part 2b spec §10).
    @Test func anEndedAutomaticPaneFillsAgain() async {
        let (controller, room) = await make(
            chats: ["a": .idle, "b": .idle, "c": .idle, "d": .idle], grid: ControlRoomGrid(layout: .twoByOne)
        )
        #expect(controller.grid.onScreen == ["a", "b"])
        // a's session leaves tmux; while its client runs the pane has not ended, and stays.
        endChat("a", in: room)
        await room.settle()
        #expect(controller.grid.session(in: 0) == "a")
        controller.clientEnded("a")
        #expect(controller.grid.session(in: 0) == "c")
        // b's pane has the keyboard when its chat ends: it gives the keyboard up, then fills.
        controller.keyboardSlot = 1
        endChat("b", in: room)
        await room.settle()
        #expect(controller.grid.session(in: 1) == "b")
        controller.clientEnded("b")
        #expect(controller.keyboardSlot == nil)
        #expect(controller.grid.session(in: 1) == "d")
        #expect(controller.endedClients.isEmpty)
        #expect(controller.grid.pinned.isEmpty)
        room.isOpen = false
    }

    /// A pick of a chat remembered in a hidden slot (past the layout's count) takes it off that slot, which ends empty
    /// and unpinned; the chat it replaces goes into a free automatic pane.
    @Test func aPickFromAHiddenSlotPushesTheOldChatIntoAFreePane() async {
        let saved = ControlRoomGrid(layout: .twoByTwo, slots: [nil, nil, nil, nil, "e"], pinned: [4])
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "e": .idle], grid: saved)
        // e is remembered off screen, so it is no candidate: a and b fill panes 1–2, and panes 3–4 stay free.
        #expect(controller.grid.onScreen == ["a", "b"])
        controller.openPicker(for: 1)
        controller.choose(.chat("e"))
        #expect(controller.grid.session(in: 1) == "e" && controller.grid.isPinned(1))
        #expect(controller.grid.session(in: 4) == nil && !controller.grid.isPinned(4))
        #expect(controller.grid.session(in: 2) == "b")       // pushed out, it took the first free automatic pane
        #expect(controller.grid.pinned == [1])
        #expect(stored().session(in: 4) == nil && stored().pinned == [1])
        room.isOpen = false
    }

    @Test func aSmallerLayoutForgetsItsHiddenAutomaticPanesAndALargerOneFills() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "c": .idle, "d": .idle, "e": .idle])
        #expect(controller.grid.onScreen == ["a", "b", "c", "d"])
        controller.setLayout(.twoByOne)
        #expect(controller.grid.onScreen == ["a", "b"])
        #expect(controller.grid.session(in: 2) == nil && controller.grid.session(in: 3) == nil)   // forgotten
        // e is the newest now: it comes first among the chats the grid does not show.
        fixture.lists.claude = ["a", "b", "c", "d"].map { session($0, minutesAgo: 10) } + [session("e")]
        await room.settle()
        #expect(controller.grid.onScreen == ["a", "b"])
        controller.setLayout(.twoByTwo)
        #expect(controller.grid.onScreen == ["a", "b", "e", "c"])
        #expect(controller.grid.pinned.isEmpty)
        room.isOpen = false
    }

    // MARK: Continuing a chat on another account (dialogs spec §5)

    @Test func aChatToMoveIsOneOfClaudeCodesInTmux() async {
        let saved = ControlRoomGrid(layout: .twoByOne, slots: ["a", "b"], pinned: [0, 1])
        await fixture.source.setTitle("Review screen", for: "a")
        let (controller, room) = await make(chats: ["a": .working, "b": .idle, "off": .idle, "out": .idle], grid: saved)
        fixture.lists.claude[1].instance = "work"
        var codex = session("x")
        codex.agent = .codex
        fixture.lists.codex = [codex]
        fixture.tmux.names["x"] = "x"
        fixture.tmux.names["out"] = nil
        await room.settle()
        #expect(await room.readTmuxNow())
        await room.settle()
        #expect(controller.chatToMove("a") == ChatToMove(sessionID: "a", tmuxSession: "a", slot: 0, account: "main", isMidTask: true, project: "Workdeck", title: "Review screen", isWorking: true))
        #expect(controller.chatToMove("b") == ChatToMove(sessionID: "b", tmuxSession: "b", slot: 1, account: "work", isMidTask: false, project: "Workdeck", title: nil))
        #expect(controller.chatToMove("off")?.tmuxSession == "off" && controller.chatToMove("off")?.slot == nil)
        #expect(room.tmuxChats["x"] != nil && controller.chatToMove("x") == nil, "Codex")
        #expect(controller.chatToMove("out") == nil && controller.chatToMove("gone") == nil)
        #expect(controller.chatToMove("a")?.isWaiting == false)
        fixture.lists.claude[0].status = .waiting
        await room.settle()
        #expect(controller.chatToMove("a")?.isWaiting == true && controller.chatToMove("a")?.isMidTask == true)
        #expect(controller.chatToMove("a")?.isWorking == false)
        room.isOpen = false
    }

    /// What × would ask that counts for a chat at its limit: it waits there, so working is no news, and a screen that
    /// cannot be read is most often the limit's own menu.
    @Test func theLimitCardSaysWhatEndsWithTheTerminal() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(
            chats: ["draft": .idle, "empty": .idle, "limit": .idle, "menu": .idle, "split": .idle], terminal: terminal,
            screens: ["draft": Screens.draft, "limit": Screens.limitReached, "menu": Screens.unknown, "split": Screens.draft]
        )
        let caution = { (id: String) async throws -> ControlRoomPaneClose.Reason? in
            await controller.caution(forMoving: try #require(controller.chatToMove(id)))
        }
        #expect(try await caution("draft") == .draft)
        #expect(try await caution("empty") == nil)
        #expect(try await caution("limit") == nil)
        #expect(try await caution("menu") == nil)
        // Split since tmux was last listed.
        fixture.tmux.morePanes = ["split": 1]
        #expect(try await caution("split") == .sharedTerminal)
        #expect(fixture.tmux.endRequests.isEmpty && controller.closeConfirmation == nil)
        room.isOpen = false
    }

    /// At its limit a chat may still wait for an answer, or end a call: that goes with the terminal, as × says. Silent for
    /// half a minute it has stopped there, which is no news.
    @Test func aQuestionIsSaidBeforeItsChatMoves() async throws {
        fixture.usage.windows["main"] = [UsageWindow(kind: .fiveHour, usedPercent: 100, resetsAt: fixture.now.addingTimeInterval(4800))]
        let (controller, room) = await make(chats: ["q": .waiting, "w": .working, "c": .compacting], terminal: FakeChatTerminal())
        #expect(room.chatLimits.count == 3)
        for index in fixture.lists.claude.indices { fixture.lists.claude[index].lastEventAt = fixture.now }
        await room.settle()
        for (id, reason) in [("q", ControlRoomPaneClose.Reason.waitingForYou), ("w", .working), ("c", .working)] {
            let chat = try #require(controller.chatToMove(id))
            #expect(await controller.caution(forMoving: chat) == reason, "\(id)")
            #expect(chat.isWorking == (id != "q") && chat.isMidTask)
        }
        fixture.now += ControlRoomChatState.silence
        await room.checkLimits()
        for (id, reason) in [("q", ControlRoomPaneClose.Reason.waitingForYou), ("w", nil), ("c", nil)] {
            let chat = try #require(controller.chatToMove(id))
            #expect(await controller.caution(forMoving: chat) == reason, "\(id)")
            #expect(!chat.isWorking && chat.isMidTask)
        }
        fixture.tmux.morePanes = ["q": 1]
        #expect(await controller.caution(forMoving: try #require(controller.chatToMove("q"))) == .sharedTerminal)
        room.isOpen = false
    }

    /// A turn that failed on the limit reads as idle. It goes on with "Continue." all the same, also once the limit ended:
    /// what ends that is only that the chat worked on, or got a prompt.
    @Test func aChatStoppedMidTaskStaysSoAfterItsLimit() async throws {
        let resetsAt = fixture.now.addingTimeInterval(4800)
        fixture.usage.windows["main"] = [UsageWindow(kind: .fiveHour, usedPercent: 100, resetsAt: resetsAt)]
        let (controller, room) = await make(chats: ["failed": .idle, "idle": .idle, "silent": .working], terminal: FakeChatTerminal())
        fixture.lists.claude[0].rateLimitFailureAt = fixture.now
        fixture.now += 60
        await room.settle()
        await room.checkLimits()
        #expect(["failed", "idle", "silent"].map { controller.chatToMove($0)?.isMidTask } == [true, false, true])
        // The next period runs.
        fixture.now = resetsAt.addingTimeInterval(1)
        fixture.usage.windows["main"] = []
        await room.checkLimits()
        #expect(room.chatLimits.isEmpty)
        #expect(["failed", "idle", "silent"].map { controller.chatToMove($0)?.isMidTask } == [true, false, true])
        // A prompt, answered since.
        fixture.lists.claude[0].lastMoveAt = fixture.now
        await room.settle()
        await room.checkLimits()
        #expect(controller.chatToMove("failed")?.isMidTask == false)
        room.isOpen = false
    }

    /// tmux did not list its panes now: what it listed last counts, and without that the card asks as × does.
    @Test func aCautionWithoutAListing() async throws {
        let terminal = FakeChatTerminal()
        fixture.tmux.morePanes = ["split": 1]
        let (controller, room) = await make(chats: ["split": .idle, "alone": .idle], terminal: terminal)
        fixture.tmux.refreshSucceeds = false
        #expect(await controller.caution(forMoving: try #require(controller.chatToMove("split"))) == .sharedTerminal)
        #expect(await controller.caution(forMoving: try #require(controller.chatToMove("alone"))) == nil)
        // In no pane tmux listed.
        var unlisted = try #require(controller.chatToMove("alone"))
        unlisted.tmuxSession = "unlisted"
        #expect(await controller.caution(forMoving: unlisted) == .unreadable)
        room.isOpen = false
    }

    /// It went on since the card opened (a prompt typed there, the limit reset): then it is asked about as × asks.
    @Test func aChatThatWentOnIsAskedAbout() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["w": .working, "q": .waiting, "c": .compacting], terminal: terminal)
        #expect(room.chatLimits.isEmpty)
        for (id, reason) in [("w", ControlRoomPaneClose.Reason.working), ("q", .waitingForYou), ("c", .working)] {
            #expect(await controller.caution(forMoving: try #require(controller.chatToMove(id))) == reason)
        }
        room.isOpen = false
    }

    @Test func theLimitCardIsForAChatAtItsLimit() async throws {
        let (controller, room) = await make(chats: ["a": .idle])
        let limit = ChatLimit(account: "main", window: nil, resetsAt: nil, stoppedMidTask: false)
        #expect(controller.limitSwitch(forChat: "a") == nil, "the app has not set it up")
        var isAtLimit = true
        var accounts = ["main", "work"]
        controller.limitSwitchSources = { [unowned controller] id in
            LimitSwitchSources(
                chat: { controller.chatToMove(id) }, limit: { isAtLimit ? limit : nil },
                accounts: { accounts.map { AccountUsage(name: $0, windows: []) } }, now: { fixedNow },
                pane: { controller.newChatPane(for: .open) }, caution: { await controller.caution(forMoving: $0) },
                switcher: FakeAccountSwitcher(), setDefaultAccount: { _, _ in }
            )
        }
        let model = try #require(controller.limitSwitch(forChat: "a"))
        await model.settle()
        #expect(model.chat.sessionID == "a" && model.limit == limit && model.picked == "work")
        #expect(controller.limitSwitch(forChat: "gone") == nil)
        accounts = ["main"]
        #expect(controller.limitSwitch(forChat: "a") == nil, "there is no other account")
        accounts = ["main", "work"]
        isAtLimit = false
        #expect(controller.limitSwitch(forChat: "a") == nil)
        room.isOpen = false
    }

    /// What the marks ask as they are drawn: a chat `claude --resume` finds, in Workdeck's tmux, and an account to go to.
    /// It never makes the card's sources, which read the sign-ins again.
    @Test func onlyAClaudeChatWithAPromptCanGoOnElsewhere() async throws {
        let (controller, room) = await make(chats: ["a": .idle, "blank": .idle, "work": .idle, "codex": .idle], open: false)
        for index in fixture.lists.claude.indices {
            switch fixture.lists.claude[index].id {
            case "blank": fixture.lists.claude[index].isBlank = true
            case "work": fixture.lists.claude[index].instance = "work"
            default: break
            }
        }
        fixture.lists.codex = fixture.lists.claude.filter { $0.id == "codex" }.map { session in
            var session = session
            session.agent = .codex
            return session
        }
        fixture.lists.claude.removeAll { $0.id == "codex" }
        fixture.lists.claude.append(session("outside"))
        var asked = 0
        controller.limitSwitchSources = { [unowned controller] id in
            asked += 1
            return LimitSwitchSources(
                chat: { controller.chatToMove(id) }, limit: { nil }, accounts: { [] }, now: { fixedNow }, pane: { nil }, caution: { _ in nil },
                switcher: FakeAccountSwitcher(), setDefaultAccount: { _, _ in }
            )
        }
        room.isOpen = true
        await room.settle()
        #expect(!controller.canContinueElsewhere("a"), "the app has not set it up")
        controller.accountsOn = { ["main", "work"] }
        #expect(["a", "work", "blank", "codex", "outside", "gone"].map(controller.canContinueElsewhere) == [true, true, false, false, false, false])
        controller.accountsOn = { ["main"] }
        #expect(!controller.canContinueElsewhere("a") && controller.canContinueElsewhere("work"))
        #expect(!controller.openLimitCard(forChat: "a") && asked == 0)
        #expect(!controller.openLimitCard(forChat: "work") && asked == 1 && controller.dialogs.open == nil, "it is at no limit")
        room.isOpen = false
    }

    // MARK: Closing a pane (pane close spec)

    @Test func anIdleChatWithAnEmptyBoxEndsAtOnce() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle], terminal: terminal)
        #expect(controller.grid.session(in: 0) == "s1")
        await controller.close(0, session: "s1")
        #expect(fixture.tmux.endRequests == ["s1"])
        #expect(controller.closeConfirmation == nil)
        #expect(controller.grid.session(in: 0) != "s1")
        #expect(room.tmuxChats["s1"] == nil)
        // Its screen was read, and nothing was typed into it.
        #expect(terminal.calls(for: "%101").contains(.capture("%101")))
        #expect(terminal.pastes.isEmpty && terminal.keyPresses.isEmpty)
        room.isOpen = false
    }

    @Test func aWorkingChatAsksAndEndsOnlyOnConfirm() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working], terminal: terminal)
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation == ControlRoomCloseConfirmation(slot: 0, session: "s1", reason: .working))
        #expect(fixture.tmux.endRequests.isEmpty)
        #expect(controller.grid.session(in: 0) == "s1")
        // A working chat asks whatever its box holds: its screen is not read.
        #expect(!terminal.calls.contains(.capture("%101")))
        await controller.confirmClose()
        #expect(controller.closeConfirmation == nil)
        #expect(fixture.tmux.endRequests == ["s1"])
        #expect(controller.grid.session(in: 0) == nil)
        room.isOpen = false
    }

    @Test func aWaitingChatOrADraftAsks() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(
            chats: ["s1": .waiting, "s2": .idle, "s3": .idle], terminal: terminal, screens: ["s2": Screens.draft]
        )
        // s3's pane is in tmux's copy mode: what its box holds cannot be told.
        terminal.setMode(true, pane: "%103")
        let asked: [(String, ControlRoomPaneClose.Reason)] = [("s1", .waitingForYou), ("s2", .draft), ("s3", .unreadable)]
        for (name, reason) in asked {
            let slot = try #require(controller.grid.slot(of: name))
            await controller.close(slot, session: name)
            #expect(controller.closeConfirmation == ControlRoomCloseConfirmation(slot: slot, session: name, reason: reason))
            controller.cancelClose()
        }
        #expect(fixture.tmux.endRequests.isEmpty)
        #expect(Set(controller.grid.onScreen) == ["s1", "s2", "s3"])
        room.isOpen = false
    }

    /// `kill-session` ends every pane of the session: an idle chat with an empty box in a split window asks, and its
    /// screen is not read; End Chat then ends the session.
    @Test func aChatWhoseTerminalIsSplitAsks() async {
        let terminal = FakeChatTerminal()
        fixture.tmux.morePanes = ["s1": 1]
        let (controller, room) = await make(chats: ["s1": .idle], terminal: terminal)
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation == ControlRoomCloseConfirmation(slot: 0, session: "s1", reason: .sharedTerminal))
        #expect(fixture.tmux.endRequests.isEmpty)
        #expect(!terminal.calls.contains(.capture("%101")))
        await controller.confirmClose()
        #expect(fixture.tmux.endRequests == ["s1"])
        #expect(controller.grid.session(in: 0) == nil)
        room.isOpen = false
    }

    /// A split made since Control Room last listed tmux (no chat came or went, so nothing listed it again): the close
    /// lists tmux afresh, sees the second pane and asks; the screen is not read and nothing ends.
    @Test func aSplitMadeSinceTheLastListingAsks() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle], terminal: terminal)
        fixture.tmux.morePanes = ["s1": 1]
        #expect(fixture.tmux.paneCount(inSession: "s1") == 1)
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation == ControlRoomCloseConfirmation(slot: 0, session: "s1", reason: .sharedTerminal))
        #expect(fixture.tmux.endRequests.isEmpty)
        #expect(!terminal.calls.contains(.capture("%101")))
        room.isOpen = false
    }

    /// The listing made at the click failed: nothing says the session holds the chat alone, so an idle chat with an
    /// empty box asks, its screen not read.
    @Test func aListingThatFailsAtTheClickAsks() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle], terminal: terminal)
        fixture.tmux.refreshSucceeds = false
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation == ControlRoomCloseConfirmation(slot: 0, session: "s1", reason: .unreadable))
        #expect(fixture.tmux.endRequests.isEmpty)
        #expect(!terminal.calls.contains(.capture("%101")))
        room.isOpen = false
    }

    /// A pane given another chat while tmux is listed for its × is left alone.
    @Test func aPaneGivenAnotherChatWhileTmuxIsListedIsLeftAlone() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle, "s2": .idle], terminal: terminal)
        let reads = fixture.tmux.refreshes
        let gate = AsyncStream<Void>.makeStream()
        fixture.tmux.refreshGate = { for await _ in gate.stream { break } }
        let closing = Task { await controller.close(0, session: "s1") }
        for _ in 0..<10_000 where fixture.tmux.refreshes == reads {
            await Task.yield()
        }
        try #require(fixture.tmux.refreshes == reads + 1)
        fixture.tmux.refreshGate = nil
        controller.place("s2", in: 0)
        gate.continuation.yield()
        await closing.value
        #expect(controller.closeConfirmation == nil)
        #expect(fixture.tmux.endRequests.isEmpty)
        #expect(controller.grid.session(in: 0) == "s2")
        room.isOpen = false
    }

    /// Another live chat in the chat's session (a nested `claude -p`, Codex's app-server running several) asks too.
    @Test func aChatSharingItsSessionWithAnotherAsks() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle], terminal: terminal)
        fixture.lists.claude.append(session("nested", minutesAgo: 1))
        fixture.tmux.names["nested"] = "s1"
        await room.settle()
        #expect(room.tmuxChats["s1"]?.chat.sessionID == "s1")
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation == ControlRoomCloseConfirmation(slot: 0, session: "s1", reason: .sharedTerminal))
        #expect(fixture.tmux.endRequests.isEmpty)
        #expect(!terminal.calls.contains(.capture("%101")))
        room.isOpen = false
    }

    @Test func cancelLeavesEverything() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working], terminal: terminal)
        controller.keyboardSlot = 0
        await controller.close(0, session: "s1")
        // The card holds the keyboard while it shows, as the picker's field does.
        #expect(controller.keyboardSlot == nil)
        controller.cancelClose()
        #expect(controller.closeConfirmation == nil)
        #expect(fixture.tmux.endRequests.isEmpty)
        #expect(controller.grid.session(in: 0) == "s1")
        // The pane that had it is asked to take it back.
        #expect(controller.focusRequest == 0)
        // Nothing is left to confirm.
        await controller.confirmClose()
        #expect(fixture.tmux.endRequests.isEmpty)
        room.isOpen = false
    }

    @Test func aPinnedPaneStaysPinnedAndEmpty() async {
        let terminal = FakeChatTerminal()
        let saved = ControlRoomGrid(layout: .twoByTwo, slots: ["s1"], pinned: [0])
        let (controller, room) = await make(chats: ["s1": .idle, "s2": .idle], grid: saved, terminal: terminal)
        #expect(controller.grid.session(in: 1) == "s2")
        await controller.close(0, session: "s1")
        #expect(fixture.tmux.endRequests == ["s1"])
        // Kept empty, as "Leave pane N empty" keeps it: the chat in the automatic pane stays where it is.
        #expect(controller.grid.session(in: 0) == nil && controller.isPinned(0))
        #expect(controller.grid.session(in: 1) == "s2")
        #expect(stored().session(in: 0) == nil && stored().isPinned(0))
        room.isOpen = false
    }

    /// The × acts on the chat its pane showed when it was clicked: a pane that shows another chat by the time the
    /// close runs is left alone, neither asked about nor ended, and its screen is not read.
    @Test func aCloseForAChatThePaneNoLongerShowsDoesNothing() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle, "s2": .idle], terminal: terminal)
        #expect(controller.grid.session(in: 0) == "s1")
        controller.place("s2", in: 0)
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation == nil)
        #expect(fixture.tmux.endRequests.isEmpty)
        #expect(!terminal.calls.contains { if case .capture = $0 { true } else { false } })
        #expect(controller.grid.session(in: 0) == "s2")
        room.isOpen = false
    }

    /// While the alert asks about a pane, the fill neither replaces its chat nor fills it: End Chat would then find
    /// another chat there and end nothing. Once the question is gone, the pane gives way again.
    @Test func thePaneAskedAboutIsKeptFromTheFillWhileTheQuestionShows() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(
            chats: ["s1": .idle, "s2": .working], grid: ControlRoomGrid(layout: .twoByOne), terminal: terminal,
            screens: ["s1": Screens.draft]
        )
        #expect(controller.grid.onScreen == ["s1", "s2"])
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation == ControlRoomCloseConfirmation(slot: 0, session: "s1", reason: .draft))
        // A chat off screen comes to wait for you: the idle automatic pane would give way to it.
        fixture.lists.claude.append(session("w", status: .waiting))
        fixture.tmux.names["w"] = "w"
        await room.settle()
        #expect(room.tmuxChats["w"] != nil)
        #expect(controller.grid.session(in: 0) == "s1")
        controller.cancelClose()
        #expect(controller.grid.session(in: 0) == "w")
        room.isOpen = false
    }

    /// The alert's End Chat takes the question in its button's action, before the session is ended: SwiftUI runs the
    /// action, then dismisses the alert through its binding, which must read the question as answered by then, and
    /// whose `cancelClose` must leave the end going.
    @Test func endChatTakesTheQuestionAtOnce() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working], terminal: terminal)
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation != nil)
        let ending = try #require(controller.beginConfirmedClose())
        #expect(controller.closeConfirmation == nil)
        controller.cancelClose()
        await ending.value
        #expect(fixture.tmux.endRequests == ["s1"])
        #expect(controller.grid.session(in: 0) == nil)
        // Nothing is left to confirm.
        #expect(controller.beginConfirmedClose() == nil)
        room.isOpen = false
    }

    /// From End Chat to its end, the pane stays kept from the fill: a chat waiting for a pane does not take it first.
    @Test func endChatEndsTheChatThoughAnotherWaitsForItsPane() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(
            chats: ["s1": .idle, "s2": .working], grid: ControlRoomGrid(layout: .twoByOne), terminal: terminal,
            screens: ["s1": Screens.draft]
        )
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation?.reason == .draft)
        fixture.lists.claude.append(session("w", status: .waiting))
        fixture.tmux.names["w"] = "w"
        await room.settle()
        #expect(controller.grid.session(in: 0) == "s1")
        let ending = try #require(controller.beginConfirmedClose())
        #expect(controller.grid.session(in: 0) == "s1")
        await ending.value
        #expect(fixture.tmux.endRequests == ["s1"])
        // Ended, its pane takes the chat that waited.
        #expect(controller.grid.session(in: 0) == "w")
        room.isOpen = false
    }

    @Test func anEndedPanesCloseOnlyEmptiesIt() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle], terminal: terminal)
        endChat("s1", in: room)
        await room.settle()
        controller.clientEnded("s1")
        #expect(controller.isEnded("s1"))
        await controller.close(0, session: "s1")
        #expect(controller.grid.session(in: 0) == nil)
        #expect(controller.closeConfirmation == nil)
        #expect(fixture.tmux.endRequests.isEmpty)
        #expect(terminal.calls.isEmpty)
        room.isOpen = false
    }

    @Test func aSecondClickWhileClosingDoesNothingMore() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working, "s2": .idle], terminal: terminal)
        let working = try #require(controller.grid.slot(of: "s1"))
        let idle = try #require(controller.grid.slot(of: "s2"))
        // Two clicks on a working chat: one question.
        async let first: Void = controller.close(working, session: "s1")
        async let second: Void = controller.close(working, session: "s1")
        _ = await (first, second)
        #expect(controller.closeConfirmation == ControlRoomCloseConfirmation(slot: working, session: "s1", reason: .working))
        // While it asks, a click on another pane changes nothing: the question stays about its own pane.
        await controller.close(idle, session: "s2")
        #expect(controller.closeConfirmation?.slot == working)
        #expect(fixture.tmux.endRequests.isEmpty)
        controller.cancelClose()
        // A second click while the idle chat's session is being ended: it is ended once.
        let gate = AsyncStream<Void>.makeStream()
        fixture.tmux.endGate = { for await _ in gate.stream { break } }
        let closing = Task { await controller.close(idle, session: "s2") }
        for _ in 0..<10_000 where fixture.tmux.endRequests.isEmpty {
            await Task.yield()
        }
        try #require(fixture.tmux.endRequests == ["s2"])
        fixture.tmux.endGate = nil
        await controller.close(idle, session: "s2")
        gate.continuation.yield()
        await closing.value
        #expect(fixture.tmux.endRequests == ["s2"])
        #expect(controller.grid.session(in: idle) != "s2")
        room.isOpen = false
    }

    /// A question or a failure that waits under a dialog is the window's next card: a × carried out meanwhile changes it
    /// no more than one under the close card does, and ends no chat.
    @Test func aCloseUnderADialogLeavesTheWaitingCard() async throws {
        let terminal = FakeChatTerminal()
        let panes = ControlRoomGrid(layout: .twoByTwo, slots: ["s1", "s2"], pinned: [0, 1])
        let (controller, room) = await make(chats: ["s1": .working, "s2": .idle], grid: panes, terminal: terminal)
        try #require(controller.dialogs.show(.setup(SetupModel())))
        await controller.close(0, session: "s1")
        let question = ControlRoomCloseConfirmation(slot: 0, session: "s1", reason: .working)
        #expect(controller.closeConfirmation == question && !controller.showsCloseCard)
        // The other chat is idle with an empty box: its × would end it at once.
        await controller.close(1, session: "s2")
        #expect(controller.closeConfirmation == question)
        #expect(fixture.tmux.endRequests.isEmpty && controller.grid.session(in: 1) == "s2")

        controller.dialogs.close()
        #expect(controller.showsCloseCard)
        // tmux refuses, a dialog open by then: a failure waits instead.
        fixture.tmux.endSucceeds = false
        let end = controller.beginConfirmedClose()
        try #require(controller.dialogs.show(.setup(SetupModel())))
        await end?.value
        try #require(controller.closeFailed && !controller.showsCloseCard)
        await controller.close(0, session: "s1")
        await controller.close(1, session: "s2")
        #expect(controller.closeConfirmation == nil, "a question came up over a failure")
        #expect(fixture.tmux.endRequests == ["s1"])
        controller.dialogs.close()
        #expect(controller.showsCloseFailure)
        room.isOpen = false
    }

    @Test func aPaneThatChangedBeforeTheConfirmationEndsNothing() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working, "s2": .idle], terminal: terminal)
        #expect(controller.grid.session(in: 0) == "s1")
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation?.session == "s1")
        controller.place("s2", in: 0)
        await controller.confirmClose()
        #expect(fixture.tmux.endRequests.isEmpty)
        #expect(controller.closeConfirmation == nil)
        #expect(controller.grid.session(in: 0) == "s2")
        room.isOpen = false
    }

    @Test func closingTheWindowDropsTheQuestion() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working], terminal: terminal)
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation != nil)
        room.isOpen = false
        #expect(controller.closeConfirmation == nil)
        await controller.confirmClose()
        #expect(fixture.tmux.endRequests.isEmpty)
    }

    @Test func theClosedChatIsNotPlacedAgain() async {
        let terminal = FakeChatTerminal()
        // One automatic pane: pane 2 is kept empty.
        let kept = ControlRoomGrid(layout: .twoByOne, slots: [], pinned: [1])
        let (controller, room) = await make(chats: ["s1": .idle, "s2": .idle], grid: kept, terminal: terminal)
        #expect(controller.grid.session(in: 0) == "s1")
        await controller.close(0, session: "s1")
        #expect(fixture.tmux.endRequests == ["s1"])
        #expect(controller.grid.session(in: 0) == "s2")
        await room.settle()
        #expect(!controller.grid.slots.contains("s1"))
        room.isOpen = false
    }

    /// tmux's list after the end failed: the session it ended is still not offered to the fill.
    @Test func theClosedChatIsNotPlacedAgainWhenTmuxCannotBeListed() async {
        let terminal = FakeChatTerminal()
        let kept = ControlRoomGrid(layout: .twoByOne, slots: [], pinned: [1])
        let (controller, room) = await make(chats: ["s1": .idle, "s2": .idle], grid: kept, terminal: terminal)
        #expect(controller.grid.session(in: 0) == "s1")
        // tmux lists for the click's decision, then fails from the end on.
        let tmux = fixture.tmux
        tmux.endGate = { tmux.refreshSucceeds = false }
        await controller.close(0, session: "s1")
        #expect(fixture.tmux.endRequests == ["s1"])
        #expect(room.tmuxChats["s1"] == nil)
        #expect(controller.grid.session(in: 0) == "s2")
        room.isOpen = false
    }

    @Test func aFailedEndLeavesThePane() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle], terminal: terminal)
        controller.keyboardSlot = 0
        fixture.tmux.endSucceeds = false
        #expect(!controller.closeFailed)
        await controller.close(0, session: "s1")
        // Asked, and tmux did not end it.
        #expect(fixture.tmux.endRequests == ["s1"])
        #expect(controller.grid.session(in: 0) == "s1")
        #expect(controller.closeConfirmation == nil)
        #expect(room.tmuxChats["s1"] != nil)
        // The window says so, until its OK; meanwhile × does nothing, and the card holds the keyboard.
        #expect(controller.closeFailed && controller.showsCloseFailure)
        #expect(controller.keyboardSlot == nil)
        await controller.close(0, session: "s1")
        #expect(fixture.tmux.endRequests == ["s1"])
        controller.dismissCloseFailure()
        #expect(!controller.closeFailed && !controller.showsCloseFailure)
        #expect(controller.focusRequest == 0)
        room.isOpen = false
    }

    /// An end that fails while the alert asks about another pane waits for the question's answer before it shows: the
    /// window never has two alerts at once. Closing the window forgets it.
    @Test func aFailedEndShowsOnceTheOpenQuestionIsAnswered() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle, "s2": .working], terminal: terminal)
        let idle = try #require(controller.grid.slot(of: "s1"))
        let working = try #require(controller.grid.slot(of: "s2"))
        fixture.tmux.endSucceeds = false
        let gate = AsyncStream<Void>.makeStream()
        fixture.tmux.endGate = { for await _ in gate.stream { break } }
        let closing = Task { await controller.close(idle, session: "s1") }
        for _ in 0..<10_000 where fixture.tmux.endRequests.isEmpty {
            await Task.yield()
        }
        try #require(fixture.tmux.endRequests == ["s1"])
        fixture.tmux.endGate = nil
        await controller.close(working, session: "s2")
        #expect(controller.closeConfirmation?.session == "s2")
        gate.continuation.yield()
        await closing.value
        #expect(controller.closeFailed && !controller.showsCloseFailure)
        controller.cancelClose()
        #expect(controller.showsCloseFailure)
        room.isOpen = false
        #expect(!controller.closeFailed)
    }

    /// A chat that does not go on: the window says so when that is known, and `controller` has it by then.
    private func failToContinue(in controller: ControlRoomGridController) async {
        let continuer = FakeChatContinuer()
        continuer.results = [.failure(.notStarted)]
        controller.continuer = continuer
        controller.continueChat(ChatToContinue(sessionID: "old", account: "main"), in: .free, takesKeyboard: false)
        #expect(await yields { controller.continueFailure != nil })
    }

    /// It comes seconds after it was asked for, and the next key was meant for a pane.
    @Test func aFailureThatComesByItselfIgnoresKeysAtFirst() async {
        var time = ContinuousClock.now
        let (controller, room) = await make(chats: ["s1": .working], terminal: FakeChatTerminal(), clock: { time })
        await failToContinue(in: controller)
        controller.answerCloseCardByKey(.confirm)
        #expect(controller.showsCloseFailure, "a Return meant for a pane answered it")
        controller.answerCloseCardByKey(.cancel)
        #expect(controller.showsCloseFailure, "an Esc meant to stop an agent answered it")
        for key in [ControlRoomCardAnswer.confirm, .cancel] {
            time += .milliseconds(500)
            controller.answerCloseCardByKey(key)
            #expect(!controller.showsCloseCard && controller.continueFailure == nil)
            await failToContinue(in: controller)
        }
        // OK's click does not wait; and one behind a question takes nothing from its keys.
        controller.answerCloseCard(.confirm)
        #expect(!controller.showsCloseCard)
        await controller.close(0, session: "s1")
        await failToContinue(in: controller)
        controller.answerCloseCardByKey(.cancel)
        #expect(controller.closeConfirmation == nil, "Cancel waited")
        room.isOpen = false
    }

    /// A × that is still worked out as a failure shows puts its question in the failure's place, and End Chat puts the failure
    /// back: a Return meant for the one never answers the other, and the keyboard stays with the card until the end is over.
    @Test func aQuestionAndAFailureInEachOthersPlace() async throws {
        var time = ContinuousClock.now
        let (controller, room) = await make(chats: ["s1": .working, "s2": .idle], terminal: FakeChatTerminal(), clock: { time })
        let working = try #require(controller.grid.slot(of: "s1")), idle = try #require(controller.grid.slot(of: "s2"))
        controller.keyboardSlot = idle
        let (listing, ending) = (TestGate(), TestGate())
        fixture.tmux.refreshGate = { await listing.wait() }
        let listings = fixture.tmux.refreshes
        let closing = Task { await controller.close(working, session: "s1") }
        try #require(await yields { fixture.tmux.refreshes > listings })
        await failToContinue(in: controller)
        time += .seconds(1)
        listing.open()
        await closing.value
        try #require(controller.closeConfirmation?.session == "s1")
        controller.answerCloseCardByKey(.confirm)
        #expect(controller.closeConfirmation != nil, "OK's Return ended the chat")
        controller.answerCloseCardByKey(.cancel)
        #expect(controller.closeConfirmation != nil, "OK's Esc took the question away unread")

        time += .milliseconds(500)
        fixture.tmux.endGate = { await ending.wait() }
        controller.answerCloseCardByKey(.confirm)
        #expect(controller.showsCloseFailure)
        controller.answerCloseCardByKey(.confirm)
        #expect(controller.showsCloseFailure, "End Chat's Return answered the failure")
        time += .milliseconds(500)
        controller.answerCloseCardByKey(.confirm)
        #expect(!controller.showsCloseCard)
        #expect(controller.focusRequest == nil && controller.keyboardSlot == nil, "the keyboard went back while the chat was ending")
        ending.open()
        #expect(await yields { controller.focusRequest == idle })
        #expect(fixture.tmux.endRequests == ["s1"] && controller.grid.session(in: working) == nil)
        room.isOpen = false
    }

    /// The first is about a chat that runs on; × does nothing until both are answered.
    @Test func ofTwoFailuresTheCloseIsAnsweredFirst() async {
        var time = ContinuousClock.now
        let (controller, room) = await make(chats: ["s1": .idle, "s2": .idle], terminal: FakeChatTerminal(), clock: { time })
        controller.keyboardSlot = 1
        fixture.tmux.endSucceeds = false
        await failToContinue(in: controller)
        await controller.close(0, session: "s1")
        #expect(fixture.tmux.endRequests.isEmpty && !controller.closeFailed, "× ended a chat behind the failure")
        controller.dismissCloseFailure()
        #expect(controller.focusRequest == 1)

        await controller.close(0, session: "s1")
        await failToContinue(in: controller)
        #expect(fixture.tmux.endRequests == ["s1"] && controller.closeFailed)
        time += .milliseconds(500)
        controller.answerCloseCardByKey(.confirm)
        #expect(!controller.closeFailed && controller.continueFailure != nil && controller.showsCloseFailure)
        controller.answerCloseCardByKey(.confirm)
        #expect(controller.showsCloseFailure, "Return pressed twice answered the one nobody read")
        time += .milliseconds(500)
        controller.answerCloseCardByKey(.confirm)
        #expect(controller.continueFailure == nil && !controller.showsCloseCard)
        room.isOpen = false
    }

    /// The first one first; the next one's card is not answered by a Return meant for the one before, two alike either.
    @Test func everyChatThatDidNotGoOnIsToldOf() async {
        var time = ContinuousClock.now
        let (controller, room) = await make(chats: ["s1": .working], terminal: FakeChatTerminal(), clock: { time })
        let continuer = FakeChatContinuer()
        controller.continuer = continuer
        let ids = ["a", "b", "c"]
        func failAll() async {
            continuer.results = [.failure(.notStarted), .failure(.unknownProcess), .failure(.unknownProcess)]
            for id in ids {
                controller.continueChat(ChatToContinue(sessionID: id, account: "main"), in: .free, takesKeyboard: false)
            }
            #expect(await yields { !ids.contains(where: controller.isContinuing) })
        }
        await failAll()
        for error in [ChatContinueError.notStarted, .unknownProcess, .unknownProcess] {
            #expect(controller.showsCloseFailure && controller.continueFailure?.error == error)
            controller.answerCloseCardByKey(.confirm)
            #expect(controller.continueFailure?.error == error, "Return pressed twice answered the one nobody read")
            time += .milliseconds(500)
            controller.answerCloseCardByKey(.confirm)
        }
        #expect(controller.continueFailure == nil && !controller.showsCloseCard)

        await failAll()
        room.isOpen = false
        #expect(controller.continueFailure == nil)
    }

    /// Starts `close(slot, session:)` and returns once its screen read is held at its first capture of `pane`;
    /// yielding the continuation lets the read go on. Later captures are not held.
    private func closeHeldAtTheScreenRead(
        _ slot: Int, session: String = "s1", of controller: ControlRoomGridController, terminal: FakeChatTerminal, pane: String
    ) async throws -> (Task<Void, Never>, AsyncStream<Void>.Continuation) {
        let gate = AsyncStream<Void>.makeStream()
        terminal.captureGate = { for await _ in gate.stream { break } }
        let closing = Task { await controller.close(slot, session: session) }
        for _ in 0..<10_000 where !terminal.calls.contains(.capture(pane)) {
            await Task.yield()
        }
        try #require(terminal.calls.contains(.capture(pane)))
        terminal.captureGate = nil
        return (closing, gate.continuation)
    }

    @Test func aPaneGivenAnotherChatWhileItsScreenIsReadIsNotAskedAbout() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(
            chats: ["s1": .idle, "s2": .idle], terminal: terminal, screens: ["s1": Screens.draft]
        )
        #expect(controller.grid.session(in: 0) == "s1")
        let (closing, gate) = try await closeHeldAtTheScreenRead(0, of: controller, terminal: terminal, pane: "%101")
        controller.place("s2", in: 0)
        gate.yield()
        await closing.value
        #expect(controller.closeConfirmation == nil)
        #expect(fixture.tmux.endRequests.isEmpty)
        #expect(controller.grid.session(in: 0) == "s2")
        room.isOpen = false
    }

    @Test func aChatThatChangedWhileItsScreenWasReadAsks() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle], terminal: terminal)
        let (closing, gate) = try await closeHeldAtTheScreenRead(0, of: controller, terminal: terminal, pane: "%101")
        // `/clear` in the same tmux session: a newer chat runs there now, and the box read was the older one's. The
        // store keeps one chat per Claude Code process: the newer replaces the older.
        var cleared = session("s1-new", minutesAgo: -1)
        cleared.pid = 101
        fixture.lists.claude = [cleared]
        fixture.tmux.names["s1-new"] = "s1"
        await room.settle()
        #expect(room.tmuxChats["s1"]?.chat.sessionID == "s1-new")
        gate.yield()
        await closing.value
        #expect(controller.closeConfirmation == ControlRoomCloseConfirmation(slot: 0, session: "s1", reason: .unreadable))
        #expect(fixture.tmux.endRequests.isEmpty)
        room.isOpen = false
    }

    /// A chat that started in the session while its screen was read (a nested agent) is looked at too: it asks.
    @Test func aChatThatJoinsTheSessionWhileItsScreenIsReadAsks() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle], terminal: terminal)
        let (closing, gate) = try await closeHeldAtTheScreenRead(0, of: controller, terminal: terminal, pane: "%101")
        fixture.lists.claude.append(session("nested", minutesAgo: 1))
        fixture.tmux.names["nested"] = "s1"
        await room.settle()
        gate.yield()
        await closing.value
        #expect(controller.closeConfirmation == ControlRoomCloseConfirmation(slot: 0, session: "s1", reason: .sharedTerminal))
        #expect(fixture.tmux.endRequests.isEmpty)
        room.isOpen = false
    }

    @Test func closingTheWindowWhileTheScreenIsReadDoesNothing() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle], terminal: terminal, screens: ["s1": Screens.draft])
        let (closing, gate) = try await closeHeldAtTheScreenRead(0, of: controller, terminal: terminal, pane: "%101")
        room.isOpen = false
        gate.yield()
        await closing.value
        #expect(controller.closeConfirmation == nil)
        #expect(fixture.tmux.endRequests.isEmpty)
    }

    @Test func aSessionGoneBeforeTheConfirmationEndsNothing() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working], terminal: terminal)
        controller.keyboardSlot = 0
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation?.session == "s1")
        // The chat ends and its session leaves tmux before End Chat; the pane's client has not told yet.
        endChat("s1", in: room)
        await room.settle()
        #expect(controller.grid.session(in: 0) == "s1")
        let reads = fixture.tmux.refreshes
        await controller.confirmClose()
        // tmux refuses to end it, and a fresh listing has it no more: handled as an ended pane, with no failure.
        #expect(fixture.tmux.endRequests == ["s1"])
        #expect(fixture.tmux.refreshes == reads + 1)
        #expect(controller.grid.session(in: 0) == nil)
        #expect(controller.keyboardSlot == nil)
        #expect(!controller.closeFailed)
        room.isOpen = false
    }

    @Test func aRefusedEndChangesNothingWithoutAFreshListing() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working], terminal: terminal)
        controller.keyboardSlot = 0
        await controller.close(0, session: "s1")
        endChat("s1", in: room)
        await room.settle()
        // tmux refuses to end it, and cannot be listed again: nothing says it is gone, and the end failed.
        fixture.tmux.refreshSucceeds = false
        await controller.confirmClose()
        #expect(fixture.tmux.endRequests == ["s1"])
        #expect(controller.grid.session(in: 0) == "s1")
        #expect(controller.closeFailed)
        // The failure's card holds the keyboard; its OK gives it back to the pane.
        #expect(controller.keyboardSlot == nil && controller.focusRequest == nil)
        controller.dismissCloseFailure()
        #expect(controller.focusRequest == 0)
        room.isOpen = false
    }

    /// A chat Workdeck just started runs in tmux before tmux is listed again (its agent has not reported): the last
    /// listing does not have it, and it is still ended.
    @Test func aSessionMissingFromTheLastListingIsStillEnded() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(terminal: terminal)
        fixture.tmux.names["new-chat"] = "fresh"
        #expect(controller.show(session: "fresh", isNew: true))
        let slot = try #require(controller.grid.slot(of: "fresh"))
        #expect(!fixture.tmux.isListed("fresh"))
        await controller.close(slot, session: "fresh")
        // No chat is known in it yet: it asks.
        #expect(controller.closeConfirmation == ControlRoomCloseConfirmation(slot: slot, session: "fresh", reason: .unreadable))
        await controller.confirmClose()
        #expect(fixture.tmux.endRequests == ["fresh"])
        #expect(fixture.tmux.names["new-chat"] == nil)
        #expect(controller.grid.session(in: slot) == nil)
        room.isOpen = false
    }

    // MARK: The close card's keyboard (close dialog spec)

    /// The card answers Return and End Chat, Esc, Cancel and a click on the dim; on the failure each is OK. Without a
    /// card nothing happens.
    @Test func theCardsAnswers() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working], terminal: terminal)
        controller.answerCloseCard(.confirm)
        controller.answerCloseCard(.cancel)
        #expect(fixture.tmux.endRequests.isEmpty && !controller.showsCloseCard)
        await controller.close(0, session: "s1")
        #expect(controller.showsCloseCard)
        controller.answerCloseCard(.cancel)
        #expect(!controller.showsCloseCard && fixture.tmux.endRequests.isEmpty)
        await controller.close(0, session: "s1")
        fixture.tmux.endSucceeds = false
        controller.answerCloseCard(.confirm)
        // Answered at once: a second answer meanwhile ends nothing more.
        controller.answerCloseCard(.confirm)
        #expect(controller.closeConfirmation == nil)
        for _ in 0..<10_000 where !controller.closeFailed {
            await Task.yield()
        }
        #expect(fixture.tmux.endRequests == ["s1"])
        #expect(controller.showsCloseCard && controller.showsCloseFailure)
        controller.answerCloseCard(.cancel)
        #expect(!controller.showsCloseCard)
        room.isOpen = false
    }

    /// A card closes the picker (its keyboard goes back with the card's), and no picker opens while one shows.
    @Test func theCardClosesThePickerAndNoneOpensUnderIt() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working, "s2": .idle], terminal: terminal)
        controller.keyboardSlot = 0
        controller.openPicker(for: 1)
        #expect(controller.pickerSlot == 1 && controller.keyboardSlot == nil)
        await controller.close(0, session: "s1")
        #expect(controller.closeConfirmation?.slot == 0)
        #expect(controller.pickerSlot == nil)
        #expect(controller.focusRequest == nil, "the keyboard went to a pane under the card")
        controller.openPicker(for: 1)
        controller.togglePicker(for: 1)
        #expect(controller.pickerSlot == nil)
        controller.cancelClose()
        #expect(controller.focusRequest == 0)
        controller.openPicker(for: 1)
        #expect(controller.pickerSlot == 1)
        room.isOpen = false
    }

    /// A pane given the keyboard while the card shows (Open from the notch) takes it once the card is gone, not before.
    @Test func aFocusWhileTheCardShowsWaitsForIt() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working, "s2": .idle], terminal: terminal)
        controller.keyboardSlot = 0
        await controller.close(0, session: "s1")
        controller.focus(1)
        #expect(controller.focusRequest == nil)
        controller.cancelClose()
        #expect(controller.focusRequest == 1)
        room.isOpen = false
    }

    /// After End Chat the keyboard waits for the end: then the pane that had it gets it back.
    @Test func endChatGivesTheKeyboardBackOnceTheEndIsOver() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working, "s2": .idle], terminal: terminal)
        let ended = try #require(controller.grid.slot(of: "s1"))
        let other = try #require(controller.grid.slot(of: "s2"))
        controller.keyboardSlot = other
        await controller.close(ended, session: "s1")
        let gate = AsyncStream<Void>.makeStream()
        fixture.tmux.endGate = { for await _ in gate.stream { break } }
        let ending = try #require(controller.beginConfirmedClose())
        #expect(!controller.showsCloseCard)
        #expect(controller.focusRequest == nil && controller.keyboardSlot == nil)
        fixture.tmux.endGate = nil
        gate.continuation.yield()
        await ending.value
        #expect(controller.grid.session(in: ended) == nil)
        #expect(controller.focusRequest == other)
        room.isOpen = false
    }

    /// The pane End Chat ended had the keyboard: emptied, it gets none back.
    @Test func endChatGivesNoKeyboardToThePaneItEmptied() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working], terminal: terminal)
        controller.keyboardSlot = 0
        await controller.close(0, session: "s1")
        await controller.confirmClose()
        #expect(fixture.tmux.endRequests == ["s1"])
        #expect(controller.grid.session(in: 0) == nil)
        #expect(controller.focusRequest == nil && controller.keyboardSlot == nil)
        room.isOpen = false
    }

    /// End Chat whose end fails: the failure's card holds the keyboard, and its OK gives it back.
    @Test func aFailedEndChatGivesTheKeyboardBackAtItsOK() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working], terminal: terminal)
        controller.keyboardSlot = 0
        await controller.close(0, session: "s1")
        fixture.tmux.endSucceeds = false
        await controller.confirmClose()
        #expect(controller.showsCloseFailure)
        #expect(controller.focusRequest == nil && controller.keyboardSlot == nil)
        controller.dismissCloseFailure()
        #expect(controller.focusRequest == 0)
        room.isOpen = false
    }

    /// The pane the card gives the keyboard back to is kept from the fill while the card shows.
    @Test func thePaneTheCardGivesTheKeyboardBackToIsKeptFromTheFill() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(
            chats: ["s1": .working, "s2": .idle], grid: ControlRoomGrid(layout: .twoByOne), terminal: terminal
        )
        let idle = try #require(controller.grid.slot(of: "s2"))
        let working = try #require(controller.grid.slot(of: "s1"))
        controller.keyboardSlot = idle
        await controller.close(working, session: "s1")
        #expect(controller.keyboardSlot == nil)
        // A chat off screen comes to wait for you: the idle automatic pane would give way to it.
        fixture.lists.claude.append(session("w", status: .waiting))
        fixture.tmux.names["w"] = "w"
        await room.settle()
        #expect(room.tmuxChats["w"] != nil)
        #expect(controller.grid.session(in: idle) == "s2")
        controller.cancelClose()
        #expect(controller.focusRequest == idle)
        room.isOpen = false
    }

    /// Closing the window drops the card's hold on the keyboard: nothing is given back to the next showing.
    @Test func closingTheWindowDropsTheCardsKeyboard() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working], terminal: terminal)
        controller.keyboardSlot = 0
        await controller.close(0, session: "s1")
        var released = 0
        var givenBack = 0
        controller.cardTookKeyboard(ControlRoomPickerKeyboard(release: { released += 1 }, giveBack: { givenBack += 1 }))
        room.isOpen = false
        #expect(!controller.showsCloseCard)
        #expect(released == 1 && givenBack == 0)
        room.isOpen = true
        await room.settle()
        #expect(controller.focusRequest == nil)
        room.isOpen = false
    }

    /// The card's hold on the keyboard: given back when the card goes and no pane had the keyboard, only released when
    /// one did; a hold that comes after its card went gives the keyboard straight back.
    @Test func theCardsHoldGivesTheKeyboardBackWhenNoPaneHadIt() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working], terminal: terminal)
        var events: [String] = []
        let hold = ControlRoomPickerKeyboard(release: { events.append("release") }, giveBack: { events.append("giveBack") })
        await controller.close(0, session: "s1")
        controller.cardTookKeyboard(hold)
        controller.cancelClose()
        #expect(events == ["giveBack"])
        #expect(controller.focusRequest == nil)
        events = []
        controller.keyboardSlot = 0
        await controller.close(0, session: "s1")
        controller.cardTookKeyboard(hold)
        controller.cancelClose()
        #expect(events == ["release"])
        #expect(controller.focusRequest == 0)
        events = []
        controller.cardTookKeyboard(hold)
        #expect(events == ["giveBack"])
        // Two holds (the window's at once, the card's when it is drawn): the newer gives the keyboard back first, and
        // the older only when the newer had nothing to give it to; both let go.
        events = []
        let newer = ControlRoomPickerKeyboard(release: { events.append("release newer") }, giveBack: { events.append("giveBack newer") })
        // No pane has the keyboard or is about to.
        controller.focusHandled()
        controller.keyboardSlot = nil
        await controller.close(0, session: "s1")
        controller.cardTookKeyboard(hold)
        controller.cardTookKeyboard(newer)
        controller.cancelClose()
        #expect(events == ["giveBack newer", "giveBack"])
        events = []
        controller.keyboardSlot = 0
        await controller.close(0, session: "s1")
        controller.cardTookKeyboard(hold)
        controller.cardTookKeyboard(newer)
        controller.cancelClose()
        #expect(events == ["release", "release newer"])
        room.isOpen = false
    }

    /// The zoom went to another pane while the card showed (the notch's Open): the pane that had the keyboard is hidden, and
    /// the list gets it, not no one.
    @Test func aHiddenPaneGetsNoKeyboardBackAndTheListDoes() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working, "s2": .idle], terminal: terminal)
        var toList = 0
        controller.giveListKeyboard = { toList += 1 }
        let working = try #require(controller.grid.slot(of: "s1"))
        let other = try #require(controller.grid.slot(of: "s2"))
        controller.toggleZoom(of: working)
        controller.focusHandled()
        controller.keyboardSlot = other
        #expect(controller.zoomedSlot == working)
        await controller.close(working, session: "s1")
        #expect(controller.showsCloseCard)
        controller.cancelClose()
        #expect(controller.focusRequest == nil && controller.keyboardSlot == nil)
        #expect(toList == 1)
        room.isOpen = false
    }

    /// The window takes the keyboard for the card as it comes up, before any key can answer it, so no pane's terminal
    /// keeps it under the card; the card gives it back through that hold.
    @Test func theCardTakesTheKeyboardAsItComesUp() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .working], terminal: terminal)
        var events: [String] = []
        controller.takeKeyboardForCard = {
            events.append("take")
            return ControlRoomPickerKeyboard(release: { events.append("release") }, giveBack: { events.append("giveBack") })
        }
        await controller.close(0, session: "s1")
        #expect(events == ["take"])
        controller.cancelClose()
        #expect(events == ["take", "giveBack"])
        // A failure's card takes it too.
        events = []
        fixture.tmux.endSucceeds = false
        await controller.close(0, session: "s1")
        await controller.confirmClose()
        #expect(controller.showsCloseFailure)
        #expect(events == ["take", "take"])
        controller.dismissCloseFailure()
        #expect(events == ["take", "take", "giveBack", "giveBack"])
        room.isOpen = false
    }

    /// A card that comes up while End Chat's end still holds the keyboard for a pane notes where the keyboard is now
    /// when a pane has it (`moved`); else the pane the end holds it for. It goes back once the end is over too: a Return
    /// pressed again meanwhile reaches no chat.
    @Test(arguments: [false, true], [false, true]) func aCardDuringAnEndNotesWhereTheKeyboardIsNow(moved: Bool, isDialog: Bool) async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(
            chats: ["s1": .working, "s2": .working, "s3": .idle, "s4": .idle], terminal: terminal
        )
        let held = try #require(controller.grid.slot(of: "s3"))
        let now = try #require(controller.grid.slot(of: "s4"))
        let ended = try #require(controller.grid.slot(of: "s1"))
        let asked = try #require(controller.grid.slot(of: "s2"))
        controller.keyboardSlot = held
        await controller.close(ended, session: "s1")
        let gate = AsyncStream<Void>.makeStream()
        fixture.tmux.endGate = { for await _ in gate.stream { break } }
        let ending = try #require(controller.beginConfirmedClose())
        #expect(controller.keyboardSlot == nil && controller.focusRequest == nil)
        // While the end runs, another chat's × asks.
        if moved {
            controller.keyboardSlot = now
        }
        let starting = TestGate()
        if isDialog {
            try await showStartingCard(of: "n", in: controller, until: starting)
            controller.dialogs.close()
        } else {
            await controller.close(asked, session: "s2")
            #expect(controller.closeConfirmation?.slot == asked)
            controller.cancelClose()
        }
        #expect(!controller.showsCard && controller.focusRequest == nil && controller.keyboardSlot == nil)
        fixture.tmux.endGate = nil
        gate.continuation.yield()
        await ending.value
        #expect(controller.focusRequest == (moved ? now : held))
        starting.open()
        room.isOpen = false
    }

    @Test func anEndedZoomedPaneGivesWayToAChatOffScreen() async {
        let terminal = FakeChatTerminal()
        // One automatic pane: pane 2 is kept empty, so b stays off screen.
        let kept = ControlRoomGrid(layout: .twoByOne, slots: [], pinned: [1])
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle], grid: kept, terminal: terminal)
        #expect(controller.grid.session(in: 0) == "a")
        // ⤢ zooms the pane and asks for the keyboard, which its terminal never takes once its client ended.
        controller.toggleZoom(of: 0)
        endChat("a", in: room)
        await room.settle()
        controller.clientEnded("a")
        #expect(controller.isEnded("a"))
        #expect(controller.grid.session(in: 0) == "a")
        await controller.close(0, session: "a")
        #expect(controller.grid.session(in: 0) == "b")
        #expect(controller.zoomedSlot == nil && controller.focusRequest == nil)
        #expect(fixture.tmux.endRequests.isEmpty)
        room.isOpen = false
    }

    @Test func aPaneEmptiedWhileItsChatEndsLetsTheKeyboardGo() async throws {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle], terminal: terminal)
        controller.keyboardSlot = 0
        let gate = AsyncStream<Void>.makeStream()
        fixture.tmux.endGate = { for await _ in gate.stream { break } }
        let closing = Task { await controller.close(0, session: "s1") }
        for _ in 0..<10_000 where fixture.tmux.endRequests.isEmpty {
            await Task.yield()
        }
        try #require(fixture.tmux.endRequests == ["s1"])
        controller.clear(0)
        #expect(controller.keyboardSlot == 0)
        gate.continuation.yield()
        await closing.value
        #expect(controller.grid.session(in: 0) == nil)
        #expect(controller.keyboardSlot == nil)
        room.isOpen = false
    }

    @Test func closingTheZoomedPaneWithTheKeyboardLetsBothGo() async {
        let terminal = FakeChatTerminal()
        let (controller, room) = await make(chats: ["s1": .idle], terminal: terminal)
        // ⤢ asks for the keyboard too; the pane's terminal took it.
        controller.toggleZoom(of: 0)
        controller.keyboardSlot = 0
        #expect(controller.zoomedSlot == 0 && controller.focusRequest == 0)
        await controller.close(0, session: "s1")
        #expect(fixture.tmux.endRequests == ["s1"])
        #expect(controller.zoomedSlot == nil)
        #expect(controller.keyboardSlot == nil)
        #expect(controller.focusRequest == nil)
        room.isOpen = false
    }

    // MARK: Sizes and own grids (pane sizes spec §1, §2, §6)

    private func twoByTwo(left: Double) throws -> ControlRoomGridShape {
        try #require(ControlRoomGridShape(axis: .columns, lines: [
            .init(share: left, panes: [0.5, 0.5]), .init(share: 1 - left, panes: [0.5, 0.5]),
        ]))
    }

    @Test func aDragWritesOnce() async throws {
        let (controller, room) = await make(chats: ["a": .idle])
        for step in 1...10 {
            controller.resize(to: try twoByTwo(left: 0.5 + Double(step) / 100), of: "2x2")
        }
        #expect(controller.grid.layout.shape == (try twoByTwo(left: 0.6)))
        // A chat placed meanwhile saves the grid, and no size with it.
        controller.place("a", in: 1)
        #expect(defaults.object(forKey: "controlRoom.grid.sizes") == nil)
        controller.resizeEnded()
        #expect(stored().layout.shape == (try twoByTwo(left: 0.6)))
        #expect(controller.grid.session(in: 1) == "a")
        room.isOpen = false
        let next = ControlRoomGridController(controlRoom: fixture.makeController(), store: ControlRoomGridStore(defaults: defaults), bringForward: {})
        #expect(next.grid.layout.shape == (try twoByTwo(left: 0.6)) && next.grid.session(in: 1) == "a")
        // An end with no drag before it writes nothing.
        defaults.removeObject(forKey: "controlRoom.grid.sizes")
        controller.resizeEnded()
        #expect(defaults.object(forKey: "controlRoom.grid.sizes") == nil)
    }

    /// A border's step changes nothing the list's rows read; a chat that changes its pane does.
    @Test func aDragLeavesTheListAlone() async throws {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle])
        let sidebar = ControlRoomSidebar(controller: room, state: .constant(ControlRoomWindowState()), grid: controller)
        let chat = try #require(room.live.first { $0.tmuxSession == "a" })
        let slot = try #require(controller.grid.slot(of: "a"))
        let changes = Counter()
        withObservationTracking {
            _ = sidebar.row(chat, picked: .everyone)
        } onChange: {
            MainActor.assumeIsolated { changes.count += 1 }
        }
        controller.resize(to: try twoByTwo(left: 0.6), of: "2x2")
        #expect(controller.grid.layout.shape == (try twoByTwo(left: 0.6)))
        #expect(changes.count == 0, "a step made the row work itself out again")
        controller.place("a", in: slot == 3 ? 2 : 3)
        #expect(changes.count == 1, "the row keeps its old number")
        room.isOpen = false
    }

    @Test func aSizeForAnotherLayoutOrFormIsIgnored() async throws {
        let (controller, room) = await make()
        controller.resize(to: try twoByTwo(left: 0.6), of: "3x2")
        controller.resize(to: ControlRoomGridLayout.threeByTwo.shape, of: "2x2")
        controller.resize(to: try #require(.equal(.rows, [2, 2])), of: "2x2")
        controller.resizeEnded()
        #expect(controller.grid.layout == .twoByTwo)
        #expect(defaults.object(forKey: "controlRoom.grid.sizes") == nil)
        room.isOpen = false
    }

    @Test func aLayoutHasItsOwnSizes() async throws {
        let (controller, room) = await make(chats: ["a": .idle])
        controller.resize(to: try twoByTwo(left: 0.7), of: "2x2")
        // Switched in the middle of a drag: what was on screen is kept for its layout, and the drag's end adds nothing.
        controller.setLayout(.threeByTwo)
        #expect(controller.grid.layout == .threeByTwo)
        controller.resize(to: try twoByTwo(left: 0.3), of: "2x2")
        controller.resizeEnded()
        controller.setLayout(.twoByTwo)
        #expect(controller.grid.layout.shape == (try twoByTwo(left: 0.7)))
        #expect(controller.grid.onScreen == ["a"])
        // The window's closing ends a drag as well.
        controller.resize(to: try twoByTwo(left: 0.4), of: "2x2")
        room.isOpen = false
        room.isOpen = true
        #expect(controller.grid.layout.shape == (try twoByTwo(left: 0.4)))
        room.isOpen = false
    }

    @Test func savingShowsTheGrid() async throws {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "c": .idle, "d": .idle])
        let before = controller.grid.slots
        #expect(before.prefix(4) == ["a", "b", "c", "d"])
        let shape = try #require(ControlRoomGridShape(axis: .rows, lines: [
            .init(share: 0.7, panes: [1]), .init(share: 0.3, panes: [0.2, 0.3, 0.5]),
        ]))
        #expect(controller.saveOwnGrid(shape, replacing: nil))
        #expect(controller.grid.layout.isOwn && controller.grid.layout.shape == shape)
        #expect(controller.grid.slots == before)
        #expect(stored() == controller.grid && controller.ownGrids == [controller.grid.layout])
        // A drag there is the layout's, not the saved grid's: the switch draws it as it was saved.
        let id = controller.grid.layout.id
        controller.resize(to: try #require(.equal(.rows, [1, 3])), of: id)
        controller.resizeEnded()
        #expect(controller.ownGrids.first?.shape == shape)
        controller.setLayout(.twoByTwo)
        controller.setLayout(controller.ownGrids[0])
        #expect(controller.grid.layout.shape == .equal(.rows, [1, 3]))
        // Saved again, it has the sizes it is saved with.
        #expect(controller.saveOwnGrid(shape, replacing: id))
        #expect(controller.grid.layout.shape == shape && controller.grid.layout.id == id && stored().layout.shape == shape)

        #expect(controller.saveOwnGrid(shape, replacing: nil) && controller.saveOwnGrid(shape, replacing: nil))
        let shown = controller.grid
        #expect(!controller.saveOwnGrid(shape, replacing: nil))
        #expect(!controller.saveOwnGrid(shape, replacing: "own-gone") && !controller.saveOwnGrid(shape, replacing: "2x2"))
        #expect(controller.grid == shown && controller.ownGrids.count == 3)
        #expect(ControlRoomGridStore(defaults: defaults).loadOwnGrids() == controller.ownGrids)
        room.isOpen = false
    }

    enum InUse: CaseIterable { case keyboard, focus, zoom, picker, card }

    /// The pane of the chat in use goes with the edit: what it had is given up as by a smaller layout, and no chat ends.
    @Test(arguments: InUse.allCases) func editingTheShownGridToFewerPanes(use: InUse) async throws {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "c": .idle, "d": .idle, "e": .idle])
        var toList = 0
        controller.giveListKeyboard = { toList += 1 }
        #expect(controller.saveOwnGrid(try #require(.equal(.columns, [1, 2, 2])), replacing: nil))
        let id = controller.grid.layout.id
        controller.place("e", in: 4)
        #expect(controller.grid.onScreen == ["a", "b", "c", "d", "e"])
        switch use {
        case .keyboard: controller.keyboardSlot = 4
        case .focus: controller.focus(4)
        case .zoom:
            controller.toggleZoom(of: 4)
            controller.focusHandled()
        case .picker: controller.openPicker(for: 4)
        case .card:
            controller.keyboardSlot = 4
            try #require(controller.dialogs.show(.setup(SetupModel())))
        }
        #expect(controller.saveOwnGrid(try #require(.equal(.columns, [1, 2])), replacing: id))
        if use == .card {
            controller.dialogs.close()
            #expect(toList == 1, "no one has the keyboard")
        }
        #expect(controller.grid.layout.id == id && controller.grid.onScreen == ["a", "b", "c"])
        #expect(controller.keyboardSlot == nil && controller.focusRequest == nil)
        #expect(controller.zoomedSlot == nil && controller.pickerSlot == nil)
        // The pinned chat past the end is remembered, on screen again with a larger layout.
        #expect(controller.grid.session(in: 4) == "e" && controller.isPinned(4) && stored() == controller.grid)
        controller.setLayout(.threeByTwo)
        #expect(controller.grid.session(in: 4) == "e" && controller.grid.onScreen.count == 5)
        #expect(fixture.tmux.endRequests.isEmpty)
        room.isOpen = false
    }

    /// Pane 5 goes with it: its pinned chat is remembered, and the keyboard it had is no pane's.
    @Test func deletingTheShownGridGivesTwoByTwo() async throws {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "c": .idle, "d": .idle, "e": .idle])
        controller.saveOwnGrid(try #require(.equal(.columns, [1, 2, 2])), replacing: nil)
        let own = controller.grid.layout
        controller.place("e", in: 4)
        controller.keyboardSlot = 4
        #expect(controller.grid.onScreen == ["a", "b", "c", "d", "e"])
        controller.resize(to: try #require(ControlRoomGridShape(axis: .columns, lines: [
            .init(share: 0.5, panes: [1]), .init(share: 0.3, panes: [0.5, 0.5]), .init(share: 0.2, panes: [0.5, 0.5]),
        ])), of: own.id)
        controller.deleteOwnGrid(own.id)
        #expect(controller.grid.layout == .twoByTwo && controller.grid.onScreen == ["a", "b", "c", "d"])
        #expect(controller.keyboardSlot == nil)
        #expect(controller.ownGrids.isEmpty && stored() == controller.grid)
        // The drag it was deleted in leaves no sizes behind either.
        controller.resizeEnded()
        #expect(defaults.dictionary(forKey: "controlRoom.grid.sizes")?[own.id] == nil)
        #expect(ControlRoomGridStore(defaults: defaults).loadOwnGrids().isEmpty)
        #expect(fixture.tmux.endRequests.isEmpty)
        // A switch drawn before it went asks for it once more.
        let shown = controller.grid
        controller.setLayout(own)
        #expect(controller.grid == shown && stored() == shown)
        controller.setLayout(.threeByTwo)
        #expect(controller.grid.session(in: 4) == "e" && controller.isPinned(4) && controller.grid.onScreen.count == 5)
        room.isOpen = false
    }

    @Test func deletingAnotherChangesNothingOnScreen() async throws {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle])
        controller.saveOwnGrid(try #require(.equal(.rows, [1, 3])), replacing: nil)
        let id = controller.grid.layout.id
        controller.resize(to: try #require(ControlRoomGridShape(axis: .rows, lines: [
            .init(share: 0.8, panes: [1]), .init(share: 0.2, panes: [0.2, 0.3, 0.5]),
        ])), of: id)
        controller.resizeEnded()
        #expect(defaults.dictionary(forKey: "controlRoom.grid.sizes")?[id] != nil)
        controller.saveOwnGrid(try #require(.equal(.columns, [1, 2])), replacing: nil)
        controller.keyboardSlot = 1
        controller.toggleZoom()
        let shown = controller.grid
        controller.deleteOwnGrid(id)
        #expect(controller.grid == shown && controller.keyboardSlot == 1 && controller.zoomedSlot == 1)
        #expect(controller.ownGrids == [shown.layout])
        #expect(defaults.dictionary(forKey: "controlRoom.grid.sizes")?[id] == nil)
        // The four layouts are no one's to delete.
        controller.deleteOwnGrid("2x2")
        #expect(controller.grid == shown && controller.ownGrids == [shown.layout])
        room.isOpen = false
    }

    @Test func chatsLeavingCountsChatsOnly() async throws {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "c": .idle])
        let shape = try #require(ControlRoomGridShape.equal(.columns, [1, 1]))
        #expect(controller.grid.onScreen == ["a", "b", "c"])
        #expect(controller.chatsLeaving(for: shape) == 1)
        #expect(controller.chatsLeaving(for: ControlRoomGridLayout.oneAndTwo.shape) == 0)
        // One that ended does not run on.
        controller.clientEnded("c")
        endChat("c", in: room)
        await room.settle()
        #expect(controller.isEnded("c") && controller.chatsLeaving(for: shape) == 0)
        room.isOpen = false
    }

    /// A free automatic pane that stays takes a chat whose own pane goes.
    @Test func chatsLeavingLeavesOutThoseAFreePaneTakes() async throws {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "c": .idle, "d": .idle, "e": .idle], grid: ControlRoomGrid(layout: .threeByTwo))
        let (three, four) = (try #require(ControlRoomGridShape.equal(.columns, [1, 2])), ControlRoomGridLayout.twoByTwo.shape)
        #expect(controller.grid.slots.prefix(5) == ["a", "b", "c", "d", "e"])
        #expect(controller.chatsLeaving(for: four) == 1 && controller.chatsLeaving(for: three) == 2)
        // One whose chat ended is as free as an empty one.
        controller.clientEnded("a")
        endChat("a", in: room)
        await room.settle()
        #expect(controller.isEnded("a") && controller.chatsLeaving(for: four) == 0 && controller.chatsLeaving(for: three) == 1)
        await controller.close(0, session: "a")
        #expect(controller.grid.slots.prefix(5) == [nil, "b", "c", "d", "e"])
        #expect(controller.chatsLeaving(for: four) == 0 && controller.chatsLeaving(for: three) == 1)
        // Not while it is in use, and not one pinned empty; a pinned chat keeps its own pane.
        controller.keyboardSlot = 0
        #expect(controller.chatsLeaving(for: four) == 1)
        controller.keyboardSlot = nil
        controller.togglePin(0)
        #expect(controller.isPinned(0) && controller.chatsLeaving(for: four) == 1)
        controller.togglePin(0)
        controller.togglePin(4)
        #expect(controller.chatsLeaving(for: four) == 1)
        controller.togglePin(4)
        // As counted.
        #expect(controller.saveOwnGrid(four, replacing: nil))
        #expect(Set(controller.grid.onScreen) == ["b", "c", "d", "e"])
        room.isOpen = false
    }

    /// A grid that is gone loads as 2×2. An automatic chat past its end is not on screen, and is not held there: it goes
    /// into a free pane, as after a change to a smaller layout.
    @Test func aChatPastTheEndOfALostGridComesBackOnScreen() async {
        defaults.set("own-gone", forKey: "controlRoom.grid.layout")
        defaults.set(["a", "", "", "", "e", "f"], forKey: "controlRoom.grid.slots")
        defaults.set([0, 5], forKey: "controlRoom.grid.pinned")
        let (controller, room) = await make(chats: ["a": .idle, "e": .waiting, "f": .idle])
        #expect(controller.grid.layout == .twoByTwo)
        #expect(controller.grid.onScreen == ["a", "e"])
        #expect(controller.grid.session(in: 5) == "f" && controller.isPinned(5))
        room.isOpen = false
    }
}

/// Starts no tmux server: the grid's tests only read.
private struct NoServerStart: ProgramRunning {
    func run(_ arguments: [String], environment: [String: String]) -> Int32? {
        nil
    }
}

/// A server that answers every check: the starter starts nothing.
private struct AnsweringServer: ProgramRunning {
    func run(_ arguments: [String], environment: [String: String]) -> Int32? {
        0
    }
}
