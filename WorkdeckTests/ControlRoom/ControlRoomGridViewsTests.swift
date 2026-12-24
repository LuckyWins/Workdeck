import AppKit
import Carbon.HIToolbox
import SwiftTerm
import SwiftUI
import Testing
@testable import Workdeck

/// The window with the terminal grid (control room terminals spec §3–§5, §8, §11). No tmux runs: a pane's client is
/// `/usr/bin/true`, which ends at once, so a placed pane over a live chat shows "Detached".
@MainActor
struct ControlRoomGridViewsTests {
    private let defaults = makeTestDefaults()
    /// Every pane of a 2×2 grid pinned empty: the panes a test does not place stay empty, as the grid's fill leaves
    /// pinned panes alone (part 2b spec §3).
    private static let keptEmpty = ControlRoomGrid(layout: .twoByTwo, slots: [], pinned: [0, 1, 2, 3])

    private func tmuxChat(
        _ name: String = "s1", project: String = "Workdeck", title: String? = "Review screen", status: SessionStatus = .working,
        minutesAgo: TimeInterval = 22, account: String? = nil, agent: AgentKind = .claudeCode, isBlank: Bool = false
    ) -> ControlRoomTmuxChat {
        let since = fixedNow.addingTimeInterval(-minutesAgo * 60)
        return ControlRoomTmuxChat(
            sessionName: name, chat: FeedChat(sessionID: name, agent: agent, project: project, account: account), title: title,
            status: status, since: since, lastActivity: since, isBlank: isBlank
        )
    }

    // MARK: Pure

