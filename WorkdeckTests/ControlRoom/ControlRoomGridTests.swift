import Foundation
import Testing
@testable import Workdeck

@MainActor
struct ControlRoomGridTests {
    private func grid(_ layout: ControlRoomGridLayout, _ names: [String]) -> ControlRoomGrid {
        var grid = ControlRoomGrid()
        grid.layout = layout
        for (index, name) in names.enumerated() {
            grid.place(name, in: index)
        }
        return grid
    }

    @Test func twoByOneHasTwoSlotsAndComesFirst() {
        #expect(ControlRoomGridLayout.twoByOne.slotCount == 2)
        #expect(ControlRoomGridLayout.twoByOne.label == "2×1")
        #expect(ControlRoomGridLayout.twoByOne.rawValue == "2x1")
        #expect(ControlRoomGridLayout.allCases == [.twoByOne, .oneAndTwo, .twoByTwo, .threeByTwo])
        #expect(ControlRoomGrid().layout == .twoByTwo)
    }

    @Test func pinsBelongToSlotsAndPlacingLeavesThemAlone() {
        var grid = ControlRoomGrid(layout: .twoByTwo, slots: ["a", "b"], pinned: [0, 9])
        #expect(grid.pinned == [0])
        grid.place("b", in: 0)
        #expect(grid.session(in: 0) == "b" && grid.session(in: 1) == "a")
        #expect(grid.isPinned(0) && !grid.isPinned(1))
        #expect(grid.automaticSlots == [1, 2, 3])
    }

    @Test func keepOnlyUnpinsTheSlotsItEmpties() {
        var grid = ControlRoomGrid(layout: .twoByTwo, slots: ["a", "gone", nil], pinned: [0, 1, 2])
        grid.keepOnly(["a"])
        #expect(grid.session(in: 1) == nil)
        #expect(grid.pinned == [0, 2])
    }

    @Test func aSmallerLayoutForgetsHiddenAutomaticPanesOnly() {
        var grid = ControlRoomGrid(layout: .threeByTwo, slots: ["a", "b", "c", "d", "e", "f"], pinned: [4])
        grid.layout = .twoByOne
        grid.forgetHiddenAutomatic()
        #expect(grid.slots == ["a", "b", nil, nil, "e", nil])
    }

    /// An automatic pane's chat is stored in its place too, and the pane stays automatic.
    @Test func everyPanesChatIsStored() {
        let defaults = makeTestDefaults()
        let store = ControlRoomGridStore(defaults: defaults)
        let grid = ControlRoomGrid(layout: .twoByOne, slots: ["a", "b", nil], pinned: [0, 2])
        store.save(grid)
        #expect(defaults.stringArray(forKey: "controlRoom.grid.slots") == ["a", "b", "", "", "", ""])
        #expect(defaults.array(forKey: "controlRoom.grid.pinned") as? [Int] == [0, 2])
        #expect(store.load() == grid)
    }

    @Test func aGridSavedBeforePinsLoadsPinned() {
        let defaults = makeTestDefaults()
        defaults.set("2x2", forKey: "controlRoom.grid.layout")
        defaults.set(["a", "", "b", "", "", ""], forKey: "controlRoom.grid.slots")
        #expect(ControlRoomGridStore(defaults: defaults).load().pinned == [0, 2])
    }

    @Test func aGridSavedBeforePinsLeavesADuplicatesPaneEmptyAndUnpinned() {
        let defaults = makeTestDefaults()
        defaults.set("2x2", forKey: "controlRoom.grid.layout")
        defaults.set(["a", "a", "", "b", "", ""], forKey: "controlRoom.grid.slots")
        let grid = ControlRoomGridStore(defaults: defaults).load()
        #expect(grid.slots == ["a", nil, nil, "b", nil, nil])
        #expect(grid.pinned == [0, 3])
    }

