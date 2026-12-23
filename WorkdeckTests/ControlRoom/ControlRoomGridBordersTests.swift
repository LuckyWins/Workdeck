import AppKit
import SwiftTerm
import SwiftUI
import Testing
@testable import Workdeck

/// The grid's borders, dragged by events sent straight to the window (control room pane sizes spec §2, §3, §7).
/// Serialized: a drag pushes the process's pointer.
@MainActor @Suite(.serialized)
struct ControlRoomGridBordersTests {
    private typealias Views = ControlRoomGridViewsTests

    private static let smallest = CGSize(width: 300, height: 200)

    /// The borders alone, over a grid of 1008 × 708 that takes what they ask for.
    private final class Board: NSView {
        let borders = ControlRoomGridBordersView()
        let home: NSWindow
        private(set) var shape: ControlRoomGridShape
        private(set) var resizes: [(shape: ControlRoomGridShape, isEvened: Bool)] = []
        private(set) var ends = 0
        private(set) var wheels = 0

        init(_ shape: ControlRoomGridShape) {
            self.shape = shape
            let bounds = CGRect(x: 0, y: 0, width: 1008, height: 708)
            home = OffscreenWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 1008, height: 708), styleMask: [.titled],
                                     backing: .buffered, defer: false)
            super.init(frame: bounds)
            home.isReleasedWhenClosed = false
            home.contentView = self
            borders.frame = bounds
            addSubview(borders)
            borders.onResize = { [unowned self] shape, isEvened in
                resizes.append((shape, isEvened))
                self.shape = shape
                show()
            }
            borders.onEnd = { [unowned self] in ends += 1 }
            show()
            home.orderFrontRegardless()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override var isFlipped: Bool { true }
        override func scrollWheel(with event: NSEvent) { wheels += 1 }

        func show(isEnabled: Bool = true) {
            borders.show(shape, smallest: ControlRoomGridBordersTests.smallest, isEnabled: isEnabled)
        }

