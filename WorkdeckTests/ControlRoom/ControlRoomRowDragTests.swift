import AppKit
import ObjectiveC
import SwiftUI
import Testing
@testable import Workdeck

/// Dragging a chat's row from the list: it starts as the pointer moves, wherever the row was pressed, beside the row's
/// clicks. No real drag session begins in a test: it would follow the user's pointer.
@MainActor
@Suite(.serialized)
struct ControlRoomRowDragTests {
    /// Shows the list with three chats and hands over the middle of the first chat's row, in the window's coordinates.
    private func showList(_ feeds: SwitchedFeeds, isRail: Bool = false, _ body: (NSWindow, CGRect) async throws -> Void) async throws {
        let list = ControlRoomSidebar(controller: feeds.controller, state: .constant(ControlRoomWindowState(isRail: isRail)))
        try await ControlRoomGridViewsTests.show(list, size: CGSize(width: isRail ? 72 : 270, height: 500)) { window in
            var row: CGRect?
            await ControlRoomGridViewsTests.expectSoon {
                row = Self.firstChatRow(in: window)
                return row != nil
            }
            ControlRoomHosting.spin(0.1)
            try await body(window, #require(row))
        }
    }

    /// Everyone's row, a repository's header where there is one, then the chats.
    private static func firstChatRow(in window: NSWindow) -> CGRect? {
        guard let table = window.contentView.flatMap({ ControlRoomGridViewsTests.views(NSTableView.self, in: $0).first }), table.numberOfRows > 3 else { return nil }
        return table.convert(table.rect(ofRow: table.numberOfRows - 1), to: nil)
    }

    @Test func aRowIsDraggedAtOnceFromAnywhere() async throws {
        let feeds = try await SwitchedFeeds(status: .working)
        defer { feeds.controller.isOpen = false }
        for isRail in [false, true] {
            // On the stripe, the ring, the title, the end of the row.
            for place in isRail ? [0.5] : [0.08, 0.15, 0.5, 0.92] {
                try await showList(feeds, isRail: isRail) { window, row in
                    let catcher = DragCatcher()
                    defer { catcher.stop() }
                    Self.drag(from: CGPoint(x: row.minX + row.width * place, y: row.midY), by: CGSize(width: 48, height: 0), in: window)
                    ControlRoomHosting.spin(0.1)
                    #expect(catcher.count == 1, "at \(place) of the row, rail: \(isRail)")
                    #expect(feeds.controller.filter.chat == nil, "a drag picks nothing")
                }
            }
        }
    }

    @Test func aRowThatDragsStillTakesClicks() async throws {
        for (clicks, expected) in [(1, ["pick"]), (2, ["pick", "open"])] {
            var did: [String] = []
            let row = Self.row()
            let list = List {
                row.modifier(ControlRoomPickedRow(
                    pick: .chat("s1"), picked: .everyone, highlight: .chat(indent: 8), combinesChildren: true,
                    onPick: { did.append("pick") }, onOpen: { did.append("open") }, drag: ControlRoomRowDrag(item: { NSItemProvider() }, row: row)
                ))
            }
            .listStyle(.sidebar)
            try await ControlRoomGridViewsTests.show(list, size: CGSize(width: 270, height: 200)) { window in
                ControlRoomHosting.spin(0.2)
                let table = try #require(window.contentView.flatMap { ControlRoomGridViewsTests.views(NSTableView.self, in: $0).first })
                let place = table.convert(table.rect(ofRow: 0), to: nil)
                let catcher = DragCatcher()
                defer { catcher.stop() }
                for click in 1...clicks {
                    let point = CGPoint(x: place.midX, y: place.midY)
                    Self.send([Self.event(.leftMouseDown, point, window, clicks: click), Self.event(.leftMouseUp, point, window, after: 0.05, clicks: click)], to: window)
                }
                ControlRoomHosting.spin(0.1)
                #expect(did == expected)
                #expect(catcher.count == 0)
            }
        }
    }

    @Test func theDraggedRowIsStillAndOnACard() throws {
        let card = ControlRoomDraggedRow(row: Self.row(), width: 240)
        #expect(ControlRoomHosting.size(of: card).width == 240 + ControlRoomDraggedRow.trailingPadding)
        #expect(ControlRoomHosting.size(of: card).height == ControlRoomHosting.height(of: Self.row().frame(width: 240)))
        // Its background is there past the row's end, where nothing else is drawn: nothing shows through, and it is lighter
        // than a dark pane.
        for dark in [false, true] {
            let pixels = try #require(ControlRoomPixels(card, width: 248, dark: dark))
            let end = CGPoint(x: 243, y: pixels.size.height / 2)
            #expect(pixels.color(at: end).alpha > 0.99, "dark: \(dark)")
            #expect(pixels.color(at: CGPoint(x: 247.5, y: 0.5)).alpha < 0.5, "its corner is round")
            if dark {
                #expect(pixels.color(at: end).red > 0.16)
            }
        }
        // Nothing AppKit draws, which the system's picture of it would leave out.
        let host = NSHostingView(rootView: card)
        host.frame.size = CGSize(width: 248, height: 40)
        host.layoutSubtreeIfNeeded()
        #expect(ControlRoomGridViewsTests.views(ControlRoomMovingView.self, in: host).isEmpty)
    }

    private static func row() -> ControlRoomChatRow {
        let chat = ControlRoomChat(
            chat: FeedChat(sessionID: "s1", agent: .claudeCode, project: "Workdeck", account: nil),
            title: "Review screen polish", status: .working, tmuxSession: "s1", lastActivity: .now, preview: nil
        )
        return ControlRoomChatRow(chat: chat, text: ControlRoomRowText(chat, waitingLine: nil, preview: "Done"), isRail: false, now: { .now }, onOpen: nil, slot: 1)
    }

    // MARK: The mouse

    private static func event(_ type: NSEvent.EventType, _ point: CGPoint, _ window: NSWindow, after: TimeInterval = 0, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + after,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1
        )!
    }

