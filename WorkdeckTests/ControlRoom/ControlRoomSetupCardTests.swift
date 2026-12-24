import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI
import Testing
@testable import Workdeck

/// The setup card (other Macs clarity spec §6, artboard 0Y; on first run with the introduction of the dialogs spec §6, 0E) and
/// the line under the list, in Control Room's window: what they show, their keys and buttons, and when the card counts as
/// seen, on made-up chats and settings. What is found and done is `SetupModelTests`'. One test at a time, as in
/// `ControlRoomNewChatCardTests`.
@MainActor
@Suite(.serialized)
struct ControlRoomSetupCardTests {
    private typealias Views = ControlRoomGridViewsTests
    private typealias Cards = ControlRoomNewChatCardTests
    private typealias Text = ControlRoomText
    private let setup = SetupFixture()
    private let settingsWindow = SettingsWindow()

    /// How often the card opened Settings, and whether the review was there by then.
    @MainActor private final class SettingsWindow {
        var opened: [Bool] = []
    }

    // MARK: What it shows

    /// Top to bottom as the artboard, each button at the end of its row.
    @Test func theCardShowsTheArtboardsRowsInOrder() async throws {
        setup.facts[\.hasCodex] = true
        setup.codexHooks.status = .connected
        setup.codex.reviewHooksConnect()
        setup.room.tmux.isAvailable = false
        setup.login.status = .enabled
        try await showWindow { window, _, _ in
            let lines = try Self.lines(inTheCardOf: window)
            var last: CGFloat = -1
            for text in [
                "Set up Control Room", "2 of 5 left", "Chats on this Mac", "Claude Code main", "Session hooks are off", "Codex",
                "Session hooks are on", "tmux", "Not installed. Terminals", "See this Mac from your others", "Remote Login",
                "sam.rivers may sign in", "Launch at login", "On, so this Mac is back", "Open it any time",
            ] {
                let line = try #require(lines.first { $0.shows(text) && $0.frame.minY > last - 2 }, "no \(text) after \(last): \(lines.map(\.text))")
                last = line.frame.minY
            }
            #expect(!lines.contains { $0.shows("Every agent in one window") }, "the introduction is first run's")
            for (button, row) in [("Connect…", "Claude Code main"), ("Install tmux…", "Not installed. Terminals")] {
                let stop = try #require(Cards.stop(button, in: window)).frameInContent
                let title = try #require(lines.first { $0.shows(row) })
                #expect(abs(stop.midY - title.frame.midY) < 16 && stop.minX > title.frame.minX + 200, "\(button) is not in its row")
            }
        }
    }

    /// The introduction and the counts first, then the same rows; the privacy line and "Open Control Room" stay in view.
    @Test func firstRunHasItsIntroduction() async throws {
        try await showWindow(isFirstRun: true) { window, _, _ in
            let lines = try Self.lines(inTheCardOf: window)
            var last: CGFloat = -1
            for text in [
                "NEW IN WORKDECK", "Control Room", "Every agent in one window.", "One chat for all agents", "This Mac",
                "4 chats found in 2 repositories", "Set up Control Room", "Chats on this Mac", "Workdeck keeps no copy",
            ] {
                let line = try #require(lines.first { $0.shows(text) && $0.frame.minY > last - 2 }, "no \(text) after \(last): \(lines.map(\.text))")
                last = line.frame.minY
            }
            #expect(lines.contains { $0.shows("Open Control Room") })
            // The three cards side by side.
            let first = try #require(lines.first { $0.shows("One chat for all agents") })
            for text in ["Terminals side by side", "Tests on your fastest Mac"] {
                let title = try #require(lines.first { $0.shows(text) }, "no \(text)")
                #expect(abs(title.frame.midY - first.frame.midY) < 4 && title.frame.minX > first.frame.maxX)
            }
            #expect(try Self.isChecked("4 chats found in 2 repositories", in: window))
        }
    }

