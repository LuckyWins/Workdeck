import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// When the collapsed list shows the row of the item under the pointer, and where.
struct ControlRoomRailHoverTests {
    private let a = ControlRoomPick.chat("a"), b = ControlRoomPick.chat("b")

    private func shown(_ pick: ControlRoomPick) -> ControlRoomRailHover {
        var hover = ControlRoomRailHover()
        hover.entered(pick)
        hover.timeCame()
        return hover
    }

    @Test func aRowShowsAfterARest() {
        var hover = ControlRoomRailHover()
        hover.entered(a)
        #expect(hover.shown == nil && hover.due == .milliseconds(150))
        // Passing over the next one starts the rest again; passing off the list ends it.
        hover.left(a)
        #expect(hover.due == nil)
        hover.entered(b)
        hover.timeCame()
        #expect(hover.shown == b && hover.due == nil)
    }

    @Test func theNextItemsRowShowsAtOnce() {
        var hover = shown(a)
        // The next item may tell of the pointer before the last one does.
        hover.entered(b)
        #expect(hover.shown == b && hover.due == nil)
        hover.left(a)
        #expect(hover.shown == b && hover.due == nil)
        // Also in the grace.
        hover.left(b)
        hover.entered(a)
        #expect(hover.shown == a && hover.due == nil)
    }

    @Test func aRowGoesOnceThePointerLeftItAndItsItem() {
        var hover = shown(a)
        hover.enteredRow()
        hover.left(a)
        #expect(hover.due == nil, "it is on the row")
        hover.leftRow()
        #expect(hover.shown == a && hover.due == .milliseconds(100))
        hover.enteredRow()
        #expect(hover.due == nil, "back in time")
        hover.leftRow()
        hover.timeCame()
        #expect(hover == ControlRoomRailHover())
    }

    @Test func aScrollTakesTheRowUntilTheNextRest() {
        var hover = shown(a)
        hover.scrolled()
        #expect(hover.shown == nil && hover.due == .milliseconds(150))
        hover.entered(b)
        #expect(hover.shown == nil)
        hover.left(b)
        hover.scrolled()
        #expect(hover == ControlRoomRailHover())
    }

    @Test func aChangeOfTheListTakesTheRow() {
        var hover = shown(a)
        hover.listChanged(to: [.everyone, b, a])
        #expect(hover.shown == nil && hover.due == .milliseconds(150), "it moved")
        hover = shown(a)
        hover.listChanged(to: [.everyone, b])
        #expect(hover == ControlRoomRailHover(), "it went")
    }

    /// The view the drag comes from must outlive it.
    @Test func aDragTakesTheRowAndKeepsItsView() {
        var hover = shown(a)
        hover.enteredRow()
        hover.dragBegan()
        #expect(hover.shown == nil && hover.dragged == a && hover.due == nil)
        hover.leftRow()
        #expect(hover.due == nil)
        hover.entered(b)
        #expect(hover.dragged == nil && hover.shown == nil && hover.due == .milliseconds(150))
        // One from the rail's own avatar, before any row showed.
        hover.dragBegan()
        #expect(hover == ControlRoomRailHover())
    }

    @Test func aRowStaysWhileItsMenuIsOpen() {
        var hover = shown(a)
        hover.enteredRow()
        hover.left(a)
        hover.menuChanged(isOpen: true)
        hover.leftRow()
        #expect(hover.shown == a && hover.due == nil)
        hover.menuChanged(isOpen: false)
        #expect(hover.shown == a && hover.due == .milliseconds(100))
    }

    @Test func theRowIsAsWideAsTheListWhereItFits() {
        let item = CGRect(x: 16, y: 200, width: 56, height: 32)
        let wide = ControlRoomRailRowPlace.card(of: .everyone, over: item, listWidth: 330, windowWidth: 1400)
        #expect(wide.x == 23 && wide.midY == 216 && wide.width == 330)
        #expect(ControlRoomRailRowPlace.card(of: .everyone, over: item, listWidth: 330, windowWidth: 300).width == 269)
    }

