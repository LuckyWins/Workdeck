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

    @Test func firstEmptySlotIsVisibleOnly() {
        var grid = grid(.twoByTwo, ["a", "b", "c"])
        #expect(grid.firstEmptySlot == 3)
        grid.place("d", in: 3)
        grid.place("e", in: 5)
        #expect(grid.firstEmptySlot == nil)
        grid.layout = .threeByTwo
        #expect(grid.firstEmptySlot == 4)
        #expect(ControlRoomGrid().firstEmptySlot == 0)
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
}