    @Test func theChatPanelsStateIsKept() {
        let store = ControlRoomGridStore(defaults: makeTestDefaults())
        #expect(store.loadChatPanelHidden() == false)
        store.saveChatPanelHidden(true)
        #expect(store.loadChatPanelHidden())
    }

    @Test func theChatPanelsWidthIsKept() {
        let store = ControlRoomGridStore(defaults: makeTestDefaults())
        #expect(store.loadChatPanelWidth() == 368)
        store.saveChatPanelWidth(520)
        #expect(store.loadChatPanelWidth() == 520)
    }

    @Test func aStoredWidthIsClamped() {
        let defaults = makeTestDefaults()
        let store = ControlRoomGridStore(defaults: defaults)
        for (stored, read) in [(-5.0, 368.0), (10_000, 640), (.nan, 368), (.infinity, 368)] as [(Double, CGFloat)] {
            defaults.set(stored, forKey: "controlRoom.chatPanelWidth")
            #expect(store.loadChatPanelWidth() == read, "stored \(stored)")
        }
        defaults.set("wide", forKey: "controlRoom.chatPanelWidth")
        #expect(store.loadChatPanelWidth() == 368)
        store.saveChatPanelWidth(900)
        #expect(store.loadChatPanelWidth() == 640)
    }

    @Test func theShownWidthLeavesTheGridItsRoom() {
        typealias W = ControlRoomChatPanelWidth
        #expect(W.listAndGrid == ControlRoomWindow.railBelow - ControlRoomWindow.feedWidth)
        #expect(W.room(windowWidth: 1600) == 640)
        #expect(W.room(windowWidth: 1402) == 640)
        #expect(W.room(windowWidth: 1300) == 538)
        #expect(W.room(windowWidth: 1130) == 368)
        #expect(W.room(windowWidth: 940) == 368)
        #expect(W.shown(stored: 640, room: 538) == 538)
        #expect(W.shown(stored: 400, room: 640) == 400)
        #expect(W.shown(stored: 100, room: 640) == 368)
        #expect(W.shown(stored: .nan, room: 640) == 368)
    }

    @Test func aDragStartsFromTheShownWidth() {
        typealias W = ControlRoomChatPanelWidth
        #expect(W.dragged(from: 368, stored: 368, by: -100, room: 640) == 468)
        #expect(W.dragged(from: 368, stored: 368, by: -400, room: 640) == 640)
        #expect(W.dragged(from: 500, stored: 500, by: 300, room: 640) == 368)
        // A narrow window caps the drag where the shown width is capped; narrowing from there is stored.
        #expect(W.dragged(from: 438, stored: 640, by: 20, room: 438) == 418)
    }

    @Test func aDragAtTheWindowsEdgeKeepsTheStoredWidth() {
        typealias W = ControlRoomChatPanelWidth
        // 1200 pt: the panel shows 438 of a stored 640; a drag to the left stops at 438 and keeps 640 for a wider window.
        #expect(W.dragged(from: 438, stored: 640, by: -100, room: 438) == 640)
        // Under 1130 pt any press, a jitter included, keeps it too.
        #expect(W.dragged(from: 368, stored: 640, by: -1, room: 368) == 640)
        #expect(W.dragged(from: 368, stored: 640, by: 1, room: 368) == 640)
        // A stored width under the room is not raised by reaching it.
        #expect(W.dragged(from: 400, stored: 400, by: -300, room: 538) == 538)
    }

    @Test func aListDragStaysWithinItsWidths() {
        typealias L = ControlRoomListBorder
        #expect(L.dragged(from: 270, by: 60) == 330)
        #expect(L.dragged(from: 270, by: 400) == 420)
        #expect(L.dragged(from: 270, by: -200) == 220)
    }