    @Test func aPaneLookReadsAsDrawn() {
        func look(_ chat: ControlRoomTmuxChat?, keyboard: Bool = false, running: Bool = true, current: Bool = true) -> ControlRoomPaneLook {
            ControlRoomPaneLook.make(slot: 1, chat: chat, hasKeyboard: keyboard, isRunning: running, now: fixedNow, isCurrent: current)
        }
        #expect(look(tmuxChat()) == ControlRoomPaneLook(
            slot: 1, project: "Workdeck", title: "Review screen", account: "main", state: "working 22 min", stateTint: .blue,
            border: .plain, isEnded: false
        ))
        #expect(look(tmuxChat()).number == 2)
        #expect(look(tmuxChat(minutesAgo: 130)).state == "working 2 h")
        #expect(look(tmuxChat(status: .compacting)).state == "working 22 min")
        #expect(look(tmuxChat(account: "work")).account == "work")
        #expect(look(tmuxChat(agent: .codex)).account == "codex")

        let waiting = look(tmuxChat(status: .waiting))
        #expect((waiting.state, waiting.stateTint, waiting.border) == ("needs you", .orange, .needsYou))
        // The keyboard's blue wins over needs you.
        #expect(look(tmuxChat(status: .waiting), keyboard: true).border == .keyboard)
        let idle = look(tmuxChat(status: .idle))
        #expect((idle.state, idle.stateTint, idle.border) == ("idle", .secondary, .plain))

        // One of another Mac has a quiet blue edge, under both of those.
        func there(_ status: SessionStatus, keyboard: Bool = false, running: Bool = true) -> ControlRoomPaneLook.Border {
            ControlRoomPaneLook.make(slot: 1, chat: tmuxChat(status: status), hasKeyboard: keyboard, isRunning: running, now: fixedNow, mac: "mini").border
        }
        #expect(there(.idle) == .otherMac && there(.waiting) == .needsYou && there(.idle, keyboard: true) == .keyboard)
        #expect(there(.waiting, running: false) == .otherMac)

        // A chat with no title yet, or a blank one, is a new chat.
        #expect(look(tmuxChat(title: nil)).title == ControlRoomText.pickerNewChat)
        #expect(look(tmuxChat(title: "Old", isBlank: true)).title == "new chat")

        // The session ended: the last chat it ran stays in the header, with "ended".
        let ended = look(tmuxChat(status: .waiting), running: false)
        #expect((ended.project, ended.title, ended.state, ended.stateTint, ended.isEnded) == ("Workdeck", "Review screen", "ended", .secondary, true))
        #expect(ended.border == .plain)
        #expect(look(tmuxChat(), keyboard: true, running: false).border == .keyboard)

        // Between chats (the gap after `/clear`): the last chat's names, no state, no needs-you border, not ended.
        let gap = look(tmuxChat(status: .waiting), current: false)
        #expect((gap.project, gap.title, gap.state, gap.border, gap.isEnded) == ("Workdeck", "Review screen", "", .plain, false))

        // What VoiceOver reads for the pane.
        #expect(look(tmuxChat()).spoken(isDetached: false) == "Pane 2, Workdeck, Review screen, working 22 min")
        #expect(look(tmuxChat()).spoken(isDetached: true) == "Pane 2, Workdeck, Review screen, working 22 min, Detached — click to attach again")
    }

    @Test func aWorkingPaneCountsMinutesThenHours() {
        func text(_ minutes: TimeInterval) -> String {
            ControlRoomText.paneWorking(since: fixedNow.addingTimeInterval(-minutes * 60), now: fixedNow)
        }
        #expect(text(0.5) == "working")
        #expect(text(1) == "working 1 min")
        #expect(text(59.9) == "working 59 min")
        #expect(text(60) == "working 1 h")
        #expect(text(179) == "working 2 h")
    }

    @Test func theGridHeaderCounts() {
        #expect(ControlRoomText.onScreen(2, of: 5) == "2 of 5 on screen")
        #expect(ControlRoomText.onScreen(0, of: 0) == "0 of 0 on screen")
        #expect(ControlRoomText.waitingOffScreen(1) == "· +1 waiting off screen")
        #expect(ControlRoomText.waitingOffScreen(3) == "· +3 waiting off screen")
        #expect(ControlRoomText.waitingOffScreen(0) == nil)
    }

    @Test func theShortcutsLineFollowsTheLayout() {
        #expect(ControlRoomText.shortcutsLine(for: .twoByTwo) == "⌥1–4 focus a pane · ⌥Z zoom · ⌥N next that needs you · ⌘0 chat list · ⌥⌘0 chat panel")
        #expect(ControlRoomText.shortcutsLine(for: .threeByTwo) == "⌥1–6 focus a pane · ⌥Z zoom · ⌥N next that needs you · ⌘0 chat list · ⌥⌘0 chat panel")
        #expect(ControlRoomText.shortcutsLine(for: .oneAndTwo) == "⌥1–3 focus a pane · ⌥Z zoom · ⌥N next that needs you · ⌘0 chat list · ⌥⌘0 chat panel")
        #expect(ControlRoomText.shortcuts(for: .twoByTwo).map(\.keys) == ["⌥1–4", "⌥Z", "⌥N", "⌘0", "⌥⌘0"])
    }

    @Test func thePanesSitAsTheLayoutsDraw() {
        let bounds = CGRect(x: 0, y: 0, width: 808, height: 608)
        func frames(_ layout: ControlRoomGridLayout) -> [CGRect] {
            (0..<layout.slotCount).map { ControlRoomPaneArrangement.frame(of: $0, layout: layout, in: bounds) }
        }
        // 2×2, 8 pt apart.
        #expect(frames(.twoByTwo) == [
            CGRect(x: 0, y: 0, width: 400, height: 300), CGRect(x: 408, y: 0, width: 400, height: 300),
            CGRect(x: 0, y: 308, width: 400, height: 300), CGRect(x: 408, y: 308, width: 400, height: 300),
        ])
        // 2×1: two full-height columns.
        #expect(frames(.twoByOne) == [
            CGRect(x: 0, y: 0, width: 400, height: 608), CGRect(x: 408, y: 0, width: 400, height: 608),
        ])
        // 1 + 2: pane 1 tall on the left, 2 and 3 stacked on the right.
        #expect(frames(.oneAndTwo) == [
            CGRect(x: 0, y: 0, width: 400, height: 608), CGRect(x: 408, y: 0, width: 400, height: 300),
            CGRect(x: 408, y: 308, width: 400, height: 300),
        ])
        // 3×2: three across, two down.
        let six = frames(.threeByTwo)
        #expect(six.map(\.minX) == [0, 272, 544, 0, 272, 544])
        #expect(six.map(\.minY) == [0, 0, 0, 308, 308, 308])
        #expect(six.allSatisfy { $0.width == 264 && $0.height == 300 })
    }

    @Test func theListGoesToItsRailWhileTheWindowIsNarrow() {
        var state = ControlRoomWindowState()
        state.widthChanged(isNarrow: true)
        #expect(state.isRail)
        state.widthChanged(isNarrow: false)
        #expect(!state.isRail)

        // A rail the user chose stays one.
        state.toggleRail()
        state.widthChanged(isNarrow: true)
        state.widthChanged(isNarrow: false)
        #expect(state.isRail)

        // What the user picks while narrow is what they have when it widens again.
        state = ControlRoomWindowState()
        state.widthChanged(isNarrow: true)
        state.toggleRail()
        #expect(!state.isRail)
        state.widthChanged(isNarrow: false)
        #expect(!state.isRail)
        state.widthChanged(isNarrow: true)
        #expect(state.isRail)
        state.toggleRail()
        state.toggleRail()
        state.widthChanged(isNarrow: false)
        #expect(state.isRail)
    }

    /// ⌥1–6 by the number row's keys and ⌥Z, ⌥N by their letters, or by their keys where the layout types no Latin
    /// letter there (R16): the user types with a Russian layout, where Z is "я" and N is "т".
    @Test func theWindowsKeysMatchOnEveryLayout() {
        func key(_ code: Int, _ characters: String, _ modifiers: NSEvent.ModifierFlags = .option) -> ControlRoomWindowKey? {
            ControlRoomWindowKey.matching(keyCode: UInt16(code), charactersIgnoringModifiers: characters, modifiers: modifiers)
        }
        // US.
        #expect(key(kVK_ANSI_Z, "z") == .zoom)
        #expect(key(kVK_ANSI_N, "n") == .nextNeedingYou)
        #expect(key(kVK_ANSI_1, "1") == .focus(0))
        #expect(key(kVK_ANSI_6, "6") == .focus(5))
        // Russian.
        #expect(key(kVK_ANSI_Z, "я") == .zoom)
        #expect(key(kVK_ANSI_N, "т") == .nextNeedingYou)
        #expect(key(kVK_ANSI_3, "3") == .focus(2))
        // French: the key that types z sits where US has W, and the number row types & é " ' ( -.
        #expect(key(kVK_ANSI_W, "z") == .zoom)
        #expect(key(kVK_ANSI_Z, "w") == nil)
        #expect(key(kVK_ANSI_1, "&") == .focus(0))
        #expect(key(kVK_ANSI_2, "é") == .focus(1))
        // Not the window's: another letter, other modifiers, the keypad.
        #expect(key(kVK_ANSI_X, "x") == nil)
        #expect(key(kVK_ANSI_Z, "z", [.option, .shift]) == nil)
        #expect(key(kVK_ANSI_Z, "z", [.option, .command]) == nil)
        #expect(key(kVK_ANSI_Z, "z", [.option, .control]) == nil)
        #expect(key(kVK_ANSI_Z, "z", []) == nil)
        #expect(key(kVK_ANSI_Z, "z", [.option, .capsLock]) == .zoom)
        #expect(key(kVK_ANSI_Keypad1, "1", [.option, .numericPad]) == nil)
    }

    @Test func thePinHasItsTextsAndShowsOnlyWhenPinnedOrHovered() {
        #expect(ControlRoomText.paneKeptEmpty == "Kept empty")
        #expect(ControlRoomText.pinHelp(isPinned: true) == "Pinned: the grid keeps this pane as you set it. Click to unpin")
        #expect(ControlRoomText.pinHelp(isPinned: false) == "Pin: keep this chat here")
        #expect(ControlRoomText.pinLabel(isPinned: true, number: 3) == "Unpin pane 3")
        #expect(ControlRoomText.pinLabel(isPinned: false, number: 3) == "Pin pane 3")
        #expect(ControlRoomPinButton.isInLayout(isPinned: true, isHovering: false))
        #expect(ControlRoomPinButton.isInLayout(isPinned: true, isHovering: true))
        #expect(ControlRoomPinButton.isInLayout(isPinned: false, isHovering: true))
        #expect(!ControlRoomPinButton.isInLayout(isPinned: false, isHovering: false))
        #expect(ControlRoomPinButton.voiceOverActionName(isPinned: false, number: 4) == "Pin pane 4")
        #expect(ControlRoomPinButton.voiceOverActionName(isPinned: true, number: 4) == nil)
        #expect(ControlRoomPinButton.symbol(isPinned: true) == "pin.fill")
        #expect(ControlRoomPinButton.symbol(isPinned: false) == "pin")
    }

    /// The header buttons' hover (CR56): no fill at rest, a soft one under the pointer, a deeper one pressed; the
    /// symbol goes primary, and red for the ×.
    @Test func theHeaderButtonsShowHoverAndPress() {
        typealias Style = ControlRoomHeaderButtonStyle
        #expect(Style.fill(isHovered: false, isPressed: false, dark: true) == nil)
        #expect(Style.fill(isHovered: false, isPressed: false, dark: false) == nil)
        #expect(Style.fill(isHovered: true, isPressed: false, dark: true) == Color.white.opacity(0.10))
        #expect(Style.fill(isHovered: true, isPressed: false, dark: false) == Color.black.opacity(0.06))
        #expect(Style.fill(isHovered: true, isPressed: true, dark: true) == Color.white.opacity(0.16))
        #expect(Style.fill(isHovered: true, isPressed: true, dark: false) == Color.black.opacity(0.10))
        #expect(Style.symbolColor(isHovered: false, isDestructive: true, base: .secondary) == .secondary)
        #expect(Style.symbolColor(isHovered: true, isDestructive: false, base: .secondary) == .primary)
        #expect(Style.symbolColor(isHovered: true, isDestructive: true, base: .secondary) == Color(nsColor: .systemRed))
        // "limit" stays orange: its color is what it says.
        #expect(Style.symbolColor(isHovered: true, isDestructive: false, isWord: true, base: .orange) == .orange)
    }

    /// The user, 2026-12-22: the arrow sat much lower than the buttons beside it, and brighter.
    @Test(arguments: [true, false]) func theHeadersArrowIsDrawnAsItsNeighbours(dark: Bool) throws {
        let look = ControlRoomPaneLook(slot: 0, project: "website", title: "Checkout copy", account: "work", state: "idle", stateTint: .secondary, border: .plain, isEnded: false)
        let header = ControlRoomPaneHeader(look: look, isZoomed: false, isPinned: true, onPick: {}, onZoom: {}, onTogglePin: {}, onClose: {})
        let pixels = try #require(ControlRoomPixels(header, width: 460, dark: dark))
        let ground = pixels.color(at: CGPoint(x: 458, y: 4)).red
        // The symbols' ink from the trailing end, each by its columns: the arrow, then ×.
        var symbols: [(top: CGFloat, bottom: CGFloat, strength: Double)] = []
        var lastInked = CGFloat.infinity
        for x in stride(from: CGFloat(455), to: 400, by: -0.5) {
            for y in stride(from: CGFloat(2), to: pixels.size.height - 2, by: 0.5) {
                let strength = abs(pixels.color(at: CGPoint(x: x, y: y)).red - ground)
                guard strength > 0.1 else { continue }
                if lastInked - x > 3 { symbols.append((y, y, 0)) }
                lastInked = x
                let (top, bottom, strongest) = symbols[symbols.count - 1]
                symbols[symbols.count - 1] = (min(top, y), max(bottom, y), max(strongest, strength))
            }
        }
        try #require(symbols.count > 2)
        let (arrow, close) = (symbols[0], symbols[1])
        #expect(abs((arrow.top + arrow.bottom) - (close.top + close.bottom)) / 2 <= 1, "\(arrow) beside \(close)")
        #expect(abs(arrow.strength - close.strength) < 0.1, "\(arrow) beside \(close)")
    }

    /// The header cuts "› title" first and hides it, "›" included, below its least width; the project is cut only
    /// when it alone does not fit; the account and the state never are.
    @Test func theHeaderCutsTheTitleFirstAndTheProjectLast() {
        func widths(_ available: CGFloat, project: CGFloat = 60, title: CGFloat = 150) -> ControlRoomHeaderWidths {
            ControlRoomPaneHeaderLayout.widths(available: available, fixed: 200, project: project, title: title, spacing: 7)
        }
        #expect(widths(600) == ControlRoomHeaderWidths(project: 60, title: 150))
        #expect(widths(340) == ControlRoomHeaderWidths(project: 60, title: 73))
        #expect(widths(300) == ControlRoomHeaderWidths(project: 60, title: 0))
        #expect(widths(240) == ControlRoomHeaderWidths(project: 40, title: 0))
        #expect(widths(150) == ControlRoomHeaderWidths(project: 0, title: 0))

        // A pane of 3×2 in a 1400 pt window (the list open: 225 pt inside the header). The title goes first; the project
        // stays whole beside a short state and is cut last, by what the state, the account and the buttons leave, beside
        // a long one; with the list on its rail the panes are wider and it is whole.
        func measured(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
            ceil(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).size().width)
        }
        func fit(list: CGFloat, project: String, account: String, state: String, pin: Bool = false) -> (fit: ControlRoomHeaderWidths, project: CGFloat, room: CGFloat) {
            let grid = CGRect(x: 0, y: 0, width: 1400 - list - 1 - ControlRoomWindow.feedWidth - 16, height: 800)
            let pane = ControlRoomPaneArrangement.frame(of: 0, layout: .threeByTwo, in: grid).width
            // The slot's number, the account, the state, ⤢, ×, ⌄ and the pin when it shows, each with its gap of 7 (the gap
            // for × is the one this change added: × and its 7 are the "+ closeWidth + 7").
            let words = ControlRoomPaneMetrics.slotSquare + measured(account, size: 10.5) + measured(state, size: 10.5)
            let buttons = ControlRoomPaneHeader.zoomWidth + ControlRoomPaneHeader.closeWidth + ControlRoomPaneHeader.pickWidth
            let pinRoom: CGFloat = pin ? ControlRoomPaneHeader.pinWidth + 7 : 0
            let fixed = words + buttons + 6 * 7 + pinRoom
            let available = pane - 2 * ControlRoomPaneHeader.horizontalPadding
            let width = measured(project, size: 12, weight: .bold)
            let fit = ControlRoomPaneHeaderLayout.widths(
                available: available, fixed: fixed, project: width, title: measured("› Review screen polish", size: 12), spacing: 7
            )
            return (fit, width, available - fixed)
        }
        let short = fit(list: 270, project: "api-server", account: "work", state: "needs you")
        // An automatic pane's hidden pin takes no room. With × in the header (21 pt with its gap) 3×2's pane with the list
        // open no longer holds "api-server" whole (63 pt in 48): the title is gone and the project is cut by what is
        // left, while a shorter name still stays whole.
        #expect(short.fit == ControlRoomHeaderWidths(project: short.room, title: 0))
        #expect(short.room == 48 && short.project == 63)
        let brief = fit(list: 270, project: "api", account: "work", state: "needs you")
        #expect(brief.fit == ControlRoomHeaderWidths(project: brief.project, title: 0))
        // With the pin in the header (pinned, or hovered) only the title gives way, and the project is cut after it.
        let pinned = fit(list: 270, project: "api-server", account: "work", state: "needs you", pin: true)
        #expect(pinned.fit.title == 0)
        #expect(pinned.fit.project == min(pinned.project, max(0, pinned.room)))
        for available in stride(from: CGFloat(150), through: 700, by: 5) {
            let fitted = ControlRoomPaneHeaderLayout.widths(
                available: available, fixed: 200 + ControlRoomPaneHeader.pinWidth + 7, project: 70, title: 150, spacing: 7
            )
            if fitted.project < 70 { #expect(fitted.title == 0) }
        }
        let long = fit(list: 270, project: "Workdeck", account: "main", state: "working 22 min")
        #expect(long.room < long.project)
        #expect(long.fit == ControlRoomHeaderWidths(project: long.room, title: 0))
        let rail = fit(list: ControlRoomWindow.railWidth, project: "Workdeck", account: "main", state: "working 22 min")
        #expect(rail.fit.project == rail.project)
    }

    /// In a pane a small window squeezes nothing is drawn over anything: with no room left for the project the account goes,
    /// then the project, and only then is the state cut.
    @Test func aSqueezedHeaderDrawsNothingOverTheState() throws {
        func pixels(_ project: String, account: String = "work", state: String = "needs you", isPinned: Bool = false, width: CGFloat) throws -> ControlRoomPixels {
            let look = ControlRoomPaneLook(
                slot: 0, project: project, title: "Checkout copy", account: account, state: state, stateTint: .orange, border: .plain, isEnded: false
            )
            let header = ControlRoomPaneHeader(look: look, isZoomed: false, isPinned: isPinned, onPick: {}, onZoom: {}, onTogglePin: {}, onClose: {})
            return try #require(ControlRoomPixels(header, width: width, dark: true))
        }
        func differ(_ a: ControlRoomPixels, _ b: ControlRoomPixels, before end: CGFloat = .infinity) -> Bool {
            stride(from: CGFloat(0), to: min(end, a.size.width), by: 0.5).contains { x in
                stride(from: CGFloat(2), to: a.size.height - 2, by: 0.5).contains { y in
                    abs(a.color(at: CGPoint(x: x, y: y)).red - b.color(at: CGPoint(x: x, y: y)).red) > 0.02
                }
            }
        }
        // Another name on the same color of square.
        let project = "website"
        let other = try #require((1...50).map { "mobile\($0)" }.first { RepositoryColor.color(for: $0) == RepositoryColor.color(for: project) })
        #expect(try differ(pixels(project, width: 300), pixels(other, width: 300)))
        #expect(try differ(pixels(project, width: 220), pixels(project, account: "home", width: 220)))
        for width in stride(from: CGFloat(170), through: 146, by: -4) {
            #expect(try !differ(pixels(project, width: width), pixels(project, account: "home", width: width)), "the account at \(width)")
        }
        for width in stride(from: CGFloat(154), through: 146, by: -4) {
            #expect(try !differ(pixels(project, width: width), pixels(other, width: width)), "the project at \(width)")
        }
        // Four columns in a small window: the number stays clear.
        for isPinned in [false, true] {
            for width in stride(from: CGFloat(170), through: 102, by: -4) {
                let (with, without) = try (pixels(project, isPinned: isPinned, width: width), pixels(project, account: "", state: "", isPinned: isPinned, width: width))
                #expect(!differ(with, without, before: 26), "the state over the number at \(width)")
            }
        }
    }

    @Test func emptyPanesPointAtTheSettingOnlyWhenNoChatRunsInTmux() {
        #expect(ControlRoomEmptyPane.content(hasReadTmux: true, tmuxChats: 0) == .startInTmux)
        #expect(ControlRoomEmptyPane.content(hasReadTmux: true, tmuxChats: 2) == .empty)
        // Before tmux is read nothing is known to be missing.
        #expect(ControlRoomEmptyPane.content(hasReadTmux: false, tmuxChats: 0) == .empty)
        #expect(ControlRoomText.startInTmux == "Start chats in Workdeck's tmux: Settings → Run Terminal chats in tmux")
    }

    @Test func zoomingAPaneGivesItTheKeyboard() async {
        let fixture = ControlRoomFixture()
        let (room, grid) = await make(fixture, chats: ["a": .idle, "b": .idle])
        grid.place("a", in: 0)
        grid.place("b", in: 1)
        grid.keyboardSlot = 0
        // The pane's ⤢: that pane, not the keyboard's.
        grid.toggleZoom(of: 1)
        #expect(grid.zoomedSlot == 1)
        #expect(grid.focusRequest == 1)
        grid.toggleZoom(of: 1)
        #expect(grid.zoomedSlot == nil)
        room.isOpen = false
    }

    @Test func theKeyboardMovesWithItsChatWhenTwoPanesSwap() async {
        let fixture = ControlRoomFixture()
        let (room, grid) = await make(fixture, chats: ["a": .idle, "b": .idle, "c": .idle], grid: Self.keptEmpty)
        grid.place("a", in: 0)
        grid.place("b", in: 2)
        grid.keyboardSlot = 0
        grid.place("a", in: 2)
        #expect(grid.keyboardSlot == 2)
        grid.place("a", in: 0)
        #expect(grid.keyboardSlot == 0)
        // The pane that had the keyboard gets the other chat: the keyboard goes with its own.
        grid.place("b", in: 0)
        #expect(grid.keyboardSlot == 2)
        // A chat from off screen takes a pane's place: no terminal moves.
        grid.keyboardSlot = 1
        grid.place("c", in: 0)
        #expect(grid.keyboardSlot == 1)
        room.isOpen = false
    }

    /// ⌘C and ⌘V are the Edit menu's, which sends `copy:` and `paste:` to the first responder: a pane's terminal.
    @Test func theEditMenusCopyAndPasteReachAPane() throws {
        let items = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] } ?? []
        let copy = try #require(items.first { $0.action == #selector(NSText.copy(_:)) }, "no Copy in the main menu")
        let paste = try #require(items.first { $0.action == #selector(NSText.paste(_:)) }, "no Paste in the main menu")
        #expect((copy.keyEquivalent, copy.keyEquivalentModifierMask) == ("c", .command))
        #expect((paste.keyEquivalent, paste.keyEquivalentModifierMask) == ("v", .command))
        let terminal = ControlRoomTerminal()
        #expect(terminal.responds(to: #selector(NSText.copy(_:))))
        #expect(terminal.responds(to: #selector(NSText.paste(_:))))
    }

    // MARK: Placing chats (spec §7, 0G)

    @Test func thePickersCopyIsExact() {
        #expect(ControlRoomText.pickerTitle(number: 3) == "Show in pane 3")
        #expect(ControlRoomText.pickerNow(project: "landing", title: "Hero variants") == "now: landing › Hero variants")
        #expect(ControlRoomText.pickerFind == "Find a chat")
        #expect(ControlRoomText.pickerLeaveEmpty(number: 3) == "Leave pane 3 empty")
        #expect(ControlRoomText.pickerKeys == "↑↓ ⏎ · esc")
        #expect(ControlRoomText.pickerNoMatch == "No chat matches")
        #expect(ControlRoomText.pastChatsReading == "Reading past chats…")
        // "now:" names the chat the pane shows, "new chat" while it has no title, and nothing for a session that runs no
        // chat.
        let chats = [
            "s1": tmuxChat("s1", project: "landing", title: "Hero variants"),
            "s2": tmuxChat("s2", title: nil),
            "s3": tmuxChat("s3", title: "Old", isBlank: true),
        ]
        #expect(ControlRoomPanePickerView.nowLine(session: "s1", chats: chats) == "now: landing › Hero variants")
        #expect(ControlRoomPanePickerView.nowLine(session: "s2", chats: chats) == "now: Workdeck › new chat")
        #expect(ControlRoomPanePickerView.nowLine(session: "s3", chats: chats) == "now: Workdeck › new chat")
        #expect(ControlRoomPanePickerView.nowLine(session: nil, chats: chats) == "now: empty")
        #expect(ControlRoomPanePickerView.nowLine(session: "gone", chats: chats) == nil)
    }

    private func pickerRow(_ id: String, slot: Int? = nil) -> ControlRoomPickerRow {
        ControlRoomPickerRow(id: id, project: "Workdeck", title: "A title", state: .working, slot: slot)
    }

    @Test func thePickersKeysWalkItsRowsThenItsButtons() {
        let list = ControlRoomPickerList(sections: [
            (.waitingOffScreen, [pickerRow("a")]), (.offScreen, [pickerRow("b"), pickerRow("c")]), (.onScreen, [pickerRow("d", slot: 0)]),
        ])
        // The captions are not lines: ↑↓ walk the chats, then "New chat here…" and "Leave pane N empty".
        #expect(list.items == [.chat("a"), .chat("b"), .chat("c"), .chat("d"), .newChat, .leaveEmpty])
        #expect(list.initial == .chat("a"))
        #expect(list.step(from: .chat("a"), by: 1) == .chat("b"))
        #expect(list.step(from: .chat("c"), by: 1) == .chat("d"))
        #expect(list.step(from: .chat("d"), by: 1) == .newChat)
        #expect(list.step(from: .newChat, by: 1) == .leaveEmpty)
        // Held at both ends.
        #expect(list.step(from: .leaveEmpty, by: 1) == .leaveEmpty)
        #expect(list.step(from: .chat("a"), by: -1) == .chat("a"))
        // What was picked stays while it is listed; once it went no other is: Return would take one nobody chose.
        #expect(list.resolve(.chat("c")) == .chat("c"))
        #expect(list.resolve(.chat("gone")) == nil)
        #expect(list.resolve(nil) == .chat("a"))
        // From there ↑↓ go to the line the picker starts on: an end may be "Leave pane N empty".
        #expect(list.step(from: .chat("gone"), by: 1) == .chat("a"))
        #expect(list.step(from: .chat("gone"), by: -1) == .chat("a"))

        // No chat to show: nothing is picked until ↑↓, so Return alone neither starts a chat nor empties the pane.
        let empty = ControlRoomPickerList(sections: [])
        #expect(empty.items == [.newChat, .leaveEmpty])
        #expect(empty.initial == nil)
        #expect(empty.step(from: nil, by: 1) == .newChat)
        #expect(empty.step(from: nil, by: -1) == .leaveEmpty)
        #expect(empty.step(from: .chat("gone"), by: 1) == .newChat)
    }

    /// 0G: the picker hangs 420 pt wide under the pane's header, its arrow over the repository's name, inside the grid.
    @Test func thePickerHangsUnderItsPanesHeader() {
        let bounds = CGRect(x: 0, y: 0, width: 745, height: 770)
        let left = ControlRoomPaneArrangement.frame(of: 2, layout: .twoByTwo, in: bounds)
        let placed = ControlRoomPickerPlacement(pane: left, bounds: bounds)
        #expect(placed.width == 420)
        #expect(placed.x == left.minX + 14)
        #expect(placed.y == left.minY + ControlRoomPaneMetrics.headerHeight + 10)
        #expect(placed.arrowX == 47)
        #expect(placed.maxHeight == bounds.maxY - placed.y - 8)
        // A pane on the right: the picker stays inside the grid, its arrow still over the name.
        let right = ControlRoomPaneArrangement.frame(of: 1, layout: .twoByTwo, in: bounds)
        let shifted = ControlRoomPickerPlacement(pane: right, bounds: bounds)
        #expect(shifted.x == bounds.maxX - 420)
        #expect(shifted.x + shifted.arrowX == right.minX + 61)
        // A grid narrower than the picker: as wide as the grid.
        let narrow = ControlRoomPickerPlacement(pane: CGRect(x: 0, y: 0, width: 300, height: 300), bounds: CGRect(x: 0, y: 0, width: 300, height: 610))
        #expect(narrow.width == 300 && narrow.x == 0)
    }

    @Test func thePickerPlaces() async throws {
        let fixture = ControlRoomFixture()
        let (room, grid) = await make(fixture, chats: ["s1": .idle, "s2": .idle, "s3": .idle, "s4": .waiting, "s5": .idle, "s6": .idle])
        for (slot, name) in ["s1", "s2", "s5", "s6"].enumerated() {
            grid.place(name, in: slot)
        }
        grid.keyboardSlot = 1
        grid.openPicker(for: 1)
        #expect(grid.pickerSlot == 1 && grid.keyboardSlot == nil)
        // The chat that waits off screen comes first and is picked.
        let list = ControlRoomPanePickerView.list(grid: grid, controlRoom: room, slot: 1, query: "", now: fixedNow)
        #expect(list.items.first == .chat("s4"))
        let picked = try #require(list.initial)
        #expect(picked == .chat("s4"))
        // Return: the chat goes into the picker's pane, the picker closes, and the keyboard goes back where it was.
        grid.choose(picked)
        #expect(grid.grid.session(in: 1) == "s4")
        #expect(grid.pickerSlot == nil)
        #expect(grid.focusRequest == 1)
        room.isOpen = false
    }

    // MARK: Chats that ended (past chats spec §3)

    /// `chats` on disk, read, for the picker of a grid that shows s1 with the keyboard in pane 1 and nothing in the others.
    private func makePast(
        _ chats: [ChatSummary], scanGate: TestGate? = nil, clock: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) async -> (ControlRoomController, ControlRoomGridController, PastChatsFixture, FakeChatContinuer) {
        let (room, grid) = await make(ControlRoomFixture(), chats: ["s1": .idle], grid: Self.keptEmpty, clock: clock)
        grid.place("s1", in: 0)
        grid.keyboardSlot = 0
        let (past, continuer) = (PastChatsFixture(), FakeChatContinuer())
        past.chats = chats
        past.gate = scanGate
        grid.pastChats = past.past
        grid.continuer = continuer
        return (room, grid, past, continuer)
    }

    @Test func aPickClosesThePickerAndPinsThePane() async throws {
        let (room, grid, past, continuer) = await makePast([PastChatsFixture.chat("old")])
        grid.togglePin(1)
        grid.openPicker(for: 1)
        await past.past.refresh()?.value
        let gate = TestGate()
        continuer.gate = {
            grid.reserve(.picked(1), for: "old", takesKeyboard: false)
            await gate.wait()
        }
        #expect(ControlRoomPanePickerView.list(grid: grid, controlRoom: room, slot: 1, query: "", now: fixedNow).items.first == .past("main/old"))
        grid.choose(.past("main/old"))
        #expect(grid.pickerSlot == nil && grid.focusRequest == 0, "the keyboard did not go back to pane 1")
        let asked = try #require(continuer.asked.first)
        #expect(asked.chat == ChatToContinue(sessionID: "old", account: "main") && asked.target == .picked(1) && !asked.takesKeyboard)
        grid.focusHandled()
        // It comes, and pins the pane; the keyboard stays.
        #expect(grid.show(session: "old", isNew: true))
        #expect(grid.grid.session(in: 1) == "old" && grid.isPinned(1) && grid.focusRequest == nil)
        gate.open()
        // A row that is gone by the time it is picked starts nothing.
        grid.openPicker(for: 1)
        grid.choose(.past("gone"))
        #expect(grid.pickerSlot == nil && continuer.asked.count == 1)
        room.isOpen = false
    }

    @Test func aChatThatRunsByNowIsOpened() async {
        let (fixture, opened, continuer) = (ControlRoomFixture(), OpenedChats(), FakeChatContinuer())
        fixture.lists.claude = [ClaudeSession(id: "s1", cwd: "/p/Workdeck", status: .idle, since: fixedNow, lastEventAt: fixedNow)]
        let room = fixture.makeController(activate: { opened.ids.append($0) })
        let grid = fixture.makeGrid(for: room, defaults: defaults)
        grid.continuer = continuer
        room.isOpen = true
        await room.settle()
        grid.continueChat(ChatToContinue(sessionID: "s1", account: "main"), in: .free, takesKeyboard: true)
        #expect(opened.ids == ["s1"] && continuer.asked.isEmpty && !grid.isContinuing("s1"))
        room.isOpen = false
    }

    @Test func anEmptyPaneSaysContinuing() async {
        let (room, grid, _, continuer) = await makePast([])
        let gate = TestGate()
        continuer.gate = { await gate.wait() }
        let chat = ChatToContinue(sessionID: "old", account: "main")
        grid.continueChat(chat, in: .picked(2), takesKeyboard: false)
        #expect(grid.isContinuing("old") && grid.isContinuing(in: 2) && !grid.isContinuing(in: 1))
        #expect(ControlRoomEmptyPane.content(hasReadTmux: true, tmuxChats: 0, isContinuing: true) == .continuing)
        #expect(ControlRoomEmptyPane.label(slot: 2, isPinned: true, content: .continuing) == "Pane 3, Continuing…")
        #expect(ControlRoomEmptyPane.label(slot: 2, isPinned: false, content: .empty) == "Pane 3, Empty")
        // A second click starts nothing.
        grid.continueChat(chat, in: .picked(1), takesKeyboard: false)
        #expect(continuer.asked.count == 1 && !grid.isContinuing(in: 1))
        gate.open()
        for _ in 0..<10_000 where grid.isContinuing("old") { await Task.yield() }
        #expect(!grid.isContinuing("old") && !grid.isContinuing(in: 2) && grid.continueFailure == nil)
        room.isOpen = false
    }

    /// Left empty by hand meanwhile, the pane has nothing coming; the one the chat comes to now says so.
    @Test func aPaneLeftEmptyNoLongerSaysContinuing() async {
        let (room, grid, _, continuer) = await makePast([])
        let gate = TestGate()
        continuer.gate = {
            grid.reserve(.picked(1), for: "old", takesKeyboard: false)
            await gate.wait()
        }
        grid.continueChat(ChatToContinue(sessionID: "old", account: "main"), in: .picked(1), takesKeyboard: false)
        #expect(grid.isContinuing(in: 1))
        grid.openPicker(for: 1)
        grid.choose(.leaveEmpty)
        #expect(!grid.isContinuing(in: 1) && grid.isContinuing(in: 2))
        gate.open()
        room.isOpen = false
    }

    @Test func aFailureShowsItsCard() async throws {
        var time = ContinuousClock.now
        let (room, grid, _, continuer) = await makePast([], clock: { time })
        room.isOpen = false
        let chat = ChatToContinue(sessionID: "old", account: "main")
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && room.hasReadTmux }
            continuer.results = [.failure(.notStarted), .failure(.notStarted)]
            grid.continueChat(chat, in: .picked(1), takesKeyboard: false)
            await Self.expectSoon("the window did not say so") { Self.shownCard(in: window) != nil }
            let words = try #require(Self.cardWords(grid, room))
            #expect(words.title == "The chat could not be continued" && words.message == ChatContinueError.notStarted.message)
            #expect(words.confirm == "OK" && words.cancel == nil && words.chat == nil && !words.isDestructive)
            time += .milliseconds(500)
            Self.pressReturn(in: window)
            await Self.expectSoon("the card stayed after Return") { Self.shownCard(in: window) == nil }
            #expect(grid.continueFailure == nil)

            // One that comes when the window it was asked for in is closed shows nowhere.
            let gate = TestGate()
            continuer.gate = { await gate.wait() }
            grid.continueChat(chat, in: .picked(1), takesKeyboard: false)
            grid.windowOpenChanged(false)
            grid.windowOpenChanged(true)
            gate.open()
            for _ in 0..<10_000 where grid.isContinuing("old") { await Task.yield() }
            #expect(!grid.isContinuing("old") && grid.continueFailure == nil)
        }
    }

    @Test func closingTheWindowForgetsTheTitles() async {
        let gate = TestGate()
        let (room, grid, past, _) = await makePast([PastChatsFixture.chat("old")], scanGate: gate)
        grid.openPicker(for: 1)
        let read = past.past.refresh()
        #expect(past.past.isReading)
        // A read that ends once the window is closed lands nowhere.
        room.isOpen = false
        gate.open()
        await read?.value
        #expect(!past.past.isReading && past.past.rows(query: "").rows.isEmpty)
        room.isOpen = true
        await room.settle()
        grid.openPicker(for: 1)
        await past.past.refresh()?.value
        #expect(past.past.rows(query: "").rows.count == 1)
        room.isOpen = false
        #expect(past.past.rows(query: "").rows.isEmpty)
    }

    /// The first match of what is typed stays picked when the past chats, read by then, come above it, and typing finds one
    /// of them.
    @Test func thePastChatsComingInMoveNoPick() async throws {
        let gate = TestGate()
        let (room, grid, past, continuer) = await makePast([PastChatsFixture.chat("old", title: "Workdeck's older plan")], scanGate: gate)
        room.isOpen = false
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && room.hasReadTmux && grid.grid.session(in: 0) == "s1" }
            grid.openPicker(for: 1)
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            Self.press("w", characters: "w", modifiers: [], keyCode: UInt16(kVK_ANSI_W), in: window)
            await Self.expectSoon { Self.pickerField(in: window)?.stringValue == "w" }
            gate.open()
            await past.past.refresh()?.value
            #expect(ControlRoomPanePickerView.list(grid: grid, controlRoom: room, slot: 1, query: "w", now: fixedNow).initial == .past("main/old"))
            Self.press("\r", characters: "\r", modifiers: [], keyCode: UInt16(kVK_Return), in: window)
            await Self.expectSoon("Return did not take the line picked before") { grid.grid.session(in: 1) == "s1" }
            #expect(continuer.asked.isEmpty)

            grid.openPicker(for: 0)
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            for (key, code) in [("o", kVK_ANSI_O), ("l", kVK_ANSI_L), ("d", kVK_ANSI_D)] {
                Self.press(key, characters: key, modifiers: [], keyCode: UInt16(code), in: window)
            }
            await Self.expectSoon { Self.pickerField(in: window)?.stringValue == "old" }
            Self.press("\r", characters: "\r", modifiers: [], keyCode: UInt16(kVK_Return), in: window)
            await Self.expectSoon("Return did not continue the match") { continuer.asked.map(\.target) == [.picked(0)] }
        }
    }

    /// The chats on screen and the buttons are under the past chats: their room is kept while they are read, or a click would
    /// land on another line than the one it was meant for.
    @Test func thePastChatsComingInMoveNoLine() async {
        let gate = TestGate()
        let (room, grid, past, _) = await makePast((0..<8).map { PastChatsFixture.chat("c\($0)", title: "Chat \($0)") }, scanGate: gate)
        grid.openPicker(for: 1)
        func height() -> CGFloat {
            NSHostingView(rootView: ControlRoomPanePickerView(grid: grid, controlRoom: room, slot: 1).frame(width: 420)).fittingSize.height
        }
        let reading = height()
        #expect(past.past.isReading)
        gate.open()
        await past.past.refresh()?.value
        #expect(past.past.rows(query: "").rows.count == 5 && past.past.rows(query: "").more == 3)
        #expect(abs(height() - reading) < 0.5)
        room.isOpen = false
    }

    /// The chats that ended are there from the second opening on, above the line the picker starts on.
    @Test func theLineThePickerStartsOnIsInSight() async throws {
        let (room, grid, past, _) = await makePast((0..<5).map { PastChatsFixture.chat("c\($0)", title: "Chat \($0)") })
        room.isOpen = false
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 420)) { window in
            await Self.expectSoon { room.isOpen && room.hasReadTmux && grid.grid.session(in: 0) == "s1" }
            for opening in ["first", "second"] {
                grid.openPicker(for: 1)
                await past.past.refresh()?.value
                let list = ControlRoomPanePickerView.list(grid: grid, controlRoom: room, slot: 1, query: "", now: fixedNow)
                #expect(list.initial == .chat("s1") && list.items.firstIndex(of: .chat("s1")) == 5)
                // Its line is the last of those that scroll.
                await Self.expectSoon("the \(opening) opening hides it") {
                    guard let rows = Self.pickerRows(in: window), let lines = rows.documentView else { return false }
                    return lines.frame.height > rows.documentVisibleRect.height + 40 && rows.documentVisibleRect.maxY > lines.frame.height - 8
                }
                grid.finishPicker()
                await Self.expectSoon { Self.pickerField(in: window) == nil }
            }
        }
    }

    /// The scroll view of the picker's lines, right under its search field.
    private static func pickerRows(in window: NSWindow) -> NSScrollView? {
        guard let content = window.contentView, let field = pickerField(in: window) else { return nil }
        let search = field.convert(field.bounds, to: content)
        return views(NSScrollView.self, in: content).first {
            let frame = $0.convert($0.bounds, to: content)
            return frame.minX < search.minX && frame.maxX > search.maxX && frame.width <= ControlRoomPickerPlacement.width
        }
    }

    /// The match runs by now, and leaves the list: Return is not for the next one, until that is picked.
    @Test(arguments: [(NSDownArrowFunctionKey, kVK_DownArrow), (NSUpArrowFunctionKey, kVK_UpArrow)])
    func aPickThatIsGoneIsNoOther(arrow: Int, code: Int) async throws {
        let (room, grid, past, continuer) = await makePast(["old", "older"].map { PastChatsFixture.chat($0, title: "An \($0) plan") })
        room.isOpen = false
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && room.hasReadTmux && grid.grid.session(in: 0) == "s1" }
            grid.openPicker(for: 1)
            await past.past.refresh()?.value
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            for (key, code) in [("o", kVK_ANSI_O), ("l", kVK_ANSI_L), ("d", kVK_ANSI_D)] {
                Self.press(key, characters: key, modifiers: [], keyCode: UInt16(code), in: window)
            }
            await Self.expectSoon { Self.pickerField(in: window)?.stringValue == "old" }
            past.live = ["old"]
            #expect(past.past.rows(query: "old").rows.map(\.sessionID) == ["older"])
            Self.pressReturn(in: window)
            #expect(continuer.asked.isEmpty && grid.pickerSlot == 1)
            let arrow = String(UnicodeScalar(arrow)!)
            Self.press(arrow, characters: arrow, modifiers: [.numericPad, .function], keyCode: UInt16(code), in: window)
            Self.pressReturn(in: window)
            #expect(continuer.asked.map(\.chat.sessionID) == ["older"])
        }
    }

    @Test func leavingAPaneEmptyClearsIt() async {
        let fixture = ControlRoomFixture()
        let (room, grid) = await make(fixture, chats: ["a": .idle, "b": .idle])
        grid.place("a", in: 0)
        grid.place("b", in: 1)
        grid.keyboardSlot = 0
        grid.openPicker(for: 1)
        grid.keyboardSlot = nil
        grid.choose(.leaveEmpty)
        #expect(grid.grid.session(in: 1) == nil)
        #expect(grid.grid.session(in: 0) == "a")
        #expect(ControlRoomGridStore(defaults: defaults).load().session(in: 1) == nil)
        #expect(grid.pickerSlot == nil)
        // The keyboard is back in pane 1; the emptied pane did not get it.
        #expect(grid.focusRequest == 0)
        room.isOpen = false
    }

    /// Placing never hands a pane the keyboard (spec §8): it goes back where it was, with its terminal when a swap
    /// moved that; Esc and a click outside do the same; a window shortcut that moves it closes the picker.
    @Test func thePickerGivesTheKeyboardBack() async {
        let fixture = ControlRoomFixture()
        let (room, grid) = await make(fixture, chats: ["a": .idle, "b": .idle, "c": .idle, "d": .idle], grid: Self.keptEmpty)
        grid.place("a", in: 0)
        grid.place("b", in: 1)
        grid.place("c", in: 2)
        // An on-screen chat swaps; the keyboard goes with its terminal.
        grid.keyboardSlot = 0
        grid.openPicker(for: 2)
        grid.keyboardSlot = nil
        grid.choose(.chat("a"))
        #expect(grid.grid.session(in: 2) == "a" && grid.grid.session(in: 0) == "c")
        #expect(grid.focusRequest == 2)
        grid.focusHandled()
        grid.keyboardSlot = 2
        // Esc or a click outside: nothing changes, the keyboard comes back.
        grid.openPicker(for: 1)
        grid.keyboardSlot = nil
        grid.finishPicker()
        #expect(grid.pickerSlot == nil && grid.focusRequest == 2)
        grid.focusHandled()
        // No pane had the keyboard: none gets it.
        grid.openPicker(for: 1)
        grid.choose(.chat("d"))
        #expect(grid.grid.session(in: 1) == "d")
        #expect(grid.focusRequest == nil)
        // The picker moving to another pane keeps the pane to go back to, and is the same opening.
        grid.keyboardSlot = 0
        let openings = grid.pickerOpenings
        grid.openPicker(for: 1)
        #expect(grid.keyboardSlot == nil, "the picker's field has the keyboard")
        grid.openPicker(for: 3)
        #expect(grid.pickerOpenings == openings + 1)
        grid.finishPicker()
        #expect(grid.focusRequest == 0)
        grid.focusHandled()
        // A window shortcut that moves the keyboard closes the picker.
        grid.openPicker(for: 1)
        grid.focus(2)
        #expect(grid.pickerSlot == nil && grid.focusRequest == 2)
        // A chat that left tmux meanwhile is not placed.
        grid.openPicker(for: 3)
        grid.choose(.chat("gone"))
        #expect(grid.grid.session(in: 3) == nil && grid.pickerSlot == nil)
        room.isOpen = false
    }

    /// A drop takes only a session in Workdeck's tmux the window knows, through `place`: one on screen swaps.
    @Test func aDropOfASessionOnScreenSwaps() async {
        let fixture = ControlRoomFixture()
        let (room, grid) = await make(fixture, chats: ["a": .idle, "b": .idle, "c": .idle])
        grid.place("a", in: 0)
        grid.place("b", in: 1)
        grid.keyboardSlot = 0
        #expect(grid.drop(["a"], in: 1))
        #expect(grid.grid.session(in: 0) == "b" && grid.grid.session(in: 1) == "a")
        // The keyboard goes with its terminal; a drop hands no pane the keyboard.
        #expect(grid.keyboardSlot == 1)
        #expect(grid.focusRequest == nil)
        // From off screen: into the pane.
        #expect(grid.drop(["c"], in: 2))
        #expect(grid.grid.session(in: 2) == "c")
        // Anything else changes nothing, and is not offered the drop's tint: text from another app, several items, none,
        // a slot the layout hides.
        #expect(grid.accepts(["c"], in: 3))
        for (items, slot) in [(["Review screen polish"], 3), (["a", "b"], 3), ([], 3), (["c"], 5)] as [([String], Int)] {
            #expect(!grid.accepts(items, in: slot), "\(items) in \(slot)")
        }
        let before = grid.grid
        #expect(!grid.drop(["Review screen polish"], in: 3))
        #expect(!grid.drop(["a", "b"], in: 3))
        #expect(!grid.drop([], in: 3))
        #expect(!grid.drop(["c"], in: 5))
        #expect(grid.grid == before)
        room.isOpen = false
    }

    /// 0G lists no pane's own chat in its picker: picking it would change nothing. The other panes' chats stay, to swap.
    @Test func thePickerLeavesItsOwnPanesChatOut() async {
        let fixture = ControlRoomFixture()
        let (room, grid) = await make(fixture, chats: ["a": .idle, "b": .idle, "c": .idle], grid: Self.keptEmpty)
        grid.place("a", in: 0)
        grid.place("b", in: 1)
        grid.openPicker(for: 0)
        let sections = ControlRoomPanePickerView.sections(grid: grid, controlRoom: room, slot: 0, query: "", now: fixedNow)
        #expect(sections.map(\.0) == [.offScreen, .onScreen])
        #expect(sections.map { $0.1.map(\.id) } == [["c"], ["b"]])
        // Its pane's chat alone on screen: no on-screen section at all.
        grid.clear(1)
        let alone = ControlRoomPanePickerView.sections(grid: grid, controlRoom: room, slot: 0, query: "", now: fixedNow)
        #expect(alone.map(\.0) == [.offScreen])
        #expect(ControlRoomPanePickerView.list(grid: grid, controlRoom: room, slot: 0, query: "", now: fixedNow).items == [.chat("b"), .chat("c"), .newChat, .leaveEmpty])
        room.isOpen = false
    }

    /// R20, for a pick and a drop, zoomed and not: the pane that had the keyboard keeps it, now on its new chat; any
    /// other keeps it with its terminal; under the zoom the zoom stays on the target, and a terminal the zoom hides gets
    /// no keyboard.
    @Test func aPickOrADropKeepsTheKeyboardAsR20Says() async {
        let fixture = ControlRoomFixture()
        let (room, grid) = await make(fixture, chats: ["x": .idle, "y": .idle, "z": .idle, "w": .idle])
        /// x in pane 1, z in pane 2, y in pane 3; the keyboard in `keyboard`, pane 1 zoomed when `zoomed`.
        func arrange(keyboard: Int?, zoomed: Bool = false) {
            grid.closePicker()
            if grid.zoomedSlot != nil {
                grid.toggleZoom()
            }
            for slot in 0..<4 {
                grid.clear(slot)
            }
            grid.place("x", in: 0)
            grid.place("z", in: 1)
            grid.place("y", in: 2)
            grid.keyboardSlot = zoomed ? 0 : keyboard
            if zoomed {
                grid.toggleZoom()
            }
            grid.keyboardSlot = keyboard
            grid.focusHandled()
        }
        /// The picker on `slot`, its field with the keyboard.
        func pick(_ name: String, in slot: Int) {
            grid.openPicker(for: slot)
            grid.keyboardSlot = nil
            grid.choose(.chat(name))
        }

        // The picker, the target with the keyboard: it stays there, on y.
        arrange(keyboard: 0)
        pick("y", in: 0)
        #expect((grid.grid.session(in: 0), grid.grid.session(in: 2)) == ("y", "x"))
        #expect(grid.focusRequest == 0)
        // The picker, the target without it: the keyboard stays in pane 2 (z's).
        arrange(keyboard: 1)
        pick("y", in: 0)
        #expect(grid.focusRequest == 1)
        // The picker, zoomed on pane 1 with the keyboard: the zoom stays on pane 1, now y, which has the keyboard.
        arrange(keyboard: 0, zoomed: true)
        pick("y", in: 0)
        #expect(grid.zoomedSlot == 0 && grid.focusRequest == 0)
        #expect(grid.grid.session(in: 0) == "y")
        // The picker, zoomed, the target another pane (as ⌥N or Open may open it): the zoom goes to the target; the
        // keyboard's terminal, now hidden, gets no keyboard.
        arrange(keyboard: 0, zoomed: true)
        pick("w", in: 3)
        #expect(grid.zoomedSlot == 3 && grid.focusRequest == nil)
        // …unless its terminal is the one that moved there.
        arrange(keyboard: 0, zoomed: true)
        pick("x", in: 3)
        #expect(grid.zoomedSlot == 3 && grid.focusRequest == 3)

        // A drop, the target with the keyboard: it stays there, on y (y's terminal takes it).
        arrange(keyboard: 0)
        #expect(grid.drop(["y"], in: 0))
        #expect(grid.keyboardSlot == 0 && grid.focusRequest == 0)
        // A drop, the target without it: it stays with its terminal, x's, which did not move.
        arrange(keyboard: 0)
        #expect(grid.drop(["y"], in: 1))
        #expect(grid.keyboardSlot == 0 && grid.focusRequest == nil)
        // A drop of the keyboard's own chat: it goes with its terminal.
        arrange(keyboard: 0)
        #expect(grid.drop(["x"], in: 1))
        #expect(grid.keyboardSlot == 1 && grid.focusRequest == nil)
        // A drop on the zoomed pane with the keyboard: the zoom stays, y takes the keyboard from x, now hidden.
        arrange(keyboard: 0, zoomed: true)
        #expect(grid.drop(["y"], in: 0))
        #expect(grid.zoomedSlot == 0 && grid.keyboardSlot == 0 && grid.focusRequest == 0)
        // A drop on the zoomed pane without the keyboard: the zoom stays, no pane gets it.
        arrange(keyboard: nil, zoomed: true)
        #expect(grid.drop(["y"], in: 0))
        #expect(grid.zoomedSlot == 0 && grid.keyboardSlot == nil && grid.focusRequest == nil)
        room.isOpen = false
    }

    /// While the picker has the keyboard, ⌥Z zooms its pane and ⌥N walks on from it.
    @Test func theWindowsKeysActOnThePickersPane() async {
        let fixture = ControlRoomFixture()
        let (room, grid) = await make(fixture, chats: ["a": .waiting, "b": .idle, "c": .waiting, "d": .waiting])
        for (slot, name) in ["a", "b", "c", "d"].enumerated() {
            grid.place(name, in: slot)
        }
        grid.keyboardSlot = 0
        grid.openPicker(for: 2)
        grid.keyboardSlot = nil
        grid.toggleZoom()
        #expect(grid.zoomedSlot == 2)
        #expect(grid.pickerSlot == 2)
        grid.toggleZoom()
        // ⌥N: from pane 3, the next that waits is pane 4; the picker closes on the way.
        grid.nextNeedingYou()
        #expect(grid.focusRequest == 3)
        #expect(grid.pickerSlot == nil)
        room.isOpen = false
    }

    /// A layout that hides the picker's pane ends the picker as Esc does: the keyboard goes back.
    @Test func aLayoutThatHidesThePickersPaneGivesTheKeyboardBack() async {
        let fixture = ControlRoomFixture()
        let (room, grid) = await make(fixture, chats: ["a": .idle, "b": .idle])
        grid.place("a", in: 0)
        grid.keyboardSlot = 0
        grid.openPicker(for: 3)
        grid.keyboardSlot = nil
        grid.setLayout(.oneAndTwo)
        #expect(grid.pickerSlot == nil)
        #expect(grid.focusRequest == 0)
        room.isOpen = false
    }

    /// The list (0): a chat on screen carries its pane's number at the end of its row; no row is dimmed for being off
    /// screen (spec §7: 0 wins over 2A).
    @Test func theListShowsSlotNumbersOnly() throws {
        let grid = ControlRoomGrid(layout: .twoByTwo, slots: ["s1", nil, nil, nil, "s4"], pinned: [0, 4])
        func chat(_ id: String, tmux: String?, status: SessionStatus? = .working) -> ControlRoomChat {
            ControlRoomChat(
                chat: FeedChat(sessionID: id, agent: .claudeCode, project: "api-server", account: nil),
                title: "Fix the limiter", status: status, tmuxSession: tmux, lastActivity: fixedNow, preview: nil
            )
        }
        let running = ["s1": tmuxChat("s1"), "s2": tmuxChat("s2"), "s4": tmuxChat("s4")].mapValues { chat in
            // Each session runs the chat named after it: c1 in s1, and so on.
            ControlRoomTmuxChat(
                sessionName: chat.sessionName, chat: FeedChat(sessionID: "c" + chat.sessionName.dropFirst(), agent: .claudeCode, project: "api-server", account: nil),
                title: chat.title, status: chat.status, since: chat.since, lastActivity: chat.lastActivity, isBlank: false
            )
        }
        #expect(ControlRoomSidebar.slot(of: chat("c1", tmux: "s1"), in: grid.paneNumbers, tmuxChats: running) == 0)
        // In tmux but off screen, not in tmux, remembered in a slot the layout hides, ended.
        #expect(ControlRoomSidebar.slot(of: chat("c2", tmux: "s2"), in: grid.paneNumbers, tmuxChats: running) == nil)
        #expect(ControlRoomSidebar.slot(of: chat("c3", tmux: nil), in: grid.paneNumbers, tmuxChats: running) == nil)
        #expect(ControlRoomSidebar.slot(of: chat("c4", tmux: "s4"), in: grid.paneNumbers, tmuxChats: running) == nil)
        #expect(ControlRoomSidebar.slot(of: chat("c5", tmux: "s1", status: nil), in: grid.paneNumbers, tmuxChats: running) == nil)
        // Two chats in one session (Codex's app-server): only the one the session runs now carries the number.
        #expect(ControlRoomSidebar.slot(of: chat("c9", tmux: "s1"), in: grid.paneNumbers, tmuxChats: running) == nil)
        #expect(ControlRoomSidebar.slot(of: chat("c1", tmux: "s1"), in: grid.paneNumbers, tmuxChats: [:]) == nil)

        // Drawn: the number on the repository's color at the row's end; off screen the row keeps its colors.
        let width: CGFloat = 280
        let color = RepositoryColor.color(for: "api-server")
        for slot in [0, nil] as [Int?] {
            let shown = chat("c1", tmux: "s1")
            let text = ControlRoomRowText(shown, waitingLine: nil, preview: "Done")
            let row = ControlRoomChatRow(chat: shown, text: text, isRail: false, now: { fixedNow }, onOpen: nil, slot: slot)
            let pixels = try #require(ControlRoomPixels(row, width: width))
            let middle = pixels.size.height / 2
            #expect(pixels.matches(color, at: CGPoint(x: width - 3, y: middle - 6)) == (slot != nil), "slot: \(String(describing: slot))")
            #expect(pixels.matches(color, at: CGPoint(x: 1, y: middle)), "the row is dimmed, slot: \(String(describing: slot))")
        }
    }

    /// Only a live chat in Workdeck's tmux drags, as its tmux session's name and nothing else (no title, no project);
    /// any other row's drag item is empty, but an ended one's that can go on (`ControlRoomEndedBarTests`).
    @Test func onlyTmuxChatsDrag() async throws {
        func chat(tmux: String?, status: SessionStatus?) -> ControlRoomChat {
            ControlRoomChat(
                chat: FeedChat(sessionID: "c1", agent: .claudeCode, project: "api-server", account: nil),
                title: "Fix the limiter", status: status, tmuxSession: tmux, lastActivity: fixedNow, preview: nil
            )
        }
        #expect(ControlRoomSidebar.dragPayload(for: chat(tmux: "c1-2", status: .working)) == "c1-2")
        #expect(ControlRoomSidebar.dragPayload(for: chat(tmux: nil, status: .working)) == nil)
        #expect(ControlRoomSidebar.dragPayload(for: chat(tmux: "c1", status: nil)) == nil)
        #expect(ControlRoomSidebar.dragItem(for: chat(tmux: nil, status: .working)).registeredTypeIdentifiers.isEmpty)
        #expect(ControlRoomSidebar.dragItem(for: chat(tmux: "c1", status: nil)).registeredTypeIdentifiers.isEmpty)
        let item = ControlRoomSidebar.dragItem(for: chat(tmux: "c1-2", status: .working))
        #expect(item.canLoadObject(ofClass: NSString.self))
        let loaded: String? = await withCheckedContinuation { continuation in
            _ = item.loadObject(ofClass: NSString.self) { object, _ in
                continuation.resume(returning: (object as? NSString).map(String.init))
            }
        }
        #expect(loaded == "c1-2")
    }

    /// Only the terminal a slot shows now (its session, the pane's latest attach) reports for the slot; a drag tints a
    /// pane when its string would be placed, or, when its string is promised for the drop, when it is a row's.
    @Test func onlyTheSlotsTerminalReportsAndOnlyARowsDragTints() {
        let grid = ControlRoomGrid(layout: .twoByTwo, slots: ["y", "x"], pinned: [0, 1])
        #expect(ControlRoomSessionPane.reportCounts(session: "y", attempt: 1, slot: 0, grid: grid, currentAttempt: 1))
        // A terminal replaced by another chat, or one from before the pane attached again.
        #expect(!ControlRoomSessionPane.reportCounts(session: "x", attempt: 1, slot: 0, grid: grid, currentAttempt: 1))
        #expect(!ControlRoomSessionPane.reportCounts(session: "y", attempt: 0, slot: 0, grid: grid, currentAttempt: 1))

        let accepts: ([String]) -> Bool = { $0 == ["c1-2"] }
        #expect(ControlRoomPaneDrop.tints(types: [.string], strings: ["c1-2"], accepts: accepts))
        // Text from another app, readable: not a session.
        #expect(!ControlRoomPaneDrop.tints(types: [.string], strings: ["Review screen polish"], accepts: accepts))
        // A row's string promised for the drop: its type tints; anything else does not.
        #expect(ControlRoomPaneDrop.tints(types: [.string], strings: [], accepts: accepts))
        #expect(!ControlRoomPaneDrop.tints(types: [.fileURL], strings: [], accepts: accepts))
        let row = ControlRoomChat(
            chat: FeedChat(sessionID: "c1", agent: .claudeCode, project: "api-server", account: nil),
            title: "Fix the limiter", status: .working, tmuxSession: "c1-2", lastActivity: fixedNow, preview: nil
        )
        #expect(ControlRoomSidebar.dragItem(for: row).registeredTypeIdentifiers == [NSPasteboard.PasteboardType.string.rawValue])
    }

    // MARK: Hosted

    @Test func aChatThatMovesToAnotherPaneKeepsItsTerminal() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.tmux.names = ["review": "review", "migrate": "migrate"]
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        grid.place("migrate", in: 1)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 2 }
            await room.settle()
            let review = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            let migrate = try #require(Self.terminal(in: window, slot: 1, grid: grid))
            Self.click(review, in: window)
            await Self.expectSoon { grid.keyboardSlot == 0 }
            grid.place("review", in: 1)
            // The same two terminals, their clients still running, in each other's place; the keyboard went along.
            await Self.expectSoon("the panes did not swap") { Self.terminal(in: window, slot: 0, grid: grid) === migrate }
            #expect(Self.terminal(in: window, slot: 1, grid: grid) === review)
            #expect(Set(Self.terminals(in: window).map(ObjectIdentifier.init)) == [ObjectIdentifier(review), ObjectIdentifier(migrate)])
            #expect(review.process.running && migrate.process.running)
            #expect(window.firstResponder === review)
            #expect(grid.keyboardSlot == 1)
        }
    }

    @Test func aListPickNeverGivesAPaneTheKeyboard() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            // The window opens with no pane holding the keyboard.
            #expect(!(window.firstResponder is ControlRoomTerminal))
            for pick in ["review", "migrate", nil, "review"] as [String?] {
                room.filter.chat = pick
                await room.settle()
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
                #expect(grid.keyboardSlot == nil)
                #expect(grid.focusRequest == nil)
                #expect(!(window.firstResponder is ControlRoomTerminal))
            }
        }
    }

    @Test func theFeedIsBesideTheGridAndANarrowWindowRailsTheList() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let content = try #require(window.contentView)
            let feed = try #require(Self.feedScrollView(in: window), "no feed beside the grid")
            let feedFrame = feed.convert(feed.bounds, to: content)
            #expect(abs(feedFrame.width - ControlRoomWindow.feedWidth) < 1, "the feed is \(feedFrame.width) pt wide")
            #expect(abs(feedFrame.maxX - content.bounds.width) < 1)
            let terminal = try #require(Self.terminals(in: window).first)
            let paneFrame = terminal.convert(terminal.bounds, to: content)
            #expect(paneFrame.maxX < feedFrame.minX, "the grid is not left of the feed")
            #expect(paneFrame.minX > Self.sidebarWidth(in: window))
            #expect(Self.sidebarWidth(in: window) > ControlRoomWindow.railWidth + 1)

            // Narrower than 1130 pt: the list goes to its rail; wider again, it comes back.
            window.setContentSize(CGSize(width: 1100, height: 900))
            await Self.expectSoon("the list is not a rail at 1100 pt") { abs(Self.sidebarWidth(in: window) - ControlRoomWindow.railWidth) < 1 }
            window.setContentSize(CGSize(width: 1400, height: 900))
            await Self.expectSoon { Self.sidebarWidth(in: window) > ControlRoomWindow.railWidth + 1 }
        }
    }

    @Test func theRailWidthCountsTheChatPanelOnlyWhenShown() {
        #expect(ControlRoomWindow.railBelow(chatPanelHidden: false) == 1130)
        #expect(ControlRoomWindow.railBelow(chatPanelHidden: true) == ControlRoomWindow.railBelow - ControlRoomWindow.feedWidth)
    }

    @Test func theShortcutsLineShowsWholeEntriesOnly() {
        // Drawn in a width that holds some entries and not all: the ink stops short of the right edge, as a cut word
        // would run to it. The widest line leaves its ink well inside the wide width too.
        func inkEnd(width: CGFloat) -> CGFloat {
            let host = NSHostingView(rootView: ControlRoomShortcutsLine(layout: .threeByTwo).frame(width: width, height: 24).environment(\.colorScheme, .light))
            host.frame = CGRect(x: 0, y: 0, width: width, height: 24)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return 0 }
            host.cacheDisplay(in: host.bounds, to: rep)
            var last: CGFloat = 0
            for x in 0..<rep.pixelsWide {
                for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 { last = CGFloat(x); break }
            }
            return last * host.bounds.width / CGFloat(rep.pixelsWide)
        }
        for width in [200, 260, 330, 420] as [CGFloat] {
            let end = inkEnd(width: width)
            #expect(end > 0 && end < width - 2, "ink runs to \(end) in \(width) pt")
        }
    }

    // MARK: The layout switch (pane sizes spec §5)

    /// A button of the grid's header as VoiceOver finds it, with its frame in the window's content.
    private struct HeaderButton {
        let label: String
        let help: String?
        let frame: CGRect
        let isSelected: Bool
        let isEnabled: Bool

        var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
    }

    /// The layouts' drawings and the `+`, left to right.
    private static func headerButtons(in window: NSWindow) throws -> [HeaderButton] {
        let content = try #require(window.contentView)
        let names = [ControlRoomText.newGrid] + ControlRoomGridLayout.fixed.map(\.label)
        return ControlRoomMarkdownViewTests.elements(in: content) { element in
            guard element.value(forKey: "accessibilityRole") as? String == NSAccessibility.Role.button.rawValue,
                  let label = element.value(forKey: "accessibilityLabel") as? String,
                  names.contains(label) || label.hasPrefix("Columns of") || label.hasPrefix("Rows of"),
                  let frame = element.value(forKey: "accessibilityFrame") as? CGRect
            else { return nil }
            return HeaderButton(
                label: label, help: element.value(forKey: "accessibilityHelp") as? String,
                frame: content.convert(window.convertFromScreen(frame), from: nil),
                isSelected: element.value(forKey: "accessibilitySelected") as? Bool ?? false,
                isEnabled: element.value(forKey: "accessibilityEnabled") as? Bool ?? true
            )
        }.sorted { $0.frame.minX < $1.frame.minX }
    }

    /// The grid alone in a window `width` wide, over chats `a`…`c`, with own grids of these shapes, the last one shown.
    private func showGrid(
        width: CGFloat = 900, own: [ControlRoomGridShape?] = [], _ body: (NSWindow, ControlRoomGridController) async throws -> Void
    ) async throws {
        let (room, grid) = await make(ControlRoomFixture(), chats: ["a": .idle, "b": .working, "c": .waiting])
        for shape in own { #expect(grid.saveOwnGrid(try #require(shape), replacing: nil)) }
        try await Self.show(ControlRoomGridView(grid: grid, controlRoom: room), size: CGSize(width: width, height: 500)) { window in
            await Self.expectSoon("the header has no buttons") { (try? Self.headerButtons(in: window).isEmpty) == false }
            try await body(window, grid)
        }
        room.isOpen = false
    }

    private static let threeOwn: [ControlRoomGridShape?] = [.equal(.columns, [1, 2, 1]), .equal(.rows, [1, 3]), .equal(.columns, [1, 1, 1])]

    /// What the content shows in `rect`, as a picture's bytes.
    private static func picture(of rect: CGRect, in window: NSWindow) throws -> Data {
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        let rep = try #require(content.bitmapImageRepForCachingDisplay(in: rect))
        content.cacheDisplay(in: rect, to: rep)
        return try #require(rep.tiffRepresentation)
    }

    @Test func theDrawingsAreTheLayoutsPanes() {
        func rects(_ layout: ControlRoomGridLayout) -> [CGRect] {
            ControlRoomGridDrawing.rects(layout.shape, in: CGSize(width: 22, height: 14))
        }
        // 0V′'s numbers.
        #expect(rects(.twoByOne) == [CGRect(x: 0, y: 0, width: 10.5, height: 14), CGRect(x: 11.5, y: 0, width: 10.5, height: 14)])
        #expect(rects(.oneAndTwo) == [
            CGRect(x: 0, y: 0, width: 10.5, height: 14), CGRect(x: 11.5, y: 0, width: 10.5, height: 6.5),
            CGRect(x: 11.5, y: 7.5, width: 10.5, height: 6.5),
        ])
        #expect(rects(.threeByTwo).count == 6)
        // A very small pane can still be seen.
        let narrow = ControlRoomGridShape(axis: .columns, lines: [.init(share: 0.02, panes: [1]), .init(share: 0.98, panes: [1])])
        #expect(narrow.map { ControlRoomGridDrawing.rects($0, in: CGSize(width: 22, height: 14))[0].width } == 3)
    }

    @Test func theSwitchHasDrawingsOnly() async throws {
        try await showGrid { window, grid in
            let buttons = try Self.headerButtons(in: window)
            let names = ["2×1", "1 + 2", "2×2", "3×2"]
            #expect(buttons.map(\.label) == names + ["New grid"] && buttons.map(\.help) == names + ["New grid"])
            #expect(buttons.filter(\.isSelected).map(\.label) == ["2×2"])
            // Each as large as a drawing with its room: a name would make its button as wide as itself.
            #expect(buttons.prefix(4).allSatisfy { $0.frame.size == CGSize(width: 38, height: 22) })
            Self.click(at: buttons[3].center, in: window)
            await Self.expectSoon("a click picks no layout") { grid.grid.layout == .threeByTwo }
            await Self.expectSoon { (try? Self.headerButtons(in: window).filter(\.isSelected).map(\.label)) == ["3×2"] }
        }
    }

    @Test func ownGridsComeAfterALine() async throws {
        try await showGrid(own: [.equal(.columns, [1, 2, 1]), .equal(.rows, [1, 3])]) { window, grid in
            let buttons = try Self.headerButtons(in: window)
            let own = ["Columns of 1, 2 and 1 panes", "Rows of 1 and 3 panes"]
            #expect(buttons.map(\.label) == ["2×1", "1 + 2", "2×2", "3×2"] + own + ["New grid"])
            #expect(buttons.filter(\.isSelected).map(\.label) == [own[1]])
            // The line's 9 pt and a gap more than between two drawings.
            #expect(buttons[3].frame.minX - buttons[2].frame.maxX == 2)
            #expect(buttons[4].frame.minX - buttons[3].frame.maxX == 13)
            #expect(buttons[5].frame.minX - buttons[4].frame.maxX == 2)
            Self.click(at: buttons[4].center, in: window)
            await Self.expectSoon("a click picks no own grid") { grid.grid.layout == grid.ownGrids[0] }
        }
    }

    @Test func threeGridsDimThePlus() async throws {
        for count in [2, 3] {
            var opened = 0
            let grids = try Self.threeOwn.prefix(count).map { ControlRoomGridLayout.own(try #require($0)) }
            let view = ControlRoomLayoutSwitch(
                shown: "2x2", ownGrids: grids, onPick: { _ in }, onNew: { opened += 1 }, onEdit: { _ in }, onDelete: { _ in }
            )
            try await Self.show(view, size: CGSize(width: 480, height: 60)) { window in
                await Self.expectSoon { (try? Self.headerButtons(in: window).count) == count + 5 }
                let plus = try #require(try Self.headerButtons(in: window).last)
                #expect(plus.label == "New grid" && plus.help == (count == 3 ? "Delete a grid first" : "New grid"))
                #expect(plus.isEnabled == (count < 3))
                Self.click(at: plus.center, in: window)
                try await Task.sleep(for: .milliseconds(100))
                #expect(opened == (count == 3 ? 0 : 1))
            }
        }
    }

    @Test func theMenuOfAnOwnGrid() async throws {
        var edited: [String] = [], deleted: [String] = []
        let own = ControlRoomGridLayout.own(try #require(.equal(.rows, [1, 3])))
        let view = ControlRoomLayoutSwitch(
            shown: "2x2", ownGrids: [own], onPick: { _ in }, onNew: {}, onEdit: { edited.append($0) }, onDelete: { deleted.append($0) }
        )
        try await Self.show(view, size: CGSize(width: 480, height: 60)) { window in
            await Self.expectSoon { (try? Self.headerButtons(in: window).count) == 6 }
            let content = try #require(window.contentView)
            @MainActor func menu(at point: CGPoint) throws -> NSMenu? {
                let event = try #require(NSEvent.mouseEvent(
                    with: .rightMouseDown, location: content.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: 1
                ))
                return content.menu(for: event)
            }
            let buttons = try Self.headerButtons(in: window)
            guard let shown = try menu(at: buttons[4].center) else {
                Issue.record("no menu")
                return
            }
            shown.update()
            #expect(shown.items.map(\.title) == ["Edit…", "Delete"])
            shown.performActionForItem(at: 0)
            shown.performActionForItem(at: 1)
            await Self.expectSoon("the menu does nothing") { edited == [own.id] && deleted == [own.id] }
            for fixed in buttons.prefix(4) {
                let items = try menu(at: fixed.center)?.items.map(\.title) ?? []
                #expect(items.isEmpty, "\(fixed.label) has a menu")
            }
        }
    }

    /// A drag moves the panes, not the picture it was saved with.
    @Test func aDragLeavesTheDrawing() async throws {
        try await showGrid(own: [.equal(.columns, [1, 1])]) { window, grid in
            let button = try #require(try Self.headerButtons(in: window).first(where: \.isSelected))
            let before = try Self.picture(of: button.frame, in: window)
            let dragged = try #require(ControlRoomGridShape(axis: .columns, lines: [.init(share: 0.8, panes: [1]), .init(share: 0.2, panes: [1])]))
            grid.resize(to: dragged, of: grid.grid.layout.id)
            grid.resizeEnded()
            try await Task.sleep(for: .milliseconds(100))
            #expect(try Self.picture(of: button.frame, in: window) == before)
            // Saved with those sizes, it is drawn anew.
            #expect(grid.saveOwnGrid(dragged, replacing: grid.grid.layout.id))
            await Self.expectSoon("the drawing stays old") { (try? Self.picture(of: button.frame, in: window)) != before }
        }
    }

    @Test func theCountsAreCutFirst() async throws {
        try await showGrid(width: 480, own: Self.threeOwn) { window, _ in
            let buttons = try Self.headerButtons(in: window)
            #expect(buttons.count == 8)
            #expect(buttons.prefix(7).allSatisfy { $0.frame.size == CGSize(width: 38, height: 22) })
            let plus = try #require(buttons.last)
            #expect(plus.frame.size == CGSize(width: 26, height: 26) && plus.frame.maxX <= 480 - 8)
            // "Terminals" is whole before them.
            #expect(buttons[0].frame.minX >= 8 + 70)
        }
    }

    /// The header in both looks, for a person to look at (`ControlRoomHosting.renderFolder`).
    @Test(.enabled(if: ControlRoomHosting.renderFolder != nil)) func renderTheLayoutSwitchForALook() async throws {
        let folder = try #require(ControlRoomHosting.renderFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let (room, grid) = await make(ControlRoomFixture(), chats: ["a": .idle, "b": .working, "c": .waiting])
        for count in 0...3 {
            if count > 0 { grid.saveOwnGrid(try #require(Self.threeOwn[count - 1]), replacing: nil) }
            for dark in [false, true] {
                try await ControlRoomHosting.render(
                    ControlRoomGridView(grid: grid, controlRoom: room), size: CGSize(width: count == 3 ? 480 : 640, height: 260), dark: dark,
                    to: folder.appending(path: "switch-\(count)-\(dark ? "dark" : "light").png")
                )
            }
        }
        room.isOpen = false
    }

    @Test func theShortcutsLineNamesTheChatPanel() {
        #expect(ControlRoomText.shortcutsLine(for: .twoByOne) == "⌥1–2 focus a pane · ⌥Z zoom · ⌥N next that needs you · ⌘0 chat list · ⌥⌘0 chat panel")
    }

    @Test func aHiddenChatPanelLeavesTheFeedOutAndKeepsTheListWideDownTo762() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        #expect(ControlRoomText.chatPanelButton(hidden: false) == "Hide the chat panel")
        #expect(ControlRoomText.chatPanelHelp(hidden: true) == "Show the chat panel (⌥⌘0)")
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1100, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            #expect(Self.feedScrollView(in: window) != nil)
            await Self.expectSoon("the list is not a rail at 1100 pt") { abs(Self.sidebarWidth(in: window) - ControlRoomWindow.railWidth) < 1 }
            @MainActor func labels() -> [String] { window.toolbar?.items.map { $0.label } ?? [] }
            // The feed's filter is the panel's: it shows with the panel and goes with it, the panel's button stays.
            await Self.expectSoon("the toolbar has no Needs you while the panel shows: \(labels())") { labels().contains(ControlRoomText.needsYou) }
            grid.toggleChatPanel()
            await Self.expectSoon("the feed is still in the window") { Self.feedScrollView(in: window) == nil }
            // 1100 pt is wide enough for the list once the panel is gone.
            await Self.expectSoon("the list did not expand once the panel was hidden") { Self.sidebarWidth(in: window) > ControlRoomWindow.railWidth + 1 }
            await Self.expectSoon("Needs you stayed in the toolbar without the panel: \(labels())") { !labels().contains(ControlRoomText.needsYou) }
            #expect(labels().contains("Show the chat panel"), "toolbar: \(labels())")
            grid.toggleChatPanel()
            await Self.expectSoon { Self.feedScrollView(in: window) != nil }
            await Self.expectSoon("Needs you did not come back with the panel: \(labels())") { labels().contains(ControlRoomText.needsYou) }
        }
    }


    @Test func withoutTmuxTheGridSaysSo() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.tmux.isAvailable = false
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        #expect(ControlRoomGridView.content(tmuxAvailable: false, binary: URL(filePath: "/usr/bin/true")) == .caption(TmuxSettingText.caption(tmuxAvailable: false)))
        #expect(ControlRoomGridView.content(tmuxAvailable: true, binary: nil) == .caption(TmuxSettingText.caption(tmuxAvailable: false)))
        #expect(ControlRoomGridView.content(tmuxAvailable: true, binary: URL(filePath: "/usr/bin/true")) == .panes(URL(filePath: "/usr/bin/true")))
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen }
            await room.settle()
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(Self.terminals(in: window).isEmpty, "a pane runs without tmux")
            // With no panes the window's keys leave nothing for a pane to take later.
            Self.press("1", characters: "¡", modifiers: .option, keyCode: UInt16(kVK_ANSI_1), in: window)
            Self.press("z", characters: "Ω", modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
            #expect(grid.focusRequest == nil)
            #expect(grid.zoomedSlot == nil)

            // tmux installed meanwhile: the window looks again when it becomes key, and the pane shows, without the
            // keyboard.
            fixture.tmux.isAvailable = true
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            await Self.expectSoon("installing tmux did not show the panes") { Self.terminals(in: window).count == 1 }
            #expect(!(window.firstResponder is ControlRoomTerminal))
            #expect(grid.keyboardSlot == nil)
        }
    }

    @Test func withNoTmuxChatsAnEmptyPanePointsAtTheSetting() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.tmux.names = [:]
        let (room, grid) = await make(fixture, chats: nil, open: false)
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && room.hasReadTmux }
            await room.settle()
            // What the empty panes and the header are drawn from.
            #expect(ControlRoomEmptyPane.content(hasReadTmux: room.hasReadTmux, tmuxChats: room.tmuxChats.count) == .startInTmux)
            let counts = grid.counts
            #expect(ControlRoomText.onScreen(counts.onScreen, of: counts.total) == "0 of 0 on screen")
            #expect(Self.terminals(in: window).isEmpty)
        }
    }

    @Test func aClickInAPaneGivesItTheKeyboardAndTheWindowsKeysComeFirst() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        // Both chats in Workdeck's tmux; their clients keep running, so the panes stay live.
        fixture.tmux.names = ["review": "review", "migrate": "migrate"]
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        grid.place("migrate", in: 1)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 2 }
            await room.settle()
            let second = try #require(Self.terminal(in: window, slot: 1, grid: grid))
            #expect(Self.reaches(second, in: window), "the mouse does not reach a live pane")
            #expect(Self.dimming(of: second, in: window) == 1)
            Self.click(second, in: window)
            await Self.expectSoon("a click did not give pane 2 the keyboard") { grid.keyboardSlot == 1 }
            #expect(window.firstResponder === second)

            // ⌥1 is the window's: pane 1 takes the keyboard, the feed stays as it was.
            let filter = room.filter
            Self.press("1", characters: "¡", modifiers: .option, keyCode: 18, in: window)
            await Self.expectSoon("⌥1 did not move the keyboard to pane 1") { grid.keyboardSlot == 0 }
            #expect(grid.focusRequest == nil)
            #expect(room.filter == filter)
            // ⌥N: the next pane whose chat needs you, migrate's.
            Self.press("n", characters: "", modifiers: .option, keyCode: 45, in: window)
            await Self.expectSoon("⌥N did not move the keyboard to pane 2") { grid.keyboardSlot == 1 }
            // ⌥Z zooms the pane with the keyboard, and again leaves the zoom.
            Self.press("z", characters: "Ω", modifiers: .option, keyCode: 6, in: window)
            await Self.expectSoon { grid.zoomedSlot == 1 }
            let first = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            await Self.expectSoon("the zoomed pane does not fill the grid") { second.frame.width > first.frame.width * 1.5 }
            Self.press("z", characters: "Ω", modifiers: .option, keyCode: 6, in: window)
            await Self.expectSoon { grid.zoomedSlot == nil }
            // ⌘0 puts the list on its rail and back.
            let listWidth = Self.sidebarWidth(in: window)
            Self.press("0", characters: "0", modifiers: .command, keyCode: 29, in: window)
            await Self.expectSoon { abs(Self.sidebarWidth(in: window) - ControlRoomWindow.railWidth) < 1 }
            Self.press("0", characters: "0", modifiers: .command, keyCode: 29, in: window)
            await Self.expectSoon { abs(Self.sidebarWidth(in: window) - listWidth) < 1 }
            // ⌥⌘0 hides the chat panel and shows it again; the list's rail does not change, and ⌘0's shortcut does not fire.
            #expect(!grid.isChatPanelHidden)
            Self.press("0", characters: "º", modifiers: [.command, .option], keyCode: 29, in: window)
            await Self.expectSoon("⌥⌘0 did not hide the chat panel") { grid.isChatPanelHidden }
            #expect(abs(Self.sidebarWidth(in: window) - listWidth) < 1)
            Self.press("0", characters: "º", modifiers: [.command, .option], keyCode: 29, in: window)
            await Self.expectSoon("⌥⌘0 did not show the chat panel") { !grid.isChatPanelHidden }
            #expect(abs(Self.sidebarWidth(in: window) - listWidth) < 1)
        }
    }

    @Test func aDetachedPaneGivesUpTheKeyboardAndAttachesAgainOnAClick() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let terminal = try #require(Self.terminals(in: window).first)
            #expect(room.tmuxChats["review"] != nil)
            Self.click(terminal, in: window)
            await Self.expectSoon { grid.keyboardSlot == 0 }
            // The client leaves while the chat runs: detached. The pane gives up the keyboard's blue, and the overlay
            // takes the mouse, so nothing reaches the ended client's terminal.
            terminal.terminate()
            await Self.expectSoon("the detached pane kept the keyboard") { grid.keyboardSlot == nil }
            await Self.expectSoon("the detached pane's overlay does not take the mouse") { !Self.reaches(terminal, in: window) }
            #expect(Self.dimming(of: terminal, in: window) == 1, "a detached pane is dimmed")
            let content = try #require(window.contentView)
            Self.click(at: terminal.convert(CGPoint(x: terminal.bounds.midX, y: terminal.bounds.midY), to: content), in: window)
            // A new terminal attaches, with the keyboard.
            await Self.expectSoon("a click did not attach again") { Self.terminals(in: window).first.map { $0 !== terminal } ?? false }
            await Self.expectSoon("the attached pane has no keyboard") { grid.keyboardSlot == 0 }
            #expect(window.firstResponder === Self.terminals(in: window).first)
            // The first terminal's report that it left the keyboard, coming last, changes nothing: not the slot's now.
            terminal.onFirstResponder?(false)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(grid.keyboardSlot == 0, "a terminal from before the attach took the keyboard's blue")
        }
    }

    /// R25: Open or a click in the notch on a chat whose pane is detached attaches it again, as the overlay's click
    /// does, and gives it the keyboard.
    @Test func openingADetachedPaneAttachesItAgain() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let terminal = try #require(Self.terminals(in: window).first)
            terminal.terminate()
            await Self.expectSoon("the pane did not detach") { !Self.reaches(terminal, in: window) }
            #expect(grid.show(session: "review", isNew: false))
            await Self.expectSoon("Open did not attach the pane again") { Self.terminals(in: window).first.map { $0 !== terminal } ?? false }
            let attached = try #require(Self.terminals(in: window).first)
            await Self.expectSoon("the attached pane has no keyboard") { grid.keyboardSlot == 0 && window.firstResponder === attached }
            #expect(attached.process.running)
            #expect(Self.reaches(attached, in: window))
        }
    }

    /// R25, now for automatic panes first (part 2b spec §6): with no empty automatic pane, a new chat or Open takes the
    /// first automatic pane whose chat ended (its client ended and tmux runs no chat in its session) before the
    /// fallbacks (for Open the idlest pane; then a pinned pane left empty or ended; else the grid does not show it). A
    /// new chat's pane stays automatic; Open pins.
    @Test func withNoEmptyPaneAChatTakesTheFirstEndedPane() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        await fixture.addWebsite()
        fixture.tmux.names = ["review": "review", "migrate": "migrate", "cx1": "cx1", "hero": "hero"]
        let (room, grid) = await make(fixture, chats: nil, open: false)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 4 }
            await room.settle()
            // The opening filled the automatic panes: the chats that need you first, then the newest.
            #expect(grid.grid.onScreen == ["migrate", "hero", "review", "cx1"] && grid.grid.pinned.isEmpty)
            /// The chat in `slot` ends: its session leaves tmux and its client ends.
            @MainActor func end(_ name: String, slot: Int) async throws {
                let terminal = try #require(Self.terminal(in: window, slot: slot, grid: grid))
                fixture.lists.claude.removeAll { $0.id == name }
                fixture.lists.codex.removeAll { $0.id == name }
                fixture.tmux.names[name] = nil
                room.receive([HookEvent(time: fixture.now, name: .sessionEnd, sessionID: name)], from: .claudeCode)
                await room.settle()
                await Self.expectSoon { room.tmuxChats[name] == nil }
                terminal.terminate()
                await Self.expectSoon("pane \(slot + 1) did not end") { Self.dimming(of: terminal, in: window) < 0.5 }
            }
            try await end("cx1", slot: 3)
            try await end("hero", slot: 1)
            // A new chat: the first ended pane, pane 2; it stays automatic.
            #expect(grid.show(session: "fresh", isNew: true))
            #expect(grid.grid.session(in: 1) == "fresh" && !grid.isPinned(1))
            #expect(grid.focusRequest == 1 || grid.keyboardSlot == 1)
            // Open: the next ended pane, pane 4, not the picker; Open pins it.
            #expect(grid.show(session: "opened", isNew: false))
            #expect(grid.grid.session(in: 3) == "opened" && grid.isPinned(3))
            #expect(grid.pickerSlot == nil)
            // None ended now: the grid does not show a new chat, which opens in Terminal instead.
            let arranged = grid.grid
            #expect(!grid.show(session: "another", isNew: true))
            #expect(grid.grid == arranged)
        }
    }

    /// A restored slot whose session tmux may no longer run starts no client before the opening's first tmux read (its
    /// pane shows only its header), and that read empties it; a restored chat tmux runs starts at once.
    @Test func aGoneSessionStartsNoClientBeforeTheFirstRead() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        grid.place("gone", in: 1)
        let gate = Gate()
        fixture.tmux.refreshGate = { await gate.wait() }
        let folder = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.recordingClient(in: folder))
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && room.tmuxChats["review"] != nil }
            await Self.expectSoon("review's client did not start") { Self.starts(in: folder) == ["=review"] }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(!room.hasReadTmux)
            #expect(grid.grid.session(in: 1) == "gone")
            #expect(Self.terminals(in: window).count == 1)
            #expect(Self.starts(in: folder) == ["=review"], "a gone session's pane started a client before the read")
            gate.open()
            await room.settle()
            await Self.expectSoon("the first read did not empty the gone session's slot") { room.hasReadTmux && grid.grid.session(in: 1) == nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(Self.starts(in: folder) == ["=review"])
            #expect(Self.terminals(in: window).count == 1)
        }
    }

    /// R17: a pane ends only when both its client and its session's chat did. Between chats (the gap after `/clear`)
    /// the pane stays live: undimmed, under the mouse, its header without a state.
    @Test func aPaneEndsOnlyWhenItsClientAndItsChatDid() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let terminal = try #require(Self.terminals(in: window).first)
            // The chat leaves Workdeck's tmux while the client still runs.
            fixture.lists.claude.removeAll { $0.id == "review" }
            fixture.tmux.names = [:]
            room.receive([HookEvent(time: fixture.now, name: .sessionEnd, sessionID: "review")], from: .claudeCode)
            await room.settle()
            await Self.expectSoon { room.tmuxChats["review"] == nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(Self.dimming(of: terminal, in: window) == 1, "a pane whose client runs is dimmed")
            #expect(Self.reaches(terminal, in: window), "the mouse does not reach a pane whose client runs")
            // Then its client ends: the same terminal stays, dimmed, and the mouse no longer reaches it.
            terminal.terminate()
            await Self.expectSoon("the ended pane is not dimmed") { Self.dimming(of: terminal, in: window) < 0.5 }
            #expect(Self.terminals(in: window).first === terminal)
            #expect(!Self.reaches(terminal, in: window), "the mouse reaches an ended pane's terminal")
            #expect(ControlRoomPaneLook.make(slot: 0, chat: nil, hasKeyboard: false, isRunning: false, now: fixture.now).state == ControlRoomText.paneEnded)
        }
    }

    /// R16, R24: with the events a US layout sends (⌥1 as "¡", ⌥Z as "Ω", ⌥N as a dead key) and a Russian one sends
    /// (⌥Z as "я", ⌥N as "т"), the window takes its keys while a pane has the keyboard, and the pane's client receives
    /// none of them.
    @Test func theWindowsKeysNeverReachAPaneOnEveryLayout() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.tmux.names = ["review": "review", "migrate": "migrate"]
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        grid.place("migrate", in: 1)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.echoingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 2 }
            await room.settle()
            let first = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            let second = try #require(Self.terminal(in: window, slot: 1, grid: grid))
            Self.click(first, in: window)
            await Self.expectSoon { grid.keyboardSlot == 0 }
            for terminal in [first, second] {
                await Self.expectSoon("a pane's client did not start") { Self.screen(of: terminal).contains("ready") }
            }
            // US English.
            Self.press("z", characters: "Ω", modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
            await Self.expectSoon("⌥Z did not zoom") { grid.zoomedSlot == 0 }
            Self.press("z", characters: "Ω", modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
            await Self.expectSoon { grid.zoomedSlot == nil }
            Self.press("n", characters: "", modifiers: .option, keyCode: UInt16(kVK_ANSI_N), in: window)
            await Self.expectSoon("⌥N did not go to the pane that needs you") { grid.keyboardSlot == 1 }
            Self.press("1", characters: "¡", modifiers: .option, keyCode: UInt16(kVK_ANSI_1), in: window)
            await Self.expectSoon("⌥1 did not focus pane 1") { grid.keyboardSlot == 0 }
            // Russian.
            Self.press("я", characters: "я", modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
            await Self.expectSoon("⌥Z on a Russian layout did not zoom") { grid.zoomedSlot == 0 }
            Self.press("я", characters: "я", modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
            await Self.expectSoon { grid.zoomedSlot == nil }
            Self.press("т", characters: "т", modifiers: .option, keyCode: UInt16(kVK_ANSI_N), in: window)
            await Self.expectSoon("⌥N on a Russian layout did not go to the pane that needs you") { grid.keyboardSlot == 1 }
            Self.press("1", characters: "1", modifiers: .option, keyCode: UInt16(kVK_ANSI_1), in: window)
            await Self.expectSoon("⌥1 on a Russian layout did not focus pane 1") { grid.keyboardSlot == 0 }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(!Self.screen(of: first).contains("<"), "a window shortcut reached pane 1")
            #expect(!Self.screen(of: second).contains("<"), "a window shortcut reached pane 2")
        }
    }

    /// R24: one local key monitor takes the window's keys while the window is in use, for that window's events only;
    /// closing the window removes it, and a window opened again has one of its own.
    @Test func theWindowsKeyMonitorLivesWithItsWindow() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        var closed: ControlRoomWindowKeys.KeyView?
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let monitoring = Self.keyViews(in: window).filter(\.isMonitoring)
            #expect(monitoring.count == 1, "\(monitoring.count) key monitors for one window")
            let keys = try #require(monitoring.first)
            closed = keys
            // The grid asks the window what has its keyboard.
            #expect(keys.keyboardOwner != nil && grid.keyboardOwner() == keys.keyboardOwner)
            // ⌥Z in another of the app's windows is not this window's.
            let other = OffscreenWindow(contentRect: CGRect(x: -20_000, y: -19_000, width: 200, height: 100), styleMask: [.titled],
                                 backing: .buffered, defer: false)
            other.isReleasedWhenClosed = false
            other.orderFrontRegardless()
            defer { other.close() }
            let elsewhere = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .option, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: other.windowNumber, context: nil, characters: "Ω", charactersIgnoringModifiers: "z",
                isARepeat: false, keyCode: UInt16(kVK_ANSI_Z)
            ))
            #expect(keys.take(elsewhere) === elsewhere)
            #expect(grid.zoomedSlot == nil)
            // Closing the window removes the monitor, while its views are still there.
            window.close()
            #expect(!keys.isMonitoring, "a closed window's key monitor stayed")
        }
        #expect(closed?.isMonitoring == false)
        try await Self.show(ControlRoomWindow(controller: room, grid: grid), size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            #expect(Self.keyViews(in: window).filter(\.isMonitoring).count == 1)
            #expect(closed?.isMonitoring == false)
        }
    }

    /// R24: while the picker's field has the keyboard, ⌥Z, ⌥N and ⌥1 (US and Russian events) are the window's: the
    /// field types none of them, and no pane hears them.
    @Test func theWindowsKeysTypeNothingInThePickersField() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.tmux.names = ["review": "review", "migrate": "migrate"]
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        grid.place("migrate", in: 1)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.echoingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 2 }
            await room.settle()
            for terminal in Self.terminals(in: window) {
                await Self.expectSoon("a pane's client did not start") { Self.screen(of: terminal).contains("ready") }
            }
            for (z, n, typedZ) in [("z", "n", "Ω"), ("я", "т", "я")] {
                // ⌥Z zooms the picker's pane, an empty one, and leaves the zoom; the field stays empty.
                grid.openPicker(for: 2)
                await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
                Self.press(z, characters: typedZ, modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
                await Self.expectSoon("⌥Z (\(z)) did not zoom the picker's pane") { grid.zoomedSlot == 2 }
                Self.press(z, characters: typedZ, modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
                await Self.expectSoon { grid.zoomedSlot == nil }
                #expect(Self.pickerField(in: window)?.stringValue == "", "⌥Z (\(z)) typed in the picker's field")
                // ⌥N: the picker closes and the pane that needs you takes the keyboard.
                Self.press(n, characters: n == "n" ? "" : n, modifiers: .option, keyCode: UInt16(kVK_ANSI_N), in: window)
                await Self.expectSoon("⌥N (\(n)) did not close the picker") { grid.pickerSlot == nil }
                await Self.expectSoon("⌥N (\(n)) did not focus pane 2") { grid.keyboardSlot == 1 }
                // ⌥1: the picker closes and pane 1 takes the keyboard.
                grid.openPicker(for: 2)
                await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
                Self.press("1", characters: z == "z" ? "¡" : "1", modifiers: .option, keyCode: UInt16(kVK_ANSI_1), in: window)
                await Self.expectSoon("⌥1 did not close the picker") { grid.pickerSlot == nil }
                await Self.expectSoon("⌥1 did not focus pane 1") { grid.keyboardSlot == 0 }
            }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            for terminal in Self.terminals(in: window) {
                #expect(!Self.screen(of: terminal).contains("<"), "a window shortcut reached a pane")
            }
        }
    }

    /// R20 under the zoom: ⌥3 to an empty pane moves the zoom there, and the terminal it now hides lets go of the
    /// keyboard: no pane has it, and typing reaches no chat.
    @Test func aZoomMovedToAnEmptyPaneLeavesNoPaneTheKeyboard() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.tmux.names = ["review": "review", "migrate": "migrate"]
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        grid.place("migrate", in: 1)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.echoingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 2 }
            await room.settle()
            let review = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            Self.click(review, in: window)
            await Self.expectSoon { grid.keyboardSlot == 0 }
            await Self.expectSoon("the echoing client did not start") { Self.screen(of: review).contains("ready") }
            Self.press("z", characters: "Ω", modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
            await Self.expectSoon { grid.zoomedSlot == 0 }
            Self.press("3", characters: "£", modifiers: .option, keyCode: UInt16(kVK_ANSI_3), in: window)
            await Self.expectSoon { grid.zoomedSlot == 2 }
            await Self.expectSoon("the hidden terminal kept the keyboard") { window.firstResponder !== review }
            await Self.expectSoon { grid.keyboardSlot == nil }
            #expect(!(window.firstResponder is ControlRoomTerminal))
            Self.press("x", characters: "x", modifiers: [], keyCode: UInt16(kVK_ANSI_X), in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(!Self.screen(of: review).contains("<78>"), "typing reached a pane the zoom hides")
        }
    }

    /// A held ⌥Z, ⌥N or ⌥1 acts once: its auto-repeats are taken without acting, and none reaches the pane as Meta.
    @Test func aHeldWindowKeyActsOnce() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.tmux.names = ["review": "review", "migrate": "migrate"]
        // Both wait for you, so ⌥N has somewhere to go each time.
        for index in fixture.lists.claude.indices where fixture.lists.claude[index].id == "review" {
            fixture.lists.claude[index].status = .waiting
        }
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        grid.place("migrate", in: 1)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.echoingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 2 }
            await room.settle()
            let review = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            let migrate = try #require(Self.terminal(in: window, slot: 1, grid: grid))
            Self.click(review, in: window)
            await Self.expectSoon { grid.keyboardSlot == 0 }
            for terminal in [review, migrate] {
                await Self.expectSoon("a pane's client did not start") { Self.screen(of: terminal).contains("ready") }
            }
            Self.press("z", characters: "Ω", modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
            #expect(grid.zoomedSlot == 0)
            for _ in 0..<3 {
                Self.press("z", characters: "Ω", modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), isARepeat: true, in: window)
                #expect(grid.zoomedSlot == 0, "a held ⌥Z toggled the zoom")
            }
            Self.press("z", characters: "Ω", modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
            #expect(grid.zoomedSlot == nil)
            Self.press("n", characters: "", modifiers: .option, keyCode: UInt16(kVK_ANSI_N), in: window)
            await Self.expectSoon { grid.keyboardSlot == 1 && grid.focusRequest == nil }
            Self.press("n", characters: "", modifiers: .option, keyCode: UInt16(kVK_ANSI_N), isARepeat: true, in: window)
            #expect(grid.focusRequest == nil, "a held ⌥N went on to the next pane")
            Self.press("1", characters: "¡", modifiers: .option, keyCode: UInt16(kVK_ANSI_1), isARepeat: true, in: window)
            #expect(grid.focusRequest == nil, "a held ⌥1 moved the keyboard")
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(grid.keyboardSlot == 1)
            for terminal in [review, migrate] {
                #expect(!Self.screen(of: terminal).contains("<"), "a held window key reached a pane")
            }
        }
    }

    /// An ⌥ key that is not the window's still reaches the pane with the keyboard, as Meta (ESC first).
    @Test func otherOptionKeysReachThePaneAsMeta() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.echoingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let terminal = try #require(Self.terminals(in: window).first)
            Self.click(terminal, in: window)
            await Self.expectSoon { grid.keyboardSlot == 0 }
            await Self.expectSoon("the echoing client did not start") { Self.screen(of: terminal).contains("ready") }
            Self.press("x", characters: "≈", modifiers: .option, keyCode: UInt16(kVK_ANSI_X), in: window)
            await Self.expectSoon("⌥X did not reach the pane as Meta") { Self.screen(of: terminal).contains("<1b><78>") }
            #expect(grid.zoomedSlot == nil && grid.focusRequest == nil)
        }
    }

    /// The picker (0G) in the window: it takes the keyboard from the pane that had it; typing finds a chat, ↑↓ walk the
    /// rows past the captions, Return places, Esc and a click outside close it, a window shortcut still works. No key
    /// reaches a pane while it is open, and after it the keyboard is back in its pane, with its terminal after a swap.
    @Test func thePickerTakesTheKeysAndGivesThemBack() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        await fixture.addWebsite()
        fixture.tmux.names = ["review": "review", "migrate": "migrate", "cx1": "cx1", "hero": "hero"]
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.setLayout(.oneAndTwo)
        grid.place("review", in: 0)
        grid.place("migrate", in: 1)
        grid.place("cx1", in: 2)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.echoingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 3 }
            await room.settle()
            let second = try #require(Self.terminal(in: window, slot: 1, grid: grid))
            Self.click(second, in: window)
            await Self.expectSoon { grid.keyboardSlot == 1 }
            for terminal in Self.terminals(in: window) {
                await Self.expectSoon("a pane's client did not start") { Self.screen(of: terminal).contains("ready") }
            }

            // A title's ⌄: pane 1's picker takes the keyboard.
            grid.openPicker(for: 0)
            await Self.expectSoon("the picker's field did not take the keyboard") { Self.pickerHasKeyboard(in: window) }
            await Self.expectSoon { grid.keyboardSlot == nil }
            // Typing finds a chat; Return puts it in pane 1.
            for (key, code) in [("h", kVK_ANSI_H), ("e", kVK_ANSI_E), ("r", kVK_ANSI_R), ("o", kVK_ANSI_O)] {
                Self.press(key, characters: key, modifiers: [], keyCode: UInt16(code), in: window)
            }
            await Self.expectSoon("typing did not reach the field") { Self.pickerField(in: window)?.stringValue == "hero" }
            Self.press("\r", characters: "\r", modifiers: [], keyCode: UInt16(kVK_Return), in: window)
            await Self.expectSoon("Return did not place the chat") { grid.grid.session(in: 0) == "hero" }
            #expect(grid.pickerSlot == nil)
            await Self.expectSoon("the keyboard did not go back to pane 2") { grid.keyboardSlot == 1 && window.firstResponder === second }

            // ↓ goes past the captions from review (off screen) to migrate (on screen, newest); Return swaps it into
            // pane 3, and the keyboard goes with migrate's terminal.
            grid.openPicker(for: 2)
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            Self.press(String(UnicodeScalar(NSDownArrowFunctionKey)!), characters: String(UnicodeScalar(NSDownArrowFunctionKey)!),
                       modifiers: [.numericPad, .function], keyCode: UInt16(kVK_DownArrow), in: window)
            Self.press("\r", characters: "\r", modifiers: [], keyCode: UInt16(kVK_Return), in: window)
            await Self.expectSoon("↓ and Return did not swap migrate into pane 3") { grid.grid.session(in: 2) == "migrate" }
            #expect(grid.grid.session(in: 1) == "cx1")
            await Self.expectSoon("the keyboard did not follow migrate's terminal") { grid.keyboardSlot == 2 && window.firstResponder === second }

            // Esc: nothing changes; the keyboard comes back.
            let arranged = grid.grid
            grid.openPicker(for: 0)
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            Self.press("\u{1b}", characters: "\u{1b}", modifiers: [], keyCode: UInt16(kVK_Escape), in: window)
            await Self.expectSoon("Esc did not close the picker") { grid.pickerSlot == nil }
            await Self.expectSoon { grid.keyboardSlot == 2 }
            #expect(grid.grid == arranged)

            // A click outside it, over a pane: the picker closes and the click stops there.
            grid.openPicker(for: 0)
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            let hero = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            #expect(!Self.reaches(hero, in: window), "a click reaches a pane while the picker is open")
            Self.click(hero, in: window)
            await Self.expectSoon("a click outside did not close the picker") { grid.pickerSlot == nil }
            await Self.expectSoon { grid.keyboardSlot == 2 }

            // ⌥1 still is the window's: the picker closes and pane 1 takes the keyboard.
            grid.openPicker(for: 1)
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            Self.press("1", characters: "¡", modifiers: .option, keyCode: UInt16(kVK_ANSI_1), in: window)
            await Self.expectSoon("⌥1 did not close the picker") { grid.pickerSlot == nil }
            await Self.expectSoon("⌥1 did not focus pane 1") { grid.keyboardSlot == 0 }
            #expect(grid.grid == arranged)

            // No key reached a pane: each client still shows nothing but "ready".
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            for terminal in Self.terminals(in: window) {
                #expect(!Self.screen(of: terminal).contains("<"), "a key reached a pane while the picker was open")
            }
        }
    }

    /// The list had the keyboard when the picker opened: Esc, a pick and a click outside give it back, so ↑↓ move the
    /// list's pick again.
    @Test func thePickerGivesTheKeyboardBackToTheList() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        await fixture.addWebsite()
        fixture.tmux.names = ["review": "review", "migrate": "migrate", "cx1": "cx1", "hero": "hero"]
        let (room, grid) = await make(fixture, chats: nil, grid: Self.keptEmpty, open: false)
        grid.place("review", in: 0)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let list = try #require(window.contentView.flatMap { Self.views(NSTableView.self, in: $0).first }, "no list")
            window.makeFirstResponder(list)
            /// ↓ (or ↑) moves the list's pick: the list has the keyboard.
            @MainActor func listMoves(down: Bool) async -> Bool {
                let before = room.filter.chat
                let key = String(UnicodeScalar(down ? NSDownArrowFunctionKey : NSUpArrowFunctionKey)!)
                Self.press(key, characters: key, modifiers: [.numericPad, .function], keyCode: UInt16(down ? kVK_DownArrow : kVK_UpArrow), in: window)
                return await ControlRoomHosting.poll(timeout: .seconds(2)) { room.filter.chat != before }
            }
            #expect(await listMoves(down: true), "↓ does not move the list's pick")

            // Esc.
            grid.openPicker(for: 1)
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            Self.press("\u{1b}", characters: "\u{1b}", modifiers: [], keyCode: UInt16(kVK_Escape), in: window)
            await Self.expectSoon { grid.pickerSlot == nil }
            await Self.expectSoon("Esc did not give the list the keyboard") { window.firstResponder === list }
            #expect(await listMoves(down: false), "↑ does not move the list's pick after Esc")

            // A pick.
            grid.openPicker(for: 1)
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            Self.press("\r", characters: "\r", modifiers: [], keyCode: UInt16(kVK_Return), in: window)
            await Self.expectSoon("Return did not place a chat") { grid.pickerSlot == nil && grid.grid.session(in: 1) != nil }
            await Self.expectSoon("a pick did not give the list the keyboard") { window.firstResponder === list }
            #expect(grid.keyboardSlot == nil)
            #expect(await listMoves(down: true), "↓ does not move the list's pick after a pick")

            // A click outside it, on the feed.
            grid.openPicker(for: 2)
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            let feed = try #require(Self.feedScrollView(in: window))
            Self.click(feed, in: window)
            await Self.expectSoon("a click on the feed did not close the picker") { grid.pickerSlot == nil }
            await Self.expectSoon("a click outside did not give the list the keyboard") { window.firstResponder === list }
            #expect(await listMoves(down: false), "↑ does not move the list's pick after a click outside")
        }
    }

    /// A pinned pane's pin sits between the state and ⤢; a click on it unpins the pane.
    @Test func clickingAPinnedPanesPinUnpinsIt() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.tmux.names = ["review": "review", "migrate": "migrate"]
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        grid.place("migrate", in: 1)
        #expect(grid.isPinned(0))
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 2 }
            await room.settle()
            let review = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            let pin = ControlRoomPaneHeader.pickWidth + 7 + ControlRoomPaneHeader.closeWidth + 7 + ControlRoomPaneHeader.zoomWidth + 7 + ControlRoomPaneHeader.pinWidth / 2
            Self.click(at: try #require(Self.headerPoint(over: review, fromTrailing: pin, in: window)), in: window)
            await Self.expectSoon("the pin did not unpin the pane") { !grid.isPinned(0) }
            #expect(grid.isPinned(1))
        }
    }

    /// The lifted header keeps its controls through the scrim's hole: its ⌄ closes the picker, its ⤢ closes it and zooms
    /// that pane; the keyboard comes back to the pane either way.
    @Test func theLiftedHeadersControlsWork() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.tmux.names = ["review": "review", "migrate": "migrate"]
        let (room, grid) = await make(fixture, chats: nil, open: false)
        grid.place("review", in: 0)
        grid.place("migrate", in: 1)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 2 }
            await room.settle()
            let review = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            Self.click(review, in: window)
            await Self.expectSoon { grid.keyboardSlot == 0 }

            // ⌄: the picker closes; nothing zooms.
            grid.openPicker(for: 0)
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            Self.click(at: try #require(Self.headerPoint(over: review, fromTrailing: ControlRoomPaneHeader.pickWidth / 2, in: window)), in: window)
            await Self.expectSoon("the lifted header's ⌄ did not close the picker") { grid.pickerSlot == nil }
            #expect(grid.zoomedSlot == nil)
            await Self.expectSoon { grid.keyboardSlot == 0 }

            // ⤢: the picker closes and the pane zooms.
            grid.openPicker(for: 0)
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            let zoom = ControlRoomPaneHeader.pickWidth + 7 + ControlRoomPaneHeader.closeWidth + 7 + ControlRoomPaneHeader.zoomWidth / 2
            Self.click(at: try #require(Self.headerPoint(over: review, fromTrailing: zoom, in: window)), in: window)
            await Self.expectSoon("the lifted header's ⤢ did not close the picker and zoom") { grid.pickerSlot == nil && grid.zoomedSlot == 0 }
            await Self.expectSoon { grid.keyboardSlot == 0 }
        }
    }

    /// R20: a drop into the pane with the keyboard gives it to the new chat's terminal. The replaced terminal may report
    /// it left the keyboard after the new one took it: that report changes nothing.
    @Test func aReplacedTerminalsLateReportKeepsTheNewOnesKeyboard() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        fixture.tmux.names = ["review": "review", "migrate": "migrate"]
        let (room, grid) = await make(fixture, chats: nil, grid: Self.keptEmpty, open: false)
        grid.place("review", in: 0)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let old = try #require(Self.terminals(in: window).first)
            Self.click(old, in: window)
            await Self.expectSoon { grid.keyboardSlot == 0 }
            #expect(grid.drop(["migrate"], in: 0))
            await Self.expectSoon("the new chat's terminal did not take the keyboard") {
                Self.terminals(in: window).first.map { $0 !== old && window.firstResponder === $0 } ?? false
            }
            #expect(grid.keyboardSlot == 0)
            // The new one reported first; the replaced one's report comes last.
            old.onFirstResponder?(false)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(grid.keyboardSlot == 0, "a replaced terminal's late report took the keyboard's blue")
        }
    }

    // MARK: Ending a chat from its pane's × (pane close spec)

    /// A window with chat "review" in pane 0 (process 101, its own pane `%101` showing an empty prompt box) and every
    /// other pane empty and pinned.
    private func closable(
        status: SessionStatus, clock: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) async -> (ControlRoomFixture, ControlRoomController, ControlRoomGridController) {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let liveness = FakeLiveness()
        liveness.startTimes[101] = fixedNow.addingTimeInterval(-3600)
        let terminal = FakeChatTerminal()
        terminal.add(pid: 101, pane: "%101", screens: [ChatScreenFixtures.empty])
        fixture.lists.claude = [
            ClaudeSession(id: "review", cwd: "/p/Workdeck", status: status, since: fixedNow, pid: 101, lastEventAt: fixedNow),
        ]
        fixture.tmux.names = ["review": "review"]
        ControlRoomGridStore(defaults: defaults).save(Self.keptEmpty)
        let room = fixture.makeController(terminal: terminal, liveness: liveness)
        let grid = fixture.makeGrid(for: room, defaults: defaults, clock: clock)
        grid.place("review", in: 0)
        return (fixture, room, grid)
    }

    /// The × is the header's button just before ⌄, ⤢ coming before it.
    private static func closePoint(over terminal: ControlRoomTerminal, in window: NSWindow) -> CGPoint? {
        headerPoint(over: terminal, fromTrailing: ControlRoomPaneHeader.pickWidth + 7 + ControlRoomPaneHeader.closeWidth / 2, in: window)
    }

    /// The accessibility tree of an offscreen hosting view is empty, so the × is found as the zoom tests find ⤢: by a
    /// click at its place. Pane 0's click asks about its working chat. An empty pane draws its own header, which has
    /// no × (`ControlRoomEmptyPane`): clicks along it, as far as the first pane's × is from its end, change nothing.
    @Test func aPaneWithAChatHasACloseButtonAndAnEmptyPaneNone() async throws {
        let (fixture, room, grid) = await closable(status: .working)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let review = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            #expect(grid.closeConfirmation == nil)
            Self.click(at: try #require(Self.closePoint(over: review, in: window)), in: window)
            await Self.expectSoon("pane 0 has no ×") { grid.closeConfirmation?.slot == 0 }
            grid.cancelClose()
            // The empty pane 1 sits right of pane 0 in the 2×2 grid, as wide: its header is as far from the pane's end.
            let content = try #require(window.contentView)
            let rect = review.convert(review.bounds, to: content)
            let step = rect.width + 2 * ControlRoomPaneMetrics.terminalHorizontal + ControlRoomPaneArrangement.spacing
            for x in stride(from: CGFloat(10), through: 200, by: 10) {
                let point = try #require(Self.headerPoint(over: review, fromTrailing: x, in: window))
                Self.click(at: CGPoint(x: point.x + step, y: point.y), in: window)
            }
            #expect(grid.closeConfirmation == nil)
            #expect(fixture.tmux.endRequests.isEmpty)
        }
    }

    @Test func clickingTheCloseButtonOfAnIdleChatEndsIt() async throws {
        let (fixture, room, grid) = await closable(status: .idle)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let review = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            Self.click(at: try #require(Self.closePoint(over: review, in: window)), in: window)
            await Self.expectSoon("the × did not end the idle chat") { fixture.tmux.endRequests == ["review"] }
            await Self.expectSoon { grid.grid.session(in: 0) == nil }
            #expect(grid.closeConfirmation == nil)
        }
    }

    /// Shows the window over `room` and `grid`, its panes running `client`, and runs `body` once pane 0's terminal is
    /// there and tmux was read.
    private func showClosable(
        _ room: ControlRoomController, _ grid: ControlRoomGridController,
        client: ControlRoomPaneTmux = ControlRoomGridViewsTests.sleepingClient, width: CGFloat = 1400,
        _ body: (NSWindow, ControlRoomTerminal) async throws -> Void
    ) async throws {
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, client)
        try await Self.show(view, size: CGSize(width: width, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let review = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            try await body(window, review)
        }
    }

    /// A click on the × of `terminal`'s pane, whose chat asks: the card shows.
    private static func askToClose(_ terminal: ControlRoomTerminal, in window: NSWindow) async throws {
        click(at: try #require(closePoint(over: terminal, in: window)), in: window)
        await expectSoon("the × did not show the card") { shownCard(in: window) != nil }
    }

    private static func pressReturn(in window: NSWindow) {
        press("\r", characters: "\r", modifiers: [], keyCode: UInt16(kVK_Return), in: window)
    }

    private static func pressEscape(in window: NSWindow) {
        press("\u{1b}", characters: "\u{1b}", modifiers: [], keyCode: UInt16(kVK_Escape), in: window)
    }

    /// The words the card draws for the grid's state now.
    private static func cardWords(_ grid: ControlRoomGridController, _ room: ControlRoomController) -> ControlRoomCloseCard.Words? {
        ControlRoomCloseCard.content(
            confirmation: grid.closeConfirmation, failed: grid.closeFailed, notContinued: grid.continueFailure, chats: room.tmuxChats
        )
            .map { ControlRoomCloseCard.Words($0, now: room.now()) }
    }

    /// A working chat's × shows Control Room's own card (artboard 0H), never the system's alert: the question, the
    /// reason, the footnote and the chat it ends, with Cancel and End Chat; 560 pt wide, 60 pt under the top of the grid
    /// and the chat panel, centered over them. The offscreen hosting view's accessibility tree is empty: the card is
    /// found by its hold on the keyboard, laid out as its background, and its words are those it draws for the grid's
    /// state.
    @Test func aCardShowsForAQuestionWithItsWordsAndChat() async throws {
        let (fixture, room, grid) = await closable(status: .working)
        try await showClosable(room, grid) { window, review in
            await Self.expectSoon { room.tmuxChats["review"]?.title == "Review screen polish" }
            #expect(Self.shownCard(in: window) == nil)
            try await Self.askToClose(review, in: window)
            #expect(grid.closeConfirmation == ControlRoomCloseConfirmation(slot: 0, session: "review", reason: .working))
            #expect(window.attachedSheet == nil, "the window showed the system's alert")
            #expect(fixture.tmux.endRequests.isEmpty)
            let words = try #require(Self.cardWords(grid, room))
            #expect(words.title == ControlRoomText.paneCloseTitle)
            #expect(words.message == ControlRoomText.paneCloseCardMessage(.working))
            #expect(words.footnote == ControlRoomText.paneCloseFootnote)
            #expect(words.chat?.project == "Workdeck")
            #expect(words.chat?.title == "Review screen polish")
            #expect(words.confirm == ControlRoomText.paneCloseConfirm && words.cancel == ControlRoomText.paneCloseCancel)
            // Over the grid and the chat panel: centered in them, 60 pt under their top.
            let content = try #require(window.contentView)
            let card = try #require(Self.shownCardFrame(in: window))
            let area = try #require(Self.detailFrame(in: window))
            #expect(abs(card.width - ControlRoomCloseCardMetrics.width) < 1, "the card is \(card.width) pt wide")
            #expect(abs(card.midX - area.midX) < 1, "the card's middle \(card.midX) is not the area's \(area.midX)")
            let fromTop = content.isFlipped ? card.minY - area.minY : area.maxY - card.maxY
            #expect(abs(fromTop - ControlRoomCloseCardMetrics.top) < 1, "the card is \(fromTop) pt under the area's top")
            #expect(card.minX > area.minX)
            grid.cancelClose()
            await Self.expectSoon("the card stayed after Cancel") { Self.shownCard(in: window) == nil }
        }
    }

    /// Esc is Cancel: the chat stays in its pane. Return is End Chat: the chat ends and its pane empties.
    @Test func returnEndsAndEscCancels() async throws {
        let (fixture, room, grid) = await closable(status: .working)
        try await showClosable(room, grid) { window, review in
            try await Self.askToClose(review, in: window)
            Self.pressEscape(in: window)
            #expect(grid.closeConfirmation == nil)
            await Self.expectSoon("Esc left the card") { Self.shownCard(in: window) == nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(fixture.tmux.endRequests.isEmpty)
            #expect(grid.grid.session(in: 0) == "review")
            #expect(Self.terminals(in: window).first === review)

            try await Self.askToClose(review, in: window)
            Self.pressReturn(in: window)
            #expect(grid.closeConfirmation == nil)
            await Self.expectSoon("Return did not end the chat") { fixture.tmux.endRequests == ["review"] }
            await Self.expectSoon("Return left the card") { Self.shownCard(in: window) == nil }
            await Self.expectSoon("the ended chat's pane did not empty") { grid.grid.session(in: 0) == nil }
        }
    }

    /// While the card shows it has the keyboard: typing, the window's ⌥ shortcuts, ⌥Return, ⌘V and ⌘Return reach no
    /// pane, the composer or the grid, while ⌘ keys go on to the menu (⌘Q, ⌘W) once no pane's terminal has the keyboard;
    /// one that takes it back meanwhile loses it to the card again. Esc gives the pane its keyboard back. Return, End
    /// Chat, reaches no pane either.
    @Test func aCardKeepsEveryKeyFromThePanes() async throws {
        let (fixture, room, grid) = await closable(status: .working)
        try await showClosable(room, grid, client: Self.echoingClient) { window, review in
            Self.click(review, in: window)
            await Self.expectSoon { grid.keyboardSlot == 0 }
            await Self.expectSoon("the echoing client did not start") { Self.screen(of: review).contains("ready") }
            try await Self.askToClose(review, in: window)
            await Self.expectSoon("the card did not take the keyboard") {
                Self.shownCard(in: window).map { window.firstResponder === $0 } ?? false
            }
            #expect(grid.keyboardSlot == nil)
            let composer = room.composer.text(in: .everyone)
            Self.press("a", characters: "a", modifiers: [], keyCode: UInt16(kVK_ANSI_A), in: window)
            Self.press("1", characters: "¡", modifiers: .option, keyCode: UInt16(kVK_ANSI_1), in: window)
            Self.press("z", characters: "Ω", modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
            Self.press("n", characters: "", modifiers: .option, keyCode: UInt16(kVK_ANSI_N), in: window)
            Self.press("я", characters: "я", modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
            Self.press("x", characters: "≈", modifiers: .option, keyCode: UInt16(kVK_ANSI_X), in: window)
            Self.press("\r", characters: "\r", modifiers: .option, keyCode: UInt16(kVK_Return), in: window)
            Self.press("\r", characters: "\r", modifiers: [], keyCode: UInt16(kVK_Return), isARepeat: true, in: window)
            Self.press("v", characters: "v", modifiers: .command, keyCode: UInt16(kVK_ANSI_V), in: window)
            Self.press("\r", characters: "\r", modifiers: .command, keyCode: UInt16(kVK_Return), in: window)
            // ⌘Q and ⌘W go on to the menu: the monitor hands them back (they are not sent here, which would quit).
            let quit = try #require(Self.commandKey("q", keyCode: kVK_ANSI_Q, in: window))
            let close = try #require(Self.commandKey("w", keyCode: kVK_ANSI_W, in: window))
            #expect(Self.localKeyMonitors(quit) === quit, "the card took ⌘Q")
            #expect(Self.localKeyMonitors(close) === close, "the card took ⌘W")
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(grid.closeConfirmation?.slot == 0, "a key answered the card")
            #expect(grid.zoomedSlot == nil && grid.focusRequest == nil && grid.pickerSlot == nil && grid.keyboardSlot == nil)
            #expect(room.composer.text(in: .everyone) == composer)
            #expect(fixture.tmux.endRequests.isEmpty)
            // A terminal that takes the keyboard back while the card shows: ⌘V would paste into its chat, so the card
            // keeps it, and the card soon has the keyboard again.
            window.makeFirstResponder(review)
            let paste = try #require(Self.commandKey("v", keyCode: kVK_ANSI_V, in: window))
            #expect(Self.localKeyMonitors(paste) == nil, "⌘V went on while a pane's terminal had the keyboard")
            await Self.expectSoon("the card did not take the keyboard back") {
                Self.shownCard(in: window).map { window.firstResponder === $0 } ?? false
            }
            await Self.expectSoon { grid.keyboardSlot == nil }

            Self.pressEscape(in: window)
            #expect(grid.closeConfirmation == nil)
            await Self.expectSoon("the pane did not get the keyboard back") { grid.keyboardSlot == 0 && window.firstResponder === review }

            try await Self.askToClose(review, in: window)
            Self.pressReturn(in: window)
            await Self.expectSoon("Return did not end the chat") { fixture.tmux.endRequests == ["review"] }
            await Self.expectSoon { grid.grid.session(in: 0) == nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(!Self.screen(of: review).contains("<"), "a key reached the pane while the card showed")
        }
    }

    /// Return twice in a row, as soon as the card shows, ends the chat once, and the second reaches no pane: the card
    /// took the keyboard as it came up. Until tmux has ended the chat the keyboard waits: a Return meanwhile reaches no
    /// pane either, so it never sends what the chat's box holds.
    @Test func returnTwiceEndsOnce() async throws {
        let (fixture, room, grid) = await closable(status: .working)
        try await showClosable(room, grid, client: Self.echoingClient) { window, review in
            Self.click(review, in: window)
            await Self.expectSoon { grid.keyboardSlot == 0 }
            await Self.expectSoon("the echoing client did not start") { Self.screen(of: review).contains("ready") }
            Self.click(at: try #require(Self.closePoint(over: review, in: window)), in: window)
            await Self.expectSoon("the × did not ask") { grid.closeConfirmation != nil }
            #expect(!(window.firstResponder is ControlRoomTerminal), "the pane kept the keyboard under the card")
            let gate = AsyncStream<Void>.makeStream()
            fixture.tmux.endGate = { for await _ in gate.stream { break } }
            Self.pressReturn(in: window)
            Self.pressReturn(in: window)
            await Self.expectSoon("Return did not end the chat") { fixture.tmux.endRequests == ["review"] }
            await Self.expectSoon("the card stayed") { Self.shownCard(in: window) == nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(!Self.screen(of: review).contains("<"), "the second Return reached the pane being ended")
            Self.pressReturn(in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(grid.keyboardSlot == nil, "the keyboard went back before the end")
            #expect(!Self.screen(of: review).contains("<"), "a Return reached the pane being ended")
            fixture.tmux.endGate = nil
            gate.continuation.yield()
            await Self.expectSoon("the ended chat's pane did not empty") { grid.grid.session(in: 0) == nil }
            #expect(fixture.tmux.endRequests == ["review"])
            #expect(grid.keyboardSlot == nil && grid.focusRequest == nil)
        }
    }

    /// A click on the dim, on the list, beside the card over a pane, or on the chat panel, is Cancel, and reaches
    /// nothing under it.
    @Test func aClickOnTheDimCancels() async throws {
        let (fixture, room, grid) = await closable(status: .working)
        try await showClosable(room, grid) { window, review in
            let list = try #require(window.contentView.flatMap { Self.views(NSTableView.self, in: $0).first }, "no list")
            let feed = try #require(Self.feedScrollView(in: window))
            let content = try #require(window.contentView)
            for target in [list, review, feed] as [NSView] {
                try await Self.askToClose(review, in: window)
                let card = try #require(Self.shownCardFrame(in: window))
                let middle = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: content)
                try #require(!card.contains(middle), "the card covers the middle of \(target)")
                #expect(!Self.reaches(target, in: window), "a click reaches \(target) under the dim")
                Self.click(target, in: window)
                await Self.expectSoon("a click on the dim over \(target) did not cancel") { grid.closeConfirmation == nil }
                await Self.expectSoon { Self.shownCard(in: window) == nil }
            }
            #expect(fixture.tmux.endRequests.isEmpty)
            #expect(grid.grid.session(in: 0) == "review")
        }
    }

    /// The card's buttons: Cancel leaves the chat, End Chat ends it.
    @Test func theCardsButtonsAnswerIt() async throws {
        let (fixture, room, grid) = await closable(status: .working)
        let titles = [ControlRoomText.paneCloseConfirm, ControlRoomText.paneCloseCancel]
        try await showClosable(room, grid) { window, review in
            try await Self.askToClose(review, in: window)
            Self.click(at: try #require(Self.closeCardButton(titles, index: 1, in: window)), in: window)
            await Self.expectSoon("Cancel did not answer the card") { grid.closeConfirmation == nil }
            await Self.expectSoon { Self.shownCard(in: window) == nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(fixture.tmux.endRequests.isEmpty)
            #expect(grid.grid.session(in: 0) == "review")

            try await Self.askToClose(review, in: window)
            Self.click(at: try #require(Self.closeCardButton(titles, index: 0, in: window)), in: window)
            await Self.expectSoon("End Chat did not end the chat") { fixture.tmux.endRequests == ["review"] }
            await Self.expectSoon { Self.shownCard(in: window) == nil }
            await Self.expectSoon { grid.grid.session(in: 0) == nil }
        }
    }

    /// The card closes an open picker, and while it shows no picker opens. The picker's pane's lifted header keeps its
    /// ×, which asks too. Cancel gives the keyboard back to the pane that had it before the picker.
    @Test func theCardClosesThePicker() async throws {
        let (_, room, grid) = await closable(status: .working)
        try await showClosable(room, grid) { window, review in
            Self.click(review, in: window)
            await Self.expectSoon { grid.keyboardSlot == 0 }
            // The picker on pane 2; pane 1's × (under the dim, so here as its action) asks.
            grid.openPicker(for: 1)
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            await grid.close(0, session: "review")
            #expect(grid.closeConfirmation?.slot == 0)
            #expect(grid.pickerSlot == nil)
            await Self.expectSoon("the card did not show") { Self.shownCard(in: window) != nil && Self.pickerField(in: window) == nil }
            grid.openPicker(for: 1)
            grid.togglePicker(for: 2)
            grid.nextNeedingYou()
            #expect(grid.pickerSlot == nil, "a picker opened under the card")
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(Self.pickerField(in: window) == nil)
            Self.pressEscape(in: window)
            await Self.expectSoon("the pane did not get the keyboard back") { grid.keyboardSlot == 0 && window.firstResponder === review }

            // The picker on pane 1: its lifted header's × asks.
            grid.openPicker(for: 0)
            await Self.expectSoon { Self.pickerHasKeyboard(in: window) }
            Self.click(at: try #require(Self.closePoint(over: review, in: window)), in: window)
            await Self.expectSoon("the lifted header's × did not ask") { grid.closeConfirmation?.slot == 0 }
            #expect(grid.pickerSlot == nil)
            await Self.expectSoon { Self.shownCard(in: window) != nil && Self.pickerField(in: window) == nil }
            Self.pressEscape(in: window)
            await Self.expectSoon("the pane did not get the keyboard back") { grid.keyboardSlot == 0 && window.firstResponder === review }
        }
    }

    /// The list had the keyboard, or the composer: Esc gives it back to it.
    @Test func theCardGivesTheKeyboardBackToTheListOrTheComposer() async throws {
        let (fixture, room, grid) = await closable(status: .working)
        try await showClosable(room, grid) { window, _ in
            let list = try #require(window.contentView.flatMap { Self.views(NSTableView.self, in: $0).first }, "no list")
            let field = try #require(ControlRoomComposerViewTests.field(in: window))
            for responder in [list, field] as [NSView] {
                window.makeFirstResponder(responder)
                try #require(window.firstResponder === responder)
                await grid.close(0, session: "review")
                await Self.expectSoon("the card did not take the keyboard from \(responder)") {
                    Self.shownCard(in: window).map { window.firstResponder === $0 } ?? false
                }
                Self.press("a", characters: "a", modifiers: [], keyCode: UInt16(kVK_ANSI_A), in: window)
                Self.pressEscape(in: window)
                await Self.expectSoon("\(responder) did not get the keyboard back") { window.firstResponder === responder }
                await Self.expectSoon { Self.shownCard(in: window) == nil }
                #expect(grid.keyboardSlot == nil)
            }
            #expect(field.string.isEmpty && room.composer.text(in: .everyone).isEmpty)
            #expect(fixture.tmux.endRequests.isEmpty)
        }
    }

    /// The window is as narrow as it goes, with the chat panel: the card stays centered over the grid and the panel,
    /// and within the area less 40 pt. The area is still about 850 pt there, so the card keeps its 560 pt: the clamp
    /// itself is `ControlRoomCloseCardTests.theCardIs560WideAtMostTheAreaLess40`.
    @Test func theCardStaysCenteredAtTheNarrowestWindow() async throws {
        let (_, room, grid) = await closable(status: .working)
        try await showClosable(room, grid, width: ControlRoomWindow.minWidth) { window, review in
            #expect(!grid.isChatPanelHidden)
            try await Self.askToClose(review, in: window)
            let card = try #require(Self.shownCardFrame(in: window))
            let area = try #require(Self.detailFrame(in: window))
            #expect(card.width <= area.width - 40 + 0.5, "the card is \(card.width) pt wide in \(area.width) pt")
            #expect(abs(card.width - ControlRoomCloseCardMetrics.width(in: area.width)) < 1)
            #expect(abs(card.midX - area.midX) < 1)
            grid.cancelClose()
        }
    }

    /// tmux could not end the idle chat its × ended at once: the card says so with OK alone, no chat and no footnote;
    /// Return dismisses it, and so does its OK.
    @Test func theFailureCardHasOneButton() async throws {
        var time = ContinuousClock.now
        let (fixture, room, grid) = await closable(status: .idle, clock: { time })
        fixture.tmux.endSucceeds = false
        try await showClosable(room, grid) { window, review in
            Self.click(at: try #require(Self.closePoint(over: review, in: window)), in: window)
            await Self.expectSoon("the end was not asked of tmux") { fixture.tmux.endRequests == ["review"] }
            await Self.expectSoon("the window did not show the failure") { Self.shownCard(in: window) != nil }
            #expect(window.attachedSheet == nil, "the window showed the system's alert")
            #expect(grid.closeConfirmation == nil && grid.showsCloseFailure)
            let words = try #require(Self.cardWords(grid, room))
            #expect(words == ControlRoomCloseCard.Words(.failed, now: room.now()))
            #expect(words.title == ControlRoomText.paneCloseFailed && words.confirm == ControlRoomText.paneCloseFailedOK)
            #expect(words.cancel == nil && words.chat == nil && words.footnote == nil)
            time += .milliseconds(500)
            Self.pressReturn(in: window)
            #expect(!grid.closeFailed)
            await Self.expectSoon("the failure stayed after Return") { Self.shownCard(in: window) == nil }
            #expect(grid.grid.session(in: 0) == "review")

            // Again, and its OK.
            Self.click(at: try #require(Self.closePoint(over: review, in: window)), in: window)
            await Self.expectSoon { fixture.tmux.endRequests.count == 2 }
            await Self.expectSoon("the window did not show the failure") { Self.shownCard(in: window) != nil }
            Self.click(at: try #require(Self.closeCardButton([ControlRoomText.paneCloseFailedOK], index: 0, in: window)), in: window)
            await Self.expectSoon("OK did not dismiss the failure") { !grid.closeFailed }
            await Self.expectSoon { Self.shownCard(in: window) == nil }
            #expect(grid.grid.session(in: 0) == "review")
        }
    }

    @Test func theCloseButtonOfAnEndedPaneOnlyEmptiesIt() async throws {
        let (fixture, room, grid) = await closable(status: .idle)
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Self.sleepingClient)
        try await Self.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Self.expectSoon { room.isOpen && Self.terminals(in: window).count == 1 }
            await room.settle()
            let review = try #require(Self.terminal(in: window, slot: 0, grid: grid))
            // The chat ends on its own: it leaves Workdeck's tmux, then its client ends.
            fixture.lists.claude.removeAll { $0.id == "review" }
            fixture.tmux.names = [:]
            room.receive([HookEvent(time: fixture.now, name: .sessionEnd, sessionID: "review")], from: .claudeCode)
            await room.settle()
            await Self.expectSoon { room.tmuxChats["review"] == nil }
            review.terminate()
            await Self.expectSoon("the pane did not end") { grid.isEnded("review") }
            Self.click(at: try #require(Self.closePoint(over: review, in: window)), in: window)
            await Self.expectSoon("the × did not empty the ended pane") { grid.grid.session(in: 0) == nil }
            #expect(fixture.tmux.endRequests.isEmpty)
            #expect(grid.closeConfirmation == nil)
            #expect(Self.shownCard(in: window) == nil && window.attachedSheet == nil)
        }
    }

    // MARK: Helpers

    /// The card while it shows, the close card or a dialog's, by its hold on the keyboard, laid out as its background:
    /// the accessibility tree of an offscreen hosting view is empty.
    static func shownCard(in window: NSWindow) -> ControlRoomCardKeyboard.Holder? {
        window.contentView.flatMap { views(ControlRoomCardKeyboard.Holder.self, in: $0).first }
    }

    /// A ⌘ key of `window` as AppKit hands it to the key monitors, for checks only: never sent.
    static func commandKey(_ key: String, keyCode: Int, in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
            isARepeat: false, keyCode: UInt16(keyCode)
        )
    }

    /// The card's frame, in the content view's coordinates.
    static func shownCardFrame(in window: NSWindow) -> CGRect? {
        guard let content = window.contentView, let card = shownCard(in: window) else { return nil }
        return card.convert(card.bounds, to: content)
    }

    /// The middle of the card's button `index` counted from its trailing end, `titles` in that order, as 0H lays them
    /// out: 13 pt titles padded 6 × 14 in a 1 pt border, 8 pt apart, inside the card's 20 × 22 padding.
    static func closeCardButton(_ titles: [String], index: Int, in window: NSWindow) -> CGPoint? {
        guard let content = window.contentView, let card = shownCardFrame(in: window), titles.indices.contains(index) else { return nil }
        let font = NSFont.systemFont(ofSize: 13)
        let widths = titles.map { ceil(NSAttributedString(string: $0, attributes: [.font: font]).size().width) + 28 }
        let trailing = card.maxX - 22 - widths[..<index].reduce(0, +) - 8 * CGFloat(index)
        let fromBottom = 20 + (ceil(font.ascender - font.descender + font.leading) + 12) / 2
        return CGPoint(x: trailing - widths[index] / 2, y: content.isFlipped ? card.maxY - fromBottom : card.minY + fromBottom)
    }

    /// Where the grid and the chat panel are, in the content view's coordinates: from the list's edge to the window's,
    /// under the toolbar. The split view's second item reaches under the list's floating glass, so the list's edge is
    /// read from the first.
    static func detailFrame(in window: NSWindow) -> CGRect? {
        guard let content = window.contentView, let split = views(NSSplitView.self, in: content).first,
              split.arrangedSubviews.count > 1 else { return nil }
        let list = split.arrangedSubviews[0].convert(split.arrangedSubviews[0].bounds, to: content)
        let detail = split.arrangedSubviews[1].convert(split.arrangedSubviews[1].bounds, to: content)
        let unobscured = content.convert(window.contentLayoutRect, from: nil)
        return CGRect(x: list.maxX, y: detail.minY, width: detail.maxX - list.maxX, height: detail.height).intersection(unobscured)
    }

    /// A point in the header of the pane `terminal` shows in, `fromTrailing` in from the end of the header's content, in
    /// the content view's coordinates: the header is above the terminal, past the body's padding.
    static func headerPoint(over terminal: ControlRoomTerminal, fromTrailing: CGFloat, in window: NSWindow) -> CGPoint? {
        guard let content = window.contentView else { return nil }
        let rect = terminal.convert(terminal.bounds, to: content)
        let above = ControlRoomPaneMetrics.terminalVertical + ControlRoomPaneMetrics.headerHeight / 2
        let x = rect.maxX + ControlRoomPaneMetrics.terminalHorizontal - ControlRoomPaneHeader.horizontalPadding - fromTrailing
        return CGPoint(x: x, y: content.isFlipped ? rect.minY - above : rect.maxY + above)
    }

    /// The picker's search field, while the picker shows.
    static func pickerField(in window: NSWindow) -> NSTextField? {
        window.contentView.flatMap { views(ControlRoomPickerSearchField.Field.self, in: $0).first }
    }

    /// Whether the picker's field is the first responder: its field editor is.
    static func pickerHasKeyboard(in window: NSWindow) -> Bool {
        guard let field = pickerField(in: window), let editor = field.currentEditor() else { return false }
        return window.firstResponder === editor
    }

    /// Lets layout and tasks run until `condition` holds, at most 5 s, and expects it to.
    static func expectSoon(
        _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool
    ) async {
        let held = await ControlRoomHosting.poll(until: condition)
        #expect(held, comment, sourceLocation: sourceLocation)
    }

    /// A pane client that stays: a script in a temporary folder stands for tmux, ignores the attach arguments and
    /// sleeps until the pane ends it.
    static let sleepingClient: ControlRoomPaneTmux = {
        let script = makeTemporaryDirectory().appending(path: "tmux")
        try? "#!/bin/sh\nexec /bin/sleep 60\n".write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return ControlRoomPaneTmux(binary: { script }, socketName: "workdeck-test-none")
    }()
    /// A pane client that prints every byte it is sent as `<hex>`, after "ready": a script in a temporary folder
    /// stands for tmux and runs Perl on a terminal without line editing or echo.
    static let echoingClient: ControlRoomPaneTmux = {
        let script = makeTemporaryDirectory().appending(path: "tmux")
        let text = """
        #!/bin/sh
        stty -icanon -echo min 1
        exec /usr/bin/perl -e '$| = 1; print "ready "; while (sysread(STDIN, $c, 1)) { printf "<%02x>", ord $c }'

        """
        try? text.write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return ControlRoomPaneTmux(binary: { script }, socketName: "workdeck-test-none")
    }()

    /// A pane client that notes the session it attaches to (its last argument, `=name`) in `starts` in `folder`, then
    /// sleeps until the pane ends it: a script there stands for tmux.
    static func recordingClient(in folder: URL) -> ControlRoomPaneTmux {
        let script = folder.appending(path: "tmux")
        let text = """
        #!/bin/sh
        for last; do :; done
        printf '%s\\n' "$last" >> "\(folder.path)/starts"
        exec /bin/sleep 60

        """
        try? text.write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return ControlRoomPaneTmux(binary: { script }, socketName: "workdeck-test-none")
    }

    /// The sessions `recordingClient(in: folder)` attached to, in order.
    static func starts(in folder: URL) -> [String] {
        let text = (try? String(contentsOf: folder.appending(path: "starts"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    /// Holds whoever waits on it until it opens.
    @MainActor final class Gate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func open() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    /// What a terminal's screen and scrollback hold, for checks only.
    static func screen(of terminal: ControlRoomTerminal) -> String {
        String(data: terminal.getBufferAsData(), encoding: .utf8) ?? ""
    }

    /// The color a terminal draws its plain text in, for pictures.
    static func textColor(of terminal: ControlRoomTerminal) -> NSColor {
        terminal.nativeForegroundColor
    }

    /// The fixture's controller and a grid over test defaults, wired as the app wires them. `chats`: sessions of those
    /// names and statuses in tmux under the same names, replacing the fixture's lists; `nil` keeps the fixture's.
    /// `grid`: a setup grid, stored first (the store keeps its pinned panes only); the opening fills the others.
    private func make(
        _ fixture: ControlRoomFixture, chats: [String: SessionStatus]?, grid setup: ControlRoomGrid? = nil, open: Bool = true,
        clock: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) async -> (ControlRoomController, ControlRoomGridController) {
        if let chats {
            fixture.lists.claude = chats.keys.sorted().map {
                ClaudeSession(id: $0, cwd: "/p/Workdeck", status: chats[$0] ?? .idle, since: fixedNow, lastEventAt: fixedNow)
            }
            fixture.tmux.names = Dictionary(uniqueKeysWithValues: chats.keys.map { ($0, $0) })
        }
        if let setup { ControlRoomGridStore(defaults: defaults).save(setup) }
        let room = fixture.makeController()
        let grid = fixture.makeGrid(for: room, defaults: defaults, clock: clock)
        if open {
            room.isOpen = true
            await room.settle()
        }
        return (room, grid)
    }

    /// Shows `view` in a titled window that takes the keyboard, with panes whose client ends at once unless the view
    /// sets its own, runs `body`, then closes the window as a closed scene does.
    static func show(
        _ view: some View, size: CGSize, _ body: (NSWindow) async throws -> Void
    ) async throws {
        let host = NSHostingView(rootView: view.environment(\.controlRoomPaneTmux, .testEnding)
            .transaction { $0.disablesAnimations = true })
        host.sceneBridgingOptions = [.toolbars, .title]
        host.sizingOptions = []
        let window = GridWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.title = ControlRoomText.title
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()
        defer {
            window.close()
            window.contentView = nil
        }
        try await body(window)
    }

    /// Reports itself key, so focus and shortcuts are live in a test host that is never the active app.
    private final class GridWindow: OffscreenWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
    }

    static func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    static func terminals(in window: NSWindow) -> [ControlRoomTerminal] {
        window.contentView.map { views(ControlRoomTerminal.self, in: $0) } ?? []
    }

    /// The terminal drawn where `slot`'s pane is: panes left to right, top to bottom.
    static func terminal(in window: NSWindow, slot: Int, grid: ControlRoomGridController) -> ControlRoomTerminal? {
        guard let content = window.contentView else { return nil }
        let sorted = terminals(in: window).sorted {
            let a = $0.convert($0.bounds, to: content), b = $1.convert($1.bounds, to: content)
            return (a.minY, a.minX) < (b.minY, b.minX)
        }
        let placed = grid.grid.visibleSlots.filter { grid.grid.session(in: $0) != nil }
        guard let index = placed.firstIndex(of: slot), sorted.indices.contains(index) else { return nil }
        return sorted[index]
    }

    /// The width of the split view's first item, the list.
    static func sidebarWidth(in window: NSWindow) -> CGFloat {
        guard let content = window.contentView, let split = views(NSSplitView.self, in: content).first,
              let first = split.arrangedSubviews.first ?? split.subviews.first else { return 0 }
        return first.frame.width
    }

    static func feedWidth(in window: NSWindow) -> CGFloat {
        guard let content = window.contentView, let feed = feedScrollView(in: window) else { return 0 }
        return feed.convert(feed.bounds, to: content).width
    }

    /// The feed's scroll view: the one whose right edge is the window's.
    static func feedScrollView(in window: NSWindow) -> NSScrollView? {
        guard let content = window.contentView else { return nil }
        return views(NSScrollView.self, in: content).first {
            let frame = $0.convert($0.bounds, to: content)
            return abs(frame.maxX - content.bounds.width) < 1 && frame.width > 100 && !(($0.documentView) is NSTableView)
        }
    }

    /// Whether a click at the middle of `view` lands in it, as AppKit hit-tests the window.
    static func reaches(_ view: NSView, in window: NSWindow) -> Bool {
        guard let frame = window.contentView?.superview else { return false }
        let center = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: frame)
        return frame.hitTest(center)?.isDescendant(of: view) ?? false
    }

    /// The opacity `view` is drawn with: its own and its ancestors' up to the window's.
    static func dimming(of view: NSView, in window: NSWindow) -> CGFloat {
        var opacity: CGFloat = 1
        var current: NSView? = view
        while let shown = current {
            opacity *= shown.alphaValue * CGFloat(shown.layer?.opacity ?? 1)
            current = shown.superview
        }
        return opacity
    }

    static func click(_ view: NSView, in window: NSWindow) {
        guard let content = window.contentView else { return }
        click(at: view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: content), in: window)
    }

    /// A left click at `point` in the content view's coordinates. The test host is never the active app, so AppKit
    /// skips its first step of a click, making the view under it first responder when it accepts that: done here.
    static func click(at point: CGPoint, in window: NSWindow) {
        guard let content = window.contentView, let frame = content.superview else { return }
        let location = content.convert(point, to: nil)
        if let hit = frame.hitTest(frame.convert(location, from: nil)), hit.acceptsFirstResponder {
            window.makeFirstResponder(hit)
        }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            ) else { continue }
            window.sendEvent(event)
        }
    }

    /// A key as AppKit hands it on: the app's local key monitors first (each window's `ControlRoomWindowKeys` while it
    /// monitors, as AppKit calls them before dispatching the event); then a key with ⌘ or ⌃ is offered to the window's
    /// key equivalents; any other (⌥ alone, plain keys) goes straight to the first responder. `characters` is what the
    /// key types with its modifiers on a US layout (⌥1 types "¡", ⌥N is a dead key and types nothing). `isARepeat`: the
    /// key is held, and this is its auto-repeat.
    static func press(
        _ key: String, characters: String, modifiers: NSEvent.ModifierFlags, keyCode: UInt16, isARepeat: Bool = false,
        in window: NSWindow
    ) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: key,
            isARepeat: isARepeat, keyCode: keyCode
        ) else { return }
        guard let passed = localKeyMonitors(event) else { return }
        if !modifiers.isDisjoint(with: [.command, .control]), window.performKeyEquivalent(with: passed) {
            return
        }
        window.sendEvent(passed)
    }

    /// The window keys' monitors of every window, in turn: `nil` once one takes the event.
    static func localKeyMonitors(_ event: NSEvent) -> NSEvent? {
        let monitors = NSApp.windows.compactMap(\.contentView).flatMap { views(ControlRoomWindowKeys.KeyView.self, in: $0) }
        var passed: NSEvent? = event
        for monitor in monitors where monitor.isMonitoring {
            passed = passed.flatMap(monitor.take)
        }
        return passed
    }

    /// The window keys' views in `window`.
    static func keyViews(in window: NSWindow) -> [ControlRoomWindowKeys.KeyView] {
        window.contentView.map { views(ControlRoomWindowKeys.KeyView.self, in: $0) } ?? []
    }
}
