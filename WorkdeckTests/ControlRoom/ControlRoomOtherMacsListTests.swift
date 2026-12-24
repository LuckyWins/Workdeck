import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Workdeck

/// Other Macs' chats in the list, and what the list and a pane's header say of their Macs (other Macs spec §6, artboards 0P, 0Q).
@MainActor
@Suite(.serialized)
struct ControlRoomOtherMacsListTests {
    private typealias Views = ControlRoomGridViewsTests
    private typealias Drags = ControlRoomRowDragTests

    private let fixture = ControlRoomFixture()
    private let defaults = makeTestDefaults()
    private let link = ManualClock()
    private let seen = Seen()

    @MainActor private final class Seen { var broughtForward = 0 }

    private struct Room {
        let room: ControlRoomController
        let grid: ControlRoomGridController
        let others: OtherMacs
    }

    private static func name(_ id: String, on mac: MacID = .mini) -> String { MacChatID.make(mac, id)! }

    private func mac(_ status: MacStatus = .connected(since: fixedNow), _ id: MacID = .mini, _ name: String = "Mac mini") -> SeenMac {
        SeenMac(id: id, name: name, fullName: name, version: "1.6.0", status: status)
    }

    /// A chat in `project` that was last heard of `ago` seconds before the fixture's now.
    private func chat(_ id: String, _ status: SessionStatus = .working, project: String = "api-server", ago: TimeInterval = 60, title: String? = nil,
                      step: String? = nil, tmux: String? = nil) -> MacChat {
        let time = fixture.now.addingTimeInterval(-ago)
        var session = ClaudeSession(id: id, cwd: "/Users/sam/\(project)", status: status, since: time, lastEventAt: time)
        session.action = step
        return MacChat(session, title: title, tmuxSession: tmux)
    }

    /// This Mac has "here" in api-server, in its tmux, and `there` runs on Mac mini.
    private func make(there: [MacChat] = [], grid setup: ControlRoomGrid? = nil, open: Bool = true, hasTmux: Bool = true) async -> Room {
        let time = fixture.now.addingTimeInterval(-300)
        fixture.lists.claude = [ClaudeSession(id: "here", cwd: "/p/api-server", status: .idle, since: time, lastEventAt: time)]
        fixture.tmux.isAvailable = hasTmux
        fixture.tmux.names = hasTmux ? ["here": "here"] : [:]
        ControlRoomGridStore(defaults: defaults).save(setup ?? ControlRoomGrid(layout: .twoByOne, slots: [], pinned: [0, 1]))
        let others = OtherMacs(clock: link)
        let room = fixture.makeController(otherMacs: others)
        let seen = seen
        let grid = ControlRoomGridController(
            controlRoom: room, store: ControlRoomGridStore(defaults: defaults), bringForward: { seen.broughtForward += 1 }
        )
        room.onOpenChange = { grid.windowOpenChanged($0) }
        others.onChange = { room.otherMacChanged($0) }
        others.update([mac()])
        let made = Room(room: room, grid: grid, others: others)
        say(there, in: made)
        if open {
            room.isOpen = true
            await room.settle()
        }
        return made
    }

    private func say(_ chats: [MacChat], from id: MacID = .mini, in made: Room) {
        link.advance(by: .seconds(1))
        made.others.receive(.made(chats), from: id)
    }

    private func row(_ id: String, in made: Room) throws -> ControlRoomChat {
        try #require(made.room.listedLive.first { $0.id == id })
    }

    private func text(_ id: String, in made: Room) throws -> ControlRoomRowText {
        ControlRoomSidebar.text(of: try row(id, in: made), in: made.room)
    }

    // MARK: A row

