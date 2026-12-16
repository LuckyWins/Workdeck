import Foundation
import Testing
@testable import Workdeck

@MainActor
struct ControlRoomGridControllerTests {
    private let fixture = ControlRoomFixture()
    private let defaults = makeTestDefaults()
    private let forwarded = Counter()

    @MainActor final class Counter { var count = 0 }

    private func session(_ id: String, status: SessionStatus = .idle) -> ClaudeSession {
        ClaudeSession(id: id, cwd: "/p/Workdeck", status: status, since: fixedNow, lastEventAt: fixedNow)
    }

    /// Chats `names` run in tmux sessions of the same names; the window is open and tmux has been read.
    private func make(
        chats: [String: SessionStatus] = [:], grid: ControlRoomGrid? = nil, open: Bool = true
    ) async -> (ControlRoomGridController, ControlRoomController) {
        fixture.lists.claude = chats.keys.sorted().map { session($0, status: chats[$0] ?? .idle) }
        fixture.tmux.names = Dictionary(uniqueKeysWithValues: chats.keys.map { ($0, $0) })
        if let grid { ControlRoomGridStore(defaults: defaults).save(grid) }
        let room = fixture.makeController()
        let counter = forwarded
        let controller = ControlRoomGridController(
            controlRoom: room, store: ControlRoomGridStore(defaults: defaults), bringForward: { counter.count += 1 }
        )
        room.onOpenChange = { controller.windowOpenChanged($0) }
        if open {
            room.isOpen = true
            await room.settle()
        }
        return (controller, room)
    }