        func show(_ shape: ControlRoomGridShape) {
            self.shape = shape
            show()
        }
    }

    private static func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1, to borders: NSView) {
        guard let window = borders.window, let event = NSEvent.mouseEvent(
            with: type, location: borders.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1
        ) else { return }
        // No tracking area is told of a pointer that is not there.
        if type == .mouseMoved { borders.mouseMoved(with: event) } else { window.sendEvent(event) }
    }

    private static func isClose(_ shares: [Double], _ wanted: [Double]) -> Bool {
        shares.count == wanted.count && zip(shares, wanted).allSatisfy { abs($0 - $1) < 0.001 }
    }

    // MARK: The borders alone

    @Test func draggingABorderResizes() {
        let board = Board(ControlRoomGridLayout.twoByTwo.shape)
        defer { board.home.close() }
        Self.send(.leftMouseDown, 800, 354, to: board.borders)
        #expect(NSCursor.current == NSCursor.rowResize)
        // 70 pt down, in the second column only.
        Self.send(.leftMouseDragged, 800, 390, to: board.borders)
        Self.send(.leftMouseDragged, 780, 424, to: board.borders)
        #expect(board.ends == 0)
        Self.send(.leftMouseUp, 780, 424, to: board.borders)
        // Still over the border.
        #expect(NSCursor.current == NSCursor.rowResize)
        #expect(Self.isClose(board.shape.lines[1].panes, [0.6, 0.4]) && board.shape.lines[0].panes == [0.5, 0.5])
        #expect(board.ends == 1 && board.resizes.allSatisfy { !$0.isEvened })

        Self.send(.leftMouseDown, 504, 100, to: board.borders)
        #expect(NSCursor.current == NSCursor.columnResize)
        Self.send(.leftMouseDragged, 604, 100, to: board.borders)
        Self.send(.leftMouseUp, 604, 100, to: board.borders)
        #expect(Self.isClose(board.shape.lines.map(\.share), [0.6, 0.4]))
        #expect(board.ends == 2)

        // As far as the second column's smallest width, the pointer over a pane by then.
        Self.send(.mouseMoved, 604, 100, to: board.borders)
        Self.send(.leftMouseDown, 604, 100, to: board.borders)
        Self.send(.leftMouseDragged, 900, 100, to: board.borders)
        Self.send(.leftMouseUp, 900, 100, to: board.borders)
        #expect(Self.isClose(board.shape.lines.map(\.share), [0.7, 0.3]))
        #expect(NSCursor.current == NSCursor.arrow, "the pointer stayed ↔ after the drag")
        #expect(board.borders.line.path == nil)
    }

    @Test func draggingACrossingMovesBoth() {
        let board = Board(ControlRoomGridLayout.twoByTwo.shape)
        defer { board.home.close() }
        Self.send(.leftMouseDown, 504, 354, to: board.borders)
        #expect(NSCursor.current == ControlRoomGridBordersView.fourWay)
        // The pointer stays the four-way one where the borders cannot follow.
        Self.send(.leftMouseDragged, 990, 700, to: board.borders)
        #expect(NSCursor.current == ControlRoomGridBordersView.fourWay)
        Self.send(.leftMouseDragged, 604, 424, to: board.borders)
        Self.send(.leftMouseUp, 604, 424, to: board.borders)
        #expect(Self.isClose(board.shape.lines.map(\.share), [0.6, 0.4]))
        #expect(board.shape.lines.allSatisfy { Self.isClose($0.panes, [0.6, 0.4]) })
        #expect(board.ends == 1)
    }

    @Test func aDoubleClickMakesEqual() throws {
        let board = Board(try #require(ControlRoomGridShape(axis: .columns, lines: [
            .init(share: 0.6, panes: [0.6, 0.4]), .init(share: 0.4, panes: [0.6, 0.4]),
        ])))
        defer { board.home.close() }
        for clicks in [1, 2] {
            Self.send(.leftMouseDown, 604, 424, clicks: clicks, to: board.borders)
            Self.send(.leftMouseUp, 604, 424, clicks: clicks, to: board.borders)
        }
        #expect(board.resizes.map(\.isEvened) == [true])
        #expect(Self.isClose(board.shape.lines.map(\.share), [0.5, 0.5]))
        #expect(board.shape.lines.allSatisfy { Self.isClose($0.panes, [0.5, 0.5]) })
        // The border left the pointer.
        #expect(NSCursor.current == NSCursor.arrow && board.borders.line.path == nil)
        // One for each press; the second is no drag.
        #expect(board.ends == 2)
        Self.send(.leftMouseDragged, 700, 500, to: board.borders)
        #expect(board.resizes.count == 1)

        // Equal already: the pointer is still on the border.
        for clicks in [1, 2] {
            Self.send(.leftMouseDown, 504, 100, clicks: clicks, to: board.borders)
            Self.send(.leftMouseUp, 504, 100, clicks: clicks, to: board.borders)
        }
        #expect(board.resizes.count == 1)
        #expect(NSCursor.current == NSCursor.columnResize && board.borders.line.path != nil)
        #expect(ControlRoomGridBorders.evening(reduceMotion: true) == nil && ControlRoomGridBorders.evening(reduceMotion: false) != nil)
    }

    /// A line for each border the drag would move, a dot where they meet, nothing at rest.
    @Test func theMarksFollowThePointer() throws {
        let board = Board(ControlRoomGridLayout.twoByTwo.shape)
        defer { board.home.close() }
        let borders = board.borders
        #expect(borders.line.path == nil && borders.dot.path == nil)
        Self.send(.mouseMoved, 800, 354, to: borders)
        #expect(borders.line.path?.boundingBox == CGRect(x: 508, y: 353, width: 500, height: 2) && borders.dot.path == nil)
        Self.send(.mouseMoved, 504, 354, to: borders)
        #expect(borders.line.path?.boundingBox == CGRect(x: 0, y: 0, width: 1008, height: 708))
        #expect(borders.dot.path?.boundingBox == CGRect(x: 499, y: 349, width: 10, height: 10))
        Self.send(.mouseMoved, 200, 200, to: borders)
        #expect(borders.line.path == nil && borders.dot.path == nil)

        // While it is dragged the line shows wherever the pointer is, and runs on through a border it holds at.
        Self.send(.leftMouseDown, 800, 354, to: borders)
        #expect(borders.line.path?.boundingBox.minX == 508)
        Self.send(.leftMouseDragged, 200, 424, to: borders)
        #expect(borders.line.path?.boundingBox.minX == 508 && abs((borders.line.path?.boundingBox.minY ?? 0) - 423) < 0.001)
        Self.send(.leftMouseDragged, 800, 360, to: borders)
        #expect(borders.line.path?.boundingBox == CGRect(x: 0, y: 353, width: 1008, height: 2))
        Self.send(.leftMouseUp, 200, 200, to: borders)
        #expect(borders.line.path == nil)
    }

    @Test func aDragEndsWithItsLayout() throws {
        func dragging(_ cut: (Board) -> Void) {
            let board = Board(ControlRoomGridLayout.twoByTwo.shape)
            defer { board.home.close() }
            Self.send(.mouseMoved, 800, 354, to: board.borders)
            Self.send(.leftMouseDown, 800, 354, to: board.borders)
            Self.send(.leftMouseDragged, 800, 424, to: board.borders)
            let before = board.resizes.count
            cut(board)
            #expect(board.ends == 1)
            #expect(NSCursor.current != NSCursor.rowResize)
            #expect(board.borders.line.path == nil, "a line with no pointer on it")
            // As it is after a cut: the button is still down, and the window sends the drag to the view it was pressed in.
            guard let event = NSEvent.mouseEvent(
                with: .leftMouseDragged, location: CGPoint(x: 800, y: 200), modifierFlags: [], timestamp: 0,
                windowNumber: board.home.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else { return }
            board.borders.mouseDragged(with: event)
            board.borders.mouseUp(with: event)
            #expect(board.ends == 1 && board.resizes.count == before)
        }
        dragging { $0.show(isEnabled: false) }
        dragging { $0.show(ControlRoomGridLayout.threeByTwo.shape) }
        // Back again with the button still down: only a new press begins another.
        dragging {
            let shape = $0.shape
            $0.show(ControlRoomGridLayout.twoByOne.shape)
            $0.show(shape)
        }
        // The list or the chat panel hidden by its key.
        dragging { $0.borders.setFrameSize(CGSize(width: 1308, height: 708)) }
        dragging { $0.borders.removeFromSuperview() }
        dragging { $0.home.close() }
    }

    @Test func theMarksAreAsSharpAsTheScreen() {
        final class ScaledWindow: NSWindow {
            var scale: CGFloat = 2
            override var backingScaleFactor: CGFloat { scale }
        }
        let window = ScaledWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless],
                                  backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let borders = ControlRoomGridBordersView()
        window.contentView?.addSubview(borders)
        #expect(borders.line.contentsScale == 2 && borders.dot.contentsScale == 2)
        // Moved to another screen.
        window.scale = 1
        borders.viewDidChangeBackingProperties()
        #expect(borders.line.contentsScale == 1 && borders.dot.contentsScale == 1)
    }

    @Test func theWheelGoesOnToWhatHoldsTheGrid() throws {
        let board = Board(ControlRoomGridLayout.twoByTwo.shape)
        defer { board.home.close() }
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
        board.borders.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        #expect(board.wheels == 1)
    }

    /// Over a gap of the real grid it ends where it does without the borders, past everything in the window.
    @Test func theWheelOverAGapIsNoOnes() async throws {
        final class Catcher: NSResponder {
            var wheels = 0
            override func scrollWheel(with event: NSEvent) { wheels += 1 }
        }
        try await showWindow { window, grid, _ in
            let borders = try Self.borders(in: window)
            let x = Self.frames(grid, in: borders)[0].maxX + 4
            let (catcher, next) = (Catcher(), window.nextResponder)
            window.nextResponder = catcher
            defer { window.nextResponder = next }
            let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
            let event = try #require(NSEvent(cgEvent: wheel))
            let hit = try #require(Self.hit(x, 200, over: borders))
            #expect(hit === borders)
            hit.scrollWheel(with: event)
            #expect(catcher.wheels == 1)
            borders.show(grid.grid.layout.shape, smallest: Self.smallest, isEnabled: false)
            let under = try #require(Self.hit(x, 200, over: borders))
            #expect(under !== borders)
            under.scrollWheel(with: event)
            #expect(catcher.wheels == 2)
        }
    }

    @Test func voiceOverMovesABorder() throws {
        let board = Board(ControlRoomGridLayout.twoByTwo.shape)
        defer { board.home.close() }
        func splitters() -> [NSAccessibilityElement] { board.borders.accessibilityChildren() as? [NSAccessibilityElement] ?? [] }
        #expect(splitters().map { $0.accessibilityLabel() } == ["Between columns 1 and 2", "Between panes 1 and 3", "Between panes 2 and 4"])
        #expect(splitters().allSatisfy { $0.accessibilityRole() == .splitter && $0.accessibilityValue() as? Int == 50 })
        let last = try #require(splitters().last)
        #expect(last.accessibilityPerformIncrement())
        #expect(Self.isClose(board.shape.lines[1].panes, [0.55, 0.45]) && board.ends == 1)
        // The same element, so VoiceOver stays on it.
        #expect(splitters().last === last && last.accessibilityValue() as? Int == 55)
        #expect(last.accessibilityPerformDecrement() && last.accessibilityPerformDecrement())
        #expect(last.accessibilityValue() as? Int == 45)

        board.show(try #require(.equal(.rows, [1, 2])))
        #expect(splitters().map { $0.accessibilityLabel() } == ["Between rows 1 and 2", "Between panes 2 and 3"])
        board.show(isEnabled: false)
        #expect(splitters().isEmpty)
    }

    // MARK: In the window

    /// Control Room with four chats in a 2×2 grid, their clients running.
    private func showWindow(_ body: (NSWindow, ControlRoomGridController, UserDefaults) async throws -> Void) async throws {
        let (fixture, defaults) = (ControlRoomFixture(), makeTestDefaults())
        let names = ["a", "b", "c", "d"]
        fixture.lists.claude = names.map { ClaudeSession(id: $0, cwd: "/p/Workdeck", status: .working, since: fixedNow, lastEventAt: fixedNow) }
        fixture.tmux.names = Dictionary(uniqueKeysWithValues: names.map { ($0, $0) })
        ControlRoomGridStore(defaults: defaults).save(ControlRoomGrid(layout: .twoByTwo, slots: names, pinned: [0, 1, 2, 3]))
        let room = fixture.makeController()
        let grid = fixture.makeGrid(for: room, defaults: defaults)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Views.sleepingClient)
        try await Views.show(view, size: CGSize(width: 1700, height: 900)) { window in
            await Views.expectSoon { room.isOpen && Views.terminals(in: window).count == 4 && Views.terminals(in: window).allSatisfy { $0.process.shellPid > 0 } }
            await room.settle()
            try await body(window, grid, defaults)
        }
    }

    private static func borders(in window: NSWindow) throws -> ControlRoomGridBordersView {
        try #require(window.contentView.flatMap { Views.views(ControlRoomGridBordersView.self, in: $0).first })
    }

    /// The view a press at a point of the grid reaches.
    private static func hit(_ x: CGFloat, _ y: CGFloat, over borders: NSView) -> NSView? {
        guard let frame = borders.window?.contentView?.superview else { return nil }
        return frame.hitTest(frame.convert(borders.convert(CGPoint(x: x, y: y), to: nil), from: nil))
    }

    private static func frames(_ grid: ControlRoomGridController, in borders: NSView) -> [CGRect] {
        grid.grid.layout.shape.frames(in: borders.bounds, smallest: ControlRoomPaneMetrics.smallestPane)
    }

    @Test func aPressBesideTheGapIsTheTerminals() async throws {
        try await showWindow { window, grid, _ in
            let borders = try Self.borders(in: window)
            let first = Self.frames(grid, in: borders)[0]
            #expect(Self.hit(first.maxX + 1, 200, over: borders) === borders)
            #expect(Self.hit(first.maxX + 7, 200, over: borders) === borders)
            #expect(Self.hit(200, first.maxY + 4, over: borders) === borders)
            // The gap's outer ends.
            #expect(Self.hit(first.maxX + 4, 1, over: borders) === borders)
            #expect(Self.hit(first.maxX + 4, borders.bounds.height - 1, over: borders) === borders)
            // A pane's edges and its corner at the crossing are the pane's.
            for (x, y) in [(first.maxX - 1, 200), (200, first.maxY - 1), (first.maxX + 9, 200), (200, first.maxY + 9), (first.maxX - 3, first.maxY - 3)] {
                #expect(Self.hit(x, y, over: borders) !== borders, "at \(x), \(y)")
            }
            for terminal in Views.terminals(in: window) {
                #expect(Views.reaches(terminal, in: window))
                let edge = terminal.convert(CGPoint(x: terminal.bounds.maxX - 1, y: terminal.bounds.midY), to: borders)
                #expect(Self.hit(edge.x, edge.y, over: borders)?.isDescendant(of: terminal) == true)
            }
        }
    }

    @Test func aDragKeepsClientsAndKeyboard() async throws {
        try await showWindow { window, grid, defaults in
            let borders = try Self.borders(in: window)
            let terminal = try #require(Views.terminal(in: window, slot: 1, grid: grid))
            grid.focus(1)
            await Views.expectSoon { window.firstResponder === terminal && grid.keyboardSlot == 1 }
            let clients = Views.terminals(in: window).map { ObjectIdentifier($0) }
            let processes = Views.terminals(in: window).map(\.process.shellPid)
            let first = Self.frames(grid, in: borders)[0]
            let height = terminal.frame.height

            Self.send(.leftMouseDown, first.maxX + 4, first.maxY + 4, to: borders)
            Self.send(.leftMouseDragged, first.maxX - 56, first.maxY + 64, to: borders)
            // The panes follow while the button is down; the sizes are kept once it is up.
            await Views.expectSoon { terminal.frame.height > height + 50 }
            let store = ControlRoomGridStore(defaults: defaults)
            #expect(store.sized(.twoByTwo).shape == ControlRoomGridLayout.twoByTwo.shape)
            Self.send(.leftMouseUp, first.maxX - 56, first.maxY + 64, to: borders)
            await Views.expectSoon { abs(Self.frames(grid, in: borders)[0].width - first.width + 60) < 1 }
            #expect(store.sized(.twoByTwo).shape == grid.grid.layout.shape)
            #expect(grid.grid.layout.shape != ControlRoomGridLayout.twoByTwo.shape)

            #expect(Views.terminals(in: window).map { ObjectIdentifier($0) } == clients)
            #expect(Views.terminals(in: window).map(\.process.shellPid) == processes)
            #expect(window.firstResponder === terminal && grid.keyboardSlot == 1)
        }
    }

    /// ⌘ keys and VoiceOver can switch the layout and back with the button still down.
    @Test func aDragCutByALayoutStaysOver() async throws {
        try await showWindow { window, grid, _ in
            let pressed = try Self.borders(in: window)
            let first = Self.frames(grid, in: pressed)[0]
            Self.send(.leftMouseDown, 200, first.maxY + 4, to: pressed)
            Self.send(.leftMouseDragged, 200, first.maxY + 64, to: pressed)
            let dragged = grid.grid.layout.shape
            #expect(dragged != ControlRoomGridLayout.twoByTwo.shape)
            let location = pressed.convert(CGPoint(x: 200, y: first.maxY + 120), to: nil)

            grid.setLayout(.twoByOne)
            await Views.expectSoon { pressed.window == nil && Views.terminals(in: window).count == 2 }
            grid.setLayout(.twoByTwo)
            await Views.expectSoon { Views.terminals(in: window).count == 4 }
            #expect(grid.grid.layout.shape == dragged)
            for type in [NSEvent.EventType.leftMouseDragged, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
                window.sendEvent(event)
                if type == .leftMouseDragged { pressed.mouseDragged(with: event) }
            }
            #expect(grid.grid.layout.shape == dragged, "the old drag went on")
            // A new press does begin one.
            let borders = try Self.borders(in: window)
            let now = Self.frames(grid, in: borders)[0]
            Self.send(.leftMouseDown, 200, now.maxY + 4, to: borders)
            Self.send(.leftMouseDragged, 200, now.maxY - 60, to: borders)
            Self.send(.leftMouseUp, 200, now.maxY - 60, to: borders)
            #expect(grid.grid.layout.shape != dragged)
        }
    }

    @Test func noBordersUnderZoomPickerOrCard() async throws {
        try await showWindow { window, grid, _ in
            let borders = try Self.borders(in: window)
            let gap = CGPoint(x: Self.frames(grid, in: borders)[0].maxX + 4, y: 200)
            @MainActor func isTaken() -> Bool { Self.hit(gap.x, gap.y, over: borders) === borders }
            let covers: [(String, () -> Void, () -> Void)] = [
                ("the zoom", { grid.toggleZoom() }, { grid.toggleZoom() }),
                ("the picker", { grid.openPicker(for: 1) }, { grid.closePicker() }),
                ("a card", { grid.dialogs.show(.welcome(WelcomeModel())) }, { grid.dialogs.close() }),
            ]
            for (name, cover, uncover) in covers {
                #expect(isTaken())
                Self.send(.mouseMoved, gap.x, gap.y, to: borders)
                #expect(borders.line.path != nil)
                cover()
                await Views.expectSoon("a border under \(name)") { !isTaken() && borders.line.path == nil }
                #expect(borders.accessibilityChildren()?.isEmpty == true)
                uncover()
                await Views.expectSoon("no border after \(name)") { isTaken() }
            }
        }
    }

    /// A row dropped on a pane lands in it: the borders over the grid take no drops.
    @Test func aDropGoesToThePaneUnderIt() async throws {
        try await showWindow { window, grid, _ in
            let borders = try Self.borders(in: window)
            let content = try #require(window.contentView)
            let targets = Views.views(NSView.self, in: content).filter { !$0.registeredDraggedTypes.isEmpty }
            #expect(!targets.contains(borders))
            let pane = Self.frames(grid, in: borders)[3]
            let place = borders.convert(CGPoint(x: pane.midX, y: pane.midY), to: nil)
            let target = try #require(targets.first { $0.convert($0.bounds, to: nil).contains(place) })
            let drop = DropInfo("a", at: place, in: window)
            #expect(target.draggingEntered(drop) != [])
            #expect(target.draggingUpdated(drop) != [])
            #expect(target.prepareForDragOperation(drop) && target.performDragOperation(drop))
            await Views.expectSoon { grid.grid.session(in: 3) == "a" }
        }
    }

    /// A drag of `text` over a window, with no drag session.
    @MainActor private final class DropInfo: NSObject, NSDraggingInfo {
        let draggingLocation: NSPoint
        let draggingPasteboard = NSPasteboard.withUniqueName()
        weak var draggingDestinationWindow: NSWindow?
        let draggingSourceOperationMask: NSDragOperation = [.copy, .move, .generic]
        let draggedImageLocation = NSPoint.zero
        let draggedImage: NSImage? = nil
        let draggingSource: Any? = nil
        let draggingSequenceNumber = 1
        var draggingFormation = NSDraggingFormation.default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        let springLoadingHighlight = NSSpringLoadingHighlight.none

        init(_ text: String, at location: NSPoint, in window: NSWindow) {
            draggingLocation = location
            draggingDestinationWindow = window
            super.init()
            draggingPasteboard.clearContents()
            draggingPasteboard.setString(text, forType: .string)
        }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(
            options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
    }
}
