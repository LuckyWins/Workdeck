import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Workdeck

/// The card that builds a grid (pane sizes spec §6, artboard 0V) in Control Room's window: its keys, its buttons and the
/// borders dragged in it. What they do to the grid is `OwnGridModelTests`'. One test at a time, as every card's.
@MainActor
@Suite(.serialized)
struct ControlRoomOwnGridCardTests {
    private typealias Views = ControlRoomGridViewsTests
    private typealias Cards = ControlRoomNewChatCardTests
    private typealias Shape = ControlRoomGridShape
    private let defaults = makeTestDefaults()

    // MARK: Saving

    /// The keys that build it reach no pane, and the pane that had the keyboard has it again.
    @Test func returnSavesAndShowsTheGrid() async throws {
        try await showWindow { window, _, grid in
            let review = try #require(Views.terminal(in: window, slot: 0, grid: grid))
            Views.click(review, in: window)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            await Views.expectSoon("the echoing client did not start") { Views.screen(of: review).contains("ready") }
            let model = try await open(grid, in: window)
            #expect(model.shape == grid.grid.layout.shape && !model.isEditing && Cards.stop("Delete", in: window) == nil)
            for key in ["a", "1", " "] { Cards.type(Character(key), in: window) }
            Views.press("1", characters: "¡", modifiers: .option, keyCode: UInt16(kVK_ANSI_1), in: window)
            try Cards.press("One column more", in: window)
            try Cards.press("Column 1, one pane less", in: window)
            #expect(model.shape.counts == [1, 2, 1] && grid.grid.layout == .twoByTwo && grid.ownGrids.isEmpty)
            Cards.return(in: window)
            #expect(grid.dialogs.open == nil && grid.ownGrids.count == 1)
            #expect(grid.grid.layout == grid.ownGrids.first && grid.grid.layout.shape == model.shape)
            await Views.expectSoon("the pane did not get the keyboard back") { grid.keyboardSlot == 0 && window.firstResponder === review }
            #expect(!Views.screen(of: review).contains("<"), "a key reached the pane under the card")
            await Views.expectSoon { Views.shownCard(in: window) == nil }
        }
    }

    /// The card's own Save: the pane with the keyboard goes, and the list gets it. (Closed before it saved, the card would
    /// give it to that pane.)
    @Test func savingWithoutTheKeyboardsPaneGivesItToTheList() async throws {
        let chats = ["a", "b", "c", "d", "e"]
        try await showWindow(chats: chats, layout: .threeByTwo) { window, _, grid in
            let last = try #require(Views.terminal(in: window, slot: 4, grid: grid))
            Views.click(last, in: window)
            await Views.expectSoon { grid.keyboardSlot == 4 }
            let model = try await open(grid, in: window)
            try Cards.press("Column 1, one pane less", in: window)
            try Cards.press("Column 2, one pane less", in: window)
            #expect(model.shape.paneCount == 4 && model.note == "4 of 6 panes · 1 chat leaves the screen and keeps running")
            Cards.return(in: window)
            #expect(grid.grid.onScreen == Array(chats.dropLast()) && grid.keyboardSlot == nil && grid.focusRequest == nil)
            let list = try #require(window.contentView.flatMap { Views.views(NSTableView.self, in: $0).first }, "no list")
            await Views.expectSoon("no one has the keyboard") { window.firstResponder === list }
        }
    }