    @Test func aRowNamesItsMac() async throws {
        let made = await make(there: [
            chat("c1", title: "Settings over CLI", step: "Run the tests", tmux: "c1"), chat("c2", .idle, step: "Edit old.swift", tmux: "c2"), chat("c3"),
        ])
        let working = try text(Self.name("c1"), in: made)
        #expect((working.title, working.mac, working.line, working.isOrange) == ("Settings over CLI", "Mac mini", "Run the tests", false))
        let idle = try text(Self.name("c2"), in: made)
        #expect((idle.mac, idle.line) == ("Mac mini", "idle"), "what it did last is no state")
        #expect(try text(Self.name("c3"), in: made).line == "working")
        #expect(working.help.contains("Mac mini"))
        #expect(ControlRoomChatRow.railHelp(working).contains("Mac mini"))
        #expect(ControlRoomChatRow.railLabel(working, agent: .claudeCode, state: .live(.working)) == "Settings over CLI, Mac mini, Claude Code, working")
        // The name it has here now.
        made.others.update([SeenMac(id: .mini, name: "Office", fullName: "Mac mini — sam.rivers", version: "1.6.0", status: .connected(since: fixedNow))])
        let renamed = try text(Self.name("c1"), in: made)
        #expect(renamed.mac == "Office" && renamed.help == "Settings over CLI · Mac mini — sam.rivers · Claude Code")
        #expect(ControlRoomChatRow.railHelp(renamed) == "Settings over CLI · Mac mini — sam.rivers")
        #expect(ControlRoomChatRow.railLabel(renamed, agent: .claudeCode, state: .live(.working)) == "Settings over CLI, Mac mini — sam.rivers, Claude Code, working")
        #expect(try text(Self.name("c3"), in: made).help == "Not in Workdeck's tmux on Mac mini — sam.rivers, so it can't be opened here.")
        #expect(made.grid.macName(of: Self.name("c1")) == "Office" && made.grid.macFullName(of: Self.name("c1")) == "Mac mini — sam.rivers")
        made.room.isOpen = false
    }

    @Test func aWaitingChatThereIsOrange() async throws {
        let made = await make(there: [chat("c1", .waiting, step: "Bash: npm run migrate", tmux: "c1")])
        let waiting = try text(Self.name("c1"), in: made)
        #expect((waiting.line, waiting.isOrange, waiting.isWaiting) == ("needs you", true, true))
        made.room.isOpen = false
    }

    @Test func thisMacsRowsAreAsBefore() async throws {
        let made = await make(there: [chat("c1")])
        let here = try text("here", in: made)
        #expect(here.mac == nil && here.line == "idle" && !here.help.contains("Mac mini"))
        #expect(ControlRoomChatRow.railLabel(here, agent: .claudeCode, state: .live(.idle)) == "\(here.title), Claude Code, idle")
        made.room.isOpen = false
    }