    @Test func layoutsHaveTheirSlotsAndLabels() {
        #expect(ControlRoomGridLayout.twoByTwo.slotCount == 4)
        #expect(ControlRoomGridLayout.oneAndTwo.slotCount == 3)
        #expect(ControlRoomGridLayout.threeByTwo.slotCount == 6)
        #expect(ControlRoomGridLayout.twoByTwo.label == "2×2")
        #expect(ControlRoomGridLayout.oneAndTwo.label == "1 + 2")
        #expect(ControlRoomGridLayout.threeByTwo.label == "3×2")
    }

    @Test func placingAChatOnScreenSwapsTheTwo() {
        var grid = grid(.twoByTwo, ["a", "b"])
        grid.place("a", in: 1)
        #expect(grid.session(in: 0) == "b")
        #expect(grid.session(in: 1) == "a")
    }

    @Test func placingIntoAnEmptySlotMovesTheChat() {
        var grid = grid(.twoByTwo, ["a"])
        grid.place("a", in: 2)
        #expect(grid.session(in: 0) == nil)
        #expect(grid.session(in: 2) == "a")
    }

    @Test func placingIntoItsOwnSlotChangesNothing() {
        var grid = grid(.twoByTwo, ["a", "b"])
        let before = grid
        grid.place("a", in: 0)
        #expect(grid == before)
    }

    @Test func aSlotOutOfRangeIsIgnored() {
        var grid = grid(.twoByTwo, ["a"])
        let before = grid
        grid.place("b", in: 6)
        grid.place("b", in: -1)
        grid.clear(9)
        #expect(grid == before)
        #expect(grid.session(in: 6) == nil)
    }

    @Test func aSmallerLayoutRemembersTheOthersPlaces() {
        var grid = grid(.threeByTwo, ["a", "b", "c", "d", "e", "f"])
        grid.layout = .twoByTwo
        #expect(grid.onScreen == ["a", "b", "c", "d"])
        #expect(grid.slot(of: "e") == nil)
        grid.layout = .threeByTwo
        #expect(grid.session(in: 4) == "e")
    }

    @Test func placingARememberedChatTakesItOffItsHiddenSlot() {
        var grid = grid(.threeByTwo, ["a", "b", "c", "d", "e"])
        grid.layout = .twoByTwo
        grid.place("e", in: 0)
        #expect(grid.session(in: 4) == "a")
        #expect(grid.session(in: 0) == "e")
        #expect(grid.slot(of: "e") == 0)
    }

    @Test func placingANewChatReplacesWhatWasThere() {
        var grid = grid(.twoByTwo, ["a", "b"])
        grid.place("x", in: 0)
        #expect(grid.onScreen == ["x", "b"])
    }

    @Test func aNewGridHasNothingOnScreen() {
        #expect(ControlRoomGrid().onScreen.isEmpty)
    }

    @Test func keepOnlyEmptiesGoneSessions() {
        var grid = grid(.threeByTwo, ["a", "b", "c", "d", "e", "f"])
        grid.keepOnly(["a", "e"])
        #expect(grid.slots == ["a", nil, nil, nil, "e", nil])
    }

    @Test func theGridRoundTripsThroughDefaults() {
        let defaults = makeTestDefaults()
        let store = ControlRoomGridStore(defaults: defaults)
        #expect(store.load() == ControlRoomGrid())
        var saved = grid(.oneAndTwo, ["a", "b"])
        saved.place("z", in: 5)
        for slot in [0, 1, 5] { saved.setPinned(true, slot) }
        store.save(saved)
        #expect(ControlRoomGridStore(defaults: defaults).load() == saved)
    }

    @Test func brokenStoredValuesLoadTheDefaultGrid() {
        let defaults = makeTestDefaults()
        defaults.set("3x2", forKey: "controlRoom.grid.layout")
        defaults.set(["a", "b"], forKey: "controlRoom.grid.slots")
        #expect(ControlRoomGridStore(defaults: defaults).load() == ControlRoomGrid())
        defaults.set("4x4", forKey: "controlRoom.grid.layout")
        defaults.set(["a", "", "", "", "", ""], forKey: "controlRoom.grid.slots")
        #expect(ControlRoomGridStore(defaults: defaults).load() == ControlRoomGrid())
    }

