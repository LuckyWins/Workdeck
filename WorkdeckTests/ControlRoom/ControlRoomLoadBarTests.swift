import AppKit
import Carbon.HIToolbox
import SwiftUI
import Synchronization
import Testing
@testable import Workdeck

/// The bar at the foot of the window and its list (load bar spec §1–§4), with made-up loads.
@MainActor @Suite(.serialized)
struct ControlRoomLoadBarTests {
    private typealias Views = ControlRoomGridViewsTests
    private typealias Cards = ControlRoomNewChatCardTests
    private typealias Text = ControlRoomText

    private let mac = FakeLoad()
    private let fixture = ControlRoomFixture()

    /// Control Room with "Review screen polish" in pane 1 and "Add last_seen and migrate" in none, after `readings`.
    private func show(
        _ size: CGSize = CGSize(width: 1400, height: 900), dark: Bool = true, readings: Int = 7,
        activityMonitor: @escaping () -> Void = {}, _ body: (NSWindow, ControlRoomController, ControlRoomGridController, LoadModel) async throws -> Void
    ) async throws {
        await fixture.fill()
        let room = fixture.makeController()
        let grid = fixture.makeGrid(for: room)
        let load = LoadModel(read: { [mac] in mac.read() }, clock: mac.clock, chats: { [100: ["review"], 101: ["migrate"]] })
        grid.place("review", in: 0)
        let view = ControlRoomWindow(controller: room, grid: grid, load: load)
            .environment(\.controlRoomPaneTmux, Views.sleepingClient)
            .environment(\.controlRoomActivityMonitor, ControlRoomActivityMonitor(open: activityMonitor))
            .preferredColorScheme(dark ? .dark : .light)
        try await Views.show(view, size: size) { window in
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await Views.expectSoon { room.isOpen && Views.terminals(in: window).count == 1 }
            await room.settle()
            await Views.expectSoon { room.tmuxChats["review"]?.title != nil }
            // The window is far off every screen, so it says itself that it is not seen; that comes first.
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            load.isShown = true
            await mac.pass(readings)
            await settle()
            try await body(window, room, grid, load)
        }
    }

    private func settle() async { await ControlRoomHosting.poll(timeout: .milliseconds(150)) { false } }

    /// A chat's tests take most of the processor, and Safari has the most memory.
    private func overload() {
        mac.state.withLock {
            $0.programs = [
                100: .init(cores: 7.1, file: "/usr/bin/swift-frontend", gigabytes: 6.8), 101: .init(cores: 0.9, file: "/usr/bin/node", gigabytes: 1.2),
                200: .init(cores: 0.5, file: "/Applications/Safari.app/Contents/MacOS/Safari", gigabytes: 9.1),
            ]
            $0.others = 1.1
            $0.swap = 1_181_116_006
        }
    }

    private func calm() {
        overload()
        mac.state.withLock { $0.programs[100]?.cores = 0.3 }
    }

    private static func bar(of window: NSWindow) throws -> CGRect {
        let bounds = try #require(window.contentView).bounds
        return CGRect(x: 0, y: bounds.maxY - 30, width: bounds.width, height: 30)
    }

    /// The bar's text, read in parts: the recognizer passes over a line as long as the window.
    private static func barLines(in window: NSWindow) throws -> [Cards.Line] {
        let bar = try bar(of: window)
        return try [0, 0.2, 0.4, 0.6].flatMap { part in
            try Cards.lines(in: window, area: CGRect(x: part * bar.width, y: bar.minY, width: bar.width * 0.4, height: bar.height))
        }
    }

    private static func shows(_ text: String, in lines: [Cards.Line]) -> Bool { lines.contains { $0.shows(text) } }

    private static func listView(in window: NSWindow) -> ControlRoomLoadListView? {
        window.contentView.flatMap { Views.views(ControlRoomLoadListView.self, in: $0).first }
    }

    private static func listArea(in window: NSWindow) throws -> CGRect {
        let list = try #require(listView(in: window))
        return list.host.convert(list.host.bounds, to: window.contentView)
    }