    /// 40 pt under the top; 600 pt wide, on first run 720.
    @Test func theCardIsWhereTheSpecPutsIt() async throws {
        for isFirstRun in [true, false] {
            setup.defaults.removeObject(forKey: "controlRoom.welcomeShown")
            try await showWindow(isFirstRun: isFirstRun) { window, _, _ in
                let frame = try #require(Views.shownCardFrame(in: window))
                let area = try #require(Views.detailFrame(in: window))
                #expect(abs(frame.width - (isFirstRun ? 720 : 600)) < 1 && abs(frame.midX - area.midX) < 1 && abs(frame.minY - area.minY - 40) < 1)
            }
        }
    }

    /// The longest name an account can have, and the longest texts: nothing is cut, and nothing goes under a button.
    @Test func everyRowIsWhole() async throws {
        let name = "client-with-long-nam"
        try #require(name.count == ClaudeInstance.maxNameLength)
        setup.addAccount(name, hooks: .notConnected)
        setup.room.tmux.isAvailable = false
        setup.facts[\.brew] = nil
        setup.facts[\.access] = .notAllowed
        // As wide as first run's, and one taller than any screen, so that nothing of it is under the fold.
        for (size, isFirstRun) in [(CGSize(width: 1400, height: 900), false), (CGSize(width: ControlRoomWindow.minWidth, height: 900), false),
                                   (CGSize(width: 1400, height: 1200), true)] {
            setup.defaults.removeObject(forKey: "controlRoom.welcomeShown")
            try await showWindow(size, isFirstRun: isFirstRun) { window, _, grid in
                let card = try #require(Views.shownCardFrame(in: window))
                let lines = try Self.lines(inTheCardOf: window)
                let read = lines.map(\.text).joined(separator: " ")
                // Every word of every row's second line, wherever it breaks.
                for row in try #require(grid.setup).rows {
                    let words = Text.setupNote(row, userName: "sam.rivers").split(separator: " ").filter { $0.count > 3 && $0.allSatisfy(\.isLetter) }
                    for word in words { #expect(read.contains(word), "no \(word) of \(row.item): \(read)") }
                }
                #expect(read.contains(name))
                for button in ["Connect…, Claude Code · \(name)", "Open brew.sh", "Open Settings", "Turn On, Launch at login"] {
                    let stop = try #require(Cards.stop(button, in: window), "no \(button)").frameInContent
                    #expect(stop.maxX <= card.maxX - 22, "\(button) reaches past its row")
                }
            }
        }
    }

    @Test func voiceOverReadsARowItsStateAndItsButton() async throws {
        setup.login.status = .enabled
        setup.facts[\.access] = .unknown
        try await showWindow { window, _, _ in
            let rows = Self.elements(in: window)
            func value(_ title: String) -> String? {
                rows.first { $0.label.hasPrefix(title) }?.value
            }
            #expect(value("Claude Code · main") == "not done" && value("tmux") == "not done", "\(rows)")
            #expect(value("Remote Login") == "not known" && value("Launch at login") == "done")
            #expect(rows.contains { $0.label.contains("Session hooks are off: its chats do not show anywhere") })
            #expect(Cards.stop("Connect…, Claude Code · main", in: window)?.accessibilityRole() == .button)
            #expect(Cards.stop("Turn On, tmux", in: window) != nil && Cards.stop("Turn On, Launch at login", in: window) == nil)
        }
    }