    @Test func duplicateStoredNamesKeepTheFirst() {
        let defaults = makeTestDefaults()
        defaults.set("2x2", forKey: "controlRoom.grid.layout")
        defaults.set(["a", "a", "", "b", "", "a"], forKey: "controlRoom.grid.slots")
        #expect(ControlRoomGridStore(defaults: defaults).load().slots == ["a", nil, nil, "b", nil, nil])
    }

    @Test func aWrongSlotCountIsPaddedOrCut() {
        #expect(ControlRoomGrid(slots: ["a"]).slots == ["a", nil, nil, nil, nil, nil])
        let long = (0..<8).map { Optional("s\($0)") }
        #expect(ControlRoomGrid(slots: long).slots == Array(long.prefix(6)))
    }

    @Test func anEmptyNameIsNotPlaced() {
        var grid = grid(.twoByTwo, ["a"])
        let before = grid
        grid.place("", in: 0)
        grid.place("", in: 1)
        #expect(grid == before)
    }

    /// A chat moved from a pinned pane into an empty one leaves its old pane automatic: the pin was the chat's, and a
    /// pinned empty pane is one the user left empty. A swap of two chats leaves both pins.
    @Test func aMoveIntoAnEmptyPaneLeavesTheOldPaneAutomatic() {
        var grid = ControlRoomGrid(layout: .twoByTwo, slots: ["a", nil, "b"], pinned: [0, 1, 2])
        grid.place("a", in: 1)
        #expect(grid.session(in: 0) == nil && !grid.isPinned(0))
        #expect(grid.session(in: 1) == "a" && grid.isPinned(1))
        grid.place("b", in: 1)
        #expect(grid.session(in: 1) == "b" && grid.session(in: 2) == "a")
        #expect(grid.isPinned(1) && grid.isPinned(2))
    }

    /// A repeated name leaves its pane empty and unpinned; a pane given no name and pinned is one left empty.
    @Test func aRepeatedNameLeavesItsPaneEmptyAndUnpinned() {
        let grid = ControlRoomGrid(layout: .twoByTwo, slots: ["a", "a", nil], pinned: [0, 1, 2])
        #expect(grid.slots.prefix(3) == ["a", nil, nil])
        #expect(grid.pinned == [0, 2])
    }

    /// The grid Control Room had on 2026-12-18: every pane pinned and stored empty by a Workdeck that did not tell a pane
    /// left empty from one whose chat had gone. Those pins are dropped, so the panes fill again; a pinned chat keeps its
    /// pin until tmux is read.
    @Test func pinsAnOlderWorkdeckStoredEmptyLoadAutomatic() {
        let defaults = makeTestDefaults()
        defaults.set("2x1", forKey: "controlRoom.grid.layout")
        defaults.set(["", "", "", "", "", ""], forKey: "controlRoom.grid.slots")
        defaults.set([0, 1, 2], forKey: "controlRoom.grid.pinned")
        let grid = ControlRoomGridStore(defaults: defaults).load()
        #expect(grid.pinned.isEmpty)
        #expect(grid.automaticSlots == [0, 1])
        defaults.set(["a", "", "", "", "", ""], forKey: "controlRoom.grid.slots")
        #expect(ControlRoomGridStore(defaults: defaults).load().pinned == [0])
    }

    /// "Leave pane N empty" is stored as such and comes back after a restart.
    @Test func aPaneLeftEmptyStaysKeptEmpty() {
        let defaults = makeTestDefaults()
        let store = ControlRoomGridStore(defaults: defaults)
        let grid = ControlRoomGrid(layout: .twoByTwo, slots: ["a", nil, "b"], pinned: [0, 1])
        store.save(grid)
        #expect(defaults.array(forKey: "controlRoom.grid.keptEmpty") as? [Int] == [1])
        #expect(store.load() == grid)
    }
}