    /// The middle of what the list shows as `text`.
    private static func row(_ text: String, in window: NSWindow) throws -> CGPoint {
        let line = try #require(try Cards.lines(in: window, area: listArea(in: window)).first { $0.shows(text) }, "no \(text) in the list")
        return CGPoint(x: line.frame.midX, y: line.frame.midY)
    }

    /// The bar's last button; the words are 14 pt from the window's edge, and 7 more in the button.
    private static func clickWhatRuns(in window: NSWindow) throws {
        let bar = try bar(of: window)
        Views.click(at: CGPoint(x: bar.maxX - 28, y: bar.midY), in: window)
    }

    private func openList(in window: NSWindow, _ load: LoadModel) async throws {
        try Self.clickWhatRuns(in: window)
        #expect(load.isListOpen)
        await Views.expectSoon("no list") { (Self.listView(in: window)?.host.frame.height ?? 0) > 100 }
        await settle()
    }

    // MARK: The bar

    @Test func theBarIsUnderEverything() async throws {
        calm()
        try await show { window, _, _, _ in
            let content = try #require(window.contentView), bar = try Self.bar(of: window)
            let split = try #require(Views.views(NSSplitView.self, in: content).first)
            #expect(abs(split.convert(split.bounds, to: content).maxY - bar.minY) < 1)
            for terminal in Views.terminals(in: window) {
                #expect(terminal.convert(terminal.bounds, to: content).maxY < bar.minY)
            }
            let pixels = try Cards.Pixels(window, dark: true)
            for x in [2, bar.midX, bar.maxX - 2] {
                #expect(pixels.isNear((0x2E, 0x2F, 0x35), at: CGPoint(x: x, y: bar.minY + 0.5)))
                #expect(pixels.isNear((0x1B, 0x1C, 0x20), at: CGPoint(x: x, y: bar.maxY - 3)))
            }
        }
    }