    /// Dimmed, with "Coming soon"; the other two are not.
    @Test func theRunsCardIsComingSoon() async throws {
        try await showWindow(isFirstRun: true) { window, _, _ in
            let lines = try Self.lines(inTheCardOf: window)
            let soon = lines.filter { $0.shows("Coming soon") }
            let runs = try #require(lines.first { $0.shows("Tests on your fastest Mac") })
            let mark = try #require(soon.first)
            // The recognizer reads the card in pieces: every find is the same one.
            #expect(soon.allSatisfy { abs($0.frame.midX - mark.frame.midX) < 8 && abs($0.frame.midY - mark.frame.midY) < 4 })
            #expect(mark.frame.maxX > runs.frame.minX && abs(mark.frame.midY - runs.frame.midY) < 40)
            let pixels = try Cards.Pixels(window, dark: true)
            @MainActor func brightest(_ text: String) throws -> Int {
                let frame = try #require(lines.first { $0.shows(text) }).frame
                var found = 0
                for x in stride(from: frame.minX, to: frame.maxX, by: 0.5) {
                    for y in stride(from: frame.minY, to: frame.maxY, by: 0.5) {
                        found = max(found, pixels.color(at: CGPoint(x: x, y: y)).red)
                    }
                }
                return found
            }
            #expect(try brightest("Tests on your fastest Mac") < 170)
            #expect(try brightest("One chat for all agents") > 200)
            #expect(try brightest("Terminals side by side") > 200)
        }
    }

    /// In the least window first run's card shows its introduction and no row that is to do: its lower edge fades while there is
    /// more under it, and is plain at the end.
    @Test func theLowerEdgeFadesWhileThereIsMore() async throws {
        try await showWindow(CGSize(width: ControlRoomWindow.minWidth, height: 600), isFirstRun: true) { window, _, _ in
            let card = try #require(Views.shownCard(in: window))
            let scroll = try #require(window.contentView.flatMap { Views.views(NSScrollView.self, in: $0).first { $0.frameInContent.intersects(card.frameInContent) && $0.documentView != nil && $0.frameInContent.width < 760 && $0.frameInContent.width > 500 } })
            let document = try #require(scroll.documentView)
            try #require(document.frame.height > scroll.contentView.bounds.height + 40)
            /// How far the boxes' fill is from the card's own at the last points that scroll.
            @MainActor func contrast(up: CGFloat) throws -> Int {
                let pixels = try Cards.Pixels(window, dark: true), frame = scroll.frameInContent
                return stride(from: frame.minX + 24, to: frame.maxX - 24, by: 2).map { x in
                    let color = pixels.color(at: CGPoint(x: x, y: frame.maxY - up))
                    return max(abs(color.red - 0x1F), abs(color.green - 0x20), abs(color.blue - 0x25))
                }.max() ?? 0
            }
            @MainActor func move(to y: CGFloat) async {
                scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
                await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            }
            let end = document.frame.height - scroll.contentView.bounds.height
            // Wherever it is but at the end, the last point is the card's.
            for y in stride(from: 0, to: end - 31, by: 23) {
                await move(to: y)
                // White text shows through its last pixel a little; a box that is not covered is 8 from the card.
                #expect(try contrast(up: 0.25) <= 4, "at \(y) of \(end)")
            }
            await move(to: end)
            // The last row's box, 4 pt over the edge.
            #expect(try contrast(up: 6) >= 6, "it still fades at the end")
        }
    }

    /// In the narrowest window, 600 pt tall, the card stays inside: its rows scroll, the privacy line and its button stay.
    /// Tab shows the control it goes to.
    @Test func aSmallWindowFitsTheCard() async throws {
        try await showWindow(CGSize(width: ControlRoomWindow.minWidth, height: 600), isFirstRun: true) { window, _, grid in
            let frame = try #require(Views.shownCardFrame(in: window))
            let area = try #require(Views.detailFrame(in: window))
            #expect(frame.minX >= area.minX + 19 && frame.maxX <= area.maxX - 19 && frame.maxY <= area.maxY - 19, "\(frame) in \(area)")
            let lines = try Self.lines(inTheCardOf: window)
            #expect(lines.contains { $0.shows("Open Control Room") } && lines.contains { $0.shows("Workdeck keeps no copy") })
            Cards.tab([.shift], in: window)
            let last = try #require(window.firstResponder as? ControlRoomCardStop.Stop)
            #expect(last.accessibilityLabel() == "Turn On, Launch at login")
            await Views.expectSoon("the last button is still under the fold") {
                frame.contains(last.frameInContent) && last.visibleRect.height > last.bounds.height - 1
            }
            Self.clickOpen(in: window)
            await Views.expectSoon { grid.dialogs.open == nil }
        }
    }

