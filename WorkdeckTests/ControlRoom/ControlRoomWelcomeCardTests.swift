import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Workdeck

/// First run's card (dialogs spec §6, artboard 0E) in Control Room's window: what it shows, its keys and buttons, and when
/// it counts as seen, on made-up chats and settings. When it comes up and what it changes is `WelcomeModelTests`'. One test
/// at a time, as in `ControlRoomNewChatCardTests`.
@MainActor
@Suite(.serialized)
struct ControlRoomWelcomeCardTests {
    private typealias Views = ControlRoomGridViewsTests
    private typealias Cards = ControlRoomNewChatCardTests
    private typealias Text = ControlRoomText
    private let welcome = WelcomeFixture()
    private let settingsWindow = SettingsWindow()

    /// How often the card opened Settings, and whether the review was there by then.
    @MainActor private final class SettingsWindow {
        var opened: [Bool] = []
    }

    // MARK: What it shows

    /// Top to bottom as the artboard, its texts the spec's where they differ: nothing of other Macs but the dimmed card.
    @Test func theCardShowsTheArtboardsRowsInOrder() async throws {
        try await showWindow { window, _, _ in
            let lines = try Self.lines(inTheCardOf: window)
            var last: CGFloat = -1
            for text in [
                "NEW IN WORKDECK", "Control Room", "Every agent in one window.", "One chat for all agents", "See what every chat did",
                "GET STARTED", "This Mac", "4 chats found in 2 repositories", "Run Terminal chats in tmux", "Needed to message these",
                "Session hooks", "Without them no Claude Code", "Workdeck keeps no copy",
            ] {
                let line = try #require(lines.first { $0.shows(text) && $0.frame.minY > last - 2 }, "no \(text) after \(last): \(lines.map(\.text))")
                last = line.frame.minY
            }
            // The three cards side by side, the actions at the end of their rows.
            let first = try #require(lines.first { $0.shows("One chat for all agents") })
            for text in ["Terminals side by side", "Tests on your fastest Mac"] {
                let title = try #require(lines.first { $0.shows(text) }, "no \(text)")
                #expect(abs(title.frame.midY - first.frame.midY) < 4 && title.frame.minX > first.frame.maxX)
            }
            #expect(lines.contains { $0.shows("Live chats in a grid") })
            for (text, row) in [("Turn On", "Run Terminal chats in tmux"), ("Connect", "Session hooks"), ("Open Control Room", "")] {
                let button = try #require(lines.first { $0.shows(text) && $0.frame.minX > first.frame.maxX }, "no \(text)")
                guard !row.isEmpty else { continue }
                let title = try #require(lines.first { $0.shows(row) })
                #expect(abs(button.frame.midY - title.frame.midY) < 16, "\(text) is not in its row")
            }
            for text in ["every Mac", "another Mac", "other Macs", "take runs"] {
                #expect(!lines.contains { $0.shows(text) }, "\(text) waits for part 5")
            }
        }
    }

    /// 720 pt wide and 40 pt under the top.
    @Test func theCardIsWhereTheSpecPutsIt() async throws {
        try await showWindow { window, _, _ in
            let frame = try #require(Views.shownCardFrame(in: window))
            let area = try #require(Views.detailFrame(in: window))
            #expect(abs(frame.width - 720) < 1 && abs(frame.midX - area.midX) < 1 && abs(frame.minY - area.minY - 40) < 1)
        }
    }