    @Test func calmNamesNobody() async throws {
        calm()
        try await show { window, _, _, _ in
            let lines = try Self.barLines(in: window)
            for text in ["Processor", "28%", "Memory", "enough", "Swap 1.1 GB", "What runs"] { #expect(Self.shows(text, in: lines), "no \(text)") }
            #expect(!Self.shows("Mostly", in: lines))
        }
    }

    @Test func aColoredBarNamesTheChat() async throws {
        overload()
        try await show { window, _, _, load in
            #expect(load.state.level == .high)
            var lines = try Self.barLines(in: window)
            for text in ["96%", "Mostly", "Workdeck › Review screen polish", "71%"] { #expect(Self.shows(text, in: lines), "no \(text)") }
            let bar = try Self.bar(of: window)
            #expect(try Cards.Pixels(window, dark: true).isNear((0x2A, 0x23, 0x18), at: CGPoint(x: bar.midX, y: bar.maxY - 3)))
            // By memory once that is worse: a program, in gigabytes.
            mac.state.withLock { $0.pressure = .veryShort }
            await mac.pass(6)
            await settle()
            lines = try Self.barLines(in: window)
            for text in ["very short", "Safari", "9.1 GB"] { #expect(Self.shows(text, in: lines), "no \(text)") }
            #expect(!Self.shows("Review screen", in: lines))
            #expect(try Cards.Pixels(window, dark: true).isNear((0x33, 0x20, 0x1F), at: CGPoint(x: bar.midX, y: bar.maxY - 3)))
        }
    }

    @Test func aNarrowWindowKeepsTheIcons() async throws {
        overload()
        try await show(CGSize(width: 1130, height: 700)) { window, _, _, _ in
            #expect(try Self.shows("Processor", in: Self.barLines(in: window)))
            window.setContentSize(CGSize(width: 1129, height: 700))
            await settle()
            let lines = try Self.barLines(in: window)
            for text in ["96%", "enough", "Review screen polish", "71%"] { #expect(Self.shows(text, in: lines), "no \(text)") }
            for text in ["Processor", "Memory", "Swap", "Mostly", "What runs"] { #expect(!Self.shows(text, in: lines), "\(text) stayed") }
        }
    }

    /// The processor when it matters most, and nothing beside it moves for it.
    @Test func aFullProcessorIsReadWhole() async throws {
        overload()
        try await show { window, _, _, _ in
            @MainActor func memory() throws -> CGFloat { try #require(try Self.barLines(in: window).first { $0.shows("Memory") }).frame.minX }
            let before = try memory()
            mac.state.withLock { $0.others = 1.5 }
            await mac.pass(2)
            await settle()
            #expect(try Self.shows("100%", in: Self.barLines(in: window)))
            #expect(try abs(memory() - before) < 1.5)
        }
    }

    @Test func voiceOverHearsTheColorOnly() async throws {
        calm()
        let room = fixture.makeController(), grid = fixture.makeGrid(for: room)
        let load = LoadModel(read: { [mac] in mac.read() }, clock: mac.clock, chats: { [:] })
        var said: [String] = []
        load.isShown = true
        try await Views.show(ControlRoomLoadBar(load: load, controller: room, grid: grid, say: { said.append($0) }), size: CGSize(width: 1200, height: 30)) { _ in
            await mac.pass(7)
            await settle()
            mac.state.withLock { $0.others = 2 }
            await mac.pass(2)
            await settle()
            #expect(said.isEmpty)
            overload()
            await mac.pass(6)
            await settle()
            #expect(said == ["This Mac is overloaded: processor 96%, memory enough, swap 1.1 GB, mostly swift-frontend, 71%"])
            await mac.pass(3)
            // Hidden, it is gray again, which is no news.
            load.isShown = false
            await settle()
            #expect(said.count == 1)
        }
    }

    @Test func theWords() {
        func row(_ owner: LoadOwner, _ processes: Int, fromBuild: Bool = false) -> LoadRow {
            LoadRow(owner: owner, processor: 0, memory: 0, heaviest: "swift-frontend", largest: "node", processes: processes, isFromBuild: fromBuild)
        }
        #expect(Text.loadDetail(row(.chat("a"), 14), by: .processor) == "swift-frontend, 14 processes")
        #expect(Text.loadDetail(row(.chat("a"), 14), by: .memory) == "node, 14 processes")
        #expect(Text.loadDetail(row(.chat("a"), 1), by: nil) == "swift-frontend")
        #expect(Text.loadDetail(row(.program("Workdeck"), 2, fromBuild: true), by: nil) == "from a build · swift-frontend, 2 processes")
        #expect(Text.loadDetail(row(.others, 0), by: nil) == "")
        // One process of the program's own name says nothing new; several do, and so does one of another name.
        #expect(Text.loadDetail(row(.program("swift-frontend"), 1), by: nil) == "")
        #expect(Text.loadDetail(row(.program("swift-frontend"), 1), by: .memory) == "node")
        #expect(Text.loadDetail(row(.program("swift-frontend"), 3), by: nil) == "swift-frontend, 3 processes")
        #expect(Text.loadDetail(row(.program("swift-frontend"), 1, fromBuild: true), by: nil) == "from a build")
        #expect(Text.loadPercent(0.956) == "96%" && Text.loadPercent(nil) == "–")
        #expect(Text.loadGigabytes(7_301_444_403) == "6.8 GB" && Text.loadSwap(nil) == "Swap –")
        #expect([.enough, .short, .veryShort, nil].map(Text.loadPressure) == ["enough", "short", "very short", "–"])
    }

    // MARK: The list

    @Test func aClickPicksTheChatAndItsPane() async throws {
        overload()
        try await show { window, room, grid, load in
            try await openList(in: window, load)
            let lines = try Cards.lines(in: window, area: Self.listArea(in: window))
            for text in ["What loads this Mac", "Review screen polish", "swift-frontend", "6.8 GB", "Safari", "9.1 GB", "macOS and others", "11%", "Open Activity Monitor"] {
                #expect(Self.shows(text, in: lines), "no \(text)")
            }
            // One that no pane shows: picked, and the keyboard stays.
            let before = window.firstResponder
            Views.click(at: try Self.row("Add last_seen", in: window), in: window)
            #expect(room.filter.chat == "migrate" && !load.isListOpen)
            await settle()
            #expect(window.firstResponder === before && grid.grid.onScreen == ["review"])

            try await openList(in: window, load)
            Views.click(at: try Self.row("Review screen", in: window), in: window)
            #expect(room.filter.chat == "review" && !load.isListOpen)
            await Views.expectSoon("its pane has no keyboard") { grid.keyboardSlot == 0 }

            // The bar's own name too.
            room.filter.chat = nil
            let name = try #require(try Self.barLines(in: window).first { $0.shows("Review screen polish") })
            Views.click(at: CGPoint(x: name.frame.midX, y: name.frame.midY), in: window)
            #expect(room.filter.chat == "review")

            // A program is nowhere to go, and neither is a chat that ended meanwhile.
            grid.toggleFold("")
            ControlRoomLoadItem.go(to: "review", load: load, controller: room, grid: grid)
            #expect(grid.foldedMacs.isEmpty, "its row is there to see")
            room.filter.chat = nil
            try await openList(in: window, load)
            Views.click(at: try Self.row("Safari", in: window), in: window)
            fixture.lists.claude = []
            await Views.expectSoon { room.live.allSatisfy { $0.id != "review" } }
            ControlRoomLoadItem.go(to: "review", load: load, controller: room, grid: grid)
            #expect(room.filter.chat == nil && load.isListOpen)
        }
    }

    @Test func aClickMeansTheRowThatWasThere() async throws {
        overload()
        try await show { window, room, _, load in
            try await openList(in: window, load)
            let place = try Self.row("Review screen", in: window)
            let list = try #require(Self.listView(in: window))
            let event = try #require(NSEvent.enterExitEvent(
                with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, trackingNumber: 0, userData: nil
            ))
            list.mouseEntered(with: event)
            // The other chat has the most from now on.
            mac.state.withLock {
                $0.programs[100]?.cores = 0.9
                $0.programs[101]?.cores = 7.1
            }
            await mac.pass(1)
            await settle()
            #expect(load.listRows.first?.owner == .chat("review"))
            #expect(load.state.rows().first?.owner == .chat("migrate"))
            Views.click(at: place, in: window)
            #expect(room.filter.chat == "review")
        }
    }

    private static func pointer(_ type: NSEvent.EventType, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.enterExitEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, trackingNumber: 0, userData: nil
        ))
    }

    /// A row that ends under the pointer moves none: the click still means the row it is on.
    @Test func aRowThatEndsKeepsItsPlace() async throws {
        overload()
        mac.state.withLock { $0.programs[201] = .init(cores: 0.2, file: "/usr/bin/cc", gigabytes: 0.5) }
        try await show { window, room, _, load in
            try await openList(in: window, load)
            let list = try #require(Self.listView(in: window)), height = list.host.frame.height
            let places = try ["Review screen", "Add last_seen", "Safari", "macOS and others"].map { try Self.row($0, in: window) }
            list.mouseEntered(with: try Self.pointer(.mouseEntered, in: window))
            // A chat and a program end, one gets a second process and a new one comes.
            fixture.lists.claude.removeAll { $0.id == "migrate" }
            mac.state.withLock {
                $0.programs[101] = nil
                $0.programs[201] = nil
                $0.programs[202] = .init(cores: 2, file: "/usr/bin/ld", gigabytes: 0.5)
                $0.programs[203] = .init(cores: 0.1, file: "/Applications/Safari.app/Contents/MacOS/Safari", gigabytes: 0.1)
            }
            // A new process has numbers from its second reading on.
            await mac.pass(2)
            await Views.expectSoon { room.live.allSatisfy { $0.id != "migrate" } }
            await settle()
            #expect(list.host.frame.height == height)
            let after = try ["Review screen", "Add last_seen", "Safari", "macOS and others"].map { try Self.row($0, in: window) }
            // A name goes up by half a line in its row when a second line comes; the rows are 40 pt apart.
            #expect(zip(places, after).allSatisfy { abs($0.y - $1.y) < 10 }, "\(places) \(after)")
            #expect(load.goneRows.map(\.owner).contains(.chat("migrate")) && !load.listRows.contains { $0.owner == .program("ld") })
            var lines = try Cards.lines(in: window, area: Self.listArea(in: window))
            #expect(!lines.contains { ["9%", "1.2 GB"].contains($0.text) }, "an ended row has numbers")
            if let folder = ControlRoomHosting.renderFolder {
                let rep = try ControlRoomComposerViewTests.snapshot(window)
                try #require(rep.representation(using: .png, properties: [:])).write(to: folder.appending(path: "load-held-dark.png"))
            }
            // The ended chat is no button.
            Views.click(at: places[1], in: window)
            #expect(room.filter.chat == nil && load.isListOpen)
            list.mouseExited(with: try Self.pointer(.mouseExited, in: window))
            await settle()
            lines = try Cards.lines(in: window, area: Self.listArea(in: window))
            #expect(!Self.shows("Add last_seen", in: lines) && load.listRows.map(\.owner).prefix(2) == [.chat("review"), .program("ld")])
        }
    }

    /// Nothing opens or moves: with another pane zoomed only the feed changes.
    @Test func aClickLeavesTheZoom() async throws {
        overload()
        try await show { window, room, grid, load in
            grid.focus(1)
            grid.toggleZoom(of: 1)
            await settle()
            #expect(grid.zoomedSlot == 1)
            let before = window.firstResponder
            ControlRoomLoadItem.go(to: "review", load: load, controller: room, grid: grid)
            await settle()
            #expect(room.filter.chat == "review" && grid.zoomedSlot == 1 && grid.focusRequest == nil && window.firstResponder === before)
        }
    }

    /// What lies under the open list hears of the pointer through its tracking areas.
    @Test func nothingUnderTheListTakesThePointer() async throws {
        overload()
        try await show { window, _, grid, load in
            let borders = try #require(window.contentView.flatMap { Views.views(ControlRoomGridBordersView.self, in: $0).first })
            let gap = borders.convert(CGPoint(x: borders.bounds.midX, y: borders.bounds.height / 4), to: borders.superview)
            #expect(borders.hitTest(gap) != nil)
            #expect(!Views.views(ControlRoomBorderGrabView.self, in: try #require(window.contentView)).isEmpty)
            try await openList(in: window, load)
            #expect(borders.hitTest(gap) == nil)
            load.closeList()
            await Views.expectSoon { borders.hitTest(gap) != nil }
        }
        try await show(CGSize(width: 1000, height: 700)) { window, _, _, load in
            let content = try #require(window.contentView)
            let item = try #require(Views.views(ControlRoomRailItem.ItemView.self, in: content).first { $0.pick == .chat("review") })
            @MainActor func rest(at x: CGFloat) throws {
                let event = try #require(NSEvent.mouseEvent(
                    with: .mouseMoved, location: CGPoint(x: x, y: 300), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 0, pressure: 0
                ))
                item.mouseMoved(with: event)
            }
            @MainActor func shows() -> Bool { !Views.views(ControlRoomRailCardView.self, in: content).isEmpty }
            try rest(at: 20)
            await Views.expectSoon("no row") { shows() }
            try await openList(in: window, load)
            await Views.expectSoon("the row stayed") { !shows() }
            try rest(at: 24)
            await ControlRoomHosting.poll(timeout: .milliseconds(600)) { false }
            #expect(!shows())
        }
    }