    /// A press at `start` whose pointer moves by `offset` in a fifth of a second, and the release. The list tracks the
    /// mouse itself from the press on, so what follows waits in the queue.
    private static func drag(from start: CGPoint, by offset: CGSize, in window: NSWindow) {
        let steps = 12
        let moves = (1...steps).map { step in
            let part = CGFloat(step) / CGFloat(steps)
            return event(.leftMouseDragged, CGPoint(x: start.x + offset.width * part, y: start.y + offset.height * part), window, after: 0.016 * Double(step))
        }
        send([event(.leftMouseDown, start, window)] + moves + [event(.leftMouseUp, CGPoint(x: start.x + offset.width, y: start.y + offset.height), window, after: 0.22)], to: window)
    }

    /// Hands the first event to the window with the rest waiting in the queue, then those nobody took.
    private static func send(_ events: [NSEvent], to window: NSWindow) {
        events.dropFirst().forEach { NSApp.postEvent($0, atStart: false) }
        events.first.map(window.sendEvent)
        while let next = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .now, inMode: .default, dequeue: true) {
            NSApp.sendEvent(next)
        }
    }
}

/// Counts the drag sessions views ask AppKit for and begins none, until `stop`.
@MainActor
private final class DragCatcher {
    private(set) var count = 0
    private var restores: [() -> Void] = []

    init() {
        // The one with a gesture came with macOS 27.
        let withGesture: @convention(block) (NSView, NSArray, AnyObject, AnyObject) -> AnyObject? = { [weak self] _, _, _, _ in
            MainActor.assumeIsolated { self?.count += 1 }
            return nil
        }
        let withEvent: @convention(block) (NSView, NSArray, AnyObject, AnyObject) -> AnyObject = { [weak self] _, _, _, _ in
            MainActor.assumeIsolated { self?.count += 1 }
            return NSDraggingSession()
        }
        replace("beginDraggingSessionWithItems:gesture:source:", with: imp_implementationWithBlock(withGesture))
        replace("beginDraggingSessionWithItems:event:source:", with: imp_implementationWithBlock(withEvent))
    }

    private func replace(_ name: String, with implementation: IMP) {
        guard let method = class_getInstanceMethod(NSView.self, NSSelectorFromString(name)) else { return }
        let original = method_setImplementation(method, implementation)
        restores.append { method_setImplementation(method, original) }
    }

    func stop() {
        restores.forEach { $0() }
        restores = []
    }
}
