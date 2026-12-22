import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Workdeck

/// A chat at its account's plan limit in Control Room's window (dialogs spec §5, artboard 0F): the marks in its pane's
/// header, its row and its feed, and the card they open, on made-up accounts, usage and moves. What it picks and moves is
/// `LimitSwitchModelTests`'. One test at a time, as in `ControlRoomNewChatCardTests`.
@MainActor
@Suite(.serialized)
struct ControlRoomLimitCardTests {
    private typealias Views = ControlRoomGridViewsTests
    private typealias Cards = ControlRoomNewChatCardTests
    private typealias Text = ControlRoomText
    private let room = ControlRoomFixture()
    private let desk = Desk()

    /// What the card reads beside the window, and what it did.
    @MainActor private final class Desk {
        let switcher = FakeAccountSwitcher()
        var accounts: [AccountUsage] = []
        /// What the limits' resets count from; the window's now unless set.
        var now: Date?
        var limit: ChatLimit?
        var pane: NewChatPane?
        var caution: ControlRoomPaneClose.Reason?
        var defaults: [String] = []
        var copied: [String] = []
        /// How often a card's sources were asked for: the accounts' sign-ins are read again with them.
        var opened = 0
    }

    // MARK: The marks

    /// Three chats of one account at its limit, and a card would take the keyboard mid-word.
    @Test func noCardOpensByItself() async throws {
        room.usage.windows = [:]
        try await showWindow(atLimit: false) { window, controller, grid in
            Views.click(try #require(Views.terminal(in: window, slot: 0, grid: grid)), in: window)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            fillMain()
            await controller.checkLimits()
            #expect(controller.chatLimits.count == 2)
            controller.filter.chat = "review"
            await controller.settle()
            await ControlRoomHosting.poll(timeout: .milliseconds(400)) { false }
            #expect(grid.dialogs.open == nil && Views.shownCard(in: window) == nil && desk.opened == 0)
            #expect(grid.keyboardSlot == 0 && window.firstResponder === Views.terminal(in: window, slot: 0, grid: grid))
        }
    }

    @Test func thePaneTheRowAndTheFeedShowTheLimit() async throws {
        try await showWindow(dark: false) { window, controller, grid in
            controller.filter.chat = "review"
            await controller.settle()
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            let marks = try Self.marks(in: window, controller)
            // The chats of main, in their panes and in the list; the one of work has none.
            #expect(marks.panes == 2, "\(marks)")
            let line = "limit · resets \(Self.clock(room.now, 80))"
            #expect(marks.rows == ["api": line, "review": line], "\(marks)")
            #expect(marks.feed && marks.button, "\(marks)")
            // Silent since: it works nowhere, though no event says that it stopped.
            #expect(controller.live.first { $0.id == "review" }?.state == .stopped(.atLimit))
            let texts = try Self.lines(in: window, area: try #require(window.contentView).bounds).map(\.text)
            #expect(!texts.contains { $0.lowercased().contains("working") }, "\(texts)")
            // Everyone's feed shows chats, not this.
            controller.filter.chat = nil
            await controller.settle()
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            let everyone = try Self.marks(in: window, controller)
            #expect(!everyone.feed && !everyone.button && everyone.panes == 2)
            #expect(desk.opened == 0, "drawing read the sign-ins")

            // The header's button opens the card of its pane's chat; the keyboard in another pane comes back to it.
            Views.click(try #require(Views.terminal(in: window, slot: 2, grid: grid)), in: window)
            await Views.expectSoon { grid.keyboardSlot == 2 }
            for (slot, id) in [(0, "review"), (1, "api")] {
                Views.click(at: try Self.markPoint(slot, in: window, grid: grid), in: window)
                await Views.expectSoon("the mark of pane \(slot + 1) did not open the card") { grid.dialogs.open != nil }
                #expect(Self.model(grid)?.chat.sessionID == id)
                #expect(!grid.openLimitCard(forChat: "review"), "another card opened over it")
                await Views.expectSoon { Views.shownCard(in: window) != nil }
                Cards.escape(in: window)
                await Views.expectSoon("pane 3 did not get the keyboard back") { grid.dialogs.open == nil && grid.keyboardSlot == 2 }
            }

            // And the feed's.
            controller.filter.chat = "api"
            await controller.settle()
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            let button = try #require(try Cards.lines(in: window).first { $0.shows("Continue with another account") })
            Views.click(at: button.frame.center, in: window)
            await Views.expectSoon("the feed's button did not open the card") { Self.model(grid)?.chat.sessionID == "api" }
        }
    }

    /// Nothing to press where the chat cannot be moved: no other account, or no prompt yet, so no transcript.
    @Test func oneAccountShowsWordsOnly() async throws {
        for isBlank in [false, true] {
            if !isBlank { desk.accounts = [Self.usage("main", 100, resetsIn: 80)] }
            try await showWindow(dark: false, accounts: isBlank ? nil : desk.accounts, blank: isBlank ? "review" : nil) { window, controller, grid in
                controller.filter.chat = isBlank ? nil : "review"
                await controller.settle()
                await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
                let marks = try Self.marks(in: window, controller)
                #expect(marks.panes == 2 && !marks.button, "\(marks)")
                if !isBlank { #expect(marks.feed && marks.rows.count == 2, "\(marks)") }
                Views.click(at: try Self.markPoint(0, in: window, grid: grid), in: window)
                await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
                #expect(!grid.canContinueElsewhere("review") && !grid.openLimitCard(forChat: "review"))
                #expect(grid.dialogs.open == nil && desk.opened == 0)
            }
        }
    }

    /// "limit" in the shades of a status as text; a click never takes the keyboard from a pane, as no header button's does.
    @Test func theMarkIsOrangeOnDarkAndLight() throws {
        for dark in [true, false] {
            for isButton in [true, false] {
                let header = Self.header(limit: ControlRoomLimitMark(reason: "main reached its 5-hour limit", onContinue: isButton ? {} : nil))
                let pixels = try #require(ControlRoomPixels(header.environment(\.colorScheme, dark ? .dark : .light), width: 460, dark: dark))
                let orange = Self.orange(in: pixels, dark: dark)
                #expect(orange.count > 20, "\(orange.count) on \(dark ? "dark" : "light")")
                // One word on the trailing side, before the pin, ⤢, × and ⌄ and after the state.
                let xs = orange.map(\.x)
                #expect((xs.max() ?? 0) - (xs.min() ?? 0) < 28 && (xs.min() ?? 0) > 300, "\(xs.min() ?? 0)–\(xs.max() ?? 0)")
                #expect(try Self.orange(in: #require(ControlRoomPixels(Self.header(limit: nil), width: 460, dark: dark)), dark: dark).isEmpty)
            }
        }
    }

    /// In a narrow header the title goes first, then the mark, before the project is cut to less than can be read; the
    /// state and × stay.
    @Test func theMarkGivesWayBeforeTheStateAndTheClose() throws {
        typealias Layout = ControlRoomPaneHeaderLayout
        #expect(Layout.showsYielding(available: 400, fixed: 200, yielding: 40, project: 60))
        #expect(Layout.showsYielding(available: 300, fixed: 200, yielding: 40, project: 60))
        // The project is cut as far as a title is before it goes: 40 pt.
        #expect(Layout.showsYielding(available: 280, fixed: 200, yielding: 40, project: 60))
        #expect(!Layout.showsYielding(available: 279, fixed: 200, yielding: 40, project: 60))
        #expect(Layout.showsYielding(available: 262, fixed: 200, yielding: 40, project: 22), "a short name needs no more than itself")
        #expect(!Layout.showsYielding(available: 261, fixed: 200, yielding: 40, project: 22))

        let mark = ControlRoomLimitMark(reason: "main reached its 5-hour limit", onContinue: {})
        var wasShown = true
        for width in stride(from: CGFloat(460), through: 200, by: -4) {
            let (with, without) = try (#require(ControlRoomPixels(Self.header(limit: mark), width: width, dark: true)),
                                       #require(ControlRoomPixels(Self.header(limit: nil), width: width, dark: true)))
            let isShown = !Self.orange(in: with, dark: true).isEmpty
            #expect(wasShown || !isShown, "it came back at \(width)")
            wasShown = isShown
            // × and ⌄ are where they were, and with the mark gone the header is as it is without one.
            for x in stride(from: width - 34, to: width, by: 0.5) {
                for y in stride(from: CGFloat(4), to: 26, by: 1) {
                    let point = CGPoint(x: x, y: y)
                    #expect(abs(with.color(at: point).red - without.color(at: point).red) < 0.02, "at \(point) of \(width)")
                }
            }
            if !isShown {
                #expect(Self.inked(with) == Self.inked(without), "\(width)")
            }
        }
        #expect(!wasShown)
    }

    // MARK: The words

    @Test func theCardsWords() {
        let calendar = Self.calendar
        /// 14 Nov 2026 at `hour`:`minute` UTC, `days` later.
        func at(_ hour: Int, _ minute: Int, days: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 11, day: 14 + days, hour: hour, minute: minute))!
        }
        let now = at(20, 20)
        func limit(_ window: UsageWindowKind?, _ resetsAt: Date?, midTask: Bool = true) -> ChatLimit {
            ChatLimit(account: "main", window: window, resetsAt: resetsAt, stoppedMidTask: midTask)
        }
        #expect(Text.limitReached(limit(.fiveHour, nil)) == "main reached its 5-hour limit")
        #expect(Text.limitReached(limit(.sevenDay, nil)) == "main reached its weekly limit")
        #expect(Text.limitReached(limit(nil, nil)) == "main reached its limit")
        func reset(_ date: Date?) -> String? {
            Text.limitReset(date, now: now, calendar: calendar)?.replacingOccurrences(of: "\u{A0}", with: " ")
        }
        #expect(reset(at(21, 40)) == "The limit resets at 21:40 (in 1 h 20 min).")
        #expect(reset(at(20, 45)) == "The limit resets at 20:45 (in 25 min).")
        #expect(reset(at(22, 20)) == "The limit resets at 22:20 (in 2 h).")
        #expect(reset(at(9, 5, days: 1)) == "The limit resets tomorrow at 09:05 (in 12 h 45 min).")
        #expect(reset(at(21, 0, days: 1)) == "The limit resets tomorrow at 21:00.")
        #expect(reset(at(9, 0, days: 5)) == "The limit resets on Thursday at 09:00.")
        #expect(reset(nil) == nil, "not known: nothing is said")
        #expect(Text.limitReset(at(21, 40), now: now, calendar: calendar)?.hasSuffix(" (in\u{A0}1\u{A0}h\u{A0}20\u{A0}min).") == true, "it breaks midway")
        #expect(reset(now) == "The limit has reset." && reset(at(20, 19)) == "The limit has reset.")

        // After the chat's name. Over, in either way, an idle chat's limit is no state of it; how it is over is not mixed up.
        func message(_ resetsAt: Date?, midTask: Bool, waiting: Bool = false, working: Bool = false, ending: Text.LimitEnding? = nil) -> String {
            let chat = ChatToMove(
                sessionID: "c1", tmuxSession: "s1", slot: 0, account: "main", isMidTask: midTask, project: "Workdeck", title: nil,
                isWaiting: waiting, isWorking: working
            )
            return Text.limitMessage(limit(.fiveHour, resetsAt, midTask: midTask), of: chat, ending: ending, now: now, calendar: calendar)
                .replacingOccurrences(of: "\u{A0}", with: " ")
        }
        #expect(message(at(21, 40), midTask: true) == " stopped mid-task. The limit resets at 21:40 (in 1 h 20 min).")
        #expect(message(at(21, 40), midTask: false) == " is at its limit. The limit resets at 21:40 (in 1 h 20 min).")
        #expect(message(nil, midTask: false) == " is at its limit.")
        #expect(message(at(20, 19), midTask: true, ending: .reset) == " stopped mid-task. The limit has reset.")
        #expect(message(at(20, 19), midTask: false, ending: .reset) == " · The limit has reset.")
        #expect(message(at(21, 40), midTask: true, ending: .lifted) == " stopped mid-task. main can work again.")
        #expect(message(at(21, 40), midTask: false, ending: .lifted) == " · main can work again.")
        // One that asks something did not stop: it waits.
        #expect(message(at(21, 40), midTask: true, waiting: true) == " waits for your answer. The limit resets at 21:40 (in 1 h 20 min).")
        #expect(message(at(21, 40), midTask: true, waiting: true, ending: .lifted) == " waits for your answer. main can work again.")
        // Nor did one still at work in its first half minute there.
        #expect(message(at(21, 40), midTask: true, working: true) == " is still working. The limit resets at 21:40 (in 1 h 20 min).")
        #expect(message(at(20, 19), midTask: true, working: true, ending: .reset) == " is still working. The limit has reset.")

        // The row in the list.
        func line(_ date: Date?) -> String { Text.limitLine(limit(.fiveHour, date), now: now, calendar: calendar) }
        #expect(line(at(21, 40)) == "limit · resets 21:40")
        #expect(line(at(9, 0, days: 1)) == "limit · resets tomorrow 09:00")
        #expect(line(at(9, 0, days: 5)) == "limit · resets Thu 09:00")
        #expect(line(nil) == "limit" && line(now) == "limit")

        // The accounts.
        func note(_ percent: Double?, _ resetsAt: Date?, mostLeft: Bool = false, signedIn: Bool = true, own: Bool = false) -> String {
            Text.limitAccount(
                AccountChoice(name: "work", usedPercent: percent, resetsAt: resetsAt, isMostLeft: mostLeft, isSignedIn: signedIn), isOwn: own,
                now: now, calendar: calendar
            )
        }
        #expect(note(12, at(23, 5), mostLeft: true) == "most left · resets 23:05")
        #expect(note(91, at(20, 45)) == "resets in 25 min")
        #expect(note(40, at(9, 0, days: 5)) == "resets Thu 09:00")
        #expect(note(100, at(21, 40), own: true) == "the chat's own account · resets 21:40")
        #expect(note(nil, nil, own: true) == "the chat's own account")
        #expect(note(nil, nil, signedIn: false) == "not signed in")
        #expect(note(nil, nil) == "limits not known")
        #expect([12, 99.7, 100, 104].map(Text.usedShare) == ["12%", "99%", "100%", "100%"])

        // The box.
        func steps(_ pane: NewChatPane?, own: Bool = false) -> String {
            let steps = Text.limitSteps(in: pane, isOwn: own)
            return steps.before + "work" + steps.after
        }
        #expect(steps(NewChatPane(number: 1), own: true) == "Workdeck ends this terminal, links the chat into work and resumes it in the same pane (1). Its history stays; nothing is copied.")
        #expect(steps(NewChatPane(number: 3)) == "Workdeck ends its terminal, links the chat into work and resumes it in pane 3. Its history stays; nothing is copied.")
        #expect(steps(NewChatPane(number: 3, replaces: "landing › Hero variants")) == "Workdeck ends its terminal, links the chat into work and resumes it in pane 3 (replaces landing › Hero variants, which keeps running). Its history stays; nothing is copied.")
        #expect(steps(nil) == "Workdeck ends its terminal, links the chat into work and resumes it in Terminal. Its history stays; nothing is copied.")
        #expect(Text.limitDefault(project: "api", account: "work") == "Open api's new chats on work from now on")

        // What ends or is lost with the terminal, as × says it, but naming what it is about: the line stands under the
        // checkbox's, far from the chat's name.
        #expect(Text.limitCaution(.working) == "The agent is working. Continuing stops it.")
        #expect(Text.limitCaution(.waitingForYou) == "The chat is waiting for your answer. Continuing drops the question.")
        #expect(Text.limitCaution(.draft) == "Text you typed in the chat's box has not been sent. Continuing loses it.")
        #expect(Text.limitCaution(.unreadable) == "Workdeck could not read the chat's screen. Text typed in it is lost.")
        #expect(Text.limitCaution(.sharedTerminal) == "Another program runs in the chat's terminal too. Continuing ends that too.")
    }

    /// Hovering an automatic pane's header brings its pin: `limit` neither goes nor moves from under the pointer, at any
    /// width and beside any state.
    @Test func theMarkStaysAsThePinComes() throws {
        let mark = ControlRoomLimitMark(reason: "main reached its 5-hour limit", onContinue: {})
        for state in ["working 22 min", "idle", ""] {
            var shown: [Int] = [], hidden: [Int] = [], moved: [Int] = []
            for width in stride(from: 460, through: 190, by: -1) {
                let places = try [false, true].map { isHovering in
                    let header = Self.header(limit: mark, state: state, isPinned: false, isHovering: isHovering)
                    let xs = Self.orange(in: try #require(ControlRoomPixels(header, width: CGFloat(width), dark: true)), dark: true).map(\.x)
                    return xs.min().map { [$0, xs.max() ?? $0] }
                }
                switch (places[0], places[1]) {
                case let (before?, after?):
                    shown.append(width)
                    if before != after { moved.append(width) }
                case (nil, nil): break
                default: hidden.append(width)
                }
            }
            #expect(hidden.isEmpty && moved.isEmpty, "\(state): it came or went at \(hidden), moved at \(moved)")
            #expect(shown.first == 460 && (shown.last ?? 460) < 340, "\(state): shown at \(shown)")
        }
    }

    /// The word is all a stopped chat's header says of its state: it is there in the narrowest pane, as a state word is, and
    /// stays where it is as the pin comes. The buttons after it are where they were.
    @Test func aStoppedChatsMarkIsNeverCut() throws {
        let mark = ControlRoomLimitMark(reason: "main reached its 5-hour limit", onContinue: {})
        for isPinned in [true, false] {
            var gone: [Int] = [], moved: [Int] = []
            for width in stride(from: 460, through: 180, by: -2) {
                let places = try [false, true].map { isHovering in
                    let header = Self.header(limit: mark, state: "limit", isPinned: isPinned, isHovering: isHovering, isAtLimit: true)
                    let xs = Self.orange(in: try #require(ControlRoomPixels(header, width: CGFloat(width), dark: true)), dark: true).map(\.x)
                    // The whole word: about 20 pt.
                    return xs.min().flatMap { least in xs.max().flatMap { $0 - least > 15 ? [least, $0] : nil } }
                }
                if places.contains(nil) { gone.append(width) } else if places[0] != places[1] { moved.append(width) }
            }
            #expect(gone.isEmpty && moved.isEmpty, "pinned \(isPinned): gone at \(gone), moved at \(moved)")
        }
    }

    /// The question of a chat at its limit goes with its terminal: the card says that it waits, and warns.
    @Test func aChatThatAsksIsNotCalledStopped() async throws {
        try await showWindow { window, controller, grid in
            room.lists.claude[0].status = .waiting
            await controller.settle()
            desk.caution = .waitingForYou
            try await open(grid, in: window)
            let shown = Self.plain(try Self.lines(inTheCardOf: window).map(\.text).joined(separator: " "))
            #expect(shown.contains(Self.plain("waits for your answer")) && !shown.contains(Self.plain("stopped mid-task")), "\(shown)")
            #expect(shown.contains(Self.plain("Continuing drops the question")), "\(shown)")
        }
    }

    /// In its first half minute at the limit a chat may still end a call: the card says that it works, and what Continue does
    /// to that; both go as it stops, with the card open.
    @Test func aChatStillAtWorkIsNotCalledStopped() async throws {
        try await showWindow { window, controller, grid in
            room.lists.claude[0].lastEventAt = room.now.addingTimeInterval(-10)
            await controller.settle()
            let model = try await open(grid, in: window)
            var shown = Self.plain(try Self.lines(inTheCardOf: window).map(\.text).joined(separator: " "))
            #expect(shown.contains(Self.plain("is still working")) && !shown.contains(Self.plain("stopped mid-task")), "\(shown)")
            #expect(shown.contains(Self.plain("Continuing stops it")) && model.caution == .working, "\(shown)")
            room.now += 25
            await controller.checkLimits()
            await Views.expectSoon { !model.chat.isWorking }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            shown = Self.plain(try Self.lines(inTheCardOf: window).map(\.text).joined(separator: " "))
            #expect(shown.contains(Self.plain("stopped mid-task")) && !shown.contains(Self.plain("still working")), "\(shown)")
            #expect(!shown.contains(Self.plain("Continuing stops it")) && model.caution == nil, "\(shown)")
        }
    }

    /// Top to bottom as the artboard has it; the chat's own account last, dimmed, and no stop of the keyboard, as a full
    /// one and one nobody is signed in to.
    @Test func theChatsOwnAccountIsLastAndOff() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            #expect(model.choices.map(\.name) == ["work", "dev", "spare", "home", "main"])
            let lines = try Self.lines(inTheCardOf: window)
            var last: CGFloat = -1
            for text in [
                "main reached its 5-hour limit", "Workdeck › Review screen", "CONTINUE THIS CHAT WITH", "work", "dev", "spare", "home", "main",
                "Workdeck ends this terminal", "Open Workdeck's new chats on", "Continue on work",
            ] {
                let line = try #require(lines.first { $0.shows(text) && $0.frame.minY > last - 2 }, "no \(text) after \(last): \(lines.map(\.text))")
                last = line.frame.minY
            }
            let shown = lines.map(\.text).joined(separator: " ")
            for text in ["stopped mid-task", "The limit resets at 17:40", "the chat's own account", "links the chat into work", "most left", "resets in 25 min", "not signed in", "12%", "91%", "100%", "same pane (1)", "in 1 h 20 min", "Wait for the reset"] {
                #expect(Self.plain(shown).contains(Self.plain(text)), "no \(text): \(shown)")
            }

            for name in ["work", "dev"] {
                let stop = try #require(Cards.stop(name + ",", in: window))
                #expect(stop.canBecomeKeyView && stop.isAccessibilityEnabled() && stop.accessibilityRole() == .radioButton)
            }
            for name in ["spare", "home", "main"] {
                let stop = try #require(Cards.stop(name + ",", in: window))
                #expect(!stop.canBecomeKeyView && !stop.isAccessibilityEnabled(), "\(name) can be picked")
                #expect(!stop.accessibilityPerformPress())
                Views.click(at: stop.frameInContent.center, in: window)
                #expect(model.picked == "work")
            }
            #expect(Cards.stop("work,", in: window)?.accessibilityLabel() == "work, most left · resets \(Self.clock(room.now, 200)), 12%")
            #expect(Cards.stop("work,", in: window)?.accessibilityValue() as? Int == 1)
            #expect(Cards.stop("main,", in: window)?.accessibilityValue() as? Int == 0)
        }
    }

    /// The spec's place and the artboard's colors, on a light window the system's.
    @Test func theCardLooksAsDrawn() async throws {
        for dark in [true, false] {
            try await showWindow(dark: dark) { window, _, grid in
                try await open(grid, in: window)
                let card = try #require(Views.shownCardFrame(in: window))
                let area = try #require(Views.detailFrame(in: window))
                #expect(abs(card.width - 600) < 1 && abs(card.midX - area.midX) < 1 && abs(card.minY - area.minY - 60) < 1)
                let pixels = try Cards.Pixels(window, dark: dark)
                let tile = CGPoint(x: card.minX + 22 + 5, y: card.minY + 20 + 18)
                let picked = try #require(Cards.stop("work,", in: window)).frameInContent
                let other = try #require(Cards.stop("dev,", in: window)).frameInContent
                #expect(abs(picked.width - 556) < 1 && abs(other.minY - picked.maxY - 6) < 1)
                let (fill, plain) = (CGPoint(x: picked.minX + 6, y: picked.midY), CGPoint(x: other.minX + 6, y: other.midY))
                guard dark else {
                    let (tile, fill) = (pixels.color(at: tile), pixels.color(at: fill))
                    #expect(tile.red > tile.blue + 25 && tile.red > 200, "\(tile)")
                    #expect(fill.blue > fill.red + 25 && fill.red > 180, "\(fill)")
                    return
                }
                #expect(pixels.isNear((0x3A, 0x2A, 0x12), at: tile), "\(pixels.color(at: tile))")
                #expect(pixels.isNear((28, 48, 72), at: fill), "\(pixels.color(at: fill))")
                #expect(pixels.isNear((0x26, 0x27, 0x2D), at: plain), "\(pixels.color(at: plain))")
                // The keyboard's line lies over the picked one's until it goes on.
                for _ in 0..<2 { Cards.tab(in: window) }
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
                #expect(try Cards.Pixels(window, dark: dark).isNear((0x2F, 0x4F, 0x7A), at: CGPoint(x: picked.midX, y: picked.minY + 0.25)))
                #expect(pixels.isNear((0x34, 0x35, 0x3B), at: CGPoint(x: other.midX, y: other.minY + 0.25)))
                // The radio: 14 pt, 12 in, a white middle in 4 pt of blue; a ring where it is not picked.
                let radio = picked.minX + 13 + 7
                #expect(pixels.isNear((255, 255, 255), at: CGPoint(x: radio, y: picked.midY)))
                #expect(pixels.isNear((0x0A, 0x84, 0xFF), at: CGPoint(x: radio - 5, y: picked.midY)))
                #expect(pixels.isNear((0x26, 0x27, 0x2D), at: CGPoint(x: radio, y: other.midY)))
                #expect(pixels.isNear((0x8E, 0x8E, 0x93), at: CGPoint(x: radio - 6.25, y: other.midY)), "\(pixels.color(at: CGPoint(x: radio - 6.25, y: other.midY)))")
                // The bars, between the radio and the percent's 44 pt: blue, orange from 80 %, red at 100 % (dimmed).
                let (left, width) = (picked.minX + 13 + 14 + 10, picked.width - 2 * 13 - 14 - 44 - 2 * 10)
                for (frame, share, color) in [(picked, 0.12, (0x0A, 0x84, 0xFF)), (other, 0.91, (0xFF, 0x9F, 0x0A))] {
                    let y = frame.maxY - 1 - 9 - 2.5
                    #expect(pixels.isNear(color, at: CGPoint(x: left + width * share - 4, y: y)), "\(pixels.color(at: CGPoint(x: left + width * share - 4, y: y)))")
                    #expect(pixels.isNear((0x3A, 0x3B, 0x42), at: CGPoint(x: left + width * share + 4, y: y)))
                    #expect(pixels.isNear((0x3A, 0x3B, 0x42), at: CGPoint(x: left + width - 4, y: y)))
                }
            }
        }
    }

    // MARK: Keys

    /// ↑↓ move among the accounts that can be picked, held at both ends; Tab and Space as in every card.
    @Test func theArrowsMoveAmongTheAccountsThatCanBePicked() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            @MainActor func hasKeyboard(_ name: String) -> Bool {
                (window.firstResponder as? ControlRoomCardStop.Stop)?.accessibilityLabel()?.hasPrefix(name) == true
            }
            #expect(hasKeyboard("work,"), "\(String(describing: window.firstResponder))")
            for (key, name) in [(ControlRoomHosting.Key.up, "work"), (.down, "dev"), (.down, "dev"), (.up, "work"), (.down, "dev")] {
                Cards.arrow(key, in: window)
                #expect(model.picked == name)
                await Views.expectSoon("the keyboard is not on \(name)") { hasKeyboard(name + ",") }
            }
            Cards.tab(in: window)
            #expect(hasKeyboard("Open Workdeck's new chats"), "Tab stopped at an account that cannot be picked")
            Cards.type(" ", in: window)
            #expect(model.setsDefault)
            let box = try #require(Cards.stop("Open Workdeck's new chats on dev", in: window))
            await Views.expectSoon { box.accessibilityValue() as? Int == 1 }
            #expect(box.accessibilityRole() == .checkBox)
            // From the checkbox too.
            Cards.arrow(.up, in: window)
            #expect(model.picked == "work")
            await Views.expectSoon { hasKeyboard("work,") }
            for _ in 0..<3 { Cards.tab(in: window) }
            #expect(hasKeyboard("work,"), "Tab did not go round")
            Cards.tab(in: window)
            Cards.tab(in: window)
            Cards.type(" ", in: window)
            #expect(!model.setsDefault)
            // Clicks pick too, and leave the keyboard.
            Views.click(at: try #require(Cards.stop("dev,", in: window)).frameInContent.center, in: window)
            Views.click(at: box.frameInContent.center, in: window)
            await Views.expectSoon { model.picked == "dev" && model.setsDefault }
            #expect(hasKeyboard("Open Workdeck's new chats"))
            #expect(desk.switcher.moves.isEmpty && grid.dialogs.open != nil)

            // The account picked fills: the pick goes on, and ↑↓ with it.
            desk.accounts[2] = Self.usage("dev", 100, resetsIn: 25)
            #expect(model.picked == "work")
            Cards.arrow(.down, in: window)
            #expect(model.picked == "work")
        }
    }

    @Test func waitClosesTheCard() async throws {
        try await showWindow { window, _, grid in
            Views.click(try #require(Views.terminal(in: window, slot: 0, grid: grid)), in: window)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            let ways: [(String, () throws -> Void)] = [
                ("Esc", { Cards.escape(in: window) }),
                ("the button", {
                    let button = try #require(try Self.lines(inTheCardOf: window).first { $0.shows("Wait for the reset") })
                    Views.click(at: button.frame.center, in: window)
                }),
                ("the dim", { grid.dialogs.dimClicked() }),
            ]
            for (name, way) in ways {
                try await open(grid, in: window)
                #expect(grid.keyboardSlot == nil)
                try way()
                await Views.expectSoon("\(name) left the card") { grid.dialogs.open == nil }
                await Views.expectSoon("\(name): the pane did not get the keyboard back") {
                    grid.keyboardSlot == 0 && window.firstResponder === Views.terminal(in: window, slot: 0, grid: grid)
                }
            }
            #expect(desk.switcher.moves.isEmpty && desk.defaults.isEmpty && room.tmux.endRequests.isEmpty)
        }
    }

    // MARK: Continue

    /// While the chat moves nothing in the card changes or closes it; then it goes, and the pane has the keyboard.
    @Test func continueShowsProgressThenThePane() async throws {
        for byCommand in [true, false] {
            let gate = TestGate()
            desk.switcher.gate = { await gate.wait() }
            let before = desk.switcher.moves.count
            try await showWindow { window, _, grid in
                Views.click(try #require(Views.terminal(in: window, slot: 0, grid: grid)), in: window)
                await Views.expectSoon { grid.keyboardSlot == 0 }
                let model = try await open(grid, in: window)
                Cards.arrow(.down, in: window)
                let wait = try #require(try Self.lines(inTheCardOf: window).first { $0.shows("Wait for the reset") })
                byCommand ? Cards.commandReturn(in: window) : Cards.return(in: window)
                await Views.expectSoon { model.isMoving && desk.switcher.moves.count == before + 1 }
                await Views.expectSoon("an account can still be picked") { Cards.stop("work,", in: window)?.isEnabled == false }
                await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
                #expect(try !Self.lines(inTheCardOf: window).contains { $0.shows("Continue on dev") }, "no progress on the button")
                Cards.escape(in: window)
                Cards.commandReturn(in: window)
                Cards.arrow(.up, in: window)
                Views.click(at: wait.frame.center, in: window)
                grid.dialogs.dimClicked()
                #expect(grid.dialogs.open != nil && model.picked == "dev", "the card changed under the move")
                gate.open()
                await Views.expectSoon("the card stayed") { grid.dialogs.open == nil }
                #expect(desk.switcher.moves.count == before + 1 && desk.switcher.moves.last?.account == "dev")
                #expect(desk.switcher.moves.last?.chat.sessionID == "review" && desk.switcher.moves.last?.chat.slot == 0)
                await Views.expectSoon("the pane did not get the keyboard back") {
                    grid.keyboardSlot == 0 && window.firstResponder === Views.terminal(in: window, slot: 0, grid: grid)
                }
            }
        }
    }

    /// Nothing changed: the reason in red, and Continue is there again. Once the chat has ended only its command and
    /// closing are left: the pasteboard gets it on the click alone, and no slip closes the card.
    @Test func anErrorStays() async throws {
        let command = "cd '/Users/test/Development/Workdeck' && CLAUDE_CONFIG_DIR='/Users/test/.claude-work' claude --resume 3f1c9a52-1b7e-4b52-9a80-0d8b5a7f2c11"
        desk.switcher.results = [.failure(.notEnded), .failure(.notStarted(command: command))]
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            Cards.return(in: window)
            await Views.expectSoon { model.error != nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            var shown = try Self.lines(inTheCardOf: window)
            #expect(shown.contains { $0.shows("could not end this chat") } && shown.contains { $0.shows("Continue on work") }, "\(shown.map(\.text))")
            #expect(!shown.contains { $0.shows("Copy") })
            let work = try #require(Cards.stop("work,", in: window))
            #expect(window.firstResponder === work && work.isEnabled, "the keyboard left its account")

            Cards.commandReturn(in: window)
            await Views.expectSoon { model.command != nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            shown = try Self.lines(inTheCardOf: window)
            let words = Self.plain(shown.map(\.text).joined())
            #expect(words.contains(Self.plain("could not be started on work")), "\(shown.map(\.text))")
            // The command wraps before the chat's ID: each part is looked for in a line, as what the recognizer finds
            // between the two is not the same on every day.
            #expect(shown.contains { $0.shows("claude --resume") } && shown.contains { $0.shows("3f1c9a52-1b7e") }, "\(shown.map(\.text))")
            #expect(!shown.contains { $0.shows("Continue on work") || $0.shows("Wait for the reset") || $0.shows("CONTINUE THIS") }, "\(shown.map(\.text))")
            #expect(desk.copied.isEmpty)
            grid.dialogs.dimClicked()
            Cards.return(in: window)
            Cards.commandReturn(in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            #expect(grid.dialogs.open != nil && desk.switcher.moves.count == 2, "a slip closed the card, or moved the chat twice")

            let copy = try #require(Cards.stop("Copy", in: window))
            Views.click(at: copy.frameInContent.center, in: window)
            await Views.expectSoon("the command was not copied") { desk.copied == [command] }
            Cards.tab(in: window)
            #expect(window.firstResponder === copy)
            Cards.type(" ", in: window)
            #expect(desk.copied == [command, command])
            let close = try #require(try Self.lines(inTheCardOf: window).first { $0.shows("Close") })
            Views.click(at: close.frame.center, in: window)
            await Views.expectSoon { grid.dialogs.open == nil }
            #expect(desk.defaults.isEmpty)
        }
    }

    /// Nobody knows whether it started: no command, which could start it twice.
    @Test func anUnknownStartLeavesOnlyClosing() async throws {
        desk.switcher.results = [.failure(.startUnknown)]
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            Cards.return(in: window)
            await Views.expectSoon { model.error != nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            let shown = try Self.lines(inTheCardOf: window)
            #expect(shown.contains { $0.shows("does not know whether it started") || $0.shows("Look in the Chats window") }, "\(shown.map(\.text))")
            #expect(!shown.contains { $0.shows("Continue on work") } && Cards.stop("Copy", in: window) == nil)
            Cards.escape(in: window)
            #expect(grid.dialogs.open == nil)
        }
    }

    /// Text typed in the chat since the card opened: the card says so and stays, and only the next Continue moves it.
    @Test func aCautionIsSaidBeforeContinue() async throws {
        try await showWindow { window, _, grid in
            let model = try await open(grid, in: window)
            #expect(try !Self.lines(inTheCardOf: window).contains { $0.shows("has not been sent") })
            desk.caution = .draft
            Cards.commandReturn(in: window)
            await Views.expectSoon { model.caution == .draft && !model.isMoving }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            #expect(grid.dialogs.open != nil && model.error == nil && desk.switcher.moves.isEmpty)
            #expect(try Self.lines(inTheCardOf: window).contains { $0.shows("Text you typed in the chat's box") })
            Cards.commandReturn(in: window)
            await Views.expectSoon { grid.dialogs.open == nil }
            #expect(desk.switcher.moves.count == 1)
        }
    }

    /// The limit ends while the card is open: it stays and says how, for a chat that stopped mid-task and for an idle one,
    /// and the chat can still be moved. Lifted by another chat of the account that works on past its full window, it has
    /// not reset, as the account's own row says.
    @Test(arguments: ["review", "api"], [ControlRoomText.LimitEnding.reset, .lifted])
    func theCardSaysHowTheLimitEnded(chat id: String, ending: ControlRoomText.LimitEnding) async throws {
        try await showWindow { window, controller, grid in
            try #require(grid.openLimitCard(forChat: id))
            let model = try #require(Self.model(grid))
            await model.settle()
            #expect(model.ending == nil)
            switch ending {
            case .reset:
                desk.now = room.now.addingTimeInterval(81 * 60)
                room.usage.windows = [:]
            case .lifted:
                var other = ClaudeSession(id: "other", cwd: "/p/other", status: .working, since: room.now, lastEventAt: room.now)
                other.lastWorkAt = room.now.addingTimeInterval(90)
                room.lists.claude.append(other)
            }
            // The usage is looked at again, or the other chat's news comes: the card is drawn again.
            await controller.checkLimits()
            await Views.expectSoon("the limit stayed") { controller.limit(of: id) == nil }
            #expect(model.ending == ending)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            let lines = try Self.lines(inTheCardOf: window)
            let shown = Self.plain(lines.map(\.text).joined(separator: " "))
            #expect(shown.contains(Self.plain("The limit has reset")) == (ending == .reset), "\(lines.map(\.text))")
            #expect(shown.contains(Self.plain("main can work again")) == (ending == .lifted), "\(lines.map(\.text))")
            #expect(shown.contains(Self.plain("stopped mid-task")) == (id == "review"), "\(lines.map(\.text))")
            #expect(!shown.contains(Self.plain("is at its limit")) && !shown.contains(Self.plain("The limit resets")), "\(lines.map(\.text))")
            #expect(lines.contains { $0.shows("main reached its 5-hour limit") } && lines.contains { $0.shows("Close") })
            #expect(!lines.contains { $0.shows("Wait for the reset") })
            #expect(grid.dialogs.open != nil && model.canContinue)
        }
    }

    // MARK: Its place

    /// Five accounts in the narrowest window, 600 pt tall: the card stays inside it, its rows scroll, its buttons stay.
    @Test func aNarrowWindowFitsTheCard() async throws {
        try await showWindow(CGSize(width: ControlRoomWindow.minWidth, height: 600)) { window, _, grid in
            let model = try await open(grid, in: window)
            let frame = try #require(Views.shownCardFrame(in: window))
            let area = try #require(Views.detailFrame(in: window))
            #expect(frame.minX >= area.minX + 19 && frame.maxX <= area.maxX - 19 && frame.maxY <= area.maxY - 19, "\(frame) in \(area)")
            #expect(abs(frame.width - 600) < 1)
            let lines = try Self.lines(inTheCardOf: window)
            #expect(lines.contains { $0.shows("Continue on work") } && lines.contains { $0.shows("Wait for the reset") })
            // What comes up as Continue is pressed is over the buttons, not under the fold.
            desk.caution = .draft
            Cards.return(in: window)
            await Views.expectSoon { model.caution == .draft && !model.isMoving }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            #expect(try Self.lines(inTheCardOf: window).contains { $0.shows("Text you typed in the chat's box") })
            desk.switcher.results = [.failure(.notEnded)]
            Cards.return(in: window)
            await Views.expectSoon { model.error != nil }
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            #expect(try Self.lines(inTheCardOf: window).contains { $0.shows("could not end this chat") })
            Cards.tab(in: window)
            Cards.tab(in: window)
            let box = try #require(window.firstResponder as? ControlRoomCardStop.Stop)
            #expect(box.accessibilityRole() == .checkBox)
            await Views.expectSoon("the checkbox is still under the fold") { frame.contains(box.frameInContent) && !box.visibleRect.isEmpty }
        }
    }

    // MARK: For a look

    /// `WORKDECK_CONTROL_ROOM_RENDER=<folder>`: the card and the marks for a look against the artboard, dark and light.
    @Test(.enabled(if: ControlRoomHosting.renderFolder != nil))
    func renderTheLimitCardForALook() async throws {
        let folder = try #require(ControlRoomHosting.renderFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for dark in [true, false] {
            for (name, size) in [("full", CGSize(width: 1400, height: 900)), ("small", CGSize(width: 940, height: 600))] {
                try await showWindow(size, dark: dark) { window, controller, grid in
                    @MainActor func write(_ state: String) async throws {
                        await ControlRoomHosting.poll(timeout: .milliseconds(400)) { false }
                        let rep = try ControlRoomComposerViewTests.snapshot(window)
                        let url = folder.appending(path: "limit-\(name)-\(state)-\(dark ? "dark" : "light").png")
                        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
                    }
                    controller.filter.chat = "review"
                    await controller.settle()
                    try await write("marks")
                    if name == "full" {
                        let rows = VStack(spacing: 0) {
                            ForEach(controller.live) {
                                ControlRoomChatRow(chat: $0, text: ControlRoomSidebar.text(of: $0, in: controller), isRail: false, now: controller.now, onOpen: {})
                            }
                        }
                        .padding(8)
                        .background(Color(nsColor: .windowBackgroundColor))
                        .environment(\.colorScheme, dark ? .dark : .light)
                        let renderer = ImageRenderer(content: rows.frame(width: 256))
                        renderer.scale = 2
                        try #require(renderer.nsImage?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
                            .write(to: folder.appending(path: "limit-rows-\(dark ? "dark" : "light").png"))
                        grid.setLayout(.threeByTwo)
                        try await write("marks-narrow")
                        grid.setLayout(.twoByTwo)
                    }
                    let five = desk.accounts
                    try await open(grid, in: window)
                    try await write("five")
                    grid.dialogs.close()
                    // The artboard's own three.
                    desk.accounts = five.filter { ["main", "work", "dev"].contains($0.name) }
                    try await open(grid, in: window)
                    try await write("mid-task")
                    let gate = TestGate()
                    desk.switcher.gate = { await gate.wait() }
                    desk.switcher.results = [.failure(.notEnded), .failure(.notStarted(
                        command: "cd '/Users/test/Development/Workdeck' && CLAUDE_CONFIG_DIR='/Users/test/.claude-work' claude --resume 3f1c9a52-1b7e-4b52-9a80-0d8b5a7f2c11"
                    ))]
                    Cards.commandReturn(in: window)
                    try await write("moving")
                    gate.open()
                    try await write("refused")
                    desk.caution = .draft
                    Cards.commandReturn(in: window)
                    try await write("draft")
                    desk.switcher.results = [.failure(.notStarted(
                        command: "cd '/Users/test/Development/Workdeck' && CLAUDE_CONFIG_DIR='/Users/test/.claude-work' claude --resume 3f1c9a52-1b7e-4b52-9a80-0d8b5a7f2c11"
                    ))]
                    Cards.commandReturn(in: window)
                    try await write("command")
                    Cards.escape(in: window)
                    (desk.caution, desk.switcher.gate) = (nil, nil)
                    try #require(grid.openLimitCard(forChat: "api"))
                    try await write("idle")
                    grid.dialogs.close()
                    desk.accounts = five.filter { ["main", "home"].contains($0.name) }
                    try #require(grid.openLimitCard(forChat: "api"))
                    try await write("signed-out")
                    grid.dialogs.close()
                    desk.accounts = five
                }
            }
        }
    }

    // MARK: Helpers

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// `minutes` after `date` as a time of the day where the test runs.
    private static func clock(_ date: Date, _ minutes: Double) -> String {
        ControlRoomText.clock(date.addingTimeInterval(minutes * 60), calendar: .current)
    }

    private func fillMain() {
        room.usage.windows["main"] = [UsageWindow(kind: .fiveHour, usedPercent: 100, resetsAt: room.now.addingTimeInterval(80 * 60))]
    }

    /// Used `percent` of its 5-hour window, `minutes` before its reset from the fixture's now.
    private static func usage(_ name: String, _ percent: Double, resetsIn minutes: Double, now: Date = ControlRoomFixture().now) -> AccountUsage {
        AccountUsage(name: name, windows: [UsageWindow(kind: .fiveHour, usedPercent: percent, resetsAt: now.addingTimeInterval(minutes * 60))])
    }

    /// Control Room's window with four panes: "Review screen" of main at work in pane 1, "Limiter" of main idle in pane 2 and
    /// "Docs" of work in pane 3. main has used all of its 5-hour window, unless `atLimit` is `false`. `blank`: a chat with
    /// no prompt yet.
    private func showWindow(
        _ size: CGSize = CGSize(width: 1400, height: 900), dark: Bool = true, atLimit: Bool = true, accounts: [AccountUsage]? = nil,
        blank: String? = nil, _ body: (NSWindow, ControlRoomController, ControlRoomGridController) async throws -> Void
    ) async throws {
        if atLimit { fillMain() }
        desk.accounts = accounts ?? {
            var home = Self.usage("home", 3, resetsIn: 60)
            home.isSignedIn = false
            return [
                Self.usage("main", 100, resetsIn: 80), Self.usage("work", 12, resetsIn: 200), Self.usage("dev", 91, resetsIn: 25),
                Self.usage("spare", 100, resetsIn: 40), home,
            ]
        }()
        let chats: [(id: String, project: String, title: String, status: SessionStatus, account: String?, minutes: Double)] = [
            ("review", "Workdeck", "Review screen", .working, nil, 22), ("api", "api-server", "Fix the limiter", .idle, nil, 40),
            ("docs", "landing", "Hero variants", .idle, "work", 60),
        ]
        room.lists.claude = chats.map { chat in
            let time = room.now.addingTimeInterval(-chat.minutes * 60)
            var session = ClaudeSession(id: chat.id, cwd: "/p/\(chat.project)", status: chat.status, since: time, lastEventAt: time)
            session.instance = chat.account
            session.isBlank = chat.id == blank
            return session
        }
        for chat in chats { await room.source.setTitle(chat.title, for: chat.id) }
        room.tmux.names = ["review": "review", "api": "api", "docs": "docs"]
        let controller = room.makeController()
        let grid = room.makeGrid(for: controller)
        for (slot, name) in ["review", "api", "docs"].enumerated() { grid.place(name, in: slot) }
        grid.accountsOn = { [desk] in desk.accounts.map(\.name) }
        grid.limitSwitchSources = { [desk, room] id in
            desk.opened += 1
            return LimitSwitchSources(
                chat: { grid.chatToMove(id) }, limit: { controller.limit(of: id) }, accounts: { desk.accounts },
                now: { desk.now ?? room.now }, pane: { desk.pane }, caution: { _ in desk.caution }, switcher: desk.switcher,
                setDefaultAccount: { desk.defaults.append("\($0) for \($1.sessionID)") }
            )
        }
        let view = ControlRoomWindow(controller: controller, grid: grid)
            .environment(\.controlRoomPaneTmux, Views.sleepingClient)
            .environment(\.controlRoomCopy, ControlRoomCopy(taker: ObjectIdentifier(desk)) { [desk] in desk.copied.append($0) })
            .preferredColorScheme(dark ? .dark : .light)
        try await Views.show(view, size: size) { window in
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await Views.expectSoon { controller.isOpen && Views.terminals(in: window).count == 3 }
            await controller.settle()
            try await body(window, controller, grid)
        }
    }

    /// The card of "Review screen", its picked account with the keyboard.
    @discardableResult
    private func open(_ grid: ControlRoomGridController, in window: NSWindow) async throws -> LimitSwitchModel {
        try #require(grid.openLimitCard(forChat: "review"))
        let model = try #require(Self.model(grid))
        await model.settle()
        await Views.expectSoon("no account took the keyboard") {
            (window.firstResponder as? ControlRoomCardStop.Stop)?.accessibilityLabel()?.hasPrefix((model.picked ?? "") + ",") == true
        }
        await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
        return model
    }

    private static func model(_ grid: ControlRoomGridController) -> LimitSwitchModel? {
        guard case let .limit(model) = grid.dialogs.open else { return nil }
        return model
    }

    /// Letters and digits only: the recognizer takes "·" and "›" for others.
    private static func plain(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// The lines of the card, whole and in pieces: the recognizer passes over some of the lines as long as the card is wide.
    private static func lines(inTheCardOf window: NSWindow) throws -> [Cards.Line] {
        try lines(in: window, area: try #require(Views.shownCardFrame(in: window)))
    }

    private static func lines(in window: NSWindow, area: CGRect) throws -> [Cards.Line] {
        let pieces = [0, 0.25, 0.5].map { CGRect(x: area.minX + $0 * area.width, y: area.minY, width: area.width / 2, height: area.height) }
        return try ([area] + pieces).flatMap { try Cards.lines(in: window, area: $0) }.sorted { $0.frame.minY < $1.frame.minY }
    }

    /// The marks a light window shows: panes whose header has the orange word, the rows' orange lines by session ID (an
    /// offscreen window does not draw its list), the feed's row and its button.
    private static func marks(
        in window: NSWindow, _ controller: ControlRoomController
    ) throws -> (panes: Int, rows: [String: String], feed: Bool, button: Bool) {
        let content = try #require(window.contentView)
        let pixels = try ControlRoomMarkdownViewTests.pixels(of: content, dark: false)
        let headers = Views.terminals(in: window).filter { terminal in
            let screen = terminal.frameInContent
            let bar = CGRect(x: screen.midX, y: screen.minY - ControlRoomPaneMetrics.terminalVertical - ControlRoomPaneMetrics.headerHeight + 5,
                             width: screen.width / 2, height: 20)
            return !orange(in: pixels, dark: false, area: bar).isEmpty
        }
        let rows = controller.live.map { ($0.id, ControlRoomSidebar.text(of: $0, in: controller)) }.filter { $0.1.isOrange }
        var panel = content.bounds
        panel.origin.x = panel.maxX - ControlRoomWindow.feedWidth
        panel.size = CGSize(width: ControlRoomWindow.feedWidth, height: 300)
        let feed = try lines(in: window, area: panel)
        return (
            headers.count, Dictionary(uniqueKeysWithValues: rows.map { ($0.0, $0.1.line) }),
            feed.contains { $0.shows("main reached its") && $0.shows("limit") }, feed.contains { $0.shows("Continue with another account") }
        )
    }

    /// The middle of the word in the header of the pinned pane `slot`: before the pin, ⤢, × and ⌄.
    private static func markPoint(_ slot: Int, in window: NSWindow, grid: ControlRoomGridController) throws -> CGPoint {
        func width(_ text: String, _ size: CGFloat) -> CGFloat {
            ceil(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size)]).size().width)
        }
        let buttons = [ControlRoomPaneHeader.pickWidth, ControlRoomPaneHeader.closeWidth, ControlRoomPaneHeader.zoomWidth, ControlRoomPaneHeader.pinWidth]
        let after = buttons.reduce(0, +) + 4 * 7
        let terminal = try #require(Views.terminal(in: window, slot: slot, grid: grid))
        return try #require(Views.headerPoint(over: terminal, fromTrailing: after + 4 + width(ControlRoomText.limitMark, 10.5) / 2, in: window))
    }

    private static func header(
        limit: ControlRoomLimitMark?, state: String = "working 22 min", isPinned: Bool = true, isHovering: Bool = false, isAtLimit: Bool = false
    ) -> some View {
        ControlRoomPaneHeader(
            look: ControlRoomPaneLook(
                slot: 0, project: "Workdeck", title: "Review screen polish", account: "main", state: state, stateTint: .blue,
                border: .plain, isEnded: false, isAtLimit: isAtLimit
            ),
            isZoomed: false, isPinned: isPinned, onPick: {}, onZoom: {}, onTogglePin: {}, onClose: {}, limit: limit, isHovering: isHovering
        )
    }

    /// The points drawn in the orange of a status as text, the repositories' squares on the leading side left out.
    private static func orange(in pixels: ControlRoomPixels, dark: Bool, area: CGRect? = nil) -> [CGPoint] {
        let area = area ?? CGRect(x: 40, y: 4, width: pixels.size.width - 40, height: 22)
        return stride(from: area.minX, to: area.maxX, by: 0.5).flatMap { x in
            stride(from: area.minY, to: area.maxY, by: 0.5).map { CGPoint(x: x, y: $0) }
        }.filter { point in
            let color = pixels.color(at: point)
            // #FF9F0A or so on dark; 60 % of it on light.
            return color.alpha > 0.9 && color.blue < 0.25 && (dark ? color.red > 0.8 : color.red > 0.5 && color.red < 0.72)
                && color.green > 0.25 && color.green < color.red * 0.75
        }
    }

    /// Where the header draws anything over its bar, to a point.
    private static func inked(_ pixels: ControlRoomPixels) -> [Int] {
        let bar = pixels.color(at: CGPoint(x: 2, y: 4))
        return (0..<Int(pixels.size.width)).filter { x in
            stride(from: CGFloat(6), to: 24, by: 0.5).contains { y in
                let color = pixels.color(at: CGPoint(x: CGFloat(x), y: y))
                return abs(color.red - bar.red) + abs(color.green - bar.green) + abs(color.blue - bar.blue) > 0.3
            }
        }
    }
}