    /// An input method's Esc cancels what it composes.
    @Test func aCompositionKeepsItsEsc() async throws {
        overload()
        try await show { window, _, _, load in
            let field = try #require(ControlRoomComposerViewTests.field(in: window))
            window.makeFirstResponder(field)
            try await openList(in: window, load)
            let none = NSRange(location: NSNotFound, length: 0)
            let escape = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: UInt16(kVK_Escape)
            ))
            field.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
            #expect(Views.localKeyMonitors(escape) != nil && load.isListOpen)
            field.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
            #expect(Views.localKeyMonitors(escape) == nil && !load.isListOpen)
        }
    }

    @Test func escClosesTheListOnly() async throws {
        overload()
        try await show { window, _, grid, load in
            @MainActor func escape(isHeld: Bool = false) -> Bool {
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: isHeld, keyCode: UInt16(kVK_Escape)
                )
                guard let event else { return false }
                return Views.localKeyMonitors(event) != nil
            }
            grid.focus(0)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            try await openList(in: window, load)
            #expect(!escape(), "the agent got it")
            #expect(!load.isListOpen)
            #expect(!escape(isHeld: true), "the agent got it, held")
            #expect(escape(), "the agent did not get its own")
            #expect(grid.keyboardSlot == 0)
        }
    }

    @Test func aClickBesideClosesTheList() async throws {
        overload()
        try await show { window, _, grid, load in
            let content = try #require(window.contentView), terminal = try #require(Views.terminals(in: window).first)
            let place = terminal.convert(CGPoint(x: 60, y: 60), to: content)
            @MainActor func hit() -> NSView? { content.superview.flatMap { $0.hitTest($0.convert(content.convert(place, to: nil), from: nil)) } }
            #expect(hit() === terminal)
            try await openList(in: window, load)
            #expect(hit() === Self.listView(in: window))
            Views.click(at: place, in: window)
            #expect(!load.isListOpen && grid.keyboardSlot == nil)
            await Views.expectSoon("the terminal is still covered") { hit() === terminal }
            // The bar's button closes it, too.
            try await openList(in: window, load)
            try Self.clickWhatRuns(in: window)
            await settle()
            #expect(!load.isListOpen)
        }
    }

    @Test func theListTakesNoKeyboard() async throws {
        overload()
        var opened = 0
        try await show(activityMonitor: { opened += 1 }) { window, _, grid, load in
            grid.focus(0)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            let terminal = window.firstResponder
            try await openList(in: window, load)
            #expect(window.firstResponder === terminal)
            // On its title, a program and a number.
            for text in ["What loads this Mac", "Safari", "9.1 GB"] { Views.click(at: try Self.row(text, in: window), in: window) }
            #expect(load.isListOpen && window.firstResponder === terminal)
            Views.click(at: try Self.row("Open Activity Monitor", in: window), in: window)
            #expect(opened == 1 && !load.isListOpen && window.firstResponder === terminal)
        }
    }

    @Test func aCardDimsTheBar() async throws {
        calm()
        try await show { window, _, grid, load in
            let place = CGPoint(x: try Self.bar(of: window).midX, y: try Self.bar(of: window).maxY - 3)
            try await openList(in: window, load)
            grid.openPicker(for: 1)
            await settle()
            #expect(!load.isListOpen)
            #expect(try !Cards.Pixels(window, dark: true).isNear((0x1B, 0x1C, 0x20), at: place))
            // The dim has the click.
            try Self.clickWhatRuns(in: window)
            #expect(grid.pickerSlot == nil && !load.isListOpen)
        }
    }

    @Test func aWindowThatIsNotSeenReadsNothing() async throws {
        calm()
        try await show { window, room, _, load in
            let unseen = UnseenChats(processes: FakeClaudeProcesses(), clock: ManualClock(), connectedAt: { .distantPast }, accountsWithoutHooks: { [] }, known: { [] })
            room.unseenChats = unseen
            unseen.isShown = true
            #expect(load.isShown)
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
            #expect(!load.isShown && load.state == LoadState())
            #expect(!unseen.isShown)
        }
    }

    // MARK: For a look

    /// `WORKDECK_CONTROL_ROOM_RENDER=<folder>`: against artboards 0W and 0W′.
    @Test(.enabled(if: ControlRoomHosting.renderFolder != nil)) func renderTheLoadForALook() async throws {
        let folder = try #require(ControlRoomHosting.renderFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for dark in [true, false] {
            for (name, width) in [("wide", 1400.0), ("narrow", 1000)] {
                for state in ["calm", "busy", "memory"] {
                    let scene = ControlRoomLoadBarTests()
                    if state == "calm" { scene.calm() } else { scene.overload() }
                    if state == "memory" {
                        scene.mac.state.withLock {
                            $0.programs[100]?.cores = 3
                            $0.pressure = .veryShort
                        }
                    }
                    try await scene.show(CGSize(width: width, height: 640), dark: dark, readings: 50) { window, _, _, load in
                        if state != "calm" { try await scene.openList(in: window, load) }
                        let rep = try ControlRoomComposerViewTests.snapshot(window)
                        try #require(rep.representation(using: .png, properties: [:]))
                            .write(to: folder.appending(path: "load-\(name)-\(state)-\(dark ? "dark" : "light").png"))
                    }
                }
            }
        }
    }
}
