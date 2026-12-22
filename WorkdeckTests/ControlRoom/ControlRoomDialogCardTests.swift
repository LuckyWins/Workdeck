import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Workdeck

/// The shell Control Room's cards share (dialogs spec §3): one card at a time over the dimmed window, its keys, its dim,
/// its place and the keyboard afterwards. The shell is shown in the window with a card of the tests' own, a search, a
/// name and a message to type in, so no test here depends on what one of the app's cards holds. The close card on the
/// same shell is tested in `ControlRoomGridViewsTests`. One test at a time: SwiftUI gives a field the keyboard only in a
/// window that is key, and each test's window takes that from the others'.
@MainActor
@Suite(.serialized)
struct ControlRoomDialogCardTests {
    private typealias Views = ControlRoomGridViewsTests
    private let defaults = makeTestDefaults()

    // MARK: Keys

    /// With a field of the card first responder, typing, a held key, ⌘V and Tab are the field's; the pane under the card
    /// gets nothing, and the window's ⌥ shortcuts do nothing. Tab goes round the card's fields, both ways.
    @Test func aCardWithFieldsTakesTypingAndThePaneNone() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, room, grid, review in
            Views.click(review, in: window)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            await Views.expectSoon("the echoing client did not start") { Views.screen(of: review).contains("ready") }
            #expect(grid.dialogs.show(.welcome(WelcomeModel())))
            await Views.expectSoon("the card's search did not take the keyboard") { Self.focus(in: window) == "Search" }
            #expect(grid.keyboardSlot == nil)