    @Test func escAndCancelChangeNothing() async throws {
        try await showWindow { window, _, grid in
            let before = grid.grid
            for byKey in [true, false] {
                try await open(grid, in: window)
                try Cards.press("One column more", in: window)
                if byKey {
                    Cards.escape(in: window)
                } else {
                    Views.click(at: try #require(Views.closeCardButton(["Save", "Cancel"], index: 1, in: window)), in: window)
                }
                await Views.expectSoon("it stayed open") { grid.dialogs.open == nil && Views.shownCard(in: window) == nil }
                #expect(grid.grid == before && grid.ownGrids.isEmpty)
            }
        }
    }

    /// Edit… starts from the sizes it is shown with, and Save sets them; Delete is there only then.
    @Test func editingSavesInItsPlaceAndDeletes() async throws {
        try await showWindow { window, _, grid in
            let saved = try #require(Shape.equal(.rows, [1, 3]))
            grid.saveOwnGrid(saved, replacing: nil)
            let id = grid.grid.layout.id
            let dragged = try #require(Shape(axis: .rows, lines: [.init(share: 0.6, panes: [1]), .init(share: 0.4, panes: [0.3, 0.3, 0.4])]))
            grid.resize(to: dragged, of: id)
            grid.setLayout(.twoByTwo)
            var model = try await open(grid, editing: id, in: window)
            #expect(model.shape == dragged && model.isEditing)
            try Cards.press("Row 2, one pane less", in: window)
            Cards.return(in: window)
            #expect(grid.ownGrids.map(\.id) == [id] && grid.grid.layout == grid.ownGrids[0] && grid.grid.layout.shape == model.shape)
            await Views.expectSoon { Views.shownCard(in: window) == nil }

            model = try await open(grid, editing: id, in: window)
            #expect(model.shape == grid.grid.layout.shape)
            Views.click(at: try #require(Views.closeCardButton(["Save", "Cancel", "Delete"], index: 2, in: window)), in: window)
            await Views.expectSoon("Delete did nothing") { grid.dialogs.open == nil }
            #expect(grid.ownGrids.isEmpty && grid.grid.layout == .twoByTwo)
        }
    }

    @Test func itOpensOverNoOtherCardAndForNoFourthGrid() async throws {
        try await showWindow { window, _, grid in
            #expect(!grid.openOwnGrid(editing: "own-gone") && !grid.openOwnGrid(editing: "2x2") && grid.dialogs.open == nil)
            try #require(grid.dialogs.show(.welcome(WelcomeModel())))
            #expect(!grid.openOwnGrid(editing: nil))
            guard case .welcome = grid.dialogs.open else { return #expect(Bool(false), "it took the other card's place") }
            grid.dialogs.close()
            for _ in 0..<3 { grid.saveOwnGrid(try #require(.equal(.columns, [1, 1, 1])), replacing: nil) }
            #expect(!grid.openOwnGrid(editing: nil) && grid.dialogs.open == nil)
            #expect(grid.openOwnGrid(editing: grid.ownGrids[1].id))
        }
    }

    /// A click beside it cancels, but not once a grid was begun.
    @Test func aClickOnTheDimKeepsWhatWasBuilt() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            let card = try #require(Views.shownCardFrame(in: window))
            let beside = CGPoint(x: card.minX - 12, y: card.midY)
            model.addLine()
            Views.click(at: beside, in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(grid.dialogs.open != nil)
            model.takePane(from: 2)
            #expect(!model.isChanged)
            Views.click(at: beside, in: window)
            await Views.expectSoon("the dim did not cancel") { grid.dialogs.open == nil }
        }
    }

    /// ⌘N does nothing over it, and a question about a chat waits until it is done: it shows then, or goes with a pane the
    /// new grid has not.
    @Test func newChatAndAQuestionWaitForTheCard() async throws {
        try await showWindow(chats: ["a", "b", "c", "d"]) { window, _, grid in
            let chat = NewChatFixture()
            grid.newChatSources = { chat.sources }
            for saves in [false, true] {
                let model = try await open(grid, in: window)
                Cards.commandN(in: window)
                guard case let .ownGrid(shown) = grid.dialogs.open, shown === model else {
                    Issue.record("⌘N took its place")
                    return
                }
                await grid.close(3, session: "d")
                #expect(grid.closeConfirmation?.slot == 3 && !grid.showsCloseCard)
                if saves {
                    try Cards.press("Column 2, one pane less", in: window)
                    Cards.return(in: window)
                    #expect(!grid.showsCard && grid.closeConfirmation == nil && grid.grid.onScreen == ["a", "b", "c"])
                } else {
                    Cards.escape(in: window)
                    #expect(grid.dialogs.open == nil && grid.showsCloseCard)
                    grid.answerCloseCard(.cancel)
                    #expect(!grid.showsCard)
                }
                await Views.expectSoon { Views.shownCard(in: window) == nil }
            }
        }
    }

    // MARK: Building

    /// Clicks go where the buttons are drawn: under the columns, beside the rows. A dim one takes none.
    @Test func theButtonsTakeClicks() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            @MainActor func click(_ name: String) async throws {
                let stop = try #require(Cards.stop(name, in: window), "no \(name)")
                let before = model.shape
                Views.click(at: Self.frame(stop, in: window).center, in: window)
                await ControlRoomHosting.poll(timeout: .milliseconds(stop.isEnabled ? 1000 : 150)) { model.shape != before }
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            }
            try await click("Column 2, one pane less")
            #expect(model.shape.counts == [2, 1])
            try await click("One column more")
            #expect(model.shape.counts == [2, 1, 1])
            try await click("Column 3, one pane more")
            #expect(model.shape.counts == [2, 1, 2])
            try await click("Rows")
            #expect(model.shape == .equal(.rows, [2, 1, 2]))
            try await click("One row more")
            #expect(model.shape.counts == [2, 1, 2], "a fourth row")
            try await click("Row 2, one pane less")
            try await click("Row 2, one pane more")
            #expect(model.shape.counts == [2, 3])
            #expect(grid.grid.layout == .twoByTwo)
        }
    }

    /// Tab goes through every button in the order they are drawn, and VoiceOver reads each by its column.
    @Test func tabReachesEveryControl() async throws {
        try await showWindow { window, _, grid in
            grid.saveOwnGrid(try #require(.equal(.columns, [1, 2])), replacing: nil)
            try await open(grid, editing: grid.grid.layout.id, in: window)
            var names: [String] = []
            for _ in 0..<9 {
                Cards.tab(in: window)
                let stop = try #require(window.firstResponder as? ControlRoomCardStop.Stop, "\(String(describing: window.firstResponder)) after \(names)")
                names.append(stop.accessibilityLabel() ?? "")
            }
            #expect(Set(names.prefix(8)) == [
                "Columns", "Rows", "Column 1, one pane less", "Column 1, one pane more", "Column 2, one pane less", "Column 2, one pane more",
                "One column more", "Delete",
            ], "\(names)")
            #expect(names[0] == "Columns" && names[1] == "Rows" && names[7] == "Delete" && names[8] == "Columns", "\(names)")
            #expect(Cards.stop("Columns", in: window)?.accessibilityValue() as? Int == 1 && Cards.stop("Rows", in: window)?.accessibilityValue() as? Int == 0)
            // Space presses it.
            Cards.tab(in: window)
            Cards.type(" ", in: window)
            await Views.expectSoon("Space did not turn it") { Cards.stop("Row 2, one pane more", in: window) != nil }
            #expect(Cards.stop("Column 1", in: window) == nil)
        }
    }

    /// 2×2 at 0.7 and 0.3 with no room for a third column: the card draws three equal ones, and Save keeps those. Shares
    /// someone set in the card, and those of a grid that is edited, stay.
    @Test func aNewGridSavesTheEqualColumnsItShows() async throws {
        let dragged = try #require(ControlRoomGridShape(axis: .columns, lines: [
            .init(share: 0.7, panes: [0.6, 0.4]), .init(share: 0.3, panes: [0.5, 0.5]),
        ]))
        @MainActor func shares(_ model: OwnGridModel) -> [Int] { model.shape.lines.map { Int(($0.share * 100).rounded()) } }
        @MainActor func add(in window: NSWindow) async throws {
            try Cards.press("One column more", in: window)
            await Views.expectSoon { Cards.stop("Column 3, one pane less", in: window) != nil }
        }
        try await showWindow { window, _, grid in
            grid.resize(to: dragged, of: "2x2")
            let new = try await open(grid, in: window)
            try requireThird(grid, false)
            try await add(in: window)
            #expect(shares(new) == [33, 33, 33])
            #expect(new.shape.lines.map(\.panes) == [[0.6, 0.4], [0.5, 0.5], [1]])
            grid.dialogs.close()

            // Dragged in the card first.
            let here = try await open(grid, in: window)
            here.resize(to: try #require(ControlRoomGridShape(axis: .columns, lines: [
                .init(share: 0.6, panes: [0.6, 0.4]), .init(share: 0.4, panes: [0.5, 0.5]),
            ])))
            try await add(in: window)
            #expect(shares(here) == [40, 27, 33])
            grid.dialogs.close()

            // A border inside a column says nothing of the columns' widths.
            let inside = try await open(grid, in: window)
            inside.resize(to: try #require(ControlRoomGridShape(axis: .columns, lines: [
                .init(share: 0.7, panes: [0.5, 0.5]), .init(share: 0.3, panes: [0.5, 0.5]),
            ])))
            try await add(in: window)
            #expect(shares(inside) == [33, 33, 33])
            grid.dialogs.close()

            try #require(grid.saveOwnGrid(dragged, replacing: nil))
            let edited = try await open(grid, editing: grid.grid.layout.id, in: window)
            try await add(in: window)
            #expect(shares(edited) == [47, 20, 33])
        }
        // With the room for a third it is drawn in proportion, and saved so.
        try await showWindow(size: CGSize(width: 1900, height: 900)) { window, _, grid in
            grid.resize(to: dragged, of: "2x2")
            let model = try await open(grid, in: window)
            try requireThird(grid, true)
            try await add(in: window)
            #expect(shares(model) == [47, 20, 33])
        }
    }

    private func requireThird(_ grid: ControlRoomGridController, _ fits: Bool) throws {
        let three = try #require(ControlRoomGridShape.equal(.columns, [2, 2, 1]))
        let bounds = CGRect(origin: .zero, size: grid.panesSize)
        try #require(three.canResize(lineBordersIn: bounds, smallest: ControlRoomPaneMetrics.smallestPane) == fits, "the grid is \(bounds.size)")
    }

    /// A column that goes takes its buttons along: the keyboard goes on to the last column's, so Tab goes on from there.
    @Test func theKeyboardStaysAtTheStepsWhenAColumnGoes() async throws {
        try await showWindow { window, _, grid in
            grid.saveOwnGrid(try #require(.equal(.columns, [2, 1, 1])), replacing: nil)
            let model = try await open(grid, in: window)
            @MainActor func focused() -> String? { (window.firstResponder as? ControlRoomCardStop.Stop)?.accessibilityLabel() }
            window.makeFirstResponder(Cards.stop("Column 3, one pane less", in: window))
            Cards.type(" ", in: window)
            #expect(model.shape.counts == [2, 1])
            await Views.expectSoon("the keyboard is at \(String(describing: window.firstResponder))") { focused() == "Column 2, one pane less" }
            Cards.tab(in: window)
            #expect(focused() == "Column 2, one pane more")
            // Down to two panes: no − is left to press, and + has it.
            window.makeFirstResponder(Cards.stop("Column 2, one pane less", in: window))
            Cards.type(" ", in: window)
            await Views.expectSoon("the keyboard is at \(String(describing: window.firstResponder))") { focused() == "Column 1, one pane more" }
            // A click takes no keyboard to them.
            model.addLine()
            await Views.expectSoon { Cards.stop("Column 2, one pane less", in: window) != nil }
            window.makeFirstResponder(Cards.stop("Columns", in: window))
            Views.click(at: Self.frame(try #require(Cards.stop("Column 2, one pane less", in: window)), in: window).center, in: window)
            await Views.expectSoon { model.shape.counts == [2] }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(focused() == "Columns")
        }
    }

    /// Borders and crossings are dragged in the drawing, down to the smallest pane of the window's grid.
    @Test func bordersAreDraggedInTheDrawing() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            let borders = try #require(Self.borders(in: window))
            let size = borders.bounds.size
            #expect(abs(size.width / size.height - grid.panesSize.width / grid.panesSize.height) < 0.01, "\(size) of \(grid.panesSize)")
            // The crossing in the middle, both ways at once.
            Self.drag(from: CGPoint(x: size.width / 2, y: size.height / 2), by: CGSize(width: 40, height: 30), in: borders)
            let moved = model.shape
            #expect(moved.lines[0].share > 0.55 && moved.lines.allSatisfy { $0.panes[0] > 0.55 }, "\(moved)")
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            // The first column as small as it goes: the window's grid shows it as wide as its smallest pane.
            let border = (size.width - Shape.spacing) * moved.lines[0].share + Shape.spacing / 2
            Self.drag(from: CGPoint(x: border, y: 20), by: CGSize(width: -size.width, height: 0), in: borders)
            let bounds = CGRect(origin: .zero, size: grid.panesSize)
            let width = model.shape.frames(in: bounds, smallest: .zero)[0].width
            let smallest = ControlRoomPaneMetrics.smallestPane.width
            #expect(width >= smallest - 1 && width < smallest * 1.03, "\(width) for \(smallest)")
            #expect(model.shape.lines[0].panes == moved.lines[0].panes)
            // Not the window's grid, and not kept.
            #expect(grid.grid.layout == .twoByTwo && defaults.object(forKey: "controlRoom.grid.sizes") == nil)
            Cards.return(in: window)
            #expect(grid.grid.layout.shape == model.shape)
        }
    }

    /// A wide grid is drawn wide, a tall one tall, as large as the artboard's box lets it.
    @Test func theDrawingHasTheGridsProportions() {
        typealias Metrics = ControlRoomOwnGridMetrics
        #expect(Metrics.drawing(of: CGSize(width: 1144, height: 736)) == CGSize(width: 572, height: 368))
        #expect(Metrics.drawing(of: CGSize(width: 1144, height: 368)) == CGSize(width: 572, height: 184))
        #expect(Metrics.drawing(of: CGSize(width: 736, height: 736)) == CGSize(width: 368, height: 368))
        // Not so narrow or low that the buttons have no room.
        #expect(Metrics.drawing(of: CGSize(width: 200, height: 736)) == CGSize(width: Metrics.least.width, height: 368))
        #expect(Metrics.drawing(of: CGSize(width: 2000, height: 200)) == CGSize(width: 572, height: Metrics.least.height))
        #expect(Metrics.drawing(of: .zero) == Metrics.box)
    }

    // MARK: For a look

    @Test(.enabled(if: ControlRoomHosting.renderFolder != nil)) func renderTheOwnGridCardForALook() async throws {
        let folder = try #require(ControlRoomHosting.renderFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let columns = try #require(Shape(axis: .columns, lines: [
            .init(share: 0.36, panes: [1]), .init(share: 0.36, panes: [0.62, 0.38]), .init(share: 0.28, panes: [1]),
        ]))
        let rows = try #require(Shape(axis: .rows, lines: [.init(share: 0.6, panes: [1]), .init(share: 0.4, panes: [0.5, 0.5])]))
        let looks: [(name: String, shape: Shape, size: CGSize, isNew: Bool)] = [
            ("columns", columns, CGSize(width: 1400, height: 900), true),
            ("rows", rows, CGSize(width: 1400, height: 900), false),
            ("six", ControlRoomGridLayout.threeByTwo.shape, CGSize(width: 1400, height: 900), true),
            ("three-rows", try #require(.equal(.rows, [1, 3, 2])), CGSize(width: 1600, height: 620), true),
            ("small", try #require(.equal(.columns, [1, 1, 1, 1])), CGSize(width: 940, height: 700), false),
        ]
        for dark in [true, false] {
            for look in looks {
                try await showWindow(chats: ["a", "b", "c", "d"], size: look.size, dark: dark) { window, _, grid in
                    if !look.isNew { grid.saveOwnGrid(look.shape, replacing: nil) }
                    let model = try await open(grid, editing: look.isNew ? nil : grid.grid.layout.id, in: window)
                    if look.isNew {
                        while model.shape.lines.count > 1 { model.takePane(from: 0) }
                        model.turn(look.shape.axis)
                        for _ in look.shape.lines.dropFirst() { model.addLine() }
                        for (line, count) in look.shape.counts.enumerated() {
                            while model.shape.counts[line] > count { model.takePane(from: line) }
                            while model.shape.counts[line] < count { model.addPane(to: line) }
                        }
                        model.resize(to: look.shape)
                    }
                    await ControlRoomHosting.poll(timeout: .milliseconds(500)) { false }
                    let rep = try ControlRoomComposerViewTests.snapshot(window)
                    try #require(rep.representation(using: .png, properties: [:]))
                        .write(to: folder.appending(path: "own-grid-\(look.name)-\(dark ? "dark" : "light").png"))
                }
            }
        }
    }

    // MARK: Helpers

    /// Control Room's window with working chats in the first panes of `layout`, every other one empty and pinned, and the
    /// echoing client in them.
    private func showWindow(
        chats: [String] = ["review"], layout: ControlRoomGridLayout = .twoByTwo, size: CGSize = CGSize(width: 1400, height: 900), dark: Bool = true,
        _ body: (NSWindow, ControlRoomController, ControlRoomGridController) async throws -> Void
    ) async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.lists.claude = chats.map { ClaudeSession(id: $0, cwd: "/p/Workdeck", status: .working, since: fixedNow, lastEventAt: fixedNow) }
        fixture.tmux.names = Dictionary(uniqueKeysWithValues: chats.map { ($0, $0) })
        let store = ControlRoomGridStore(defaults: defaults)
        store.saveOwnGrids([])
        store.save(ControlRoomGrid(layout: layout, slots: [], pinned: Set(0..<layout.slotCount)))
        let room = fixture.makeController()
        let grid = fixture.makeGrid(for: room, defaults: defaults)
        for (slot, chat) in chats.enumerated() { grid.place(chat, in: slot) }
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Views.echoingClient)
        try await Views.show(view, size: size) { window in
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await Views.expectSoon { room.isOpen && Views.terminals(in: window).count == min(chats.count, layout.slotCount) }
            await room.settle()
            try await body(window, room, grid)
        }
    }

    @discardableResult
    private func open(_ grid: ControlRoomGridController, editing id: String? = nil, in window: NSWindow) async throws -> OwnGridModel {
        try #require(grid.openOwnGrid(editing: id), "the card did not open")
        guard case let .ownGrid(model) = grid.dialogs.open else { throw CocoaError(.fileNoSuchFile) }
        await Views.expectSoon("the card did not take the keyboard") {
            Views.shownCard(in: window).map { window.firstResponder === $0 } ?? false && Self.borders(in: window) != nil
        }
        return model
    }

    /// The card's, not those of the panes under it.
    private static func borders(in window: NSWindow) -> ControlRoomGridBordersView? {
        window.contentView.flatMap { content in
            Views.views(ControlRoomGridBordersView.self, in: content).first { ControlRoomCardKeyboard.Holder.isInCard($0, of: window) }
        }
    }

    private static func frame(_ view: NSView, in window: NSWindow) -> CGRect {
        view.convert(view.bounds, to: window.contentView)
    }

    /// Through the window, so whatever lies over the borders would take it.
    private static func drag(from start: CGPoint, by distance: CGSize, in borders: ControlRoomGridBordersView) {
        guard let window = borders.window else { return }
        let places = [start, CGPoint(x: start.x + distance.width / 2, y: start.y + distance.height / 2),
                      CGPoint(x: start.x + distance.width, y: start.y + distance.height)]
        for (type, place) in [(NSEvent.EventType.leftMouseDown, places[0]), (.leftMouseDragged, places[1]), (.leftMouseDragged, places[2]),
                              (.leftMouseUp, places[2])] {
            NSEvent.mouseEvent(
                with: type, location: borders.convert(place, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            ).map(window.sendEvent)
        }
    }
}