    /// Each button Tab goes to is clear of the lower fade, which would dim the one with the keyboard.
    @Test func tabNeverLeavesAButtonUnderTheFade() async throws {
        try await showWindow(CGSize(width: ControlRoomWindow.minWidth, height: 600), isFirstRun: true) { window, _, _ in
            var passed: [String] = []
            for modifiers in [NSEvent.ModifierFlags](repeating: [], count: 6) + [NSEvent.ModifierFlags](repeating: .shift, count: 6) {
                Cards.tab(modifiers, in: window)
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
                let stop = try #require(window.firstResponder as? ControlRoomCardStop.Stop)
                let scroll = try #require(stop.enclosingScrollView), document = try #require(scroll.documentView)
                let under = document.frame.height - scroll.documentVisibleRect.maxY
                let clear = scroll.documentVisibleRect.maxY - stop.convert(stop.bounds, to: document).maxY
                let name = stop.accessibilityLabel() ?? ""
                #expect(under <= 1 || clear >= 29, "\(name): \(clear) over the edge, \(under) under it")
                passed.append(name)
            }
            #expect(Set(passed).count > 1, "\(passed)")
        }
    }

    // MARK: What it does

    /// Space on "Turn On" (Tab goes to it first): the row is checked, its button gone, and the card keeps the keyboard.
    @Test func turnOnChecksItsRow() async throws {
        setup.connectHooks()
        try await showWindow { window, _, grid in
            let isOn = try Self.isChecked("Installed", in: window)
            #expect(!isOn)
            #expect(try Self.isChecked("Session hooks are on", in: window))
            Cards.tab(in: window)
            #expect((window.firstResponder as? ControlRoomCardStop.Stop)?.accessibilityLabel() == "Turn On, tmux")
            Cards.type(" ", in: window)
            #expect(setup.settings.runsTerminalChatsInTmux)
            await Views.expectSoon("Turn On stayed") { Cards.stop("Turn On, tmux", in: window) == nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(try Self.isChecked("Chats run in it", in: window))
            #expect(Views.shownCard(in: window).map { window.firstResponder === $0 } == true, "the card lost the keyboard")
            #expect(grid.dialogs.open != nil)
            Cards.return(in: window)
            #expect(grid.dialogs.open == nil)
        }
    }

    /// Turned on in Settings or by `workdeck /settings` meanwhile.
    @Test func theRowFollowsTheSetting() async throws {
        try await showWindow { window, _, _ in
            #expect(Cards.stop("Turn On, tmux", in: window) != nil)
            setup.settings.runsTerminalChatsInTmux = true
            await Views.expectSoon("the row did not follow") { Cards.stop("Turn On, tmux", in: window) == nil }
        }
    }

    /// Without tmux there is a way to it and no Turn On; the row follows as Terminal has installed it, with the window as it is.
    @Test func tmuxIsInstalledThenTurnedOn() async throws {
        setup.room.tmux.isAvailable = false
        try await showWindow { window, _, _ in
            #expect(Cards.stop("Turn On, tmux", in: window) == nil)
            try Cards.press("Install tmux…", in: window)
            await Views.expectSoon("no way back to Terminal") { Cards.stop("Show, tmux", in: window) != nil }
            #expect(Cards.stop("Turn On, tmux", in: window) == nil && Cards.stop("Install tmux…", in: window) == nil)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(try Self.lines(inTheCardOf: window).contains { $0.shows("brew install tmux") })
            setup.room.tmux.isAvailable = true
            await Views.expectSoon("tmux was not looked for") { Cards.stop("Turn On, tmux", in: window) != nil }
        }
        #expect(setup.launcher.commands.count == 1)
    }

    /// Back from Homebrew's page or System Settings.
    @Test func itLooksAgainAsTheWindowBecomesKey() async throws {
        setup.room.tmux.isAvailable = false
        setup.facts[\.brew] = nil
        try await showWindow { window, _, _ in
            #expect(Cards.stop("Open brew.sh", in: window) != nil)
            setup.facts[\.brew] = "/usr/local/bin/brew"
            setup.login.status = .enabled
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(Cards.stop("Open brew.sh", in: window) != nil, "it looked with nothing to look for")
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            await Views.expectSoon("it did not look again") {
                Cards.stop("Install tmux…", in: window) != nil && Cards.stop("Turn On, Launch at login", in: window) == nil
            }
        }
    }

    /// "Connect…" opens Settings with the review of `settings.json`, and the card stays; the tick comes once they are written.
    @Test func connectOpensSettingsAndTheCardStays() async throws {
        setup.hooks.plan = sampleChange()
        try await showWindow { window, _, grid in
            try Cards.press("Connect…", in: window)
            #expect(settingsWindow.opened == [true])
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(setup.hooks.reviewedConnects.isEmpty && Cards.stop("Connect…", in: window) != nil)
            #expect(grid.dialogs.open != nil)
            #expect(try !Self.isChecked("Session hooks are off", in: window))
            setup.sessions.confirmHooksReview()
            await Views.expectSoon("the button stayed") { Cards.stop("Connect…", in: window) == nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(try Self.isChecked("Session hooks are on", in: window))
            #expect(grid.dialogs.open != nil)
        }
    }

    /// Its settings cannot be read: Settings would open on nothing.
    @Test func connectWithoutAReviewSaysWhyOnTheRow() async throws {
        setup.hooks.planError = ClaudeConnectorError.invalidSettings
        try await showWindow { window, _, grid in
            try Cards.press("Connect…", in: window)
            let words = ClaudeConnectorError.invalidSettings.localizedDescription.split(separator: " ").filter { $0.count > 3 && $0.allSatisfy(\.isLetter) }
            await Views.expectSoon("the row says nothing") {
                let read = ((try? Self.lines(inTheCardOf: window)) ?? []).map(\.text).joined(separator: " ")
                return words.allSatisfy(read.contains)
            }
            #expect(settingsWindow.opened.isEmpty && grid.dialogs.open != nil)
        }
    }

    // MARK: The line under the list

    @Test func theLineOpensTheCardAndHides() async throws {
        try await showWindow(opensCard: false) { window, _, grid in
            @MainActor func line() async throws -> [Cards.Line] {
                await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
                let area = try #require(Views.detailFrame(in: window))
                return try Cards.lines(in: window, area: CGRect(x: 0, y: area.maxY - 140, width: area.minX, height: 140))
            }
            await Views.expectSoon { grid.setup?.firstMissing != nil }
            var lines = try await line()
            let open = try #require(lines.first { $0.shows("Set up") }, "\(lines.map(\.text))")
            #expect(lines.contains { $0.shows("Session hooks") })
            #expect(setup.facts[\.asked] == 0, "Remote Login was looked at for the line")
            Views.click(at: open.frame.center, in: window)
            guard case .setup = grid.dialogs.open else {
                Issue.record("Set up… did not open the card")
                return
            }
            await Views.expectSoon { Views.shownCard(in: window).map { window.firstResponder === $0 } ?? false }
            Cards.escape(in: window)
            await Views.expectSoon { Views.shownCard(in: window) == nil }
            // ×, at the end of the line.
            Views.click(at: CGPoint(x: open.frame.maxX + 11 + 8 + 9, y: open.frame.midY), in: window)
            await Views.expectSoon("× did not hide it") { grid.setup?.firstMissing == nil }
            lines = try await line()
            #expect(!lines.contains { $0.shows("Set up") || $0.shows("Session hooks") })
            setup.setUpChats()
            await Views.expectSoon { setup.store.loadSetupHidden().isEmpty }
            #expect(grid.setup?.firstMissing == nil)
        }
    }

    /// In the least height a list longer than the window scrolls its last row clear of the line, and each takes its click.
    @Test func theListsLastRowScrollsClearOfTheLine() async throws {
        let macs = try ControlRoomMacsFixture()
        for index in 0..<8 {
            var event = HookEvent(time: setup.room.now.addingTimeInterval(-Double(300 + index) * 60), name: .userPromptSubmit, sessionID: "ended-\(index)")
            event.cwd = "/p/landing"
            writeSessionEvent(event, to: setup.room.claudeLive)
            event.name = .sessionEnd
            event.time += 30
            writeSessionEvent(event, to: setup.room.claudeLive)
        }
        let size = CGSize(width: 1200, height: 420 + ControlRoomLoadMetrics.height)
        try await showWindow(size, opensCard: false, state: ControlRoomWindowState(showsEnded: true)) { window, room, grid in
            grid.macs = macs.macs
            await Views.expectSoon("Ended is short: \(room.ended.count)") { room.ended.count > 8 }
            await Views.expectSoon { grid.setup?.firstMissing != nil }
            let content = try #require(window.contentView)
            let table = try #require(Views.views(NSTableView.self, in: content).first), scroll = try #require(table.enclosingScrollView)
            await Views.expectSoon("it does not scroll") { table.frame.height > scroll.frame.height + 40 }
            @MainActor func toTheEnd() async {
                let end = table.frame.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom
                scroll.contentView.scroll(to: CGPoint(x: 0, y: end))
                scroll.reflectScrolledClipView(scroll.contentView)
                await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            }
            @MainActor func setUp() throws -> Cards.Line {
                let area = try #require(Views.detailFrame(in: window))
                let lines = try Cards.lines(in: window, area: CGRect(x: 0, y: area.maxY - 140, width: area.minX, height: 140))
                return try #require(lines.first { $0.shows("Set up") }, "\(lines.map(\.text))")
            }
            // The list makes its last rows, and knows their heights, only once it is there.
            var (last, read): (Cards.Line?, [Cards.Line]) = (nil, [])
            for _ in 0..<10 {
                await toTheEnd()
                read = try ControlRoomMacRowsTests.list(in: window)
                let found = read.first { $0.shows("Add a Mac") }
                defer { last = found }
                if let found, let last, abs(found.frame.minY - last.frame.minY) < 1 { break }
            }
            let place = "\(table.frame), \(scroll.contentView.bounds), \(scroll.contentInsets), \(read.map(\.text))"
            let add = try #require(last, "\(place)")
            let open = try setUp()
            // The line's box begins 8 pt over its text and the button's.
            #expect(add.frame.maxY < open.frame.minY - 12, "\(add.frame) under \(open.frame)")
            #expect(add.frame.minY > scroll.frameInContent.minY)
            Views.click(at: add.frame.center, in: window)
            guard case .addMac = grid.dialogs.open else {
                let hit = content.superview?.hitTest(content.convert(add.frame.center, to: content.superview))
                return #expect(Bool(false), "Add a Mac… opened no card: \(add.frame), \(open.frame), \(place), \(String(describing: hit))")
            }
            grid.dialogs.close()
            await Views.expectSoon { Views.shownCard(in: window) == nil }
            Views.click(at: open.frame.center, in: window)
            guard case .setup = grid.dialogs.open else { return #expect(Bool(false), "Set up… opened no card") }
        }
    }

    /// The collapsed list has no room for it, and nothing is looked at for it.
    @Test func theCollapsedListHasNoLine() async throws {
        try await showWindow(CGSize(width: ControlRoomWindow.minWidth, height: 700), opensCard: false) { window, _, grid in
            await ControlRoomHosting.poll(timeout: .milliseconds(400)) { false }
            #expect(grid.setup != nil && Views.sidebarWidth(in: window) < 120)
            let lines = try Cards.lines(in: window)
            #expect(!lines.contains { $0.shows("Set up") })
        }
    }

    // MARK: Closing it

    /// Return, ⌘↩, Esc, its button and a click on the dim. Until then no key reaches a pane, and the card is spent by the
    /// answer. Nothing had the keyboard before it, so the list gets it then, as in a window that opens without a card.
    @Test func everyAnswerClosesIt() async throws {
        let answers: [(String, (NSWindow) throws -> Void)] = [
            ("Return", { Cards.return(in: $0) }), ("⌘↩", { Cards.commandReturn(in: $0) }), ("Esc", { Cards.escape(in: $0) }),
            ("its button", { Self.clickOpen(in: $0) }),
            ("the dim", { window in
                let area = try #require(Views.detailFrame(in: window))
                Views.click(at: CGPoint(x: area.minX + 30, y: area.maxY - 30), in: window)
            }),
        ]
        for (name, answer) in answers {
            setup.defaults.removeObject(forKey: "controlRoom.welcomeShown")
            try await showWindow(isFirstRun: true) { window, room, grid in
                Cards.type("x", in: window)
                Views.press("1", characters: "¡", modifiers: .option, keyCode: UInt16(kVK_ANSI_1), in: window)
                #expect(grid.dialogs.open != nil && grid.keyboardSlot == nil && !setup.isSpent)
                try answer(window)
                await Views.expectSoon("\(name) did not close it") { grid.dialogs.open == nil }
                await Views.expectSoon { Views.shownCard(in: window) == nil }
                #expect(setup.isSpent, "\(name) did not spend it")
                #expect(room.filter.chat == nil)
                Cards.arrow(.down, in: window)
                await Views.expectSoon("↓ does nothing after \(name)") { room.filter.chat != nil }
            }
        }
    }

    /// Its own text says "Start one with ⌘N.": the key closes it, seen as with any answer, and opens the New chat card.
    @Test func commandNStartsAChatFromIt() async throws {
        let chat = NewChatFixture()
        try await showWindow(isFirstRun: true) { window, _, grid in
            grid.newChatSources = { chat.sources }
            // From one of its buttons too.
            Cards.tab(in: window)
            let opening = grid.dialogs.openings
            Cards.commandN(in: window)
            guard case .newChat = grid.dialogs.open else {
                Issue.record("⌘N did not open the New chat card")
                return
            }
            #expect(setup.isSpent && grid.dialogs.openings == opening + 1)
            await Views.expectSoon("the New chat card did not take the keyboard") {
                ControlRoomCardKeyboard.Holder.isInCard(window.firstResponder, of: window)
            }
            Cards.escape(in: window)
            #expect(grid.dialogs.open == nil)
        }
    }

    // MARK: Seen

    /// Spent once its window is on screen, answered or not: not while the window is only made, or lies where no one sees it.
    @Test func itCountsOnceItIsOnScreen() async throws {
        let (controller, grid) = setup.make()
        let host = NSHostingView(rootView: ControlRoomWindow(controller: controller, grid: grid).environment(\.controlRoomPaneTmux, .testEnding))
        host.sceneBridgingOptions = [.toolbars, .title]
        host.sizingOptions = []
        let window = SeenWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 1100, height: 700), styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.close()
            window.contentView = nil
        }
        window.orderFrontRegardless()
        await Views.expectSoon { Views.shownCard(in: window) != nil }
        await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
        #expect(!setup.isSpent, "no one saw it")
        window.isOnScreen = true
        #expect(setup.isSpent)
        #expect(grid.dialogs.open != nil)
    }

    /// Says itself whether it is on screen, as no window of the tests is.
    private final class SeenWindow: OffscreenWindow {
        var isOnScreen = false {
            didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) }
        }

