import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// The list's Macs, and the card that removes one (other Macs spec §5, §6, artboards 0P, 0Q and 0H). One test at a time, as
/// every card's.
@MainActor
@Suite(.serialized)
struct ControlRoomMacRowsTests {
    private typealias Views = ControlRoomGridViewsTests
    private typealias Cards = ControlRoomNewChatCardTests
    private let cards = ControlRoomNewChatCardTests()

    /// Mac mini and Studio, added; the one answers, the other as told.
    private func added(_ studio: FakeSSH.Answer) throws -> ControlRoomMacsFixture {
        let macs = try ControlRoomMacsFixture(added: [.made(addresses: ["mac-mini.local"]), .made("Studio", id: .studio, addresses: ["studio.local"])])
        macs.ssh.answers = ["mac-mini.local": .mac(.made()), "studio.local": studio]
        return macs
    }

    private static func isOnline(_ macs: ControlRoomMacsFixture, _ id: MacID = .mini) -> Bool {
        if case .connected = macs.controller.macs.first(where: { $0.id == id })?.status { true } else { false }
    }

    /// The lines of the list's column.
    static func list(in window: NSWindow) throws -> [ControlRoomNewChatCardTests.Line] {
        // The glass is left blank in a picture of the window, and its rows' labels are black over it.
        let table = try #require(window.contentView.flatMap { Views.views(NSTableView.self, in: $0).first })
        let drawn = try #require(table.bitmapImageRepForCachingDisplay(in: table.bounds))
        table.cacheDisplay(in: table.bounds, to: drawn)
        return try Cards.lines(in: try #require(drawn.cgImage), of: table, area: table.bounds, over: .white).map { line in
            Cards.Line(text: line.text, frame: table.convert(line.frame, to: window.contentView))
        }
    }

    /// Whether the card, on a dark window, has its orange line: the text recognizer passes over it.
    static func showsWarning(in window: NSWindow) throws -> Bool {
        let card = try #require(Views.shownCardFrame(in: window))
        let pixels = try Cards.Pixels(window, dark: true)
        return stride(from: card.minY, to: card.maxY, by: 1).contains { y in
            stride(from: card.minX, to: card.midX, by: 0.5).contains { pixels.isNear((0xFF, 0xB3, 0x40), at: CGPoint(x: $0, y: y)) }
        }
    }

    /// The Remove card's lines, whole and its texts alone: the recognizer passes over some in the one and reads them in the other.
    private static func cardLines(in window: NSWindow) throws -> [Cards.Line] {
        let card = try #require(Views.shownCardFrame(in: window))
        return try [card, card.divided(atDistance: card.height * 0.4, from: .minYEdge).slice, card.divided(atDistance: card.height * 0.65, from: .minYEdge).slice]
            .flatMap { try Cards.lines(in: window, area: $0) }
    }

    // MARK: The list