    /// The two avatars lie on each other: the row's own measures.
    @Test @MainActor func theRowsAvatarLiesOnTheRails() {
        #expect(ControlRoomRailRowPlace.avatarCenter(of: a)
            == ControlRoomListMetrics.stripeWidth + ControlRoomListMetrics.chatPadding + ControlRoomAvatar.ringInset + ControlRoomChatRow.avatarSize / 2)
        #expect(ControlRoomRailRowPlace.avatarCenter(of: .everyone) == ControlRoomListMetrics.highlightReach + ControlRoomEveryoneRow.tileSize / 2)
    }
}

/// The row over the panes of a real window. No pointer moves: the rail's items are told of one.
@MainActor
@Suite(.serialized)
struct ControlRoomRailRowTests {
    private typealias Views = ControlRoomGridViewsTests

    @MainActor
    private struct Rail {
        let window: NSWindow
        let room: ControlRoomController
        let grid: ControlRoomGridController

        func item(_ pick: ControlRoomPick) throws -> ControlRoomRailItem.ItemView {
            try #require(window.contentView.flatMap { Views.views(ControlRoomRailItem.ItemView.self, in: $0).first { $0.pick == pick } })
        }

        var card: ControlRoomRailCardView? {
            window.contentView.flatMap { Views.views(ControlRoomRailCardView.self, in: $0).first }
        }

        func frame(_ view: NSView) -> CGRect { view.convert(view.bounds, to: window.contentView) }

        func hit(_ point: CGPoint) -> NSView? {
            guard let content = window.contentView, let frame = content.superview else { return nil }
            return frame.hitTest(content.convert(point, to: frame))
        }

        static func pointer(_ type: NSEvent.EventType, _ window: NSWindow) -> NSEvent {
            NSEvent.enterExitEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
            )!
        }