        override var occlusionState: NSWindow.OcclusionState {
            isOnScreen ? .visible : []
        }
    }

    // MARK: Helpers

    /// Control Room's window with the fixture's four chats in two repositories, and the setup card, on first run or opened again;
    /// the setting is off and the hooks are not connected unless the test says so.
    private func showWindow(
        _ size: CGSize = CGSize(width: 1400, height: 900), isFirstRun: Bool = false,
        opensCard: Bool = true, state: ControlRoomWindowState = ControlRoomWindowState(),
        _ body: (NSWindow, ControlRoomController, ControlRoomGridController) async throws -> Void
    ) async throws {
        await setup.room.fill()
        if !isFirstRun { setup.store.saveWelcomeShown() }
        let (controller, grid) = setup.make()
        let view = ControlRoomWindow(controller: controller, grid: grid, initialState: state)
            .environment(\.controlRoomPaneTmux, Views.sleepingClient)
            .environment(\.controlRoomSettingsOpener, ControlRoomSettingsOpener(opener: ObjectIdentifier(settingsWindow)) { [settingsWindow, setup] in
                settingsWindow.opened.append(setup.sessions.hooksReview != nil)
            })
            .preferredColorScheme(.dark)
        try await Views.show(view, size: size) { window in
            window.appearance = NSAppearance(named: .darkAqua)
            await controller.settle()
            if opensCard {
                if !isFirstRun { #expect(grid.openSetup()) }
                await Views.expectSoon("the card does not have the keyboard") {
                    Views.shownCard(in: window).map { window.firstResponder === $0 } ?? false
                }
                await Views.expectSoon("nothing was looked at") { grid.setup?.rows.first?.step != .unknown }
            }
            await ControlRoomHosting.poll(timeout: .milliseconds(150)) { false }
            try await body(window, controller, grid)
        }
    }

    /// The lines of the card, whole and in pieces: the recognizer passes over some of the lines as long as the card is wide.
    private static func lines(inTheCardOf window: NSWindow) throws -> [Cards.Line] {
        let area = try #require(Views.shownCardFrame(in: window))
        let pieces = [0, 1.0 / 3, 2.0 / 3].map { CGRect(x: area.minX + $0 * area.width, y: area.minY, width: area.width / 3, height: area.height) }
        return try ([area] + pieces).flatMap { try Cards.lines(in: window, area: $0) }.sorted { $0.frame.minY < $1.frame.minY }
    }

    /// Whether the row with the note `note` has its tick: green around the middle of its mark.
    private static func isChecked(_ note: String, in window: NSWindow) throws -> Bool {
        let card = try #require(Views.shownCardFrame(in: window))
        let lines = try lines(inTheCardOf: window)
        let line = try #require(lines.first { $0.shows(note) }, "no row \(note): \(lines.map(\.text))")
        // 22 pt of the card, 12 of the row and half of the mark, which is in the middle of the two lines.
        let mark = CGPoint(x: card.minX + 22 + 12 + 11, y: line.frame.midY - 9)
        let pixels = try Cards.Pixels(window, dark: true)
        return [-7.5, 7.5].allSatisfy { pixels.isNear((0x30, 0xD1, 0x58), at: CGPoint(x: mark.x + $0, y: mark.y)) }
    }

    /// The labels and values VoiceOver has of the window's elements.
    private static func elements(in window: NSWindow) -> [(label: String, value: String?)] {
        guard let content = window.contentView else { return [] }
        func text(_ name: String, of element: NSObject) -> String? {
            let selector = NSSelectorFromString(name)
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() as? String : nil
        }
        return ControlRoomMarkdownViewTests.elements(in: content) { element in
            text("accessibilityLabel", of: element).map { ($0, text("accessibilityValue", of: element)) }
        }
    }

    private static func clickOpen(in window: NSWindow) {
        guard let button = Views.closeCardButton([Text.welcomeOpen], index: 0, in: window) else { return }
        Views.click(at: button, in: window)
    }
}