    @Test func withoutMacsOnlyAddShows() async throws {
        let macs = try ControlRoomMacsFixture()
        try await cards.showWindow { window, _, grid in
            grid.macs = macs.macs
            var add: Cards.Line?
            await Views.expectSoon("no Add a Mac") {
                add = (try? Self.list(in: window))?.first { $0.shows("Add a Mac") }
                return add != nil
            }
            let lines = try Self.list(in: window)
            #expect(!lines.contains { $0.text.uppercased() == "MACS" || $0.shows("Mac mini M2 Pro") }, "\(lines.map(\.text))")
            Views.click(at: try #require(add).frame.center, in: window)
            guard case .addMac = grid.dialogs.open else { return #expect(Bool(false), "it opened no card") }
            #expect(macs.isLooking)
            grid.dialogs.close()
            #expect(!macs.isLooking)
        }
    }

    /// The headings say what the section at the bottom did, and "Add a Mac" alone stays there.
    @Test func theHeadingsSayTheStates() async throws {
        let macs = try added(.nothing)
        macs.controller.start()
        #expect(await ControlRoomHosting.poll { Self.isOnline(macs) })
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let room = fixture.makeController(otherMacs: macs.controller.others)
        let grid = fixture.makeGrid(for: room)
        grid.macs = macs.macs
        room.isOpen = true
        await room.settle()
        try await Views.show(ListAlone(room: room, grid: grid, shown: ShownEnded()), size: CGSize(width: 280, height: 900)) { window in
            var lines: [Cards.Line] = []
            await Views.expectSoon { window.contentView.map { !Views.views(NSTableView.self, in: $0).isEmpty } == true }
            await Views.expectSoon("no headings: \(lines.map(\.text))") {
                lines = (try? Self.list(in: window)) ?? []
                return lines.contains { $0.shows("connecting") }
            }
            var last: CGFloat = 0
            for text in ["This Mac", "mini", "Studio", "Ended", "Add a Mac"] {
                let line = try #require(lines.first { $0.shows(text) && $0.frame.minY > last }, "no \(text): \(lines.map(\.text))")
                last = line.frame.minY
            }
            #expect(!lines.contains { $0.text.uppercased() == "MACS" || $0.text == "+" })
            let content = try #require(window.contentView)
            await Views.expectSoon { ((try? Self.list(in: window))?.last?.frame.maxY).map { (10..<32).contains(content.bounds.height - $0) } == true }
            let table = try #require(Views.views(NSTableView.self, in: content).first)
            let scroll = try #require(table.enclosingScrollView)
            #expect(table.frame.height <= scroll.frame.height - scroll.contentInsets.top, "It scrolls with nothing to show")
        }
        room.isOpen = false
        macs.controller.stop()
    }

    /// Rows over them come and go: the section stays at the window's bottom.
    @Test(arguments: [400.0, 700]) func rowsThatGoLeaveTheSectionAtTheBottom(height: Double) async throws {
        let macs = try ControlRoomMacsFixture()
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let room = fixture.makeController()
        let grid = fixture.makeGrid(for: room)
        grid.macs = macs.macs
        let shown = ShownEnded()
        try await Views.show(ListAlone(room: room, grid: grid, shown: shown), size: CGSize(width: 280, height: height)) { window in
            await Views.expectSoon { window.contentView.map { !Views.views(NSTableView.self, in: $0).isEmpty } == true }
            @MainActor func gap() -> CGFloat? {
                guard let add = (try? Self.list(in: window))?.first(where: { $0.shows("Add a Mac") }), let content = window.contentView else { return nil }
                return content.bounds.height - add.frame.maxY
            }
            // A longer list than the window has the section at its end, which only a scroll shows.
            if height > 500 { await Views.expectSoon("not at the bottom: \(gap() ?? -1)") { gap().map { (10..<32).contains($0) } == true } }
            for showsEnded in height > 500 ? [false, true, false] : [false] {
                withAnimation(.smooth(duration: 0.25)) { shown.value = showsEnded }
                await ControlRoomHosting.poll(timeout: .milliseconds(500)) { false }
                await Views.expectSoon("Ended \(showsEnded): \(gap() ?? -1)") { gap().map { (10..<32).contains($0) } == true }
            }
            fixture.lists.claude.removeAll { $0.id == "migrate" }
            room.receive([HookEvent(time: fixture.now, name: .sessionEnd, sessionID: "migrate")], from: .claudeCode)
            await room.settle()
            await ControlRoomHosting.poll(timeout: .milliseconds(500)) { false }
            await Views.expectSoon("a chat ended: \(gap() ?? -1)") { gap().map { (10..<32).contains($0) } == true }
        }
    }

    /// The table keeps its height while there is room under its rows: that the section's own row moved is all there is to see.
    @Test func theSectionsPlaceIsToldAsItsRowMoves() async throws {
        let (scroll, table) = (NSScrollView(frame: CGRect(x: 0, y: 0, width: 200, height: 400)), NSTableView(frame: CGRect(x: 0, y: 0, width: 200, height: 400)))
        let row = NSTableRowView(frame: CGRect(x: 0, y: 300, width: 200, height: 40))
        let probe = ControlRoomListPlace.Probe(frame: CGRect(x: 0, y: 0, width: 200, height: 40))
        scroll.documentView = table
        table.addSubview(row)
        var tops: [CGFloat] = []
        probe.onChange = { top, _ in tops.append(top) }
        let window = OffscreenWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 200, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        row.addSubview(probe)
        await Views.expectSoon("\(tops)") { tops == [300] }
        row.setFrameOrigin(CGPoint(x: 0, y: 100))
        await Views.expectSoon("\(tops)") { tops == [300, 100] }
        row.setFrameOrigin(CGPoint(x: 0, y: 100.4))
        await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
        #expect(tops.count == 2, "less than half a point")
        // The list has it in another of its rows.
        let other = NSTableRowView(frame: CGRect(x: 0, y: 200, width: 200, height: 40))
        table.addSubview(other)
        other.addSubview(probe)
        probe.look()
        await Views.expectSoon("\(tops)") { tops == [300, 100, 200] }
        other.setFrameOrigin(CGPoint(x: 0, y: 50))
        await Views.expectSoon("\(tops)") { tops == [300, 100, 200, 50] }
        window.close()
    }

    @MainActor @Observable final class ShownEnded {
        var value = true
    }

    private struct ListAlone: View {
        let room: ControlRoomController
        let grid: ControlRoomGridController
        @Bindable var shown: ShownEnded

        var body: some View {
            ControlRoomSidebar(controller: room, state: Binding(
                get: { ControlRoomWindowState(showsEnded: shown.value) }, set: { shown.value = $0.showsEnded }
            ), grid: grid)
            // The rows slide to their places, as in the app.
            .transaction { $0.disablesAnimations = false }
        }
    }

    /// Beside the name while there is room, else whole under it.
    @Test func aLongStateWraps() {
        func height(_ note: String, _ width: CGFloat) -> CGFloat {
            ControlRoomHosting.size(of: ControlRoomMacHeadingLabel(name: "Mac mini", note: note, look: .offline).frame(width: width)).height
        }
        let one = height("offline · 18:04", 200)
        #expect(one < 18)
        #expect(height("Workdeck isn't running there", 200) > one + 10)
        #expect(height("Another Mac answers at its address. Nothing was sent.", 200) > one + 24)
    }

    @Test func theMenuFitsTheState() async throws {
        typealias Rows = ControlRoomMacHeading
        #expect(Rows.actions(for: nil) == [.settings])
        // Settings opens this Mac's, so no other Mac has it.
        #expect(Rows.actions(for: .connected(since: fixedNow)) == [.rename, .remove])
        #expect(Rows.actions(for: .connecting) == [.tryNow, .rename, .remove])
        #expect(Rows.actions(for: .offline(.removedThere, since: nil)).map(\.title) == ["Try Now", "Rename", "Remove"])

        let macs = try added(.ends(255, errors: "ssh: connect to host studio.local port 22: Operation timed out\r\n"))
        let (room, defaults) = (ControlRoomFixture(), makeTestDefaults())
        let grid = room.makeGrid(for: room.makeController(), defaults: defaults)
        grid.macs = macs.macs
        func heading(_ id: MacID?) -> Rows {
            Rows(part: ControlRoomListPart(mac: id, groups: []), mac: macs.controller.others.macs.first { $0.id == id }, macs: macs.macs, grid: grid)
        }
        heading(nil).perform(.settings)
        #expect(macs.settingsOpened == 1)
        macs.controller.start()
        #expect(await ControlRoomHosting.poll { Self.isOnline(macs) && !macs.ssh.tried.filter { $0.hasPrefix("studio") }.isEmpty })
        let tried = macs.ssh.tried.count
        heading(.studio).perform(.tryNow)
        #expect(await ControlRoomHosting.poll { macs.ssh.tried.count == tried + 1 })
        macs.controller.stop()
    }

    // MARK: Ways to the cards

    @Test func addAMacFromTheNewChatCard() async throws {
        let macs = try ControlRoomMacsFixture()
        try await cards.showWindow { window, _, grid in
            grid.macs = macs.macs
            try await cards.open(grid, in: window)
            let link = try #require(Cards.stop("Other Macs", in: window))
            #expect(link.accessibilityLabel() == "Other Macs, Add a Mac" && link.accessibilityRole() == .button)
            Views.click(link, in: window)
            guard case .addMac = grid.dialogs.open else { return #expect(Bool(false), "it opened no card") }
            await Views.expectSoon("the line did not take the keyboard") {
                (window.firstResponder as? NSView)?.superview?.superview?.accessibilityLabel() == ControlRoomText.addMacPlaceholder
                    || Cards.field(ControlRoomText.addMacPlaceholder, in: window)?.currentEditor() === window.firstResponder
            }
        }
    }

    /// Nothing typed or picked there is lost, however the other card is done.
    @Test func theNewChatCardComesBackAsItWas() async throws {
        let macs = try ControlRoomMacsFixture()
        try await cards.showWindow { window, controller, grid in
            grid.macs = macs.macs
            let model = try await cards.open(grid, in: window)
            let project = try #require(model.projects.last)
            model.find(project.name)
            model.pick(project)
            await model.settle()
            (model.place, model.message, model.agent) = (.worktree, "Fix the header", .codex)
            await model.settle()
            @MainActor func isBack() -> Bool { if case let .newChat(shown) = grid.dialogs.open { shown === model } else { false } }
            for way in ["Esc", "Cancel", "Add Mac"] {
                #expect(isBack())
                Views.click(try #require(Cards.stop("Other Macs", in: window)), in: window)
                guard case let .addMac(adding) = grid.dialogs.open else { return #expect(Bool(false), "it opened no card") }
                await Views.expectSoon { Cards.field(ControlRoomText.addMacPlaceholder, in: window) != nil }
                switch way {
                case "Esc": Cards.escape(in: window)
                case "Cancel": grid.dialogs.close()
                default:
                    macs.announce()
                    adding.picked = ControlRoomMacsFixture.mini
                    await Views.expectSoon { adding.canAdd }
                    Cards.return(in: window)
                    // Its last step first.
                    await Views.expectSoon { if case .added = adding.step { true } else { false } }
                    #expect(!isBack())
                    try await Task.sleep(for: .milliseconds(550))
                    Cards.return(in: window)
                }
                await Views.expectSoon("\(way) lost the card") { isBack() }
                #expect(!macs.isLooking)
                await Views.expectSoon("the search did not take the keyboard") {
                    Cards.field(ControlRoomText.newChatFind, in: window)?.currentEditor().map { $0 === window.firstResponder } == true
                }
            }
            #expect(model.message == "Fix the header" && model.project == project && model.query == project.name)
            #expect(model.place == .worktree && model.agent == .codex)
            // A second Return, or Esc, meant for the card before starts nothing and loses nothing.
            grid.dialogs.openAddMac()
            grid.dialogs.close()
            Cards.escape(in: window)
            Cards.return(in: window)
            #expect(isBack() && !model.isStarting)
            try await Task.sleep(for: .milliseconds(550))
            Cards.escape(in: window)
            #expect(grid.dialogs.open == nil)
            // Only from there: another Add a Mac brings no card back, and neither does a window that closed meanwhile.
            #expect(grid.openAddMac())
            grid.dialogs.close()
            #expect(grid.dialogs.open == nil)
            #expect(grid.openNewChat())
            grid.dialogs.openAddMac()
            controller.isOpen = false
            controller.isOpen = true
            #expect(grid.dialogs.open == nil && !macs.isLooking)
            #expect(grid.openAddMac())
            grid.dialogs.close()
            #expect(grid.dialogs.open == nil)
        }
    }

    /// From Settings: the window opens first and shows the card then, first run's after it.
    @Test func aClosedWindowOpensWithTheCard() async throws {
        let macs = try added(.nothing)
        macs.controller.start()
        let (room, defaults) = (ControlRoomFixture(), makeTestDefaults())
        let controller = room.makeController()
        var broughtForward = 0
        let grid = ControlRoomGridController(controlRoom: controller, store: ControlRoomGridStore(defaults: defaults), bringForward: { broughtForward += 1 })
        controller.onOpenChange = { grid.windowOpenChanged($0) }
        #expect(!grid.openAddMac() && broughtForward == 0)
        grid.macs = macs.macs
        #expect(grid.openAddMac() && broughtForward == 1 && grid.dialogs.open == nil && !macs.isLooking)
        controller.isOpen = true
        guard case .addMac = grid.dialogs.open else { return #expect(Bool(false), "it opened no card") }
        #expect(macs.isLooking)
        // One card at a time: the window comes forward with the one it has.
        #expect(!grid.openRemoveMac(.mini) && broughtForward == 2)
        controller.isOpen = false
        #expect(!macs.isLooking)
        controller.isOpen = true
        #expect(grid.dialogs.open == nil)
        #expect(!grid.openRemoveMac(MacID("11111111-52d4-4c1a-9f6e-2a8d7b1c4e50")!) && grid.openRemoveMac(.mini))
        guard case let .removeMac(model) = grid.dialogs.open else { return #expect(Bool(false), "it opened no card") }
        #expect(model.name == "Mac mini")
        controller.isOpen = false
        macs.controller.stop()
    }

    // MARK: Rename

    @Test func aMacIsRenamedOnItsCard() async throws {
        let macs = try ControlRoomMacsFixture(added: [.made("Mac mini — sam.rivers"), .made("Studio", id: .studio)])
        macs.controller.start()
        try await cards.showWindow { window, _, grid in
            grid.macs = macs.macs
            var field: NSTextField? { Cards.field(ControlRoomText.renameMacField, in: window) }
            var name: String? { macs.controller.macs.first?.name }
            @MainActor func open() async throws -> RenameMacModel {
                #expect(grid.openRenameMac(.mini))
                guard case let .renameMac(model) = grid.dialogs.open else { throw CocoaError(.fileNoSuchFile) }
                await Views.expectSoon("the field did not take the keyboard") { field?.currentEditor().map { $0 === window.firstResponder } == true }
                return model
            }
            @MainActor func type(_ text: String) async {
                field?.currentEditor()?.selectAll(nil)
                for letter in text { Cards.type(letter, in: window) }
                await Views.expectSoon { field?.stringValue == text }
            }
            #expect(!grid.openRenameMac(MacID("11111111-52d4-4c1a-9f6e-2a8d7b1c4e50")!))
            let model = try await open()
            #expect(model.fullName == "Mac mini — sam.rivers" && field?.stringValue == "mini")
            #expect(!grid.openRenameMac(.studio), "one card at a time")
            let lines = try Self.cardLines(in: window)
            for text in ["Rename", "sam.rivers", "Up to 12 characters. Empty gives the suggested name back.", "Cancel"] {
                #expect(lines.contains { $0.shows(text) }, "no \(text): \(lines.map(\.text))")
            }
            await type("Attic")
            // A slip beside the card loses nothing typed.
            grid.dialogs.dimClicked()
            #expect(grid.dialogs.open != nil)
            Cards.escape(in: window)
            #expect(grid.dialogs.open == nil && name == "mini")
            // From the menu.
            ControlRoomMacHeading(
                part: ControlRoomListPart(mac: .mini, groups: []), mac: macs.controller.others.macs.first { $0.id == .mini }, macs: macs.macs, grid: grid
            ).perform(.rename)
            await Views.expectSoon("the field did not take the keyboard") { field?.currentEditor().map { $0 === window.firstResponder } == true }
            await type("Office")
            Cards.return(in: window)
            await Views.expectSoon { grid.dialogs.open == nil && name == "Office" }
            _ = try await open()
            await type(" ")
            Cards.return(in: window)
            await Views.expectSoon { grid.dialogs.open == nil && name == "mini" }
        }
        #expect(ControlRoomText.renameMacTitle("Mac mini — sam.rivers") == "Rename “Mac mini — sam.rivers”")
        macs.controller.stop()
    }

    /// The name is left as it is, and the other way round.
    @Test func aMacsIconIsPickedOnItsCard() async throws {
        let macs = try ControlRoomMacsFixture(added: [.made("Mac mini — sam.rivers")])
        macs.controller.start()
        try await cards.showWindow { window, _, grid in
            grid.macs = macs.macs
            #expect(grid.openRenameMac(.mini))
            guard case let .renameMac(model) = grid.dialogs.open else { return #expect(Bool(false), "it opened no card") }
            await Views.expectSoon("the field did not take the keyboard") { Cards.field(ControlRoomText.renameMacField, in: window)?.currentEditor() != nil }
            #expect(model.icon == .mini && !model.isChanged)
            @MainActor func stop(_ icon: MacIcon) throws -> ControlRoomCardStop.Stop {
                try #require(Views.views(ControlRoomCardStop.Stop.self, in: window.contentView!).first { $0.accessibilityLabel() == ControlRoomMacIconPicker.spoken(icon) })
            }
            let all = try MacIcon.allCases.map(stop)
            #expect(Set(all.map(\.frame.width)).count == 1 && Set(all.map { $0.convert($0.bounds, to: nil).minY }).count == 1, "one row")
            #expect(window.makeFirstResponder(try stop(.studio)))
            Cards.type(" ", in: window)
            await Views.expectSoon("not picked") { model.icon == .studio }
            #expect(model.isChanged && macs.controller.macs.first?.icon == .mini, "nothing before Rename")
            Cards.return(in: window)
            await Views.expectSoon("not kept") { grid.dialogs.open == nil && macs.controller.macs.first?.icon == .studio }
            #expect(macs.controller.macs.first?.name == "mini")
        }
        macs.controller.stop()
    }

    /// The number that tells it from another is not its name: a name left as it is stays the suggestion.
    @Test func anUnchangedNameIsNotKept() throws {
        let macs = try ControlRoomMacsFixture(added: [.made(), .made(id: .studio)])
        macs.controller.start()
        let model = try #require(RenameMacModel(.studio, macs: macs.controller))
        #expect(model.text == "mini 2" && !model.isChanged)
        model.rename()
        macs.controller.rename(.mini, to: "Office")
        #expect(macs.controller.macs.map(\.name) == ["Office", "mini"])
        macs.controller.stop()
    }

    /// A Mac's names are for the screen: nothing that is logged or dumped has them.
    @Test func whatNamesAMacDoesNotTellIt() throws {
        let macs = try ControlRoomMacsFixture(added: [.made()])
        macs.controller.start()
        defer { macs.controller.stop() }
        let model = try #require(RenameMacModel(.mini, macs: macs.controller))
        model.text = "Office"
        let seen = try #require(macs.controller.macs.first)
        func told(_ value: Any) -> String {
            var dumped = ""
            dump(value, to: &dumped)
            return "\(value) \(String(reflecting: value)) \(dumped)"
        }
        for text in [told(seen), told([seen]), told(model), told(ControlRoomDialogs.Kind.renameMac(model))] {
            for name in ["mini", "Office"] { #expect(!text.contains(name), "\(text)") }
        }
    }

    // MARK: Remove

    @Test func offlineRemoveSaysTheKeyStays() async throws {
        let macs = try added(.nothing)
        macs.controller.start()
        #expect(await ControlRoomHosting.poll { Self.isOnline(macs) })
        try await cards.showWindow { window, _, grid in
            grid.macs = macs.macs
            #expect(grid.openRemoveMac(.studio))
            await Views.expectSoon { Views.shownCard(in: window) != nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            let lines = try Self.cardLines(in: window)
            for text in ["Remove Studio?", "Its chats leave this Mac. Chats there keep running.", "Cancel", "Remove"] {
                let isShown = lines.contains { $0.shows(text) }
                #expect(isShown, "no \(text): \(lines.map(\.text))")
            }
            #expect(try Self.showsWarning(in: window))
            #expect(ControlRoomText.removeMacKeyStays("Studio")
                == "Studio is offline, so this Mac's key stays there. Take it out there too, in Workdeck's Settings → Macs.")
            Cards.return(in: window)
            await Views.expectSoon { grid.dialogs.open == nil }
            #expect(macs.controller.macs.map(\.id) == [.mini])
            // Esc removes nothing.
            #expect(grid.openRemoveMac(.mini))
            await Views.expectSoon { Views.shownCard(in: window) != nil }
            Cards.escape(in: window)
            #expect(grid.dialogs.open == nil && macs.controller.macs.count == 1)
        }
        macs.controller.stop()
    }

    /// A Mac that took this one's key out has nothing left to take out: as the command says it.
    @Test func aMacThatRemovedThisOneKeepsNoKey() async throws {
        let macs = try added(.refusal(.notPaired))
        macs.controller.start()
        #expect(await ControlRoomHosting.poll {
            if case .offline(.removedThere, _) = macs.controller.macs.first(where: { $0.id == .studio })?.status { true } else { false }
        })
        let model = try #require(RemoveMacModel(.studio, macs: macs.controller))
        #expect(!model.keyStays && ControlRoomText.removeMacMessage(keyStays: model.keyStays, isGone: model.isKeyGone)
            == "Its chats leave this Mac. Chats there keep running.")
        let isDone = await model.remove()
        #expect(isDone && !model.keyStays && model.isKeyGone && macs.controller.macs.map(\.id) == [.mini])
        macs.controller.stop()
    }

    /// One that does not say it did is gone from here all the same: the card says so then, and can only be closed.
    @Test func anOnlineMacIsAskedToTakeTheKeyOut() async throws {
        let macs = try added(.mac(.made("Studio", id: .studio)))
        let gate = TestGate()
        var answers: [LinkAnswer] = [.done, .failed("Not now")]
        macs.ssh.onAsk = { _ in
            await gate.wait()
            return answers.removeFirst()
        }
        macs.controller.start()
        #expect(await ControlRoomHosting.poll { Self.isOnline(macs) && Self.isOnline(macs, .studio) })
        try await cards.showWindow { window, _, grid in
            grid.macs = macs.macs
            @MainActor func open(_ id: MacID) async throws -> RemoveMacModel {
                #expect(grid.openRemoveMac(id))
                guard case let .removeMac(model) = grid.dialogs.open else { throw CocoaError(.fileNoSuchFile) }
                await Views.expectSoon { Views.shownCard(in: window) != nil }
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
                return model
            }
            let studio = try await open(.studio)
            let lines = try Self.cardLines(in: window)
            #expect(lines.contains { $0.shows("Remove Studio?") })
            #expect(ControlRoomText.removeMacMessage(keyStays: studio.keyStays, isGone: studio.isKeyGone)
                == "Its chats leave this Mac, and this Mac's key is taken out there. Chats there keep running.")
            #expect(try !Self.showsWarning(in: window))
            Cards.return(in: window)
            await Views.expectSoon { studio.isRemoving }
            // Under way, nothing answers it.
            Cards.return(in: window)
            Cards.escape(in: window)
            grid.dialogs.dimClicked()
            #expect(grid.dialogs.open != nil && !studio.keyStays)
            gate.open()
            await Views.expectSoon { grid.dialogs.open == nil }
            #expect(macs.controller.macs.map(\.id) == [.mini])

            let mini = try await open(.mini)
            Cards.return(in: window)
            await Views.expectSoon { mini.isUnconfirmed }
            #expect(macs.controller.macs.isEmpty)
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            let after = try Self.cardLines(in: window)
            #expect(try Self.showsWarning(in: window))
            #expect(after.contains { $0.text == "Close" })
            #expect(!after.contains { $0.text == "Cancel" || $0.text == "Remove" }, "\(after.map(\.text))")
            grid.dialogs.dimClicked()
            #expect(grid.dialogs.open != nil, "A slip took the only word of it away")
            Cards.return(in: window)
            #expect(await ControlRoomHosting.poll { grid.dialogs.open == nil })
        }
        #expect(answers.isEmpty)
        macs.controller.stop()
    }
}
