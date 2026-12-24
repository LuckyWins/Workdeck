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
        hover.enteredRow(a)
        hover.left(a)
        #expect(hover.due == nil, "it is on the row")
        hover.leftRow(a)
        #expect(hover.shown == a && hover.due == .milliseconds(100))
        hover.enteredRow(a)
        #expect(hover.due == nil, "back in time")
        hover.leftRow(a)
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

    /// A chat at work moves up the list each time it does something: the row the pointer is on stays through that.
    @Test func aRowStaysWhileTheListMovesUnderIt() {
        let moved = [ControlRoomPick.everyone, b, a]
        // On the row, whatever slides under it.
        var hover = shown(a)
        hover.enteredRow(a)
        hover.left(a)
        hover.listChanged(to: moved)
        hover.entered(b, moved: false)
        #expect(hover.shown == a && hover.due == nil)
        // The item that is there by now has its row once the pointer is off this one.
        hover.leftRow(a)
        #expect(hover.shown == b && hover.due == nil)

        // On the avatar: the pointer did not move, in either order.
        for leavesFirst in [true, false] {
            hover = shown(a)
            if leavesFirst { hover.left(a, moved: false) }
            hover.listChanged(to: moved)
            hover.entered(b, moved: false)
            if !leavesFirst { hover.left(a, moved: false) }
            #expect(hover.shown == a && hover.due == nil)
            hover.moved(over: b)
            #expect(hover.shown == b, "it moved")
        }
        // With nothing where it was, until the pointer moves.
        hover = shown(a)
        hover.listChanged(to: moved)
        hover.left(a, moved: false)
        #expect(hover.shown == a && hover.isSlidAway && hover.due == .milliseconds(100))
        hover.timeCame()
        #expect(hover == ControlRoomRailHover())

        // In its menu.
        hover = shown(a)
        hover.enteredRow(a)
        hover.menuChanged(isOpen: true)
        hover.leftRow(a)
        hover.listChanged(to: moved)
        #expect(hover.shown == a && hover.due == nil)
        // A rest is not begun anew, and the time to come back goes on.
        hover = ControlRoomRailHover()
        hover.entered(a)
        hover.listChanged(to: moved)
        #expect(hover.item == a && hover.due == .milliseconds(150))
        hover.timeCame()
        hover.left(a)
        hover.listChanged(to: moved)
        #expect(hover.shown == a && hover.due == .milliseconds(100))
    }

    @Test func aRowGoesWithItsChat() {
        var hover = shown(a)
        hover.enteredRow(a)
        hover.listChanged(to: [.everyone, b])
        #expect(hover == ControlRoomRailHover())
        hover.entered(a)
        hover.listChanged(to: [.everyone, b])
        #expect(hover == ControlRoomRailHover())
    }

    /// What was told of one row does not hold for the next.
    @Test func beingOnARowEndsWithIt() {
        var hover = shown(a)
        hover.enteredRow(a)
        hover.leftRow(a)
        hover.entered(b)
        // The last row, as it fades.
        hover.enteredRow(a)
        hover.left(b)
        #expect(hover.shown == b && hover.due == .milliseconds(100))
        hover.enteredRow(b)
        hover.leftRow(a)
        #expect(hover.shown == b && hover.due == nil)
    }

    /// The drag comes from that view whatever the list does.
    @Test func aDragKeepsItsViewWhateverTheListDoes() {
        var hover = shown(a)
        hover.dragBegan()
        let dragged = hover
        hover.listChanged(to: [.everyone, b, a])
        hover.listChanged(to: [.everyone, b])
        #expect(hover == dragged)
        hover.scrolled()
        hover.hide()
        hover.entered(b, moved: false)
        #expect(hover.dragged == a && hover.shown == nil)
        hover.entered(b)
        #expect(hover.dragged == nil)
    }

    /// The view the drag comes from must outlive it.
    @Test func aDragTakesTheRowAndKeepsItsView() {
        var hover = shown(a)
        hover.enteredRow(a)
        hover.dragBegan()
        #expect(hover.shown == nil && hover.dragged == a && hover.due == nil)
        hover.leftRow(a)
        #expect(hover.due == nil)
        hover.entered(b)
        #expect(hover.dragged == nil && hover.shown == nil && hover.due == .milliseconds(150))
        // One from the rail's own avatar, before any row showed.
        hover.dragBegan()
        #expect(hover == ControlRoomRailHover())
    }

    @Test func aRowStaysWhileItsMenuIsOpen() {
        var hover = shown(a)
        hover.enteredRow(a)
        hover.left(a)
        hover.menuChanged(isOpen: true)
        hover.leftRow(a)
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
        let load: LoadModel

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

        /// Somewhere else each time, as the pointer moves, but nowhere near a row; or at `place`, where it was.
        static func pointer(_ type: NSEvent.EventType, _ window: NSWindow, at place: CGPoint? = nil) -> NSEvent {
            NSEvent.enterExitEvent(
                with: type, location: place ?? CGPoint(x: -Double.random(in: 1...10_000), y: 0), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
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
        showsEnded: Bool = true, more: Int = 0, height: CGFloat = 900, activate: @escaping (String) -> Void = { _ in }, others: OtherMacs? = nil,
        _ body: (Rail, ControlRoomFixture) async throws -> Void
    ) async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        for number in 0..<more {
            let time = fixture.now.addingTimeInterval(-9_000 - Double(number))
            fixture.lists.claude.append(ClaudeSession(id: "more-\(number)", cwd: "/p/tools", status: .idle, since: time, lastEventAt: time))
        }
        let room = fixture.makeController(activate: activate, otherMacs: others)
        others?.onChange = { room.otherMacChanged($0) }
        let grid = fixture.makeGrid(for: room)
        grid.place("review", in: 0)
        let load = LoadModel(read: { nil }, chats: { [:] })
        let view = ControlRoomWindow(controller: room, grid: grid, load: load, initialState: ControlRoomWindowState(isRail: true, showsEnded: showsEnded))
            .environment(\.controlRoomPaneTmux, Views.sleepingClient)
        try await Views.show(view, size: CGSize(width: 1400, height: height)) { window in
            await Views.expectSoon { room.isOpen && Views.terminals(in: window).count == 1 }
            await room.settle()
            ControlRoomHosting.spin(0.2)
            try await body(Rail(window: window, room: room, grid: grid, load: load), fixture)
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

    /// Its row is the open list's, and goes with its Mac's link; the Mac's name over it has none.
    @Test func anotherMacsChatHasItsRow() async throws {
        let others = OtherMacs()
        func seen(_ status: MacStatus) -> SeenMac { SeenMac(id: .mini, name: "mini", fullName: "Mac mini — sam.rivers", version: "1.6.0", status: status) }
        others.update([seen(.connected(since: fixedNow))])
        let session = ClaudeSession(id: "c1", cwd: "/Users/sam/api-server", status: .idle, since: fixedNow, lastEventAt: fixedNow)
        others.receive(.made([MacChat(session, title: "Migrate", tmuxSession: "c1")]), from: .mini)
        try await show(others: others) { rail, _ in
            let pick = ControlRoomPick.chat(try #require(MacChatID.make(.mini, "c1")))
            let card = try await rail.rest(on: pick)
            #expect(abs(rail.frame(card).midY - rail.frame(try rail.item(pick)).midY) < 1)
            #expect(try ControlRoomMacRowsTests.list(in: rail.window).contains { $0.shows("mini") && !$0.shows("sam") })
            // This Mac's chats come first, and the name stands between.
            let last = try #require(rail.room.live.last)
            #expect(rail.frame(try rail.item(pick)).minY - rail.frame(try rail.item(.chat(last.id))).maxY > 18)
            others.update([seen(.offline(.noAnswer, since: fixedNow))])
            await Views.expectSoon("the row stayed") { rail.card == nil }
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
                // The next click is no second one. In time the host had: while another test holds the main actor the row still
                // waits for a second click, and takes one that comes as that ends for neither.
                await ControlRoomHosting.poll(timeout: .seconds(NSEvent.doubleClickInterval + 0.1)) { false }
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

    enum Held: CaseIterable { case onTheRow, onTheAvatar, onTheAvatarWithNothingUnder, inItsMenu, dragged }

    /// Another chat does something and comes to the top.
    @Test(arguments: Held.allCases) func theRowStaysAsTheListMoves(held: Held) async throws {
        try await show(showsEnded: false) { rail, fixture in
            let pick = ControlRoomPick.chat("review")
            let card = try await rail.rest(on: pick)
            let (item, frame) = (try rail.item(pick), rail.frame(card))
            let model = try #require(item.model)
            let place = CGPoint(x: -5, y: 0)
            model.pointer = { _ in place }
            item.mouseEntered(with: Rail.pointer(.mouseEntered, rail.window, at: place))
            let catcher = DragCatcher()
            defer { catcher.stop() }
            switch held {
            case .onTheRow, .inItsMenu:
                card.mouseEntered(with: Rail.pointer(.mouseEntered, rail.window))
                item.mouseExited(with: Rail.pointer(.mouseExited, rail.window))
                if held == .inItsMenu { NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nil) }
            case .onTheAvatar, .onTheAvatarWithNothingUnder: break
            case .dragged:
                let start = try #require(rail.window.contentView).convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)
                ControlRoomRowDragTests.drag(from: start, by: CGSize(width: 60, height: 0), in: rail.window)
                await Views.expectSoon("no drag") { model.hover.dragged == pick }
            }
            for (step, id) in ["migrate", "review"].enumerated() {
                let before = rail.room.live.map(\.id)
                let time = fixture.now.addingTimeInterval(Double(step) - 5)
                let index = try #require(fixture.lists.claude.firstIndex { $0.id == id })
                fixture.lists.claude[index].lastEventAt = time
                rail.room.receive([HookEvent(time: time, name: .preToolUse, sessionID: id)], from: .claudeCode)
                await rail.room.settle()
                #expect(rail.room.live.map(\.id) != before, "nothing moved")
                ControlRoomHosting.spin(0.05)
                guard step == 0 else { continue }
                // What AppKit tells of as items slide under a pointer that is still.
                if [.onTheAvatar, .onTheAvatarWithNothingUnder].contains(held) {
                    item.mouseExited(with: Rail.pointer(.mouseExited, rail.window, at: place))
                }
                if held == .onTheAvatar {
                    try rail.item(.chat("migrate")).mouseEntered(with: Rail.pointer(.mouseEntered, rail.window, at: place))
                }
            }
            await ControlRoomHosting.poll(timeout: .milliseconds(400)) { false }
            #expect(card.window != nil && rail.card === card && rail.frame(card) == frame)
            #expect(held == .dragged ? model.hover.dragged == pick : model.hover.shown == pick)
            if held == .onTheAvatarWithNothingUnder {
                model.pointer = { _ in CGPoint(x: -50, y: 0) }
                await Views.expectSoon("it stayed once the pointer moved") { rail.card == nil }
            }
            if held == .inItsMenu { NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: nil) }
        }
    }

    /// Nobody else tells of the pointer.
    @Test func theItemAndTheRowWatchThePointer() async throws {
        try await show { rail, _ in
            let card = try await rail.rest(on: .chat("migrate"))
            let watched: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect]
            let views: [(NSView, NSTrackingArea.Options)] = [(try rail.item(.chat("migrate")), watched), (card, watched.union(.cursorUpdate))]
            for (view, wanted) in views {
                #expect(view.trackingAreas.contains { $0.options.isSuperset(of: wanted) && $0.owner === view }, "\(type(of: view))")
            }
        }
    }

    /// The row a drag began on lies unseen over a terminal.
    @Test func anUnseenRowHasNoPointerOfItsOwn() async throws {
        try await show { rail, _ in
            let card = try await rail.rest(on: .chat("migrate"))
            #expect(card.pointerArea == card.bounds)
            let model = try #require(try rail.item(.chat("migrate")).model)
            model.dragBegan()
            await Views.expectSoon("the drag took no row") { model.hover.dragged != nil }
            #expect(card.window != nil && card.pointerArea == nil)
        }
    }

    enum End: CaseIterable { case picker, card, isCovered, openList, otherWindow, scroll, chatGone }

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
            // What runs lies over the window: `ControlRoomRailRowLayer.isCovered`.
            case .isCovered: rail.load.toggleList()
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
            if [.picker, .card, .isCovered].contains(end) {
                item.mouseEntered(with: Rail.pointer(.mouseEntered, rail.window))
                #expect(model.hover == ControlRoomRailHover(), "none comes under it")
            }
        }
    }

    /// The item goes, the pointer goes on along the row, and the time comes before AppKit tells of it.
    @Test func aRowStaysUnderAPointerNobodyToldOfYet() async throws {
        try await show { rail, _ in
            let card = try await rail.rest(on: .chat("migrate"))
            let item = try rail.item(.chat("migrate"))
            let model = try #require(item.model)
            let place = CGPoint(x: -5, y: 0)
            model.pointer = { _ in place }
            item.mouseEntered(with: Rail.pointer(.mouseEntered, rail.window, at: place))
            item.mouseExited(with: Rail.pointer(.mouseExited, rail.window, at: place))
            #expect(model.hover.isSlidAway)
            let onRow = card.convert(CGPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
            model.pointer = { _ in onRow }
            await ControlRoomHosting.poll(timeout: .milliseconds(400)) { false }
            #expect(model.hover.shown == .chat("migrate") && model.hover.due == nil && rail.card === card)
            card.mouseExited(with: Rail.pointer(.mouseExited, rail.window))
            await Views.expectSoon("the row stayed") { rail.card == nil }
        }
    }

    /// The item's view goes with its line in the list, the row stays under the pointer.
    @Test func aRowWithoutItsItemGoesWithTheWindowsFocus() async throws {
        try await show { rail, _ in
            let card = try await rail.rest(on: .chat("migrate"))
            let item = try rail.item(.chat("migrate"))
            let model = try #require(item.model)
            card.mouseEntered(with: Rail.pointer(.mouseEntered, rail.window))
            item.removeFromSuperview()
            #expect(item.window == nil && model.hover.shown == .chat("migrate"))
            model.windowLeft(NSWindow())
            #expect(model.hover.shown != nil, "another window")
            model.windowLeft(rail.window)
            #expect(model.hover.shown == nil)
        }
    }

    /// With the rail at its end a chat that goes makes the list shorter, which moves what is seen of it: nobody scrolled.
    @Test func aShorterListIsNoScroll() async throws {
        try await show(showsEnded: false, more: 30, height: 500) { rail, fixture in
            let clip = try #require(try rail.item(.everyone).enclosingScrollView?.contentView)
            // The list knows its height only once its rows were seen.
            var end = 0.0
            while let last = clip.documentView.map({ $0.frame.maxY - clip.bounds.height }), last > end + 1 {
                end = last
                clip.scroll(to: CGPoint(x: 0, y: end))
                clip.enclosingScrollView?.reflectScrolledClipView(clip)
                ControlRoomHosting.spin(0.2)
            }
            #expect(end > 300 && abs(clip.bounds.minY - end) < 1, "\(end)")
            // The topmost chat that is seen whole.
            let items = Views.views(ControlRoomRailItem.ItemView.self, in: clip).map { ($0.pick, $0.convert($0.bounds, to: clip)) }
            let pick = try #require(items.filter { clip.bounds.contains($0.1) && $0.0 != .everyone }.min { $0.1.minY < $1.1.minY }?.0)
            let card = try await rail.rest(on: pick)
            let model = try #require(try rail.item(pick).model)
            card.mouseEntered(with: Rail.pointer(.mouseEntered, rail.window))
            let before = clip.bounds.minY
            var seen: [String] = []
            let watch = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { _ in
                MainActor.assumeIsolated { seen.append("\(clip.bounds.minY) of \(clip.documentView?.frame.height ?? 0)") }
            }
            defer { NotificationCenter.default.removeObserver(watch) }
            fixture.lists.claude.removeAll { ["more-3", "more-4", "more-5"].contains($0.id) }
            rail.room.receive([HookEvent(time: fixture.now, name: .sessionEnd, sessionID: "more-3")], from: .claudeCode)
            await rail.room.settle()
            await ControlRoomHosting.poll(timeout: .milliseconds(600)) { false }
            #expect(clip.bounds.minY < before, "\(seen)")
            #expect(model.hover.shown == pick && rail.card === card, "\(seen)")
            clip.setBoundsOrigin(CGPoint(x: 0, y: clip.bounds.minY - 6))
            #expect(model.hover.shown == nil, "that is a scroll")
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