            Self.typeKey("a", kVK_ANSI_A, in: window)
            Self.typeKey("a", kVK_ANSI_A, isARepeat: true, in: window)
            await Views.expectSoon("typing did not reach the field") { card.search == "aa" }
            // ⌥1 is the field's "¡" and ⌥Z its "Ω", not the window's shortcuts.
            Views.press("1", characters: "¡", modifiers: .option, keyCode: UInt16(kVK_ANSI_1), in: window)
            Views.press("z", characters: "Ω", modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
            await Views.expectSoon { card.search == "aa¡Ω" }
            #expect(grid.zoomedSlot == nil && grid.focusRequest == nil)
            // ⌘V goes on to the menu, whose Paste goes to the first responder: the field's editor. (Not sent: it would
            // read the user's clipboard.)
            let paste = try #require(Views.commandKey("v", keyCode: kVK_ANSI_V, in: window))
            #expect(Views.localKeyMonitors(paste) === paste, "the card took ⌘V from its field")
            #expect(window.firstResponder?.responds(to: #selector(NSText.paste(_:))) == true)

            // Tab: the search, the name, the message, and the search again; ⇧Tab goes back.
            for next in ["Name", "Message", "Search", "Name"] {
                Self.tab(in: window)
                #expect(Self.focus(in: window) == next)
            }
            Self.typeKey("b", kVK_ANSI_B, in: window)
            await Views.expectSoon { card.name == "b" }
            for previous in ["Search", "Message", "Name"] {
                Self.tab(.shift, in: window)
                #expect(Self.focus(in: window) == previous)
            }
            #expect(card.message.isEmpty, "Tab typed in the message")

            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(!Views.screen(of: review).contains("<"), "a key reached the pane under the card")
            #expect(room.composer.text(in: .everyone).isEmpty)
            #expect(grid.dialogs.open != nil && card.cancels == 0 && card.confirms == 0)
        }
    }

    /// Esc is the card's Cancel, Return in a one-line field and ⌘↩ anywhere its main button. A held Return or Esc
    /// answers nothing.
    @Test func escCancelsAndCommandReturnConfirms() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, _, grid, _ in
            for (press, field, answers) in [
                (Self.escape, "Search", (1, 0)), (Self.commandReturn, "Search", (1, 1)), (Self.commandReturn, "Message", (1, 2)),
                (Self.return, "Name", (1, 3)), (Self.escape, "Message", (2, 3)),
            ] {
                try #require(grid.dialogs.show(.welcome(WelcomeModel())))
                await Views.expectSoon { Self.focus(in: window) == "Search" }
                try Self.give(field, theKeyboardIn: window)
                press(true, window)
                #expect(grid.dialogs.open != nil, "a held key answered the card")
                press(false, window)
                #expect((card.cancels, card.confirms) == answers, "in \(field)")
                #expect(grid.dialogs.open == nil)
                await Views.expectSoon { Views.shownCard(in: window) == nil }
            }
        }
    }

    /// With no field of the card first responder the card itself has the keyboard: Return and ⌘↩ are still its main
    /// button, other keys do nothing, and Tab goes to its first field.
    @Test func aCardWithNoFieldInUseKeepsItsKeys() async throws {
        let card = FieldsCard.Model()
        card.takesFocus = false
        try await showWindow(card) { window, _, grid, _ in
            for press in [Self.return, Self.commandReturn] {
                try #require(grid.dialogs.show(.welcome(WelcomeModel())))
                await Views.expectSoon("the card did not take the keyboard") { Self.cardHasKeyboard(in: window) }
                Self.typeKey("a", kVK_ANSI_A, in: window)
                let confirms = card.confirms
                press(false, window)
                #expect(card.confirms == confirms + 1 && grid.dialogs.open == nil)
                await Views.expectSoon { Views.shownCard(in: window) == nil }
            }
            try #require(grid.dialogs.show(.welcome(WelcomeModel())))
            await Views.expectSoon { Self.cardHasKeyboard(in: window) }
            Self.tab(in: window)
            #expect(Self.focus(in: window) == "Search")
            #expect(card.search.isEmpty)
        }
    }

    /// Return in a multi-line field is a line break, held or not; it answers nothing.
    @Test func returnInAMultiLineFieldIsALineBreak() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, _, grid, _ in
            try #require(grid.dialogs.show(.welcome(WelcomeModel())))
            await Views.expectSoon { Self.focus(in: window) == "Search" }
            try Self.give("Message", theKeyboardIn: window)
            Self.typeKey("a", kVK_ANSI_A, in: window)
            Self.return(false, window)
            Self.return(true, window)
            Self.typeKey("b", kVK_ANSI_B, in: window)
            await Views.expectSoon("Return typed no line break") { card.message == "a\n\nb" }
            #expect(grid.dialogs.open != nil && card.confirms == 0)
        }
    }

    /// While an input method composes, Return, Esc and Tab are its own: they reach the field and answer nothing.
    @Test func whileComposingTheInputMethodHasReturnAndEsc() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, _, grid, _ in
            try #require(grid.dialogs.show(.welcome(WelcomeModel())))
            for field in ["Search", "Message"] {
                await Views.expectSoon { Self.focus(in: window) != nil }
                try Self.give(field, theKeyboardIn: window)
                let editor = try #require(window.firstResponder as? NSTextView)
                editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                try #require(editor.hasMarkedText())
                for code in [kVK_Return, kVK_Escape, kVK_Tab] {
                    let key = try #require(Self.key("", code, in: window))
                    #expect(Views.localKeyMonitors(key) === key, "the card took a key from the input method in \(field)")
                }
                #expect(grid.dialogs.open != nil && Self.focus(in: window) == field)
                editor.unmarkText()
            }
            #expect(card.cancels == 0 && card.confirms == 0)
        }
    }

    /// A held key answers once and stops there: its press closes the card and the pane has the keyboard again, but the
    /// repeats reach no chat, where an Esc stops the agent and a Return sends what its box holds. A new press does. The
    /// close card's too, and Return held on after ⌘ of ⌘↩ is let go.
    @Test func aHeldKeyThatAnsweredStopsAtTheCard() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, _, grid, review in
            @MainActor func paneHasKeyboard() -> Bool { grid.keyboardSlot == 0 && window.firstResponder === review }
            Views.click(review, in: window)
            await Views.expectSoon { paneHasKeyboard() }
            await Views.expectSoon("the echoing client did not start") { Views.screen(of: review).contains("ready") }
            for (press, held) in [
                (Self.escape, Self.escape), (Self.return, Self.return), (Self.commandReturn, Self.commandReturn), (Self.commandReturn, Self.return),
            ] {
                try #require(grid.dialogs.show(.welcome(WelcomeModel())))
                await Views.expectSoon { Self.focus(in: window) == "Search" }
                press(false, window)
                #expect(grid.dialogs.open == nil)
                await Views.expectSoon("the pane did not get the keyboard back") { paneHasKeyboard() }
                for _ in 0..<3 { held(true, window) }
            }
            await grid.close(0, session: "review")
            await Views.expectSoon { Self.cardHasKeyboard(in: window) }
            Self.escape(false, window)
            #expect(!grid.showsCard)
            await Views.expectSoon("the pane did not get the keyboard back") { paneHasKeyboard() }
            for _ in 0..<3 { Self.escape(true, window) }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(!Views.screen(of: review).contains("<"), "a held key went on into the pane: \(Views.screen(of: review))")

            Self.escape(false, window)
            Self.escape(true, window)
            await Views.expectSoon("a new Esc did not reach the pane") { Views.screen(of: review).contains("<1b><1b>") }
        }
    }

    // MARK: One card

    /// No card shows over another. A close question that comes up under a dialog waits, its pane kept for it, and shows
    /// once the dialog closed, with the keyboard; the failure too.
    @Test func oneCardAtATime() async throws {
        let card = FieldsCard.Model()
        var time = ContinuousClock.now
        try await showWindow(card, clock: { time }) { window, _, grid, review in
            Views.click(review, in: window)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            try #require(grid.dialogs.show(.welcome(WelcomeModel())))
            #expect(!grid.dialogs.show(.welcome(WelcomeModel())), "a dialog opened over a dialog")
            await Views.expectSoon { Self.focus(in: window) == "Search" }
            // A × whose chat's screen was still being read when the dialog opened.
            await grid.close(0, session: "review")
            #expect(grid.closeConfirmation?.slot == 0 && !grid.showsCloseCard)
            Self.typeKey("a", kVK_ANSI_A, in: window)
            await Views.expectSoon("the waiting question took the dialog's keys") { card.search == "a" }
            #expect(window.contentView.map { Views.views(ControlRoomCardKeyboard.Holder.self, in: $0).count } == 1)

            Self.escape(false, window)
            #expect(card.cancels == 1 && grid.dialogs.open == nil)
            #expect(grid.showsCloseCard, "the question did not show after the dialog")
            #expect(!grid.dialogs.show(.welcome(WelcomeModel())), "a dialog opened over the close card")
            await Views.expectSoon("the close card did not take the keyboard") {
                let width = Views.shownCardFrame(in: window)?.width ?? 0
                return Self.cardHasKeyboard(in: window) && abs(width - ControlRoomCloseCardMetrics.width) < 1
            }
            time += .milliseconds(500)
            Self.escape(false, window)
            #expect(grid.closeConfirmation == nil && !grid.showsCard)
            await Views.expectSoon("the pane did not get the keyboard back") { grid.keyboardSlot == 0 && window.firstResponder === review }
        }
    }

    /// A question that waited goes when its pane shows another chat by the time the dialog closes, and when the window
    /// closes, as the dialog does.
    @Test func aWaitingQuestionGoesWithItsChatOrTheWindow() async throws {
        let (fixture, room, grid) = await make()
        room.isOpen = true
        await room.settle()
        fixture.lists.claude.append(ClaudeSession(id: "other", cwd: "/p/Workdeck", status: .idle, since: fixedNow, lastEventAt: fixedNow))
        try #require(grid.dialogs.show(.welcome(WelcomeModel())))
        await grid.close(0, session: "review")
        try #require(grid.closeConfirmation != nil)
        grid.place("other", in: 0)
        grid.dialogs.close()
        #expect(grid.closeConfirmation == nil && !grid.showsCard)

        try #require(grid.dialogs.show(.welcome(WelcomeModel())))
        await grid.close(0, session: "other")
        room.isOpen = false
        #expect(grid.dialogs.open == nil && grid.closeConfirmation == nil && !grid.showsCard)
    }

    /// It goes too when its chat ended by the time the dialog closes: there is nothing left to end.
    @Test func aWaitingQuestionGoesWhenItsChatEnded() async throws {
        let (fixture, room, grid) = await make()
        room.isOpen = true
        await room.settle()
        try #require(grid.dialogs.show(.welcome(WelcomeModel())))
        await grid.close(0, session: "review")
        try #require(grid.closeConfirmation != nil)
        fixture.tmux.names = [:]
        room.receive([HookEvent(time: fixture.now, name: .sessionEnd, sessionID: "review")], from: .claudeCode)
        await room.settle()
        grid.clientEnded("review")
        try #require(grid.isEnded("review") && grid.grid.session(in: 0) == "review")
        grid.dialogs.close()
        #expect(grid.closeConfirmation == nil && !grid.showsCard, "it asks about a chat that ended")
        room.isOpen = false
    }

    /// A question that waited shows in the place of a card just answered, and End Chat cannot be undone: a Return meant
    /// for that card, pressed twice, ends nothing, and its Esc does not take the question away unread. The question ignores
    /// both for half a second; clicks answer it at once. One that did not wait takes its keys at once.
    @Test func aWaitingQuestionIgnoresKeysAtFirst() async throws {
        let card = FieldsCard.Model()
        let fixture = ControlRoomFixture()
        var time = ContinuousClock.now
        try await showWindow(card, chats: ["review", "api", "docs"], fixture: fixture, clock: { time }) { window, _, grid, _ in
            @MainActor func raise(_ session: String, in slot: Int) async throws {
                try #require(grid.dialogs.show(.welcome(WelcomeModel())))
                await Views.expectSoon { Self.focus(in: window) == "Search" }
                await grid.close(slot, session: session)
                Self.return(false, window)
                try #require(grid.showsCloseCard && grid.closeConfirmation?.session == session)
                await Views.expectSoon("the question did not take the dialog's place") {
                    Self.cardHasKeyboard(in: window) && abs((Views.shownCardFrame(in: window)?.width ?? 0) - ControlRoomCloseCardMetrics.width) < 1
                }
            }
            try await raise("review", in: 0)
            Self.escape(false, window)
            #expect(grid.showsCloseCard, "a second Esc took the question away")
            time += .milliseconds(500)
            Self.escape(false, window)
            #expect(!grid.showsCard, "Esc still does nothing")
            try await raise("review", in: 0)
            let list = try #require(window.contentView.flatMap { Views.views(NSTableView.self, in: $0).first }, "no list")
            Views.click(at: try Self.point(on: list, besideTheCardIn: window), in: window)
            await Views.expectSoon("a click on the dim waited") { !grid.showsCard }

            try await raise("review", in: 0)
            Self.return(false, window)
            #expect(grid.showsCloseCard, "a second Return ended the chat")
            time += .milliseconds(499)
            Self.return(false, window)
            #expect(grid.showsCloseCard, "a Return ended the chat within half a second")
            time += .milliseconds(1)
            Self.return(true, window)
            #expect(grid.showsCloseCard, "a held Return ended the chat")
            Self.return(false, window)
            #expect(!grid.showsCard, "Return still does nothing")
            await Views.expectSoon { fixture.tmux.endRequests == ["review"] && grid.grid.session(in: 0) == nil }

            try await raise("api", in: 1)
            let button = Views.closeCardButton([ControlRoomText.paneCloseConfirm, ControlRoomText.paneCloseCancel], index: 0, in: window)
            Views.click(at: try #require(button), in: window)
            await Views.expectSoon("End Chat's click waited") { fixture.tmux.endRequests == ["review", "api"] && grid.grid.session(in: 1) == nil }

            try await raise("docs", in: 2)
            time += .milliseconds(500)
            Self.escape(false, window)
            await grid.close(2, session: "docs")
            try #require(grid.showsCloseCard)
            Self.return(false, window)
            #expect(!grid.showsCard, "a question that did not wait ignored Return")
            await Views.expectSoon { fixture.tmux.endRequests == ["review", "api", "docs"] }
        }
    }

    /// tmux refused an end while a dialog is open: the failure waits for the dialog too.
    @Test func aFailureWaitsForTheDialog() async throws {
        let (fixture, room, grid) = await make()
        fixture.tmux.endSucceeds = false
        room.isOpen = true
        await room.settle()
        await grid.close(0, session: "review")
        let gate = Views.Gate()
        fixture.tmux.endGate = { await gate.wait() }
        let end = grid.beginConfirmedClose()
        #expect(grid.dialogs.show(.welcome(WelcomeModel())), "a dialog could not open while a chat was ending")
        gate.open()
        await end?.value
        #expect(grid.closeFailed && !grid.showsCloseCard && !grid.showsCloseFailure && grid.dialogs.open != nil)
        grid.answerCloseCard(.confirm)
        #expect(grid.closeFailed, "an unseen failure was answered")
        grid.dialogs.close()
        #expect(grid.showsCloseCard && grid.showsCloseFailure)
        grid.answerCloseCard(.confirm)
        #expect(!grid.showsCard)
    }

    /// A card that closed, drawn once more as it goes, answers nothing for the one opened after it. A card not drawn yet
    /// can be cancelled and not confirmed.
    @Test func aClosedCardAnswersNothingForTheNext() throws {
        let dialogs = ControlRoomDialogs()
        var answered: [String] = []
        func draw(_ name: String, opening: Int) {
            dialogs.cardActions(ControlRoomCardActions(
                canDismiss: { true }, onCancel: { answered.append("\(name) cancel") }, onConfirm: { answered.append("\(name) confirm") }
            ), opening: opening)
        }
        try #require(dialogs.show(.welcome(WelcomeModel())))
        let first = dialogs.openings
        draw("first", opening: first)
        dialogs.close()
        draw("first", opening: first)
        try #require(dialogs.show(.welcome(WelcomeModel())))
        draw("first", opening: first)
        dialogs.answer(.confirm)
        dialogs.dimClicked()
        #expect(answered.isEmpty && dialogs.open != nil)
        draw("second", opening: dialogs.openings)
        dialogs.answer(.confirm)
        dialogs.dimClicked()
        #expect(answered == ["second confirm", "second cancel"])

        dialogs.close()
        try #require(dialogs.show(.welcome(WelcomeModel())))
        dialogs.answer(.cancel)
        #expect(dialogs.open == nil)
    }

    @Test func openingACardClosesThePicker() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, _, grid, review in
            Views.click(review, in: window)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            grid.openPicker(for: 1)
            await Views.expectSoon { Views.pickerHasKeyboard(in: window) }
            #expect(grid.dialogs.show(.welcome(WelcomeModel())))
            #expect(grid.pickerSlot == nil)
            await Views.expectSoon("the card did not take the picker's place") {
                Self.focus(in: window) == "Search" && Views.pickerField(in: window) == nil
            }
            grid.openPicker(for: 1)
            grid.togglePicker(for: 2)
            #expect(grid.pickerSlot == nil, "a picker opened under the card")
            Self.escape(false, window)
            await Views.expectSoon("the pane did not get the keyboard back") { grid.keyboardSlot == 0 && window.firstResponder === review }
        }
    }

    // MARK: The dim

    /// A click on the dim, over the list, beside the card over a pane, or over the chat panel, is Cancel.
    @Test func aClickOnTheDimCancels() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, _, grid, review in
            let targets = try Self.dimmed(review, in: window)
            for (index, target) in targets.enumerated() {
                try #require(grid.dialogs.show(.welcome(WelcomeModel())))
                await Views.expectSoon { Self.focus(in: window) == "Search" }
                #expect(!Views.reaches(target, in: window), "a click reaches \(target) under the dim")
                Views.click(at: try Self.point(on: target, besideTheCardIn: window), in: window)
                await Views.expectSoon("a click on the dim over \(target) did not cancel") { grid.dialogs.open == nil }
                #expect(card.cancels == index + 1 && card.confirms == 0)
                await Views.expectSoon { Views.shownCard(in: window) == nil }
            }
        }
    }

    /// With text typed the click does nothing, the field keeping the keyboard; Esc still cancels. A click on the card
    /// itself never does.
    @Test func aClickOnTheDimKeepsTypedText() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, _, grid, review in
            try #require(grid.dialogs.show(.welcome(WelcomeModel())))
            await Views.expectSoon { Self.focus(in: window) == "Search" }
            let frame = try #require(Views.shownCardFrame(in: window))
            Views.click(at: CGPoint(x: frame.minX + 8, y: frame.midY), in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(grid.dialogs.open != nil, "a click on the card reached the dim")

            try Self.give("Message", theKeyboardIn: window)
            Self.typeKey("a", kVK_ANSI_A, in: window)
            await Views.expectSoon { card.message == "a" }
            for target in try Self.dimmed(review, in: window) {
                Views.click(at: try Self.point(on: target, besideTheCardIn: window), in: window)
            }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(grid.dialogs.open != nil && card.message == "a" && card.cancels == 0, "a click on the dim lost the text")
            #expect(Self.focus(in: window) == "Message")
            Self.escape(false, window)
            #expect(grid.dialogs.open == nil && card.cancels == 1)
        }
    }

    /// Text an input method still composes is not in the field's text yet, and is lost as easily: while there is some the
    /// click does nothing either, whichever field has it.
    @Test func aClickOnTheDimKeepsTextBeingComposed() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, _, grid, review in
            for (index, field) in ["Search", "Message"].enumerated() {
                try #require(grid.dialogs.show(.welcome(WelcomeModel())))
                await Views.expectSoon { Self.focus(in: window) == "Search" }
                try Self.give(field, theKeyboardIn: window)
                let editor = try #require(window.firstResponder as? NSTextView)
                @MainActor func compose(_ text: String) {
                    editor.setMarkedText(
                        text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)
                    )
                }
                compose("ni")
                try #require(editor.hasMarkedText() && card.message.isEmpty)
                let targets = try Self.dimmed(review, in: window)
                for target in targets {
                    Views.click(at: try Self.point(on: target, besideTheCardIn: window), in: window)
                }
                await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
                #expect(grid.dialogs.open != nil && card.cancels == index, "a click on the dim lost what \(field) composes")
                try #require(Self.focus(in: window) == field && editor.hasMarkedText())
                // Nothing left of it: the click is Cancel again.
                compose("")
                try #require(!editor.hasMarkedText())
                Views.click(at: try Self.point(on: targets[0], besideTheCardIn: window), in: window)
                await Views.expectSoon("a click on the dim did not cancel after \(field)") { grid.dialogs.open == nil }
                await Views.expectSoon { Views.shownCard(in: window) == nil }
            }
        }
    }

    /// The borders beside the grid cannot be grabbed under a card, a dialog or the close card: their grab areas, and the
    /// ↔ pointer over them, are gone while it shows.
    @Test func noBorderIsGrabbedUnderACard() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, _, grid, _ in
            @MainActor func grabs() -> Int { window.contentView.map { Views.views(ControlRoomBorderGrabView.self, in: $0).count } ?? 0 }
            await Views.expectSoon("the list's border and the chat panel's cannot be grabbed") { grabs() == 2 }
            try #require(grid.dialogs.show(.welcome(WelcomeModel())))
            await Views.expectSoon { Self.focus(in: window) == "Search" }
            #expect(grabs() == 0, "a border can be grabbed under the dialog")
            Self.escape(false, window)
            await Views.expectSoon("the borders did not come back") { grabs() == 2 }
            await grid.close(0, session: "review")
            await Views.expectSoon { Self.cardHasKeyboard(in: window) }
            #expect(grabs() == 0, "a border can be grabbed under the close card")
        }
    }

    // MARK: Its place

    /// The artboards' three places: as wide as asked, at most the area less 40 pt, centered over the grid and the chat
    /// panel, `top` under their top; as tall as its rows.
    @Test func theCardIsPlacedAsTheArtboardsDraw() async throws {
        let card = FieldsCard.Model()
        for (width, top, windowWidth) in [(700.0, 60.0, 1400.0), (600, 60, 1400), (720, 40, 1400), (900, 40, ControlRoomWindow.minWidth)] {
            card.width = width
            card.top = top
            try await showWindow(card, size: CGSize(width: windowWidth, height: 900)) { window, _, grid, _ in
                try #require(grid.dialogs.show(.welcome(WelcomeModel())))
                await Views.expectSoon { Self.focus(in: window) == "Search" }
                let content = try #require(window.contentView)
                let frame = try #require(Views.shownCardFrame(in: window))
                let area = try #require(Views.detailFrame(in: window))
                #expect(abs(frame.width - min(width, area.width - 40)) < 1, "\(frame.width) pt wide in \(area.width) pt")
                #expect(abs(frame.midX - area.midX) < 1)
                #expect(abs((content.isFlipped ? frame.minY - area.minY : area.maxY - frame.maxY) - top) < 1)
                // 20 pt over and under, the search, the name and the message 16 pt apart, and the buttons.
                let rows = FieldsCard.fieldHeight * 2 + FieldsCard.messageHeight + FieldsCard.buttonHeight
                #expect(abs(frame.height - (40 + rows + 3 * 16)) < 1, "\(frame.height) pt tall")
                grid.dialogs.close()
            }
        }
    }

    /// The window draws first run's dialog on the shell itself, 0E's 720 pt wide and 40 pt under the top; it closes.
    @Test func theWindowDrawsFirstRunOnTheShell() async throws {
        let (_, room, grid) = await make()
        let view = ControlRoomWindow(controller: room, grid: grid).environment(\.controlRoomPaneTmux, Views.sleepingClient)
        try await Views.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await Views.expectSoon { room.isOpen && Views.terminals(in: window).count == 1 }
            for answer in [Self.escape, Self.return] {
                try #require(grid.dialogs.show(.welcome(WelcomeModel())))
                await Views.expectSoon("the card did not take the keyboard") { Self.cardHasKeyboard(in: window) }
                let content = try #require(window.contentView)
                let frame = try #require(Views.shownCardFrame(in: window))
                let area = try #require(Views.detailFrame(in: window))
                #expect(abs(frame.width - 720) < 1)
                #expect(abs((content.isFlipped ? frame.minY - area.minY : area.maxY - frame.maxY) - 40) < 1)
                answer(false, window)
                #expect(grid.dialogs.open == nil)
                await Views.expectSoon { Views.shownCard(in: window) == nil }
            }
        }
    }

    /// A card taller than the room it has, here in a window 500 pt tall: its content scrolls under its buttons, which
    /// stay on it, and the whole card stays 20 pt clear of the window's bottom. Tab shows the field it goes to.
    @Test func aTallCardScrollsAndKeepsItsButtons() async throws {
        let card = FieldsCard.Model()
        card.filler = 600
        try await showWindow(card, size: CGSize(width: 1400, height: 500)) { window, _, grid, _ in
            try #require(grid.dialogs.show(.welcome(WelcomeModel())))
            await Views.expectSoon { Self.focus(in: window) == "Search" }
            let content = try #require(window.contentView)
            let frame = try #require(Views.shownCardFrame(in: window))
            let area = try #require(Views.detailFrame(in: window))
            let fromTop = content.isFlipped ? frame.minY - area.minY : area.maxY - frame.maxY
            let underIt = content.isFlipped ? area.maxY - frame.maxY : frame.minY - area.minY
            #expect(abs(fromTop - 60) < 1 && abs(underIt - 20) < 1, "\(fromTop) pt over the card, \(underIt) pt under it")
            let message = try #require(Self.field("Message", in: window))
            let scroll = try #require(Self.scrollView(of: message, in: window))
            #expect((scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height + 100, "the content does not scroll")
            #expect(!Self.isShown(message, in: scroll))

            // From the search, ⇧Tab goes round to the message, past the fold.
            Self.tab(.shift, in: window)
            #expect(Self.focus(in: window) == "Message")
            await Views.expectSoon("the message is still under the fold") { Self.isShown(message, in: scroll) }

            // The trailing button at its place in the card's bottom corner answers it.
            let bottom = 20 + FieldsCard.buttonHeight / 2
            Views.click(at: CGPoint(x: frame.maxX - 22 - 40, y: content.isFlipped ? frame.maxY - bottom : frame.minY + bottom), in: window)
            await Views.expectSoon("the button is not where the card's bottom is") { card.confirms == 1 }
            #expect(grid.dialogs.open == nil)
        }
    }

    // MARK: The keyboard afterwards

    /// The pane that had the keyboard gets it back from the card's field, and typing reaches its chat again.
    @Test func theKeyboardReturnsToItsPane() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, _, grid, review in
            Views.click(review, in: window)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            await Views.expectSoon("the echoing client did not start") { Views.screen(of: review).contains("ready") }
            for answer in [Self.escape, Self.commandReturn] {
                try #require(grid.dialogs.show(.welcome(WelcomeModel())))
                await Views.expectSoon { Self.focus(in: window) == "Search" }
                // A terminal that takes the keyboard under the card loses it to the card again, and ⌘V reaches no chat.
                window.makeFirstResponder(review)
                let paste = try #require(Views.commandKey("v", keyCode: kVK_ANSI_V, in: window))
                #expect(Views.localKeyMonitors(paste) == nil, "⌘V went on while a pane's terminal had the keyboard")
                Self.typeKey("x", kVK_ANSI_X, in: window)
                await Views.expectSoon("the card did not take the keyboard back") { Self.cardHasKeyboard(in: window) }
                answer(false, window)
                #expect(grid.dialogs.open == nil)
                await Views.expectSoon("the pane did not get the keyboard back") { grid.keyboardSlot == 0 && window.firstResponder === review }
            }
            #expect(!Views.screen(of: review).contains("<"))
            Self.typeKey("x", kVK_ANSI_X, in: window)
            await Views.expectSoon("typing did not reach the pane again") { Views.screen(of: review).contains("<78>") }
        }
    }

    /// A card that goes right after it took the keyboard back from a terminal, before that terminal's word that it left:
    /// the pane still gets the keyboard back.
    @Test func aCardThatGoesRightAfterItTookTheKeyboardBackGivesItBack() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, _, grid, review in
            Views.click(review, in: window)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            try #require(grid.dialogs.show(.welcome(WelcomeModel())))
            await Views.expectSoon { Self.focus(in: window) == "Search" }
            window.makeFirstResponder(review)
            // The main queue holds the terminal's word that it has the keyboard, then the card's taking it back; the
            // word that it left comes after this.
            var cardHadKeyboard: Bool?
            DispatchQueue.main.async {
                cardHadKeyboard = Self.cardHasKeyboard(in: window)
                grid.dialogs.close()
            }
            await Views.expectSoon("the pane did not get the keyboard back") {
                cardHadKeyboard != nil && grid.keyboardSlot == 0 && window.firstResponder === review
            }
            #expect(cardHadKeyboard == true, "the card closed before it took the keyboard back")
        }
    }

    /// Another pane that asked for the keyboard while the card showed, for its own sake or for a chat opened from
    /// elsewhere, does not get it before the card closes, and then gets it instead of the pane that had it.
    @Test func aPaneThatAskedMeanwhileGetsTheKeyboard() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card, chats: ["review", "api"]) { window, _, grid, review in
            let api = try #require(Views.terminal(in: window, slot: 1, grid: grid))
            for terminal in [review, api] {
                await Views.expectSoon("the echoing client did not start") { Views.screen(of: terminal).contains("ready") }
            }
            let asks: [() -> Bool] = [
                {
                    grid.focus(1)
                    return true
                },
                { grid.show(session: "api", isNew: false) },
            ]
            for ask in asks {
                Views.click(review, in: window)
                await Views.expectSoon { grid.keyboardSlot == 0 && window.firstResponder === review }
                try #require(grid.dialogs.show(.welcome(WelcomeModel())))
                await Views.expectSoon { Self.focus(in: window) == "Search" }
                #expect(ask())
                await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
                #expect(Self.focus(in: window) == "Search" && grid.keyboardSlot == nil, "the pane took the keyboard from the card")
                Self.escape(false, window)
                await Views.expectSoon("the pane that asked did not get the keyboard") { grid.keyboardSlot == 1 && window.firstResponder === api }
            }
            Self.typeKey("x", kVK_ANSI_X, in: window)
            await Views.expectSoon("typing did not reach the pane that asked") { Views.screen(of: api).contains("<78>") }
            #expect(!Views.screen(of: review).contains("<"))
        }
    }

    /// End Chat's end is over while a dialog that opened meanwhile shows: the keyboard stays the dialog's, which still
    /// takes it back from what takes it.
    @Test func anEndUnderADialogLeavesItTheKeyboard() async throws {
        let card = FieldsCard.Model()
        let fixture = ControlRoomFixture()
        let gate = Views.Gate()
        fixture.tmux.endGate = { await gate.wait() }
        try await showWindow(card, fixture: fixture) { window, _, grid, review in
            Views.click(review, in: window)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            await grid.close(0, session: "review")
            await Views.expectSoon { Self.cardHasKeyboard(in: window) }
            Self.return(false, window)
            await Views.expectSoon { fixture.tmux.endRequests == ["review"] }
            try #require(grid.dialogs.show(.welcome(WelcomeModel())))
            await Views.expectSoon { Self.focus(in: window) == "Search" }
            gate.open()
            await Views.expectSoon("the chat did not end") { grid.grid.session(in: 0) == nil }
            #expect(Self.focus(in: window) == "Search")
            let list = try #require(window.contentView.flatMap { Views.views(NSTableView.self, in: $0).first }, "no list")
            window.makeFirstResponder(list)
            await Views.expectSoon("the end let go of the dialog's keyboard") { Self.cardHasKeyboard(in: window) }
            Self.escape(false, window)
            #expect(!grid.showsCard)
        }
    }

    /// The list had the keyboard, or the composer: closing the card gives it back to it from the card's field. While the
    /// card shows neither can take it: both lie outside the card, the one after it in the window's views, the other
    /// before.
    @Test func theKeyboardReturnsToTheListOrTheComposer() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, room, grid, _ in
            let list = try #require(window.contentView.flatMap { Views.views(NSTableView.self, in: $0).first }, "no list")
            let composer = try #require(ControlRoomComposerViewTests.field(in: window))
            for responder in [list, composer] as [NSView] {
                for field in ["Search", "Message"] {
                    window.makeFirstResponder(responder)
                    try #require(window.firstResponder === responder)
                    try #require(grid.dialogs.show(.welcome(WelcomeModel())))
                    await Views.expectSoon { Self.focus(in: window) == "Search" }
                    window.makeFirstResponder(responder)
                    await Views.expectSoon("the card let \(responder) have the keyboard") { Self.cardHasKeyboard(in: window) }
                    try Self.give(field, theKeyboardIn: window)
                    Self.escape(false, window)
                    await Views.expectSoon("\(responder) did not get the keyboard back from \(field)") { window.firstResponder === responder }
                    await Views.expectSoon { Views.shownCard(in: window) == nil }
                    #expect(grid.keyboardSlot == nil)
                }
            }
            #expect(room.composer.text(in: .everyone).isEmpty)
        }
    }

    /// A card closed and another opened before the window is drawn: the new one has the keyboard and its own fields.
    @Test func aCardOpenedRightAfterAnotherIsANewOne() async throws {
        let card = FieldsCard.Model()
        try await showWindow(card) { window, _, grid, review in
            Views.click(review, in: window)
            await Views.expectSoon { grid.keyboardSlot == 0 }
            try #require(grid.dialogs.show(.welcome(WelcomeModel())))
            await Views.expectSoon { Self.focus(in: window) == "Search" }
            let first = Views.shownCard(in: window)
            grid.dialogs.close()
            try #require(grid.dialogs.show(.welcome(WelcomeModel())))
            await Views.expectSoon("the second card has no keyboard") { Views.shownCard(in: window) !== first && Self.focus(in: window) == "Search" }
            window.makeFirstResponder(review)
            await Views.expectSoon("the second card did not hold the keyboard") { Self.cardHasKeyboard(in: window) }
            Self.escape(false, window)
            await Views.expectSoon { grid.keyboardSlot == 0 && window.firstResponder === review }
        }
    }

    // MARK: Helpers

    /// A window with the working chats `chats` in the first panes, every other pane empty and pinned.
    private func make(
        chats: [String] = ["review"], fixture: ControlRoomFixture = ControlRoomFixture(),
        clock: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) async -> (ControlRoomFixture, ControlRoomController, ControlRoomGridController) {
        await fixture.fill()
        fixture.lists.claude = chats.map {
            ClaudeSession(id: $0, cwd: "/p/Workdeck", status: .working, since: fixedNow, lastEventAt: fixedNow)
        }
        fixture.tmux.names = Dictionary(uniqueKeysWithValues: chats.map { ($0, $0) })
        ControlRoomGridStore(defaults: defaults).save(ControlRoomGrid(layout: .twoByTwo, slots: [], pinned: [0, 1, 2, 3]))
        let room = fixture.makeController()
        let grid = fixture.makeGrid(for: room, defaults: defaults, clock: clock)
        for (slot, chat) in chats.enumerated() {
            grid.place(chat, in: slot)
        }
        return (fixture, room, grid)
    }

    /// Shows Control Room's window, whose dialogs draw `card`, with the echoing client in the panes of `chats`, and runs
    /// `body` with pane 0's terminal once every one is there and tmux was read.
    private func showWindow(
        _ card: FieldsCard.Model, size: CGSize = CGSize(width: 1400, height: 900), chats: [String] = ["review"],
        fixture: ControlRoomFixture = ControlRoomFixture(), clock: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
        _ body: (NSWindow, ControlRoomController, ControlRoomGridController, ControlRoomTerminal) async throws -> Void
    ) async throws {
        let (_, room, grid) = await make(chats: chats, fixture: fixture, clock: clock)
        let view = ControlRoomWindow(controller: room, grid: grid)
            .environment(\.controlRoomPaneTmux, Views.echoingClient)
            .environment(\.controlRoomDialogDrawing, ControlRoomDialogDrawing { AnyView(FieldsCard(model: card, dialogs: $1)) })
        try await Views.show(view, size: size) { window in
            await Views.expectSoon { room.isOpen && Views.terminals(in: window).count == chats.count }
            await room.settle()
            let review = try #require(Views.terminal(in: window, slot: 0, grid: grid))
            try await body(window, room, grid, review)
        }
    }

    /// The card's field of that name: the search and the name by their placeholders, the message as the one text view
    /// in the card.
    private static func field(_ name: String, in window: NSWindow) -> NSView? {
        guard let content = window.contentView else { return nil }
        if name == "Message" {
            return Views.views(NSTextView.self, in: content).first {
                !$0.isFieldEditor && ControlRoomCardKeyboard.Holder.isInCard($0, of: window)
            }
        }
        return Views.views(NSTextField.self, in: content).first { $0.placeholderString == name }
    }

    /// The name of the card's field that has the keyboard.
    private static func focus(in window: NSWindow) -> String? {
        ["Search", "Name", "Message"].first { name in
            guard let field = field(name, in: window) else { return false }
            return window.firstResponder === ((field as? NSTextField)?.currentEditor() ?? field)
        }
    }

    private static func give(_ name: String, theKeyboardIn window: NSWindow) throws {
        guard focus(in: window) != name else { return }
        let view: NSView = try #require(field(name, in: window))
        window.makeFirstResponder(view)
        try #require(focus(in: window) == name)
    }

    /// The card itself is first responder: none of its fields is.
    private static func cardHasKeyboard(in window: NSWindow) -> Bool {
        Views.shownCard(in: window).map { window.firstResponder === $0 } ?? false
    }

    /// The scroll view of the card's rows, around `view`: the message's own is inside it.
    private static func scrollView(of view: NSView, in window: NSWindow) -> NSScrollView? {
        var found: NSScrollView?
        var current: NSView? = view
        while let shown = current {
            if let scroll = shown as? NSScrollView, ControlRoomCardKeyboard.Holder.isInCard(scroll, of: window) { found = scroll }
            current = shown.superview
        }
        return found
    }

    private static func isShown(_ view: NSView, in scroll: NSScrollView) -> Bool {
        scroll.contentView.bounds.insetBy(dx: -1, dy: -1).contains(view.convert(view.visibleRect, to: scroll.contentView))
            && view.visibleRect.height > view.bounds.height - 1
    }

    /// The list, pane 0's terminal and the feed: a click on each is on the dim.
    private static func dimmed(_ review: ControlRoomTerminal, in window: NSWindow) throws -> [NSView] {
        let list = try #require(window.contentView.flatMap { Views.views(NSTableView.self, in: $0).first }, "no list")
        return [list, review, try #require(Views.feedScrollView(in: window))]
    }

    /// A point on `view` that the card leaves free: near its bottom corner, leading or trailing.
    private static func point(on view: NSView, besideTheCardIn window: NSWindow) throws -> CGPoint {
        let content = try #require(window.contentView)
        let card = try #require(Views.shownCardFrame(in: window))
        let frame = view.convert(view.bounds, to: content).intersection(content.bounds)
        let points = [frame.minX + 6, frame.maxX - 6].flatMap { x in [frame.minY + 6, frame.midY, frame.maxY - 6].map { CGPoint(x: x, y: $0) } }
        let area = content.convert(window.contentLayoutRect, from: nil)
        return try #require(points.first { !card.contains($0) && area.contains($0) }, "the card covers \(view)")
    }

    private static func key(_ characters: String, _ code: Int, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: UInt16(code)
        )
    }

    private static func typeKey(_ key: String, _ code: Int, isARepeat: Bool = false, in window: NSWindow) {
        Views.press(key, characters: key, modifiers: [], keyCode: UInt16(code), isARepeat: isARepeat, in: window)
    }

    private static func tab(_ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) {
        let typed = modifiers.contains(.shift) ? "\u{19}" : "\t"
        Views.press(typed, characters: typed, modifiers: modifiers, keyCode: UInt16(kVK_Tab), in: window)
    }

    /// A key, held (its auto-repeat) or pressed.
    private typealias Press = (_ isARepeat: Bool, _ window: NSWindow) -> Void
    private static let `return`: Press = {
        Views.press("\r", characters: "\r", modifiers: [], keyCode: UInt16(kVK_Return), isARepeat: $0, in: $1)
    }
    private static let commandReturn: Press = {
        Views.press("\r", characters: "\r", modifiers: .command, keyCode: UInt16(kVK_Return), isARepeat: $0, in: $1)
    }
    private static let escape: Press = {
        Views.press("\u{1b}", characters: "\u{1b}", modifiers: [], keyCode: UInt16(kVK_Escape), isARepeat: $0, in: $1)
    }
}

