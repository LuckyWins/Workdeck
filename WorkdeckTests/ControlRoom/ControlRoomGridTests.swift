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
        #expect(ControlRoomGridLayout.twoByOne.id == "2x1")
        #expect(ControlRoomGridLayout.fixed == [.twoByOne, .oneAndTwo, .twoByTwo, .threeByTwo])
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

    @Test func brokenStoredSlotsLoadEmptyInTheirLayout() {
        let defaults = makeTestDefaults()
        defaults.set("3x2", forKey: "controlRoom.grid.layout")
        defaults.set(["a", "b"], forKey: "controlRoom.grid.slots")
        #expect(ControlRoomGridStore(defaults: defaults).load() == ControlRoomGrid(layout: .threeByTwo))
        defaults.removeObject(forKey: "controlRoom.grid.layout")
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

    // MARK: Sizes and own grids (pane sizes spec §1, §6)

    private static let uneven = ControlRoomGridShape(axis: .columns, lines: [
        .init(share: 0.6, panes: [0.7, 0.3]), .init(share: 0.4, panes: [0.5, 0.5]),
    ])!

    @Test func sizesAreKeptForEachLayout() {
        let defaults = makeTestDefaults()
        let store = ControlRoomGridStore(defaults: defaults)
        var twoByTwo = ControlRoomGridLayout.twoByTwo
        twoByTwo.shape = Self.uneven
        store.saveSizes(of: twoByTwo)
        store.save(ControlRoomGrid(layout: twoByTwo, slots: ["a"]))

        let next = ControlRoomGridStore(defaults: defaults)
        #expect(next.load() == ControlRoomGrid(layout: twoByTwo, slots: ["a"]))
        #expect(next.sized(.threeByTwo) == .threeByTwo)
        // Another layout's sizes leave these alone, and forgetting them gives equal panes.
        var twoByOne = ControlRoomGridLayout.twoByOne
        twoByOne.shape = ControlRoomGridShape(axis: .columns, lines: [.init(share: 0.2, panes: [1]), .init(share: 0.8, panes: [1])])!
        next.saveSizes(of: twoByOne)
        #expect(next.sized(.twoByOne) == twoByOne && next.sized(.twoByTwo) == twoByTwo)
        next.forgetSizes(of: "2x2")
        #expect(next.sized(.twoByOne) == twoByOne && next.sized(.twoByTwo) == .twoByTwo)
    }

    @Test func ownGridsComeBackInOrder() throws {
        let defaults = makeTestDefaults()
        let store = ControlRoomGridStore(defaults: defaults)
        let grids = [
            ControlRoomGridLayout.own(Self.uneven),
            .own(try #require(.equal(.rows, [1, 3]))),
            .own(try #require(.equal(.columns, [1, 2, 1]))),
        ]
        store.saveOwnGrids(grids)
        store.save(ControlRoomGrid(layout: grids[1], slots: ["a", nil, "b"], pinned: [1, 2]))
        #expect(ControlRoomGridStore(defaults: defaults).loadOwnGrids() == grids)
        #expect(ControlRoomGridStore(defaults: defaults).load() == ControlRoomGrid(layout: grids[1], slots: ["a", nil, "b"], pinned: [1, 2]))
    }

    enum Damage: CaseIterable { case unknownLayout, noLayout, sizesAreText, sumOfTwo, anotherCount, anotherAxis, fourthOwnGrid, ownGridIsText, shownOwnGridOfTwo }

    /// A bad entry costs only itself: the chats, the pins and the panes left empty load, and so do the sizes and the grids
    /// beside it.
    @Test(arguments: Damage.allCases) func damagedValuesLeaveTheChats(damage: Damage) throws {
        let defaults = makeTestDefaults()
        let store = ControlRoomGridStore(defaults: defaults)
        var twoByOne = ControlRoomGridLayout.twoByOne
        twoByOne.shape = ControlRoomGridShape(axis: .columns, lines: [.init(share: 0.2, panes: [1]), .init(share: 0.8, panes: [1])])!
        store.saveSizes(of: twoByOne)
        let own = try (0..<3).map { _ in ControlRoomGridLayout.own(try #require(.equal(.rows, [1, 3]))) }
        store.saveOwnGrids(own)
        let chats = ControlRoomGrid(layout: .twoByTwo, slots: ["a", nil, "b", nil, "e", nil], pinned: [1, 2, 4])
        store.save(chats)

        let keys = (layout: "controlRoom.grid.layout", sizes: "controlRoom.grid.sizes", own: "controlRoom.grid.own")
        func form(_ axis: String, _ shares: [Double], _ panes: [[Double]]) -> [String: Any] {
            ["axis": axis, "lines": zip(shares, panes).map { ["share": $0, "panes": $1] as [String: Any] }]
        }
        func setSizes(_ value: Any) {
            var sizes = defaults.dictionary(forKey: keys.sizes) ?? [:]
            sizes["2x2"] = value
            defaults.set(sizes, forKey: keys.sizes)
        }
        var entries = defaults.array(forKey: keys.own) ?? []
        var ownLeft = own
        switch damage {
        case .unknownLayout: defaults.set("own-gone", forKey: keys.layout)
        case .noLayout: defaults.removeObject(forKey: keys.layout)
        case .sizesAreText: setSizes("wide")
        case .sumOfTwo: setSizes(form("columns", [1, 1], [[0.5, 0.5], [0.5, 0.5]]))
        case .anotherCount: setSizes(form("columns", [0.4, 0.6], [[1], [0.5, 0.5]]))
        case .anotherAxis: setSizes(form("rows", [0.4, 0.6], [[0.5, 0.5], [0.5, 0.5]]))
        case .fourthOwnGrid:
            entries.append(form("rows", [1], [[0.5, 0.5]]).merging(["id": "own-fourth"]) { $1 })
            defaults.set(entries, forKey: keys.own)
            defaults.set("own-fourth", forKey: keys.layout)
        case .ownGridIsText:
            entries = ["grid"] + entries.dropFirst()
            defaults.set(entries, forKey: keys.own)
            ownLeft.removeFirst()
        case .shownOwnGridOfTwo:
            entries[0] = form("rows", [1, 1], [[1], [0.2, 0.3, 0.5]]).merging(["id": own[0].id]) { $1 }
            defaults.set(entries, forKey: keys.own)
            defaults.set(own[0].id, forKey: keys.layout)
            ownLeft.removeFirst()
        }
        let next = ControlRoomGridStore(defaults: defaults)
        #expect(next.load() == chats)
        #expect(next.sized(.twoByOne) == twoByOne)
        #expect(next.loadOwnGrids() == ownLeft)
    }

    /// Everything the sizes hold in the wrong form altogether.
    @Test func sizesAndOwnGridsOfAnotherKindAreLeftOut() {
        let defaults = makeTestDefaults()
        let store = ControlRoomGridStore(defaults: defaults)
        let chats = ControlRoomGrid(layout: .twoByOne, slots: ["a", "b"], pinned: [0])
        store.save(chats)
        defaults.set("sizes", forKey: "controlRoom.grid.sizes")
        defaults.set(["id": "own-x"], forKey: "controlRoom.grid.own")
        #expect(store.load() == chats && store.loadOwnGrids().isEmpty)
        var sized = ControlRoomGridLayout.twoByTwo
        sized.shape = Self.uneven
        store.saveSizes(of: sized)
        #expect(store.sized(.twoByTwo) == sized)
    }

    /// An entry that names a fixed layout, or one already there, is no grid of the user's own.
    @Test func anOwnGridNeedsAnIdentifierOfItsOwn() throws {
        let defaults = makeTestDefaults()
        let store = ControlRoomGridStore(defaults: defaults)
        store.saveOwnGrids([.own(Self.uneven)])
        let entry = try #require(defaults.array(forKey: "controlRoom.grid.own")?.first as? [String: Any])
        let first = store.loadOwnGrids()
        #expect(first.count == 1)
        defaults.set([entry, entry, entry.merging(["id": "3x2"]) { $1 }], forKey: "controlRoom.grid.own")
        #expect(store.loadOwnGrids() == first)
    }

    @Test func onlyNumbersAndIdentifiersAreStored() throws {
        let defaults = makeTestDefaults()
        let store = ControlRoomGridStore(defaults: defaults)
        let own = ControlRoomGridLayout.own(Self.uneven)
        store.saveOwnGrids([own])
        store.saveSizes(of: own)
        store.save(ControlRoomGrid(layout: own, slots: ["a"]))
        func texts(_ value: Any) -> [String] {
            switch value {
            case let text as String: [text]
            case let list as [Any]: list.flatMap(texts)
            case let fields as [String: Any]: fields.keys + fields.values.flatMap(texts)
            default: value is NSNumber ? [] : ["\(type(of: value))"]
            }
        }
        let sizes = try #require(defaults.object(forKey: "controlRoom.grid.sizes"))
        let grids = try #require(defaults.object(forKey: "controlRoom.grid.own"))
        #expect(Set(texts(sizes)) == [own.id, "axis", "columns", "lines", "share", "panes"])
        #expect(Set(texts(grids)) == [own.id, "id", "axis", "columns", "lines", "share", "panes"])
        #expect(defaults.string(forKey: "controlRoom.grid.layout") == own.id)
    }
}