    private func stored() -> ControlRoomGrid { ControlRoomGridStore(defaults: defaults).load() }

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
        let saved = ControlRoomGrid(layout: .twoByTwo, slots: ["old", nil, nil, nil], pinned: [0])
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
        // Written by hand: the store drops automatic panes, so this is how one is there when the window opens.
        defaults.set("2x2", forKey: "controlRoom.grid.layout")
        defaults.set(["a", "b", "", "", "", ""], forKey: "controlRoom.grid.slots")
        defaults.set([0], forKey: "controlRoom.grid.pinned")
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle], open: false)
        room.isOpen = true
        await room.settle()
        #expect(controller.grid.pinned == [0] && controller.grid.session(in: 1) == "b")
        controller.place("b", in: 0)
        #expect(controller.grid.session(in: 0) == "b" && controller.grid.session(in: 1) == "a")
        #expect(controller.grid.isPinned(0) && !controller.grid.isPinned(1))
        #expect(stored().pinned == [0])
        #expect(stored().session(in: 0) == "b" && stored().session(in: 1) == nil)
        room.isOpen = false
    }

    @Test func countsAreOnScreenTotalAndWaitingOffScreen() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .waiting, "c": .idle])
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
        let (controller, room) = await make(chats: ["a": .idle, "b": .waiting])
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

    @Test func showPlacesAChatInTheFirstEmptyPane() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle])
        controller.place("a", in: 0)
        #expect(controller.show(session: "b", isNew: true))
        #expect(controller.grid.session(in: 1) == "b")
        #expect(controller.focusRequest == 1)
        #expect(stored().session(in: 1) == "b")
        #expect(forwarded.count == 1)
        room.isOpen = false
    }

    @Test func showOpensThePickerWhenTheGridIsFull() async {
        let names = ["a", "b", "c", "d", "e"]
        let (controller, room) = await make(chats: Dictionary(uniqueKeysWithValues: names.map { ($0, SessionStatus.idle) }))
        for (slot, name) in names.prefix(4).enumerated() { controller.place(name, in: slot) }
        controller.keyboardSlot = 3
        #expect(controller.show(session: "e", isNew: false))
        #expect(controller.pickerSlot == 3)
        #expect(controller.pickerPreselect == "e")
        #expect(forwarded.count == 1)
        controller.closePicker()
        #expect(controller.pickerPreselect == nil)
        room.isOpen = false
    }

    @Test func aNewChatWithAFullGridIsOnlyListed() async {
        let names = ["a", "b", "c", "d", "e"]
        let (controller, room) = await make(chats: Dictionary(uniqueKeysWithValues: names.map { ($0, SessionStatus.idle) }))
        for (slot, name) in names.prefix(4).enumerated() { controller.place(name, in: slot) }
        let before = controller.grid
        #expect(controller.show(session: "e", isNew: true))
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
    /// socket file is there.
    private func workdeckTmux(_ fake: FakeTmux, folder: URL) -> WorkdeckTmuxController {
        WorkdeckTmuxController(
            tmux: { fake.binary },
            starter: TmuxServerStarter(supportDirectory: folder.appending(path: "Support"), runner: NoServerStart(),
                                       environment: [:], isExecutable: { _ in false }),
            workdeck: URL(filePath: "/Applications/Workdeck.app/Contents/Helpers/workdeck"),
            launcher: FakeTerminalLauncher(),
            scripts: FakeScriptRunner(),
            scriptFolder: folder.appending(path: "Scripts"),
            call: fake.call,
            parentPID: { _ in nil },
            workspace: FakeWorkspace(),
            socket: folder.appending(path: "socket")
        )
    }

    /// The grid over a real `ControlRoomController` and the app's tmux controller over `fake`; chat `a` runs in the
    /// session `s1` (its pane's process), and the saved grid holds `s1` and `gone`.
    private func makeOverTmux(_ fake: FakeTmux, folder: URL) -> (ControlRoomGridController, ControlRoomController) {
        fake.panePIDs = ["s1": 100]
        fixture.lists.claude = [ClaudeSession(id: "a", cwd: "/p/Workdeck", status: .idle, since: fixedNow, pid: 100, lastEventAt: fixedNow)]
        ControlRoomGridStore(defaults: defaults).save(ControlRoomGrid(layout: .twoByTwo, slots: ["s1", "gone"], pinned: [0, 1]))
        let room = fixture.makeController(tmux: workdeckTmux(fake, folder: folder))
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
        #expect(controller.grid.session(in: 4) == nil)
        #expect(controller.grid.slots.filter { $0 == "e" }.count == 1)
        #expect(controller.focusRequest == 0)

        // With the visible panes full, the picker is offered instead and the hidden copy stays alone.
        controller.clear(0)
        controller.place("d", in: 0)
        controller.place("f", in: 3)
        controller.place("e", in: 4)
        #expect(controller.grid.firstEmptySlot == nil)
        #expect(controller.show(session: "e", isNew: false))
        #expect(controller.pickerPreselect == "e")
        #expect(controller.grid.slots.filter { $0 == "e" }.count == 1)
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

    /// R25: with no empty pane a chat takes the first pane whose chat ended; a detached pane, whose chat may still run,
    /// is not taken. A pane that leaves the screen, or the window's closing, forgets its client.
    @Test func showTakesTheFirstEndedPaneWhenNoneIsEmpty() async {
        let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "c": .idle, "d": .idle])
        for (slot, name) in ["a", "b", "c", "d"].enumerated() { controller.place(name, in: slot) }
        controller.clientEnded("c")
        controller.clientEnded("d")
        let before = controller.grid
        #expect(controller.show(session: "e", isNew: true))
        #expect(controller.grid == before, "a detached pane was taken")
        // d's chat leaves tmux: its pane has ended.
        fixture.lists.claude.removeAll { $0.id == "d" }
        fixture.tmux.names["d"] = nil
        room.receive([HookEvent(time: fixture.now, name: .sessionEnd, sessionID: "d")], from: .claudeCode)
        await room.settle()
        #expect(controller.isEnded("d"))
        #expect(controller.show(session: "e", isNew: true))
        #expect(controller.grid.session(in: 3) == "e")
        #expect(controller.focusRequest == 3)
        #expect(controller.endedClients == ["c"])
        // None ended now: Open falls back to the picker.
        #expect(controller.show(session: "f", isNew: false))
        #expect(controller.pickerSlot != nil && controller.pickerPreselect == "f")
        controller.closePicker()
        controller.clear(2)
        #expect(controller.endedClients.isEmpty)
        controller.clientEnded("a")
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
}

/// Starts no tmux server: the grid's tests only read.
private struct NoServerStart: ProgramRunning {
    func run(_ arguments: [String], environment: [String: String]) -> Int32? {
        nil
    }
}