/// A card on the shared shell with what New chat has: a search and a name on one line each and a message on several, the
/// search taking the keyboard as it opens; a click on the dim cancels while the message is empty.
private struct FieldsCard: View {
    @MainActor @Observable
    final class Model {
        var search = ""
        var name = ""
        var message = ""
        /// Rows between the name and the message, for a card taller than its window.
        var filler: CGFloat = 0
        var width: CGFloat = 700
        var top: CGFloat = 60
        var takesFocus = true
        var cancels = 0
        var confirms = 0
    }

    static let fieldHeight: CGFloat = 24
    static let messageHeight: CGFloat = 60
    static let buttonHeight: CGFloat = 28

    @Bindable var model: Model
    let dialogs: ControlRoomDialogs
    @FocusState private var isSearching: Bool

    var body: some View {
        ControlRoomDialogCard(
            label: "Fields", width: model.width, top: model.top, canDismiss: model.message.isEmpty,
            onCancel: {
                model.cancels += 1
                dialogs.close()
            },
            onConfirm: {
                model.confirms += 1
                dialogs.close()
            }
        ) {
            TextField("Search", text: $model.search)
                .focused($isSearching)
                .frame(height: Self.fieldHeight)
            TextField("Name", text: $model.name)
                .frame(height: Self.fieldHeight)
            if model.filler > 0 {
                Color.gray.frame(height: model.filler)
            }
            TextEditor(text: $model.message)
                .frame(height: Self.messageHeight)
        } buttons: {
            Button("Start") {
                model.confirms += 1
                dialogs.close()
            }
            .buttonStyle(.plain)
            .focusable(false)
            .frame(width: 80, height: Self.buttonHeight)
            .contentShape(Rectangle())
        }
        .onAppear { isSearching = model.takesFocus }
    }
}
