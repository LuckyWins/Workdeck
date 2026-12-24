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
    /// `here`: more of this Mac's, in landing.
    private func make(here: [String] = [], there: [MacChat] = [], grid setup: ControlRoomGrid? = nil, open: Bool = true, hasTmux: Bool = true) async -> Room {
        let time = fixture.now.addingTimeInterval(-300)
        fixture.lists.claude = [ClaudeSession(id: "here", cwd: "/p/api-server", status: .idle, since: time, lastEventAt: time)]
            + here.map { ClaudeSession(id: $0, cwd: "/p/landing", status: .idle, since: time, lastEventAt: time) }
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
        #expect((working.title, working.macFullName, working.line, working.isOrange) == ("Settings over CLI", "Mac mini", "Run the tests", false))
        let idle = try text(Self.name("c2"), in: made)
        #expect((idle.macFullName, idle.line) == ("Mac mini", "idle"), "what it did last is no state")
        #expect(try text(Self.name("c3"), in: made).line == "working")
        #expect(working.help.contains("Mac mini"))
        #expect(ControlRoomChatRow.railHelp(working).contains("Mac mini"))
        #expect(ControlRoomChatRow.railLabel(working, agent: .claudeCode, state: .live(.working)) == "Settings over CLI, Mac mini, Claude Code, working")
        // The name it has here now.
        made.others.update([SeenMac(id: .mini, name: "Office", fullName: "Mac mini — sam.rivers", version: "1.6.0", status: .connected(since: fixedNow))])
        let renamed = try text(Self.name("c1"), in: made)
        #expect(renamed.help == "Settings over CLI · Mac mini — sam.rivers · Claude Code")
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
        #expect(here.macFullName == nil && here.line == "idle" && !here.help.contains("Mac mini"))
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
    private func showList(_ made: Room, isRail: Bool = false, showsEnded: Bool = false, width: CGFloat = 270, _ body: (NSWindow) async throws -> Void) async throws {
        let list = ControlRoomSidebar(controller: made.room, state: .constant(ControlRoomWindowState(isRail: isRail, showsEnded: showsEnded)), grid: made.grid)
        try await Views.show(list, size: CGSize(width: isRail ? 72 : width, height: 500)) { window in
            await Views.expectSoon("no list") { Self.table(in: window).map { $0.numberOfRows > 1 } == true }
            ControlRoomHosting.spin(0.2)
            try await body(window)
        }
    }

    private static func table(in window: NSWindow) -> NSTableView? {
        window.contentView.flatMap { Views.views(NSTableView.self, in: $0).first }
    }

    /// The table's row of "here": after Everyone, This Mac and the repository.
    private static let here = 3

    /// Of a chat there, by its last activity: after "here", the Mac's heading and the one repository. The rail has no This Mac.
    private static func there(_ index: Int, isRail: Bool = false) -> Int { (isRail ? 5 : 6) + index }

    private static func place(ofRow row: Int, in window: NSWindow) throws -> CGPoint {
        let table = try #require(table(in: window))
        let frame = table.convert(table.rect(ofRow: row), to: nil)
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

    /// A Mac's chats come from under its heading and go back there in one piece, the Macs under it with them (the user, 2026-12-25:
    /// the list's own animation brought some rows from above and some from below).
    @Test func aMacUnfoldsFromUnderItsHeading() async throws {
        let made = await make(here: ["b", "c"], there: [chat("c1", ago: 60)])
        let key = ControlRoomFoldMotion.key
        try await showList(made) { window in
            let table = try #require(Self.table(in: window))
            func shift(_ row: Int) -> CGFloat? {
                (table.rowView(atRow: row, makeIfNecessary: false)?.layer?.animation(forKey: key) as? CABasicAnimation)?.fromValue as? CGFloat
            }
            let (rows, heading) = (table.numberOfRows, 1)
            let shown = rows - 5
            #expect(shown > 3)
            // The other Mac's heading, its repository and chat, then "Add a Mac" is not there without `macs`.
            let there = table.rect(ofRow: rows - 3).minY
            Self.click(try Self.place(ofRow: heading, in: window), in: window)
            await Views.expectSoon("not folded") { table.numberOfRows == rows - shown && shift(heading + 1) != nil }
            let up = there - table.rect(ofRow: heading + 1).minY
            #expect(up > 100)
            for row in (heading + 1)..<table.numberOfRows { #expect(shift(row).map { abs($0 - up) < 1 } == true, "\(row): \(String(describing: shift(row)))") }
            let leaving = try #require(Views.views(ControlRoomFoldMotion.Leaving.self, in: window.contentView!.superview!).first)
            #expect(leaving.hitTest(CGPoint(x: leaving.frame.midX, y: leaving.frame.midY)) == nil)
            #expect(abs(leaving.frame.height - up) < 20 && leaving.picture.contentsRect.minY == 0, "the rows right under the heading, not those below")
            await Views.expectSoon("it stays") { leaving.superview == nil }

            Self.click(try Self.place(ofRow: heading, in: window), in: window)
            await Views.expectSoon("not unfolded") { table.numberOfRows == rows && shift(heading + 1) != nil }
            for row in (heading + 1)..<rows { #expect(shift(row).map { abs($0 + up) < 1 } == true, "\(row): \(String(describing: shift(row)))") }
            for row in 0..<rows {
                let isNew = (heading + 1...heading + shown).contains(row)
                #expect((table.rowView(atRow: row, makeIfNecessary: false)?.layer?.mask != nil) == isNew, "\(row)")
            }
            #expect(shift(0) == nil && shift(heading) == nil)
            await Views.expectSoon("a mask stays") { (0..<rows).allSatisfy { table.rowView(atRow: $0, makeIfNecessary: false)?.layer?.mask == nil } }
        }
        made.room.isOpen = false
    }

    @Test func eachMacHasItsPart() async throws {
        let made = await make(there: [chat("c1", ago: 60), chat("c2", project: "landing", ago: 30)])
        #expect(made.room.listParts.map(\.mac) == [nil, .mini])
        #expect(made.room.listParts.map { $0.groups.map(\.project) } == [["api-server"], ["landing", "api-server"]])
        #expect(made.room.listedLive.map(\.id) == ["here", Self.name("c2"), Self.name("c1")])
        // Everyone, two headings, three repositories, three chats.
        try await showList(made) { window in
            #expect(Self.table(in: window)?.numberOfRows == 9)
        }
        try await showList(made, isRail: true) { window in
            // A rail's repository is there, and empty; this Mac has no name there.
            #expect(Self.table(in: window)?.numberOfRows == 8)
        }
        made.others.update([mac(.offline(.noAnswer, since: fixture.now))])
        #expect(made.room.listedLive.map(\.id) == ["here"], "its chats leave the list with it")
        #expect(made.room.listParts.map(\.mac) == [nil, .mini], "and its heading stays")
        try await showList(made, isRail: true) { window in
            #expect(Self.table(in: window)?.numberOfRows == 3, "no name over nothing")
        }
        // Without Macs the list is as it was.
        made.others.update([])
        try await showList(made) { window in
            #expect(Self.table(in: window)?.numberOfRows == 3)
        }
        made.room.isOpen = false
    }

    private static let longName = "Mac mini — sam.rivers"

    private func long(_ name: String, _ status: MacStatus = .connected(since: fixedNow)) -> SeenMac {
        SeenMac(id: .mini, name: name, fullName: Self.longName, version: "1.6.0", status: status)
    }

    /// The short name stands once, over the chats; the long one is a tooltip and VoiceOver's.
    @Test func theHeadingHasTheShortNameAndNoRowTheLong() async throws {
        let made = await make(there: [chat("c1", .waiting, title: "Add last_seen and migrate", tmux: "c1"), chat("c2", .idle, title: "Pricing table")])
        made.others.update([long("sam-macbookp")])
        say([chat("c1", .waiting, title: "Add last_seen and migrate", tmux: "c1"), chat("c2", .idle, title: "Pricing table")], in: made)
        for width in [220, 300] as [CGFloat] {
            try await showList(made, width: width) { window in
                let table = try #require(Self.table(in: window))
                var lines: [String] = []
                await Views.expectSoon("\(width): \(lines)") {
                    lines = ((try? ControlRoomMacRowsTests.list(in: window)) ?? []).map(\.text)
                    return lines.contains { $0.contains("This Mac") } && lines.contains { $0.contains("sam-macbookp") } && lines.contains { $0.contains("1 waits") }
                }
                #expect(!lines.contains { $0.contains("sam.riv") || $0.contains("Mac mini") }, "\(width): \(lines)")
                #expect(abs(table.rect(ofRow: 1).height - table.rect(ofRow: 4).height) < 12, "one line at \(width)")
            }
        }
        made.room.isOpen = false
    }

    /// The corner of an avatar there, and of none here.
    @Test func anAvatarThereHasASmallMac() async throws {
        let made = await make(there: [chat("c1", .idle, title: "Same", tmux: "c1")])
        var here = try row("here", in: made)
        here.title = "Same"
        let there = try row(Self.name("c1"), in: made)
        for isRail in [false, true] {
            func hasMark(_ chat: ControlRoomChat) throws -> Bool {
                let row = ControlRoomChatRow(chat: chat, text: ControlRoomSidebar.text(of: chat, in: made.room), isRail: isRail, now: { fixedNow }, onOpen: nil)
                let pixels = try #require(ControlRoomPixels(row, width: isRail ? 60 : 240, dark: true))
                return stride(from: CGFloat(0), to: 60, by: 0.5).contains { x in
                    stride(from: pixels.size.height / 2, to: pixels.size.height, by: 0.5).contains { y in
                        let color = pixels.color(at: CGPoint(x: x, y: y))
                        return abs(color.red - 0.39) < 0.06 && abs(color.green - 0.82) < 0.06 && color.blue > 0.94
                    }
                }
            }
            #expect(try hasMark(there) && !hasMark(here), "rail: \(isRail)")
        }
        made.room.isOpen = false
    }

    /// What lies under the row, a pick's gray too, shows between the avatar and the mark.
    @Test(arguments: [true, false]) func theMarkHasNoFrame(isRail: Bool) async throws {
        let made = await make(there: [chat("c1", .idle, title: "Same", tmux: "c1")])
        let there = try row(Self.name("c1"), in: made)
        for dark in [true, false] {
            let row = ControlRoomChatRow(chat: there, text: ControlRoomSidebar.text(of: there, in: made.room), isRail: isRail, now: { fixedNow }, onOpen: nil)
            let pixels = try #require(ControlRoomPixels(row.background(Color(red: 1, green: 0, blue: 1)), width: isRail ? 60 : 240, dark: dark))
            func points(_ matches: (NSColor) -> Bool) -> [CGPoint] {
                stride(from: CGFloat(0), to: 60, by: 0.5).flatMap { x in
                    stride(from: CGFloat(0), to: pixels.size.height, by: 0.5).map { CGPoint(x: x, y: $0) }
                }.filter { point in
                    let color = pixels.color(at: point)
                    return matches(NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha))
                }
            }
            let mark = points { abs($0.redComponent - 0.39) < 0.06 && abs($0.greenComponent - 0.82) < 0.06 && $0.blueComponent > 0.94 }
            let left = try #require(mark.map(\.x).min()), right = try #require(mark.map(\.x).max())
            let top = try #require(mark.map(\.y).min()), bottom = try #require(mark.map(\.y).max())
            let middle = CGPoint(x: (left + right) / 2, y: (top + bottom) / 2)
            // A point off its edges: over the avatar on two sides, past it on the others.
            for point in [CGPoint(x: left - 1, y: middle.y), CGPoint(x: middle.x, y: top - 1), CGPoint(x: right + 1, y: middle.y), CGPoint(x: middle.x, y: bottom + 1)] {
                let color = pixels.color(at: point)
                #expect(color.red > 0.95 && color.green < 0.05 && color.blue > 0.95, "\(point) dark: \(dark): \(color)")
            }
        }
        made.room.isOpen = false
    }

    /// This Mac's ended chats are not the last Mac's.
    @Test func theRailSetsEndedApart() async throws {
        let made = await make(there: [chat("c1")])
        made.room.receive([HookEventName.userPromptSubmit, .stop, .sessionEnd].enumerated().map { index, name in
            var event = HookEvent(time: fixture.now.addingTimeInterval(TimeInterval(index) - 600), name: name, sessionID: "gone")
            event.cwd = "/p/api-server"
            return event
        }, from: .claudeCode)
        await made.room.settle()
        #expect(made.room.ended.map(\.id) == ["gone"])
        // Everyone; a repository and its chat; the Mac's name, a repository and its chat; the line; Ended, which is empty, and its chat.
        try await showList(made, isRail: true, showsEnded: true) { window in
            #expect(Self.table(in: window)?.numberOfRows == 9)
        }
        // With no chat of another Mac over them there is nothing to set them apart from.
        made.others.update([mac(.offline(.noAnswer, since: fixture.now))])
        try await showList(made, isRail: true, showsEnded: true) { window in
            #expect(Self.table(in: window)?.numberOfRows == 5)
        }
        made.room.isOpen = false
    }

    /// Whatever room it is given, the badge has its whole name.
    @Test func theBadgeIsNeverCut() throws {
        for size in [ControlRoomMacBadge.Size.text, .header] {
            let badge = ControlRoomMacBadge(name: "sam-macbookp", fullName: Self.longName, icon: .macBook, size: size)
            let renderer = ImageRenderer(content: badge)
            let whole = try #require(renderer.cgImage).width
            renderer.proposedSize = ProposedViewSize(width: 30, height: 16)
            #expect(renderer.cgImage?.width == whole && whole > 70)
        }
        #expect(ControlRoomMacBadge.spoken("mini", Self.longName) == "mini, Mac mini — sam.rivers" && ControlRoomMacBadge.spoken("Office", "Office") == "Office")
    }

    /// A chat starts on this Mac: only its repositories have a `+`.
    @Test func onlyThisMacsRepositoriesHaveAPlus() async throws {
        let made = await make(there: [chat("c1")])
        try await showList(made) { window in
            @MainActor func hasPlus(row: Int) async throws -> Bool {
                let table = try #require(Self.table(in: window))
                let rect = table.convert(table.rect(ofRow: row), to: window.contentView)
                // From the count to the name.
                for fromTrailing in stride(from: CGFloat(20), to: 90, by: 6) where made.grid.dialogs.open == nil {
                    Views.click(at: CGPoint(x: rect.maxX - fromTrailing, y: rect.midY), in: window)
                    await ControlRoomHosting.poll(timeout: .milliseconds(30)) { made.grid.dialogs.open != nil }
                }
                return made.grid.dialogs.open != nil
            }
            let sources = NewChatFixture()
            made.grid.newChatSources = { sources.sources }
            let (there, here) = (try await hasPlus(row: Self.there(-1)), try await hasPlus(row: Self.here - 1))
            #expect(!there && here)
        }
        made.room.isOpen = false
    }

    @Test func aPickGoesAsItsMacDoes() async throws {
        let made = await make(there: [chat("c1", tmux: "c1")])
        try await showList(made) { window in
            await Views.expectSoon("the list took no keyboard") {
                window.selectNextKeyView(nil)
                Self.press(kVK_DownArrow, in: window)
                return made.room.picked == .chat("here")
            }
            Self.press(kVK_DownArrow, in: window)
            #expect(made.room.picked == .chat(Self.name("c1")))
            made.others.update([mac(.offline(.noAnswer, since: fixture.now))])
            #expect(made.room.picked == .everyone)
            Self.press(kVK_DownArrow, in: window)
            #expect(made.room.picked == .chat("here"))
        }
        made.room.isOpen = false
    }

    /// One click breaks no layout (other Macs clarity spec §8): it opens a chat in a pane, or under the zoom; two open any.
    @Test func aClickPicksItAndTwoOpenIt() async throws {
        let made = await make(there: [chat("c1", tmux: "c1"), chat("c2", ago: 90, tmux: "c2")])
        try await showList(made) { window in
            made.room.filter.chat = "here"
            Self.click(try Self.place(ofRow: Self.there(0), in: window), in: window)
            await Views.expectSoon("not picked") { made.room.picked == .chat(Self.name("c1")) }
            #expect(made.room.filter.chat == nil, "the chat panel is this Mac's")
            #expect(made.grid.grid.slot(of: Self.name("c1")) == nil && made.grid.focusRequest == nil)
            made.grid.openOtherMacsChat(Self.name("c1"))
            made.grid.focusHandled()
            Self.click(try Self.place(ofRow: Self.there(0), in: window), in: window)
            await Views.expectSoon("its pane has no keyboard") { made.grid.focusRequest != nil }
            // Under the zoom it takes the pane that shows.
            let slot = try #require(made.grid.grid.slot(of: Self.name("c1")))
            if made.grid.zoomedSlot == nil { made.grid.toggleZoom(of: slot) }
            Self.click(try Self.place(ofRow: Self.there(1), in: window), in: window)
            await Views.expectSoon("not shown") { made.grid.grid.slot(of: Self.name("c2")) == slot }
            #expect(made.grid.zoomedSlot == slot)
            // One here does the same.
            Self.click(try Self.place(ofRow: Self.here, in: window), in: window)
            await Views.expectSoon { made.room.picked == .chat("here") }
            #expect(made.room.filter.chat == "here" && made.grid.grid.slot(of: "here") == slot)
        }
        made.room.isOpen = false
    }

    /// The heading folds what stands under it, in the open list only.
    @Test func aClickOnTheHeadingFolds() async throws {
        let made = await make(there: [chat("c1", tmux: "c1"), chat("c2", ago: 90)])
        try await showList(made) { window in
            let table = try #require(Self.table(in: window))
            let all = table.numberOfRows
            Self.click(try Self.place(ofRow: Self.there(-2), in: window), in: window)
            // The repository and both chats.
            await Views.expectSoon("not folded: \(table.numberOfRows) of \(all)") { table.numberOfRows == all - 3 }
            #expect(made.grid.foldedMacs == [MacID.mini.text] && made.room.picked == .everyone)
            #expect(made.room.listParts[1].chats.count == 2, "its heading counts them")
            // Asked for from outside, its chat is there to see.
            made.grid.showOtherMacsChat(Self.name("c1"))
            #expect(made.grid.grid.slot(of: Self.name("c1")) != nil, "it has a pane, and its row shows all the same")
            await Views.expectSoon("not unfolded") { table.numberOfRows == all }
            #expect(made.grid.foldedMacs.isEmpty)
        }
        made.grid.toggleFold(MacID.mini.text)
        try await showList(made, isRail: true) { window in
            let table = try #require(Self.table(in: window))
            #expect(table.numberOfRows > Self.there(1, isRail: true), "the rail folds nothing")
        }
        // A Mac that is removed is forgotten.
        made.others.update([])
        #expect(made.grid.foldedMacs.isEmpty)
        made.room.isOpen = false
    }

    @Test func whatIsAskedForUnfoldsItsMac() async throws {
        let made = await make(there: [chat("c1"), chat("c2", tmux: "c2")])
        for id in ["c1", "c2"] {
            made.grid.toggleFold(MacID.mini.text)
            made.grid.showOtherMacsChat(Self.name(id))
            #expect(made.grid.foldedMacs.isEmpty, "\(id)")
        }
        made.grid.toggleFold("")
        #expect(made.grid.show(session: "here", isNew: false) && made.grid.foldedMacs.isEmpty)
        // One of another Mac leaves this one as it is.
        made.grid.toggleFold("")
        made.grid.showOtherMacsChat(Self.name("c1"))
        #expect(made.grid.foldedMacs == [""])
        made.room.isOpen = false
    }

    /// Removed in Settings or by the command, the window may be closed.
    @Test func aRemovedMacIsForgottenBehindAClosedWindow() async {
        let made = await make(open: false)
        made.others.update([mac(), mac(.connected(since: fixedNow), .studio, "Mac Studio")])
        for part in ["", MacID.mini.text, MacID.studio.text] { made.grid.toggleFold(part) }
        made.others.update([mac(.connected(since: fixedNow), .studio, "Mac Studio")])
        #expect(made.grid.foldedMacs == ["", MacID.studio.text])
        // With the last one the headings go.
        made.others.update([])
        #expect(made.grid.foldedMacs.isEmpty && ControlRoomGridStore(defaults: defaults).loadFoldedMacs().isEmpty)
    }

    @Test func arrowsOpenNothing() async throws {
        let made = await make(there: [chat("c1", tmux: "c1")])
        try await showList(made) { window in
            await Views.expectSoon("the list took no keyboard") {
                window.selectNextKeyView(nil)
                Self.press(kVK_DownArrow, in: window)
                return made.room.picked == .chat("here")
            }
            Self.press(kVK_DownArrow, in: window)
            #expect(made.room.picked == .chat(Self.name("c1")))
            #expect(made.room.filter.chat == nil && made.grid.grid.slot(of: Self.name("c1")) == nil && seen.broughtForward == 0)
            Self.press(kVK_UpArrow, in: window)
            #expect(made.room.picked == .chat("here"))
            Self.press(kVK_DownArrow, in: window)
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
            Self.click(try Self.place(ofRow: Self.there(0), in: window), in: window)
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
            @MainActor func isSeen(_ index: Int) -> Bool { table.visibleRect.insetBy(dx: 0, dy: -1).contains(table.rect(ofRow: Self.there(index, isRail: isRail))) }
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

    /// The first chat of a Mac comes into sight with the heading that names it.
    @Test(.hangGuard, arguments: [false, true]) func theFirstChatBringsItsHeading(isRail: Bool) async throws {
        let made = await make(there: (0..<40).map { chat("c\($0)", ago: 60 + TimeInterval($0)) })
        try await showList(made, isRail: isRail) { window in
            let table = try #require(Self.table(in: window))
            @MainActor func isSeen(_ index: Int) -> Bool { table.visibleRect.insetBy(dx: 0, dy: -1).contains(table.rect(ofRow: Self.there(index, isRail: isRail))) }
            made.grid.showOtherMacsChat(Self.name("c35"))
            await Views.expectSoon("not down") { isSeen(35) && !isSeen(0) }
            made.grid.showOtherMacsChat(Self.name("c0"))
            await Views.expectSoon("no heading from the notch") { isSeen(0) && isSeen(-2) }
            // ↑ from the second, with the first and the heading over the list's edge.
            made.room.pick(.chat(Self.name("c1")))
            await Views.expectSoon("the list took no keyboard") {
                window.selectNextKeyView(nil)
                Self.press(kVK_DownArrow, in: window)
                return made.room.picked != .chat(Self.name("c1"))
            }
            made.room.pick(.chat(Self.name("c1")))
            table.scroll(CGPoint(x: 0, y: table.rect(ofRow: Self.there(1, isRail: isRail)).minY))
            await Views.expectSoon("not scrolled") { !isSeen(0) && !isSeen(-2) }
            Self.press(kVK_UpArrow, in: window)
            #expect(made.room.picked == .chat(Self.name("c0")))
            await Views.expectSoon("no heading with ↑") { isSeen(0) && isSeen(-2) }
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

    @Test func theHeadingsCountTheirChats() async throws {
        let made = await make()
        let office = MacID("5b0e7a1c-52d4-4c1a-9f6e-2a8d7b1c4e50")!
        made.others.update([mac(), mac(.connected(since: fixedNow), .studio, "Studio"), mac(.offline(.noAnswer, since: fixture.now), office, "Office")])
        func heading(_ id: MacID?) throws -> ControlRoomMacHeading {
            let part = try #require(made.room.listParts.first { $0.mac == id })
            return ControlRoomMacHeading(part: part, mac: made.others.macs.first { $0.id == id }, macs: nil, grid: nil)
        }
        func said(_ id: MacID?) throws -> ControlRoomMacHeadingLabel { try heading(id).label(now: fixture.now) }
        #expect(try (said(nil).name, said(nil).note, said(nil).look) == ("This Mac", "1 chat", .here))
        #expect(try said(nil).spoken == "This Mac, 1 chat")
        #expect(try said(.studio).note == "connected", "it has not said yet")
        say([chat("c1"), chat("c2", .idle)], in: made)
        say([chat("c1", .waiting), chat("c2", .waiting), chat("c3")], from: .studio, in: made)
        #expect(try (said(.mini).note, said(.mini).isWaiting, said(.mini).look) == ("2 chats", false, .there))
        #expect(try (said(.studio).note, said(.studio).isWaiting, said(.studio).spoken) == ("2 wait", true, "Studio, 2 wait"))
        #expect(try said(office).note.hasPrefix("offline · ") && !said(office).isWaiting && said(office).look == .offline)
        made.others.update([SeenMac(id: .mini, name: "mini", fullName: Self.longName, version: "1.6.0", status: .connected(since: fixedNow))])
        #expect(try said(.mini).spoken == "mini, Mac mini — sam.rivers, 2 chats")
        #expect(try heading(.mini).tooltip == Self.longName && heading(nil).tooltip.isEmpty)
        // This Mac's own that waits.
        fixture.lists.claude[0].status = .waiting
        made.room.isOpen = false
        made.room.isOpen = true
        await made.room.settle()
        #expect(try (said(nil).note, said(nil).isWaiting) == ("1 waits", true))
        // Orange is drawn.
        func hasOrange(_ label: ControlRoomMacHeadingLabel) throws -> Bool {
            let pixels = try #require(ControlRoomPixels(label, width: 220, dark: true))
            return stride(from: CGFloat(150), to: 220, by: 0.5).contains { x in
                stride(from: CGFloat(0), to: pixels.size.height, by: 0.5).contains { y in
                    let color = pixels.color(at: CGPoint(x: x, y: y))
                    return color.red > 0.8 && color.blue < 0.4 && color.alpha > 0.8
                }
            }
        }
        #expect(try hasOrange(said(nil)) && !hasOrange(ControlRoomMacHeadingLabel(name: "mini", note: "2 chats", look: .there)))
        made.room.isOpen = false
    }

    /// Only a count is blue: a Mac that is not there yet does not look like one that is.
    @Test func aHeadingsStateIsGray() async throws {
        let made = await make(there: [chat("c1")])
        func isBlue(_ status: MacStatus, dark: Bool) throws -> Bool {
            made.others.update([mac(status, .mini, "mini")])
            if case .connected = status { say([chat("c1")], in: made) }
            let heading = ControlRoomMacHeading(part: made.room.listParts[1], mac: made.others.macs[0], macs: nil, grid: nil)
            let pixels = try #require(ControlRoomPixels(heading.label(now: fixture.now), width: 220, dark: dark))
            return stride(from: CGFloat(140), to: 220, by: 0.5).contains { x in
                stride(from: CGFloat(0), to: pixels.size.height, by: 0.5).contains { y in
                    let color = pixels.color(at: CGPoint(x: x, y: y))
                    return color.alpha > 0.5 && color.blue - color.red > 0.15
                }
            }
        }
        for dark in [true, false] {
            #expect(try isBlue(.connected(since: fixedNow), dark: dark), "1 chat")
            #expect(try !isBlue(.connecting, dark: dark))
            #expect(try !isBlue(.offline(.noAnswer, since: fixture.now), dark: dark))
        }
        made.room.isOpen = false
    }

    // MARK: A pane's header

    private func look(_ mac: String?, title: String = "Pricing table on phones", state: String = "needs you", account: String = "work") -> ControlRoomPaneLook {
        ControlRoomPaneLook(slot: 0, project: "landing", title: title, account: account, state: state, stateTint: .orange, border: .plain, isEnded: false, mac: mac)
    }

    @Test func voiceOverNamesTheMac() {
        #expect(look("Mac mini").spoken(isDetached: false) == "Pane 1, landing, Pricing table on phones, Mac mini, needs you")
        var short = look("mini")
        short.macFullName = "Mac mini — sam.rivers"
        #expect(short.spoken(isDetached: false) == "Pane 1, landing, Pricing table on phones, Mac mini — sam.rivers, needs you")
        #expect(look(nil).spoken(isDetached: false) == "Pane 1, landing, Pricing table on phones, needs you")
    }

    /// The title and the project are cut, and the account goes, in the smallest pane too.
    @Test func thePanesBadgeIsWhole() throws {
        let name = "sam-macbookp"
        let whole = try #require(ImageRenderer(content: ControlRoomMacBadge(name: name, fullName: name, icon: .display, size: .header)).cgImage).width
        func pixels(_ look: ControlRoomPaneLook, _ width: CGFloat) throws -> ControlRoomPixels {
            let header = ControlRoomPaneHeader(look: look, isZoomed: false, isPinned: false, onPick: {}, onZoom: {}, onTogglePin: {}, onClose: {})
            return try #require(ControlRoomPixels(header, width: width, dark: true))
        }
        for width in [600, 400, ControlRoomPaneMetrics.smallestPane.width] {
            let drawn = try pixels(look(name), width)
            // Right after the pane's number.
            let blue = stride(from: CGFloat(28), to: width, by: 0.5).filter { x in
                let color = drawn.color(at: CGPoint(x: x, y: 15))
                return color.blue - color.red > 0.08
            }
            let first = try #require(blue.first), last = try #require(blue.last)
            #expect(first < 36, "it starts at \(first)")
            #expect(abs(last - first + 0.5 - CGFloat(whole)) <= 2, "\(last - first) of \(whole) at \(width)")
        }
        func differ(_ a: ControlRoomPixels, _ b: ControlRoomPixels) -> Bool {
            stride(from: CGFloat(0), to: a.size.width, by: 0.5).contains { x in
                stride(from: CGFloat(2), to: a.size.height - 2, by: 0.5).contains { y in
                    abs(a.color(at: CGPoint(x: x, y: y)).red - b.color(at: CGPoint(x: x, y: y)).red) > 0.02
                }
            }
        }
        // Wide: the account is there. Narrow: it is gone.
        #expect(try differ(pixels(look(name), 460), pixels(look(name, account: "home"), 460)))
        let smallest = ControlRoomPaneMetrics.smallestPane.width
        #expect(try !differ(pixels(look(name), smallest), pixels(look(name, account: "home"), smallest)))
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
