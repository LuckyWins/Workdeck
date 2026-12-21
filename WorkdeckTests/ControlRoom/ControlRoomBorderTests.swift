import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// The borders of the chat list and the chat panel, dragged. Serialized: a drag pushes the process's pointer, and a test
/// that waits mid-drag would leave it pushed while another checks it.
@MainActor @Suite(.serialized)
struct ControlRoomBorderTests {
    private let defaults = makeTestDefaults()

    /// The fixture's controller and a grid over this suite's defaults, the window closed.
    private func make(_ fixture: ControlRoomFixture) -> (ControlRoomController, ControlRoomGridController) {
        let room = fixture.makeController()
        return (room, fixture.makeGrid(for: room, defaults: defaults))
    }

    @Test func aStoredWidthWidensTheFeed() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        ControlRoomGridStore(defaults: defaults).saveChatPanelWidth(520)
        let (room, grid) = make(fixture)
        grid.place("review", in: 0)
        try await ControlRoomGridViewsTests.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await ControlRoomGridViewsTests.expectSoon { room.isOpen && ControlRoomGridViewsTests.terminals(in: window).count == 1 }
            await room.settle()
            let content = try #require(window.contentView)
            await ControlRoomGridViewsTests.expectSoon("the feed is \(ControlRoomGridViewsTests.feedWidth(in: window)) pt wide") { abs(ControlRoomGridViewsTests.feedWidth(in: window) - 520) < 1 }
            let feed = try #require(ControlRoomGridViewsTests.feedScrollView(in: window))
            #expect(abs(feed.convert(feed.bounds, to: content).maxX - content.bounds.width) < 1)
        }
    }

    @Test func aWidePanelShrinksBeforeTheListRails() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        ControlRoomGridStore(defaults: defaults).saveChatPanelWidth(640)
        let (room, grid) = make(fixture)
        grid.place("review", in: 0)
        try await ControlRoomGridViewsTests.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1300, height: 900)) { window in
            await ControlRoomGridViewsTests.expectSoon { room.isOpen && ControlRoomGridViewsTests.terminals(in: window).count == 1 }
            await room.settle()
            // 1300 pt: the panel gives up width first, the list stays open.
            await ControlRoomGridViewsTests.expectSoon("at 1300 pt the feed is \(ControlRoomGridViewsTests.feedWidth(in: window)) pt wide") { abs(ControlRoomGridViewsTests.feedWidth(in: window) - 538) < 1 }
            #expect(ControlRoomGridViewsTests.sidebarWidth(in: window) > ControlRoomWindow.railWidth + 1)
            // Under 1130 pt: the panel at its narrowest, and the list goes to its rail as before.
            window.setContentSize(CGSize(width: 1100, height: 900))
            await ControlRoomGridViewsTests.expectSoon("at 1100 pt the feed is \(ControlRoomGridViewsTests.feedWidth(in: window)) pt wide") { abs(ControlRoomGridViewsTests.feedWidth(in: window) - 368) < 1 }
            await ControlRoomGridViewsTests.expectSoon("the list is not a rail at 1100 pt") { abs(ControlRoomGridViewsTests.sidebarWidth(in: window) - ControlRoomWindow.railWidth) < 1 }
            // Wide again: the stored width and the list come back.
            window.setContentSize(CGSize(width: 1600, height: 900))
            await ControlRoomGridViewsTests.expectSoon("at 1600 pt the feed is \(ControlRoomGridViewsTests.feedWidth(in: window)) pt wide") { abs(ControlRoomGridViewsTests.feedWidth(in: window) - 640) < 1 }
            await ControlRoomGridViewsTests.expectSoon { ControlRoomGridViewsTests.sidebarWidth(in: window) > ControlRoomWindow.railWidth + 1 }
        }
    }

    @Test func draggingThePanelsBorderWidensIt() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = make(fixture)
        grid.place("review", in: 0)
        try await ControlRoomGridViewsTests.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await ControlRoomGridViewsTests.expectSoon { room.isOpen && ControlRoomGridViewsTests.terminals(in: window).count == 1 }
            await room.settle()
            let border = try Self.panelBorder(in: window)
            // Pressed on the divider, dragged 120 pt to the left, released; the pointer is the column's while it drags.
            Self.send(.leftMouseDown, at: border, in: window)
            #expect(NSCursor.current == NSCursor.columnResize, "the pointer is not ↔ during the drag")
            Self.send(.leftMouseDragged, at: border - 60, in: window)
            Self.send(.leftMouseDragged, at: border - 120, in: window)
            Self.send(.leftMouseUp, at: border - 120, in: window)
            #expect(NSCursor.current != NSCursor.columnResize, "the pointer stayed ↔ after the drag")
            await ControlRoomGridViewsTests.expectSoon("the panel is \(grid.chatPanelWidth) pt wide after the drag") { abs(grid.chatPanelWidth - 488) < 1 }
            await ControlRoomGridViewsTests.expectSoon("the feed is \(ControlRoomGridViewsTests.feedWidth(in: window)) pt wide after the drag") { abs(ControlRoomGridViewsTests.feedWidth(in: window) - 488) < 1 }
            #expect(abs(ControlRoomGridStore(defaults: defaults).loadChatPanelWidth() - 488) < 1)
        }
    }

    @Test func theBordersGrabAreaLeavesTheFeedAlone() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = make(fixture)
        grid.place("review", in: 0)
        try await ControlRoomGridViewsTests.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await ControlRoomGridViewsTests.expectSoon { room.isOpen && ControlRoomGridViewsTests.terminals(in: window).count == 1 }
            await room.settle()
            let border = try Self.panelBorder(in: window)
            // The divider and the grid's padding to its left take the press; the feed's first points keep their scrolls.
            #expect(Self.hit(at: border, in: window) is ControlRoomBorderGrabView)
            #expect(Self.hit(at: border - 6, in: window) is ControlRoomBorderGrabView)
            #expect(!(Self.hit(at: border + 1.5, in: window) is ControlRoomBorderGrabView))
        }
    }

    @Test func aDragCutShortByHidingThePanelIsKept() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = make(fixture)
        grid.place("review", in: 0)
        try await ControlRoomGridViewsTests.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await ControlRoomGridViewsTests.expectSoon { room.isOpen && ControlRoomGridViewsTests.terminals(in: window).count == 1 }
            await room.settle()
            let border = try Self.panelBorder(in: window)
            Self.send(.leftMouseDown, at: border, in: window)
            Self.send(.leftMouseDragged, at: border - 80, in: window)
            await ControlRoomGridViewsTests.expectSoon { abs(grid.chatPanelWidth - 448) < 1 }
            // ⌥⌘0 mid-drag: the release never comes, the width is stored all the same.
            grid.toggleChatPanel()
            await ControlRoomGridViewsTests.expectSoon("the cut drag was not stored") { abs(ControlRoomGridStore(defaults: defaults).loadChatPanelWidth() - 448) < 1 }
            #expect(NSCursor.current != NSCursor.columnResize, "the pointer stayed ↔ after the cut drag")
        }
    }

    @Test func theBorderStaysWhileThePickerShows() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = make(fixture)
        grid.place("review", in: 0)
        try await ControlRoomGridViewsTests.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await ControlRoomGridViewsTests.expectSoon { room.isOpen && ControlRoomGridViewsTests.terminals(in: window).count == 1 }
            await room.settle()
            let border = try Self.panelBorder(in: window)
            grid.openPicker(for: 1)
            await ControlRoomGridViewsTests.expectSoon { !(Self.hit(at: border - 4, in: window) is ControlRoomBorderGrabView) }
            #expect(!(Self.hit(at: border, in: window) is ControlRoomBorderGrabView))
            grid.closePicker()
            await ControlRoomGridViewsTests.expectSoon("the border did not come back after the picker") { Self.hit(at: border - 4, in: window) is ControlRoomBorderGrabView }
        }
    }

    @Test func draggingTheListsBorderWidensIt() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = make(fixture)
        grid.place("review", in: 0)
        try await ControlRoomGridViewsTests.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await ControlRoomGridViewsTests.expectSoon { room.isOpen && ControlRoomGridViewsTests.terminals(in: window).count == 1 }
            await room.settle()
            let edge = ControlRoomGridViewsTests.sidebarWidth(in: window)
            #expect(abs(edge - 270) < 1)
            // Pressed over the grid's padding right of the list's divider, dragged 60 pt right, released.
            Self.send(.leftMouseDown, at: edge + 4, in: window)
            #expect(NSCursor.current == NSCursor.columnResize, "the pointer is not ↔ during the drag")
            Self.send(.leftMouseDragged, at: edge + 34, in: window)
            Self.send(.leftMouseDragged, at: edge + 64, in: window)
            Self.send(.leftMouseUp, at: edge + 64, in: window)
            await ControlRoomGridViewsTests.expectSoon("the list is \(ControlRoomGridViewsTests.sidebarWidth(in: window)) pt wide") { abs(ControlRoomGridViewsTests.sidebarWidth(in: window) - 330) < 1 }
            // Past its widest, the list stops at 420 pt.
            Self.send(.leftMouseDown, at: 334, in: window)
            Self.send(.leftMouseDragged, at: 734, in: window)
            Self.send(.leftMouseUp, at: 734, in: window)
            await ControlRoomGridViewsTests.expectSoon("the list is \(ControlRoomGridViewsTests.sidebarWidth(in: window)) pt wide") { abs(ControlRoomGridViewsTests.sidebarWidth(in: window) - 420) < 1 }
        }
    }

    @Test func theListsGrabAreaIsOverTheGridsPaddingAndNotOnTheRail() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = make(fixture)
        grid.place("review", in: 0)
        try await ControlRoomGridViewsTests.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await ControlRoomGridViewsTests.expectSoon { room.isOpen && ControlRoomGridViewsTests.terminals(in: window).count == 1 }
            await room.settle()
            let edge = ControlRoomGridViewsTests.sidebarWidth(in: window)
            #expect(Self.hit(at: edge + 4, in: window) is ControlRoomBorderGrabView)
            #expect(!(Self.hit(at: edge + 10, in: window) is ControlRoomBorderGrabView))
            // The rail's width is fixed: no grab area beside it.
            window.setContentSize(CGSize(width: 1100, height: 900))
            await ControlRoomGridViewsTests.expectSoon { abs(ControlRoomGridViewsTests.sidebarWidth(in: window) - ControlRoomWindow.railWidth) < 1 }
            await ControlRoomGridViewsTests.expectSoon("a grab area beside the rail") { !(Self.hit(at: ControlRoomWindow.railWidth + 4, in: window) is ControlRoomBorderGrabView) }
        }
    }


    /// Half a point left of the feed's edge, on the chat panel's divider, in the content view's coordinates.
    static func panelBorder(in window: NSWindow) throws -> CGFloat {
        let content = try #require(window.contentView)
        let feed = try #require(ControlRoomGridViewsTests.feedScrollView(in: window))
        return feed.convert(feed.bounds, to: content).minX - 0.5
    }

    /// The view a press at `x`, half way down the content view, reaches.
    static func hit(at x: CGFloat, in window: NSWindow) -> NSView? {
        guard let content = window.contentView, let frame = content.superview else { return nil }
        let location = content.convert(CGPoint(x: x, y: content.bounds.midY), to: nil)
        return frame.hitTest(frame.convert(location, from: nil))
    }

    /// A mouse event at `x`, half way down the content view, through the window as AppKit sends it. Synchronous: the
    /// pointer is the process's, and another test's window may set it at the next suspension.
    static func send(_ type: NSEvent.EventType, at x: CGFloat, in window: NSWindow) {
        guard let content = window.contentView, let event = NSEvent.mouseEvent(
            with: type, location: content.convert(CGPoint(x: x, y: content.bounds.midY), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
        ) else { return }
        window.sendEvent(event)
    }
}