    /// Neither a row's words nor its Mac are in what a log or a report would print.
    @Test func itsWordsStayOnTheScreen() async throws {
        let made = await make(there: [chat("c1", title: "Secret", step: "Run the tests")])
        let row = try row(Self.name("c1"), in: made)
        for printed in ["\(row)", String(reflecting: row), Mirror(reflecting: row).children.map { "\($0)" }.joined()] {
            for word in ["Secret", "Run the tests", "Mac mini"] { #expect(!printed.contains(word), "\(word)") }
        }
        made.room.isOpen = false
    }

    // MARK: The list

    /// The list alone in a window.
    private func showList(_ made: Room, isRail: Bool = false, _ body: (NSWindow) async throws -> Void) async throws {
        let list = ControlRoomSidebar(controller: made.room, state: .constant(ControlRoomWindowState(isRail: isRail)), grid: made.grid)
        try await Views.show(list, size: CGSize(width: isRail ? 72 : 270, height: 500)) { window in
            await Views.expectSoon("no list") { Self.table(in: window).map { $0.numberOfRows > 1 } == true }
            ControlRoomHosting.spin(0.2)
            try await body(window)
        }
    }

    private static func table(in window: NSWindow) -> NSTableView? {
        window.contentView.flatMap { Views.views(NSTableView.self, in: $0).first }
    }

    /// The chat's row, by the one group the list has: Everyone, the header, then the chats by their last activity.
    private static func place(ofChat index: Int, in window: NSWindow) throws -> CGPoint {
        let table = try #require(table(in: window))
        let frame = table.convert(table.rect(ofRow: 2 + index), to: nil)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private static func click(_ point: CGPoint, in window: NSWindow) {
        Drags.send([Drags.event(.leftMouseDown, point, window), Drags.event(.leftMouseUp, point, window, after: 0.05)], to: window)
    }

    private static func press(_ key: Int, in window: NSWindow) {
        let text = switch key {
        case kVK_DownArrow: String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case kVK_UpArrow: String(UnicodeScalar(NSUpArrowFunctionKey)!)
        default: "\r"
        }
        Views.press(text, characters: text, modifiers: key == kVK_Return ? [] : [.numericPad, .function], keyCode: UInt16(key), in: window)
    }

    @Test func itStandsInItsRepository() async throws {
        let made = await make(there: [chat("c1", ago: 60), chat("c2", project: "landing", ago: 30)])
        let groups = ControlRoomGroup.groups(made.room.listedLive)
        #expect(groups.map(\.project) == ["landing", "api-server"])
        #expect(groups.last?.chats.map(\.id) == [Self.name("c1"), "here"])
        // ↑↓ walk them, and the list shows them: Everyone, two headers, three chats.
        try await showList(made) { window in
            #expect(Self.table(in: window)?.numberOfRows == 6)
        }
        try await showList(made, isRail: true) { window in
            // A rail's header is there, and empty.
            #expect(Self.table(in: window)?.numberOfRows == 6)
        }
        made.others.update([mac(.offline(.noAnswer, since: fixture.now))])
        #expect(made.room.listedLive.map(\.id) == ["here"], "its chats leave the list with it")
        made.room.isOpen = false
    }

    @Test func aClickOpensItEveryoneStays() async throws {
        let made = await make(there: [chat("c1", tmux: "c1")])
        try await showList(made) { window in
            made.room.filter.chat = "here"
            Self.click(try Self.place(ofChat: 0, in: window), in: window)
            await Views.expectSoon("not picked") { made.room.picked == .chat(Self.name("c1")) }
            #expect(made.room.filter.chat == nil, "the chat panel is this Mac's")
            #expect(made.grid.grid.slot(of: Self.name("c1")) != nil && made.grid.focusRequest != nil)
            // A chat here is picked in its place; its click opens nothing.
            made.grid.focusHandled()
            Self.click(try Self.place(ofChat: 1, in: window), in: window)
            await Views.expectSoon { made.room.picked == .chat("here") }
            #expect(made.room.filter.chat == "here" && made.grid.focusRequest == nil)
        }
        made.room.isOpen = false
    }

    @Test func arrowsOpenNothing() async throws {
        let made = await make(there: [chat("c1", tmux: "c1")])
        try await showList(made) { window in
            await Views.expectSoon("the list took no keyboard") {
                window.selectNextKeyView(nil)
                Self.press(kVK_DownArrow, in: window)
                return made.room.picked == .chat(Self.name("c1"))
            }
            #expect(made.room.filter.chat == nil && made.grid.grid.slot(of: Self.name("c1")) == nil && seen.broughtForward == 0)
            Self.press(kVK_DownArrow, in: window)
            #expect(made.room.picked == .chat("here"))
            Self.press(kVK_UpArrow, in: window)
            #expect(made.room.picked == .chat(Self.name("c1")))
            // Return opens it.
            Self.press(kVK_Return, in: window)
            #expect(made.grid.grid.slot(of: Self.name("c1")) != nil)
        }
        made.room.isOpen = false
    }

    @Test func outsideTmuxItOnlySaysWhy() async throws {
        let made = await make(there: [chat("c1")])
        let id = Self.name("c1")
        #expect(try text(id, in: made).help == "Not in Workdeck's tmux on Mac mini, so it can't be opened here.")
        #expect(ControlRoomSidebar.dragPayload(for: try row(id, in: made)) == nil)
        try await showList(made) { window in
            Self.click(try Self.place(ofChat: 0, in: window), in: window)
            await Views.expectSoon("not picked") { made.room.picked == .chat(id) }
            #expect(made.grid.grid.onScreen.isEmpty && made.grid.focusRequest == nil && seen.broughtForward == 0)
        }
        made.room.isOpen = false
    }

    @Test func withoutTmuxHereItSaysWhatItTakes() async throws {
        for (hasTmux, help) in [(true, nil), (false, "To open it here, this Mac needs tmux.")] as [(Bool, String?)] {
            let made = await make(there: [chat("c1", title: "Migrate", tmux: "c1"), chat("c2")], hasTmux: hasTmux)
            #expect(try text(Self.name("c1"), in: made).help == help ?? "Migrate · Mac mini · Claude Code")
            #expect(try text(Self.name("c2"), in: made).help.hasPrefix("Not in Workdeck's tmux on Mac mini"))
            #expect(try !text("here", in: made).help.contains("tmux"))
            made.room.isOpen = false
        }
    }

    /// A click in the notch on a chat that no pane takes: its row may be far down the list, open or collapsed, and the window
    /// may only be opening.
    @Test(.hangGuard, arguments: [false, true], [false, true]) func theNotchScrollsToTheRow(isRail: Bool, isOpen: Bool) async throws {
        let made = await make(there: (0..<40).map { chat("c\($0)", ago: 60 + TimeInterval($0)) }, open: isOpen)
        if !isOpen {
            made.grid.showOtherMacsChat(Self.name("c35"))
            made.room.isOpen = true
            await made.room.settle()
        }
        try await showList(made, isRail: isRail) { window in
            let table = try #require(Self.table(in: window))
            @MainActor func isSeen(_ index: Int) -> Bool { table.visibleRect.insetBy(dx: 0, dy: -1).contains(table.rect(ofRow: 2 + index)) }
            if isOpen {
                #expect(!isSeen(35))
                made.grid.showOtherMacsChat(Self.name("c35"))
            }
            await Views.expectSoon("the row is not in sight") { isSeen(35) }
            // Another, back up; and the same one again once the user has scrolled away.
            for index in [2, 35] {
                made.grid.showOtherMacsChat(Self.name("c\(index)"))
                await Views.expectSoon("not \(index)") { isSeen(index) }
            }
            table.scrollRowToVisible(0)
            #expect(!isSeen(35))
            made.grid.showOtherMacsChat(Self.name("c35"))
            await Views.expectSoon("not again") { isSeen(35) }
        }
        made.room.isOpen = false
    }

    @Test func itsDragLandsInAPane() async throws {
        let made = await make(there: [chat("c1", tmux: "c1")])
        let payload = try #require(ControlRoomSidebar.dragPayload(for: try row(Self.name("c1"), in: made)))
        #expect(payload == Self.name("c1"), "its Mac's ID and the session's name, and nothing else of it")
        #expect(made.grid.accepts([payload], in: 1) && made.grid.drop([payload], in: 1))
        #expect(made.grid.grid.session(in: 1) == Self.name("c1") && made.grid.isPinned(1))
        // No Mac here has it.
        #expect(!made.grid.accepts([Self.name("c1", on: .studio)], in: 0))
        made.room.isOpen = false
    }

    /// The highlight is one: whatever the feed is given next takes it, and it goes with its row and with the window.
    @Test func theHighlightGoesWithItsRow() async {
        let made = await make(there: [chat("c1")])
        let pick = ControlRoomPick.chat(Self.name("c1"))
        made.room.pick(pick)
        #expect(made.room.picked == pick && made.room.filter.chat == nil)
        made.room.filter.chat = "here"
        #expect(made.room.picked == .chat("here"))
        made.room.pick(pick)
        made.room.pick(.everyone)
        #expect(made.room.picked == .everyone)
        made.room.pick(pick)
        say([], in: made)
        #expect(made.room.picked == .everyone)
        say([chat("c1")], in: made)
        made.room.pick(pick)
        made.room.isOpen = false
        #expect(made.room.picked == .everyone)
    }

    /// From the notch: a chat that no pane takes has its row highlighted, the window open or not, with tmux here or without.
    @Test(arguments: [true, false], [true, false]) func theNotchHighlightsWhatNoPaneTakes(isOpen: Bool, hasTmux: Bool) async {
        let made = await make(there: [chat("c1"), chat("c2", tmux: "c2")], open: isOpen, hasTmux: hasTmux)
        made.grid.showOtherMacsChat(Self.name("c1"))
        #expect(seen.broughtForward == 1)
        if !isOpen {
            made.room.isOpen = true
            await made.room.settle()
        }
        #expect(made.room.picked == .chat(Self.name("c1")) && made.room.filter.chat == nil)
        // One a pane takes leaves the list as it is.
        made.room.pick(.everyone)
        made.grid.showOtherMacsChat(Self.name("c2"))
        #expect(made.room.picked == (hasTmux ? .everyone : .chat(Self.name("c2"))))
        #expect((made.grid.grid.slot(of: Self.name("c2")) != nil) == hasTmux)
        made.room.isOpen = false
    }

    @Test func theChatPanelKnowsNoOtherMac() async {
        let made = await make(there: [chat("c1", .waiting, title: "Migrate", tmux: "c1")])
        made.room.pick(.chat(Self.name("c1")))
        #expect(made.room.composerChats.map(\.sessionID) == ["here"])
        #expect(made.room.everyoneLine == nil && made.room.live.map(\.id) == ["here"])
        #expect(ComposerFeed(made.room.filter) == .everyone)
        _ = made.room.composer.edit("@", caret: 1, in: .everyone)
        #expect(made.room.composerPicker(in: .everyone, caret: 1)?.entries.map(\.address) == [.all, .chat("here")])
        made.room.isOpen = false
    }

    // MARK: The Macs

    @Test func theMacsCountTheirChats() async throws {
        let macs = try ControlRoomMacsFixture()
        let others = macs.controller.others
        others.update([mac(), mac(.connected(since: fixedNow), .studio, "Studio"), mac(.offline(.noAnswer, since: fixture.now), MacID("5b0e7a1c-52d4-4c1a-9f6e-2a8d7b1c4e50")!, "Office")])
        let grid = fixture.makeGrid(for: fixture.makeController(), defaults: defaults)
        func said(_ id: MacID?, chats: Int = 2, waiting: Int = 0) -> ControlRoomMacRow {
            let rows = ControlRoomMacRows(macs: macs.macs, grid: grid, chats: chats, waiting: waiting)
            let mac = id.flatMap { id in others.macs.first { $0.id == id } }
            return rows.macRow(mac?.name ?? "MacBook Pro", status: mac?.status, id: id, now: fixture.now)
        }
        #expect(said(nil).note == "2 chats" && !said(nil).isWaiting)
        #expect(said(nil, waiting: 1).note == "1 waits" && said(nil, waiting: 1).isWaiting)
        #expect(said(.mini).note == "connected", "it has not said yet")
        others.receive(.made([chat("c1"), chat("c2", .idle)]), from: .mini)
        others.receive(.made([chat("c1", .waiting), chat("c2", .waiting), chat("c3")]), from: .studio)
        #expect(said(.mini).note == "2 chats" && !said(.mini).isWaiting)
        #expect(said(.studio).note == "2 wait" && said(.studio).isWaiting)
        #expect(said(.studio).spoken == "Studio, 2 wait")
        let office = try #require(others.macs.last)
        #expect(said(office.id).note.hasPrefix("offline · ") && !said(office.id).isWaiting)
        // Orange is drawn.
        let orange = try #require(ControlRoomPixels(said(.studio), width: 220, dark: true))
        let plain = try #require(ControlRoomPixels(said(.mini), width: 220, dark: true))
        func isOrange(_ pixels: ControlRoomPixels) -> Bool {
            let color = pixels.color(at: CGPoint(x: 4, y: pixels.size.height / 2))
            return color.red > 0.9 && color.green > 0.4 && color.green < 0.75 && color.blue < 0.3
        }
        #expect(isOrange(orange) && !isOrange(plain), "the dot")
    }

    // MARK: A pane's header

    private func look(_ mac: String?, title: String = "Pricing table on phones", state: String = "needs you") -> ControlRoomPaneLook {
        ControlRoomPaneLook(slot: 0, project: "landing", title: title, account: "work", state: state, stateTint: .orange, border: .plain, isEnded: false, mac: mac)
    }

    @Test func voiceOverNamesTheMac() {
        #expect(look("Mac mini").spoken(isDetached: false) == "Pane 1, landing, Pricing table on phones, Mac mini, needs you")
        var short = look("mini")
        short.macFullName = "Mac mini — sam.rivers"
        #expect(short.spoken(isDetached: false) == "Pane 1, landing, Pricing table on phones, Mac mini — sam.rivers, needs you")
        #expect(look(nil).spoken(isDetached: false) == "Pane 1, landing, Pricing table on phones, needs you")
    }

    /// Mac name first, down to what can be read, then the title; the account goes before either the Mac or the project does.
    @Test func aLongMacNameIsCutBeforeTheTitle() throws {
        typealias Layout = ControlRoomPaneHeaderLayout
        func mac(_ available: CGFloat, name: CGFloat = 160) -> CGFloat {
            Layout.mac(name, available: available, fixed: 200, project: 60, title: 150, spacing: 7)
        }
        // 200 and the project, the title and the Mac with their gaps: 584 holds all.
        #expect(mac(600) == 160 && mac(584) == 160)
        #expect(mac(540) == 116, "the title is whole still")
        #expect(mac(480) == Layout.minimumMac && mac(360) == Layout.minimumMac, "now the title gives way")
        #expect(mac(600, name: 40) == 40 && mac(360, name: 40) == 40, "a short one is never cut")
        #expect(mac(290) == 0, "the project would be cut past reading")

        func pixels(_ look: ControlRoomPaneLook, _ width: CGFloat) throws -> ControlRoomPixels {
            let header = ControlRoomPaneHeader(look: look, isZoomed: false, isPinned: false, onPick: {}, onZoom: {}, onTogglePin: {}, onClose: {})
            guard let pixels = ControlRoomPixels(header, width: width, dark: true) else { throw CocoaError(.fileReadCorruptFile) }
            return pixels
        }
        func differ(_ a: ControlRoomPixels, _ b: ControlRoomPixels) -> Bool {
            stride(from: CGFloat(0), to: a.size.width, by: 0.5).contains { x in
                stride(from: CGFloat(2), to: a.size.height - 2, by: 0.5).contains { y in
                    abs(a.color(at: CGPoint(x: x, y: y)).red - b.color(at: CGPoint(x: x, y: y)).red) > 0.02
                }
            }
        }
        var home = look("Mac mini")
        home = ControlRoomPaneLook(slot: 0, project: "landing", title: home.title, account: "home", state: home.state, stateTint: .orange, border: .plain, isEnded: false, mac: "Mac mini")
        // Wide: the account is there. Narrow: it is gone, and the Mac is not.
        #expect(try differ(pixels(look("Mac mini"), 460), pixels(home, 460)))
        for width in [296, 262] as [CGFloat] {
            #expect(try !differ(pixels(look("Mac mini"), width), pixels(home, width)), "the account at \(width)")
        }
        #expect(try differ(pixels(look("Mac mini"), 262), pixels(look("Studio 2"), 262)), "the Mac")
    }

    @Test(.hangGuard) func aPanesHeaderHasTheMacsName() async throws {
        let made = await make(there: [chat("c1", title: "Migrate", tmux: "c1")])
        made.grid.macs = try ControlRoomMacsFixture().macs
        #expect(made.grid.show(session: Self.name("c1"), isNew: false))
        try await Views.show(ControlRoomGridView(grid: made.grid, controlRoom: made.room), size: CGSize(width: 1000, height: 500)) { window in
            let content = try #require(window.contentView)
            await Views.expectSoon("no pane names it") {
                ControlRoomMarkdownViewTests.elements(in: content) { $0.value(forKey: "accessibilityLabel") as? String }
                    .contains { $0.hasPrefix("Pane 1, api-server, Migrate, Mac mini") }
            }
        }
        made.room.isOpen = false
    }
}