    /// Dimmed, with "Coming soon"; the other two are not.
    @Test func theRunsCardIsComingSoon() async throws {
        try await showWindow { window, _, _ in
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

    /// In the narrowest window, 600 pt tall, the card stays inside: its rows scroll, the privacy line and its button stay.
    /// Tab shows the control it goes to.
    @Test func aSmallWindowFitsTheCard() async throws {
        try await showWindow(CGSize(width: ControlRoomWindow.minWidth, height: 600)) { window, _, grid in
            let frame = try #require(Views.shownCardFrame(in: window))
            let area = try #require(Views.detailFrame(in: window))
            #expect(frame.minX >= area.minX + 19 && frame.maxX <= area.maxX - 19 && frame.maxY <= area.maxY - 19, "\(frame) in \(area)")
            let lines = try Self.lines(inTheCardOf: window)
            #expect(lines.contains { $0.shows("Open Control Room") } && lines.contains { $0.shows("Workdeck keeps no copy") })
            Cards.tab([.shift], in: window)
            let connect = try #require(window.firstResponder as? ControlRoomCardStop.Stop)
            #expect(connect.accessibilityLabel()?.hasPrefix(Text.welcomeConnect) == true)
            await Views.expectSoon("Connect… is still under the fold") {
                frame.contains(connect.frameInContent) && connect.visibleRect.height > connect.bounds.height - 1
            }
            Self.clickOpen(in: window)
            await Views.expectSoon { grid.dialogs.open == nil }
        }
    }

    // MARK: What it does

    /// Space on "Turn On" (Tab goes to it first): the row is checked, its button gone, and the card keeps the keyboard.
    @Test func turnOnChecksItsRow() async throws {
        try await showWindow { window, _, grid in
            let mark = try Self.mark(of: "Run Terminal chats in tmux", in: window)
            #expect(try !Self.isChecked(at: mark, in: window))
            #expect(try Self.isChecked(at: Self.mark(of: "This Mac", in: window), in: window))
            Cards.tab(in: window)
            #expect((window.firstResponder as? ControlRoomCardStop.Stop)?.accessibilityLabel()?.hasPrefix(Text.welcomeTurnOn) == true)
            Cards.type(" ", in: window)
            #expect(welcome.settings.runsTerminalChatsInTmux)
            await Views.expectSoon("Turn On stayed") { Cards.stop(Text.welcomeTurnOn, in: window) == nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(try Self.isChecked(at: mark, in: window))
            #expect(Views.shownCard(in: window).map { window.firstResponder === $0 } == true, "the card lost the keyboard")
            #expect(grid.dialogs.open != nil)
            Cards.return(in: window)
            #expect(grid.dialogs.open == nil)
        }
    }

    /// Turned on in Settings or by `workdeck /settings` meanwhile.
    @Test func theRowFollowsTheSetting() async throws {
        try await showWindow { window, _, _ in
            #expect(Cards.stop(Text.welcomeTurnOn, in: window) != nil)
            welcome.settings.runsTerminalChatsInTmux = true
            await Views.expectSoon("the row did not follow") { Cards.stop(Text.welcomeTurnOn, in: window) == nil }
        }
    }

    @Test func withoutTmuxTheButtonIsOff() async throws {
        welcome.room.tmux.isAvailable = false
        try await showWindow { window, _, _ in
            let lines = try Self.lines(inTheCardOf: window)
            #expect(lines.contains { $0.shows("Needs tmux: brew install tmux") })
            #expect(Cards.stop(Text.welcomeTurnOn, in: window)?.isEnabled == false)
            #expect(try !Self.isChecked(at: Self.mark(of: "Run Terminal chats in tmux", in: window), in: window))
        }
    }

    /// "Connect…" opens Settings with the review of `settings.json`, and the card stays; its row goes once they are
    /// connected there.
    @Test func connectOpensSettingsAndTheCardStays() async throws {
        welcome.hooks.plan = sampleChange()
        try await showWindow { window, _, grid in
            try Cards.press(Text.welcomeConnect, in: window)
            #expect(settingsWindow.opened == [true])
            #expect(welcome.hooks.reviewedConnects.isEmpty && Cards.stop(Text.welcomeConnect, in: window) != nil)
            #expect(grid.dialogs.open != nil)
            welcome.sessions.confirmHooksReview()
            await Views.expectSoon("the row stayed") { Cards.stop(Text.welcomeConnect, in: window) == nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(try !Self.lines(inTheCardOf: window).contains { $0.shows("Session hooks") })
            #expect(grid.dialogs.open != nil)
        }
    }

    // MARK: Closing it

    /// Return, ⌘↩, Esc, its button and a click on the dim. Until then no key reaches a pane, and the card is spent by the
    /// answer.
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
            welcome.defaults.removeObject(forKey: "controlRoom.welcomeShown")
            try await showWindow { window, _, grid in
                Cards.type("x", in: window)
                Views.press("1", characters: "¡", modifiers: .option, keyCode: UInt16(kVK_ANSI_1), in: window)
                #expect(grid.dialogs.open != nil && grid.keyboardSlot == nil && !welcome.isSpent)
                try answer(window)
                await Views.expectSoon("\(name) did not close it") { grid.dialogs.open == nil }
                await Views.expectSoon { Views.shownCard(in: window) == nil }
                #expect(welcome.isSpent, "\(name) did not spend it")
            }
        }
    }

    // MARK: Seen

    /// Spent once its window is on screen, answered or not: not while the window is only made, or lies where no one sees it.
    @Test func itCountsOnceItIsOnScreen() async throws {
        let (controller, grid) = welcome.make()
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
        #expect(!welcome.isSpent, "no one saw it")
        window.isOnScreen = true
        #expect(welcome.isSpent)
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

    // MARK: Settings

    /// Settings has one long form: a review that opens is scrolled to, whether Settings was open or opens with it.
    @Test func settingsScrollsToTheReview() async throws {
        welcome.hooks.plan = sampleChange()
        for isOpenFirst in [true, false] {
            welcome.sessions.cancelHooksReview()
            if !isOpenFirst { welcome.sessions.reviewHooksConnect() }
            let host = NSHostingView(rootView: LongSettings(sessions: welcome.sessions, settings: welcome.settings, tmux: welcome.room.tmux))
            host.sizingOptions = []
            let window = OffscreenWindow(
                contentRect: CGRect(x: -20_000, y: -20_000, width: 420, height: 600), styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            defer {
                window.close()
                window.contentView = nil
            }
            let offset = { Views.views(NSScrollView.self, in: host).map(\.contentView.bounds.minY).max() ?? 0 }
            if isOpenFirst {
                await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
                #expect(offset() < 1)
                welcome.sessions.reviewHooksConnect()
            }
            await Views.expectSoon("the review is under the fold") { offset() > 400 }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            let lines = try Cards.lines(in: window)
            // The change it is about, and its buttons.
            #expect(lines.contains { $0.shows("\"x\" : 1") } && lines.contains { $0.shows("Cancel") }, "\(lines.map(\.text))")
        }
    }

    private struct LongSettings: View {
        let sessions: ClaudeSessionsController
        let settings: ClaudeCodeSettings
        let tmux: FakeWorkdeckTmux

        var body: some View {
            Form {
                ForEach(0..<4, id: \.self) { section in
                    Section("Before \(section)") {
                        ForEach(0..<6, id: \.self) { SwiftUI.Text("Row \($0)") }
                    }
                }
                ClaudeSessionsSettingsSection(controller: sessions, settings: settings, tmux: tmux)
                Section("After") {
                    ForEach(0..<20, id: \.self) { SwiftUI.Text("Row \($0)") }
                }
            }
            .formStyle(.grouped)
            .modifier(SettingsHooksReviewReveal(isOpen: sessions.hooksReview != nil))
        }
    }

    // MARK: For a look

    /// `WORKDECK_CONTROL_ROOM_RENDER=<folder>`: the card for a look against the artboard, dark and light.
    @Test(.enabled(if: ControlRoomHosting.renderFolder != nil))
    func renderTheWelcomeCardForALook() async throws {
        let folder = try #require(ControlRoomHosting.renderFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for dark in [true, false] {
            for (name, size) in [("full", CGSize(width: 1400, height: 900)), ("small", CGSize(width: 940, height: 600))] {
                for state in ["off", "on", "no-tmux", "hooks", "no-chats"] {
                    let scene = WelcomeFixture()
                    scene.room.tmux.isAvailable = state != "no-tmux"
                    scene.settings.runsTerminalChatsInTmux = state == "on"
                    if !["hooks", "no-chats"].contains(state) { scene.connectHooks() }
                    try await showWindow(size, dark: dark, scene: scene, hasChats: state != "no-chats") { window, _, _ in
                        if state == "hooks" { Cards.tab(in: window) }
                        await ControlRoomHosting.poll(timeout: .milliseconds(400)) { false }
                        let rep = try ControlRoomComposerViewTests.snapshot(window)
                        let url = folder.appending(path: "welcome-\(name)-\(state)-\(dark ? "dark" : "light").png")
                        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
                    }
                }
            }
        }
    }

    // MARK: Helpers

    /// Control Room's window as it opens for the first time, with the fixture's four chats in two repositories; the setting
    /// is off and the hooks are not connected unless `scene` says so.
    private func showWindow(
        _ size: CGSize = CGSize(width: 1400, height: 900), dark: Bool = true, scene: WelcomeFixture? = nil, hasChats: Bool = true,
        _ body: (NSWindow, ControlRoomController, ControlRoomGridController) async throws -> Void
    ) async throws {
        let scene = scene ?? welcome
        if hasChats { await scene.room.fill() }
        let (controller, grid) = scene.make()
        let view = ControlRoomWindow(controller: controller, grid: grid)
            .environment(\.controlRoomPaneTmux, Views.sleepingClient)
            .environment(\.controlRoomOpenSettings) { [settingsWindow] in
                settingsWindow.opened.append(scene.sessions.hooksReview != nil)
            }
            .preferredColorScheme(dark ? .dark : .light)
        try await Views.show(view, size: size) { window in
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await controller.settle()
            await Views.expectSoon("the card does not have the keyboard") {
                Views.shownCard(in: window).map { window.firstResponder === $0 } ?? false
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

    /// The middle of the mark before the row `title`.
    private static func mark(of title: String, in window: NSWindow) throws -> CGPoint {
        let card = try #require(Views.shownCardFrame(in: window))
        let line = try #require(try lines(inTheCardOf: window).first { $0.shows(title) }, "no row \(title)")
        // 22 pt of the card, 12 of the row and half of the mark; the mark is in the middle of the two lines.
        return CGPoint(x: card.minX + 22 + 12 + 11, y: line.frame.midY + 9)
    }

    /// Green around its middle, where a row not done yet has its box.
    private static func isChecked(at mark: CGPoint, in window: NSWindow) throws -> Bool {
        let pixels = try Cards.Pixels(window, dark: true)
        return [-7.5, 7.5].allSatisfy { pixels.isNear((0x30, 0xD1, 0x58), at: CGPoint(x: mark.x + $0, y: mark.y)) }
    }

    private static func clickOpen(in window: NSWindow) {
        guard let button = Views.closeCardButton([Text.welcomeOpen], index: 0, in: window) else { return }
        Views.click(at: button, in: window)
    }
}