        /// The pointer rests on an item until its row is there, laid out.
        func rest(on pick: ControlRoomPick) async throws -> ControlRoomRailCardView {
            let item = try item(pick)
            item.mouseEntered(with: Self.pointer(.mouseEntered, window))
            await Views.expectSoon("no row came") { item.model?.hover.shown == pick && (card?.frame.width ?? 0) > 100 }
            ControlRoomHosting.spin(0.05)
            return try #require(card)
        }
    }

    private func show(
        showsEnded: Bool = true, activate: @escaping (String) -> Void = { _ in }, _ body: (Rail, ControlRoomFixture) async throws -> Void
    ) async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let room = fixture.makeController(activate: activate)
        let grid = fixture.makeGrid(for: room)
        grid.place("review", in: 0)
        let view = ControlRoomWindow(controller: room, grid: grid, initialState: ControlRoomWindowState(isRail: true, showsEnded: showsEnded))
            .environment(\.controlRoomPaneTmux, Views.sleepingClient)
        try await Views.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Views.expectSoon { room.isOpen && Views.terminals(in: window).count == 1 }
            await room.settle()
            ControlRoomHosting.spin(0.2)
            try await body(Rail(window: window, room: room, grid: grid), fixture)
        }
    }

    @Test func theRowLiesOverThePanesAndMovesNothing() async throws {
        try await show { rail, _ in
            let terminal = try #require(Views.terminals(in: rail.window).first)
            let before = (Views.sidebarWidth(in: rail.window), rail.frame(terminal), rail.frame(try rail.item(.chat("migrate"))))
            #expect(abs(before.0 - ControlRoomWindow.railWidth) < 1)
            // Each kind of item, a chat that ended too.
            let ended = try #require(rail.room.ended.first)
            for pick in [ControlRoomPick.everyone, .chat(ended.id), .chat("migrate")] {
                let card = try await rail.rest(on: pick)
                let (item, row) = (rail.frame(try rail.item(pick)), rail.frame(card))
                #expect(abs(row.minX - (item.midX - ControlRoomRailRowPlace.avatarCenter(of: pick))) < 1 && abs(row.midY - item.midY) < 1, "\(pick): \(row) on \(item)")
                #expect(abs(row.width - 270) < 1 && (30...60).contains(row.height), "\(pick): \(row)")
                let past = CGPoint(x: row.maxX - 12, y: row.midY)
                #expect(rail.frame(terminal).minX < past.x)
                #expect(rail.hit(past)?.isDescendant(of: card) == true && rail.hit(past)?.acceptsFirstResponder == false)
                #expect(rail.hit(CGPoint(x: item.midX, y: item.midY))?.isDescendant(of: card) == true)
                // Nothing beside it is taken.
                #expect(rail.hit(CGPoint(x: row.maxX + 12, y: row.midY))?.isDescendant(of: card) == false)
                #expect(rail.hit(CGPoint(x: past.x, y: row.maxY + 4))?.isDescendant(of: card) == false)
            }
            #expect(Views.sidebarWidth(in: rail.window) == before.0 && rail.frame(terminal) == before.1)
            #expect(rail.frame(try rail.item(.chat("migrate"))) == before.2)
            let card = try #require(rail.card)
            let over = CGPoint(x: rail.frame(card).maxX - 12, y: rail.frame(card).midY)
            try rail.item(.chat("migrate")).mouseExited(with: Rail.pointer(.mouseExited, rail.window))
            await Views.expectSoon("the row stayed") { rail.card == nil }
            #expect(rail.hit(over)?.isDescendant(of: terminal) == true)
        }
    }

    @Test func theRowTakesClicksAndNoKeyboard() async throws {
        let opened = OpenedChats()
        try await show(activate: { opened.ids.append($0) }) { rail, _ in
            let holder = rail.window.firstResponder
            let row = rail.frame(try await rail.rest(on: .chat("migrate")))
            // On its avatar, its title, its end.
            for x in [row.minX + 24, row.midX, row.maxX - 3] {
                rail.room.filter.chat = nil
                Views.click(at: CGPoint(x: x, y: row.midY), in: rail.window)
                await Views.expectSoon("nothing picked at \(x)") { rail.room.filter.chat == "migrate" }
                // The next click is no second one.
                try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1))
            }
            #expect(opened.ids.isEmpty && rail.window.firstResponder === holder && rail.card != nil)
            let content = try #require(rail.window.contentView)
            let point = content.convert(CGPoint(x: row.midX, y: row.midY), to: nil)
            for click in 1...2 {
                ControlRoomRowDragTests.send([
                    ControlRoomRowDragTests.event(.leftMouseDown, point, rail.window, clicks: click),
                    ControlRoomRowDragTests.event(.leftMouseUp, point, rail.window, after: 0.05, clicks: click),
                ], to: rail.window)
            }
            await Views.expectSoon("the double click did nothing") { opened.ids == ["migrate"] }
            #expect(rail.window.firstResponder === holder)
        }
    }

    @Test func theRowIsDraggedAndGoes() async throws {
        try await show { rail, _ in
            let card = try await rail.rest(on: .chat("migrate"))
            let row = rail.frame(card)
            let catcher = DragCatcher()
            defer { catcher.stop() }
            let start = try #require(rail.window.contentView).convert(CGPoint(x: row.midX, y: row.midY), to: nil)
            ControlRoomRowDragTests.drag(from: start, by: CGSize(width: 60, height: 0), in: rail.window)
            await Views.expectSoon("the row stayed") { (try? rail.item(.chat("migrate")).model?.hover.shown) == .some(nil) }
            #expect(catcher.count == 1)
            ControlRoomHosting.spin(0.05)
            #expect(card.window != nil, "the drag comes from it")
            #expect(rail.hit(CGPoint(x: row.maxX - 12, y: row.midY))?.isDescendant(of: card) == false, "the pane under it takes the drop")
        }
    }

    enum End: CaseIterable { case picker, card, openList, otherWindow, scroll, chatGone }

    @Test(arguments: End.allCases) func theRowGoes(end: End) async throws {
        try await show(showsEnded: false) { rail, fixture in
            _ = try await rail.rest(on: .chat("migrate"))
            let item = try rail.item(.chat("migrate"))
            let model = try #require(item.model)
            // As when the pointer leaves the row's item with what covers it; a scroll leaves it there.
            switch end {
            case .picker: rail.grid.openPicker(for: 1)
            case .card:
                let past = PastChatsFixture()
                rail.grid.pastChats = past.past
                rail.grid.continueEnded(try #require(rail.room.ended.first { $0.chat.agent == .claudeCode }))
                #expect(await yields { rail.grid.showsCard })
            case .openList: Views.press("0", characters: "0", modifiers: .command, keyCode: 29, in: rail.window)
            case .otherWindow: NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: rail.window)
            case .scroll:
                let clip = try #require(item.enclosingScrollView?.contentView)
                clip.setBoundsOrigin(CGPoint(x: 0, y: clip.bounds.minY + 6))
                #expect(model.hover.shown == nil)
            case .chatGone:
                fixture.lists.claude.removeAll { $0.id == "migrate" }
                rail.room.receive([HookEvent(time: fixture.now, name: .sessionEnd, sessionID: "migrate")], from: .claudeCode)
                await rail.room.settle()
            }
            if end != .scroll {
                await Views.expectSoon("the row stayed") { model.hover.shown == nil && rail.card == nil }
            }
            if [.picker, .card].contains(end) {
                item.mouseEntered(with: Rail.pointer(.mouseEntered, rail.window))
                #expect(model.hover == ControlRoomRailHover(), "none comes under it")
            }
        }
    }

    @Test func withReduceMotionTheRowIsThereAtOnce() {
        #expect(ControlRoomMotion(reduceMotion: true).hover == nil && ControlRoomMotion(reduceMotion: false).hover != nil)
    }

    /// Pictures for a look, with `WORKDECK_CONTROL_ROOM_RENDER` set to a folder.
    @Test(.enabled(if: ControlRoomHosting.renderFolder != nil)) func renderTheRow() async throws {
        let folder = try #require(ControlRoomHosting.renderFolder)
        for (name, pick) in [("chat", ControlRoomPick.chat("migrate")), ("everyone", .everyone)] {
            for dark in [true, false] {
                let fixture = ControlRoomFixture()
                await fixture.fill()
                let room = fixture.makeController()
                let grid = fixture.makeGrid(for: room)
                grid.place("review", in: 0)
                fixture.tmux.names["migrate"] = "migrate"
                grid.place("migrate", in: 1)
                let view = ControlRoomWindow(controller: room, grid: grid, initialState: ControlRoomWindowState(isRail: true, showsEnded: true))
                    .environment(\.controlRoomPaneTmux, try ControlRoomPaneScreens.client())
                try await ControlRoomHosting.render(
                    view, size: CGSize(width: 1280, height: 760), dark: dark, to: folder.appending(path: "task-13a-rail-\(name)-\(dark ? "dark" : "light").png")
                ) {
                    await room.settle()
                    // The panes' screens come from a process.
                    let contents = NSApp.windows.compactMap(\.contentView)
                    await Views.expectSoon("no screen came") {
                        contents.flatMap { Views.views(ControlRoomTerminal.self, in: $0) }.contains { Views.screen(of: $0).contains("ReviewScreen") }
                    }
                    let items = contents.flatMap { Views.views(ControlRoomRailItem.ItemView.self, in: $0) }
                    guard let item = items.first(where: { $0.pick == pick }), let window = item.window else { return }
                    item.mouseEntered(with: Rail.pointer(.mouseEntered, window))
                }
            }
        }
    }
}
