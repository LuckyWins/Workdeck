import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI
import Testing
@testable import Workdeck

/// Quick answers as drawn (control room part 3 spec §5, artboard 0K): capsules that mark in blue with a check, Submit,
/// the line for "Other", options for reading only, the failure line and `Answer in the terminal`. In windows far off
/// every screen that report themselves key without the app being active; one test at a time, as they click.
@MainActor
@Suite(.serialized)
struct ControlRoomQuickAnswerViewTests {
    let fixture = ControlRoomFixture()
    private typealias Screens = ChatScreenFixtures

    private final class Opened {
        var ids: [String] = []
        var count = 0
    }

    /// A Claude Code chat `w` in Workdeck's tmux waiting on the call `call-w` of `tool`, whose transcript gives `call`;
    /// its process 101 runs in pane `%101`, which shows `screens`. The window open on Everyone.
    private func make(
        tool: String, call: PendingCall, screens: [[String]], terminal: FakeChatTerminal, opened: Opened = Opened()
    ) async throws -> (ControlRoomController, FeedItem) {
        let now = fixture.now
        var chat = ClaudeSession(id: "w", cwd: "/p/Workdeck", status: .waiting, since: now, lastEventAt: now)
        chat.pid = 101
        fixture.lists.claude = [chat]
        fixture.tmux.names = ["w": "w"]
        let liveness = FakeLiveness()
        liveness.startTimes[101] = now.addingTimeInterval(-600)
        terminal.add(pid: 101, pane: "%101", screens: screens)
        func event(_ name: HookEventName, _ secondsAgo: TimeInterval, _ configure: (inout HookEvent) -> Void = { _ in }) -> HookEvent {
            var event = HookEvent(time: now.addingTimeInterval(-secondsAgo), name: name, sessionID: "w")
            event.cwd = "/p/Workdeck"
            configure(&event)
            return event
        }
        for event in [
            event(.userPromptSubmit, 60),
            event(.preToolUse, 50) { $0.tool = tool; $0.action = tool; $0.toolUseID = "call-w" },
            event(.permissionRequest, 40),
        ] {
            writeSessionEvent(event, to: fixture.claudeLive)
        }
        await fixture.source.scriptCall(call, id: "call-w")
        let room = fixture.makeController(activate: { opened.ids.append($0) }, terminal: terminal, liveness: liveness)
        room.isOpen = true
        await room.settle()
        let item = try #require(room.items.first { if case .needsYou(_, _, _, _, false) = $0 { true } else { false } })
        return (room, item)
    }

    private var key: TurnKey {
        TurnKey(sessionID: "w", end: fixture.now.addingTimeInterval(-40))
    }

    /// Around the message, and the window's width: wide enough for a question's capsules and Submit on one row.
    private static let padding: CGFloat = 12
    private static let width: CGFloat = 600

    /// The message over the field, as the chat panel shows them, the message on the field's top edge while `shown`
    /// says so; the window's keys answering into `keys`.
    private func panel(_ room: ControlRoomController, _ item: FeedItem, keys: Keys = Keys(), shown: Shown = Shown()) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ShownMessage(room: room, item: item, shown: shown)
                .padding(Self.padding)
            ControlRoomComposer(controller: room)
        }
        .background(ControlRoomWindowKeys { keys.taken.append($0); return true })
        .frame(width: size.width, height: size.height)
    }

    private final class Keys {
        var taken: [ControlRoomWindowKey] = []
    }

    /// Whether the message shows: as a lazy feed makes a row again on scrolling back or on coming back to its feed.
    @Observable
    final class Shown {
        var isShown = true
    }

    /// The message while `shown` says so.
    private struct ShownMessage: View {
        let room: ControlRoomController
        let item: FeedItem
        let shown: Shown

        var body: some View {
            if shown.isShown {
                ControlRoomMessage(row: .item(item), controller: room, chats: [:], showsChat: true)
            }
        }
    }

    /// "Other"'s line alone, holding what it is given.
    @Observable
    final class OtherLineText {
        var text = ""
        var takesFocus = false
        var focused = 0
    }

    private struct OtherLineHost: View {
        let typed: OtherLineText

        var body: some View {
            ControlRoomOtherLine(text: typed.text, isEnabled: true, takesFocus: typed.takesFocus,
                                 onFocused: { typed.focused += 1; typed.takesFocus = false },
                                 onChange: { typed.text = $0 }, onSubmit: {})
        }
    }

    /// The submits a hand-made message asked for.
    private final class Submits {
        var count = 0
    }

    private var size: CGSize {
        CGSize(width: Self.width, height: 520)
    }

    /// The lunch question's capsules as drawn unmarked: its options, then "Other…".
    private var lunchCapsules: [NeedsYouOption] {
        NeedsYouQuestion(Screens.lunchAsked).options + [NeedsYouOption(number: 3, label: ControlRoomText.otherOption, detail: nil)]
    }

    /// Where the message's last row is in `panel` (accessibility trees are not built in the test host): the centers of
    /// its capsules (`options`, unmarked, in order) and of Submit at its trailing edge, in the content's points from its
    /// top left; from the field's place, the composer's measures and the views' own sizes.
    private func lastRow(_ options: [NeedsYouOption], field: NSView, in window: NSWindow) throws -> (capsules: [CGPoint], submit: CGPoint) {
        let composerTop = try ControlRoomComposerViewTests.fieldTop(field, in: window) - ControlRoomComposerMetrics.outerTop
            - ControlRoomComposerMetrics.innerVertical - (ControlRoomComposerMetrics.buttonSize.height - ControlRoomComposerText.lineHeight) / 2
        let sizes = options.map { ControlRoomHosting.size(of: ControlRoomOptionCapsule(option: $0, answered: false)) }
        let submit = ControlRoomHosting.size(of: ControlRoomSubmitButton(isEnabled: false) {})
        let height = (sizes.map(\.height) + [submit.height]).max() ?? 0
        let y = composerTop - Self.padding - height / 2
        var x = Self.padding
        var capsules: [CGPoint] = []
        for size in sizes {
            capsules.append(CGPoint(x: x + size.width / 2, y: y))
            x += size.width + 6
        }
        let limit = ControlRoomSideLayout.limit(for: Self.width - 2 * Self.padding)
        return (capsules, CGPoint(x: Self.padding + limit - submit.width / 2, y: y))
    }

    // MARK: Clicks

    @Test func aClickOnACapsuleMarksItKeepsTheKeyboardAndSubmitSends() async throws {
        let terminal = FakeChatTerminal()
        let (room, item) = try await make(
            tool: "AskUserQuestion", call: .questions([Screens.lunchAsked]), screens: [Screens.lunch, Screens.empty], terminal: terminal
        )
        let key = key
        try await ControlRoomGridViewsTests.show(panel(room, item), size: size) { window in
            await ControlRoomGridViewsTests.expectSoon { ControlRoomComposerViewTests.field(in: window) != nil }
            let field = try #require(ControlRoomComposerViewTests.field(in: window))
            window.makeFirstResponder(field)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            let row = try lastRow(lunchCapsules, field: field, in: window)
            // Submit is there from the start, off until a mark.
            try await ControlRoomComposerViewTests.realClick(at: row.submit, in: window)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(terminal.calls.isEmpty)

            try await ControlRoomComposerViewTests.realClick(at: row.capsules[1], in: window)
            await ControlRoomGridViewsTests.expectSoon("a click did not mark it") { room.quickAnswer(for: key).marks.chosen == [[2]] }
            // The keyboard stays in the field, and nothing was typed into the chat.
            #expect(window.firstResponder === field)
            #expect(terminal.calls.isEmpty)

            // Submit turns blue as the mark is drawn, around where it is clicked (its word is white).
            await ControlRoomGridViewsTests.expectSoon("Submit did not turn blue where it is clicked") {
                guard let rep = try? ControlRoomComposerViewTests.snapshot(window) else { return false }
                let scale = window.backingScaleFactor
                return stride(from: row.submit.x - 24, through: row.submit.x + 24, by: 2).contains { x in
                    guard let color = rep.colorAt(x: Int(x * scale), y: Int(row.submit.y * scale))?.usingColorSpace(.sRGB) else { return false }
                    return color.blueComponent > color.redComponent + 0.3
                }
            }
            try await ControlRoomComposerViewTests.realClick(at: row.submit, in: window)
            await ControlRoomGridViewsTests.expectSoon("Submit did not send") { terminal.keyPresses == [["2"]] }
            #expect(window.firstResponder === field)
            await room.settle()
        }
    }

    @Test func markingOtherOpensItsLineWithTheKeyboard() async throws {
        let terminal = FakeChatTerminal()
        let (room, item) = try await make(
            tool: "AskUserQuestion", call: .questions([Screens.lunchAsked]),
            screens: [Screens.lunch, Screens.lunchOtherTyped, Screens.lunchOtherTyped, Screens.empty], terminal: terminal
        )
        let key = key
        let keys = Keys()
        let shown = Shown()
        try await ControlRoomGridViewsTests.show(panel(room, item, keys: keys, shown: shown), size: size) { window in
            await ControlRoomGridViewsTests.expectSoon { ControlRoomComposerViewTests.field(in: window) != nil }
            let field = try #require(ControlRoomComposerViewTests.field(in: window))
            let content = try #require(window.contentView)
            #expect(ControlRoomGridViewsTests.views(NSTextField.self, in: content).isEmpty)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            // "Other" is the last option, numbered after the question's own.
            let row = try lastRow(lunchCapsules, field: field, in: window)
            try await ControlRoomComposerViewTests.realClick(at: row.capsules[2], in: window)
            await ControlRoomGridViewsTests.expectSoon("Other did not mark") { room.quickAnswer(for: key).marks.chosen == [[3]] }
            // Its line shows under the options and takes the keyboard.
            await ControlRoomGridViewsTests.expectSoon("the line did not take the keyboard") {
                guard let editor = ControlRoomGridViewsTests.views(NSTextField.self, in: content).first?.currentEditor() else { return false }
                return window.firstResponder === editor
            }
            let line = try #require(ControlRoomGridViewsTests.views(NSTextField.self, in: content).first)
            let editor = try #require(line.currentEditor() as? NSTextView)
            editor.insertText("Pasta", replacementRange: editor.selectedRange())
            await ControlRoomGridViewsTests.expectSoon { room.quickAnswer(for: key).marks.other[0] == "Pasta" }
            // The window's keys still work there, and type nothing.
            ControlRoomGridViewsTests.press("z", characters: "Ω", modifiers: .option, keyCode: UInt16(kVK_ANSI_Z), in: window)
            #expect(keys.taken == [.zoom])
            #expect(editor.string == "Pasta")
            // Submit follows the line, at its trailing edge, blue once the line has words: found by its blue, up from the
            // message's foot. (Return in the line submits too, which the test host, never the active app, cannot press.)
            let composerTop = try ControlRoomComposerViewTests.fieldTop(field, in: window) - ControlRoomComposerMetrics.outerTop
                - ControlRoomComposerMetrics.innerVertical - (ControlRoomComposerMetrics.buttonSize.height - ControlRoomComposerText.lineHeight) / 2
            let x = Self.padding + ControlRoomSideLayout.limit(for: Self.width - 2 * Self.padding) - 6
            var submitBottom: CGFloat?
            await ControlRoomGridViewsTests.expectSoon("Submit after the line did not turn blue") {
                guard let rep = try? ControlRoomComposerViewTests.snapshot(window) else { return false }
                let scale = window.backingScaleFactor
                submitBottom = stride(from: composerTop - Self.padding, to: composerTop - 80, by: -1).first { y in
                    guard let color = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) else { return false }
                    return color.blueComponent > color.redComponent + 0.3
                }
                return submitBottom != nil
            }
            try await ControlRoomComposerViewTests.realClick(at: CGPoint(x: x - 10, y: try #require(submitBottom) - 6), in: window)
            await ControlRoomGridViewsTests.expectSoon("Submit did not send") { terminal.pastes == ["Pasta"] }
            #expect(terminal.keyPresses == [["3"]])
            await room.settle()
            #expect(terminal.enters == ["%101"])

            // Made again (a lazy feed scrolled back, the feed shown again), the line leaves the keyboard where it is.
            window.makeFirstResponder(field)
            shown.isShown = false
            await ControlRoomGridViewsTests.expectSoon { ControlRoomGridViewsTests.views(NSTextField.self, in: content).isEmpty }
            shown.isShown = true
            await ControlRoomGridViewsTests.expectSoon { !ControlRoomGridViewsTests.views(NSTextField.self, in: content).isEmpty }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(window.firstResponder === field, "the line took the keyboard as it showed again")
        }
    }

    /// What "Other"'s line holds goes to the agent as written: no smart quotes or dashes, no text replacement or
    /// spelling correction, as in the composer's field.
    @Test func theOtherLineKeepsWhatIsTyped() async throws {
        let typed = OtherLineText()
        let view = VStack {
            Spacer(minLength: 0)
            OtherLineHost(typed: typed)
                .padding(Self.padding)
        }
        .frame(width: Self.width, height: 120)
        try await ControlRoomGridViewsTests.show(view, size: CGSize(width: Self.width, height: 120)) { window in
            let content = try #require(window.contentView)
            await ControlRoomGridViewsTests.expectSoon { !ControlRoomGridViewsTests.views(NSTextField.self, in: content).isEmpty }
            // Asked to take the keyboard once it shows, as a click on Other asks.
            typed.takesFocus = true
            await ControlRoomGridViewsTests.expectSoon("the line did not take the keyboard") {
                guard let editor = ControlRoomGridViewsTests.views(NSTextField.self, in: content).first?.currentEditor() else { return false }
                return window.firstResponder === editor
            }
            #expect(typed.focused == 1)
            let line = try #require(ControlRoomGridViewsTests.views(NSTextField.self, in: content).first)
            let editor = try #require(line.currentEditor() as? NSTextView)
            #expect(!editor.isAutomaticQuoteSubstitutionEnabled)
            #expect(!editor.isAutomaticDashSubstitutionEnabled)
            #expect(!editor.isAutomaticTextReplacementEnabled)
            #expect(!editor.isAutomaticSpellingCorrectionEnabled)
            // Typed a character at a time, as keys reach it.
            let words = "say \"hi\" -- it's teh end "
            for character in words {
                editor.insertText(String(character), replacementRange: editor.selectedRange())
            }
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(editor.string == words)
            #expect(typed.text == words)
        }
    }

    @Test func aFailedAnswerShowsItsLineAndTheLinkOpensTheChat() async throws {
        let opened = Opened()
        // The line, then the link, at the window's foot.
        let view = VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            ControlRoomAnswerFailed { opened.count += 1 }
                .padding(Self.padding)
        }
        .frame(width: Self.width, height: 200, alignment: .bottomLeading)
        try await ControlRoomGridViewsTests.show(view, size: CGSize(width: Self.width, height: 200)) { window in
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            let content = try #require(window.contentView)
            let line = ControlRoomHosting.size(of: Text(ControlRoomText.answerFailed).font(.subheadline))
            let link = ControlRoomHosting.size(of: ControlRoomTerminalLink {})
            let height = max(line.height, link.height)
            let point = CGPoint(x: Self.padding + line.width + 6 + link.width / 2, y: content.bounds.height - Self.padding - height / 2)
            try await ControlRoomComposerViewTests.realClick(at: point, in: window)
            await ControlRoomGridViewsTests.expectSoon("the link did nothing") { opened.count == 1 }
        }
        // A message whose answer failed shows the line: taller by it than one whose answer did not fail.
        var failed = QuickAnswer()
        failed.marks.toggle(question: 0, option: 1, allowsSeveral: false)
        func height(_ state: QuickAnswer) -> CGFloat {
            ControlRoomHosting.height(of: ControlRoomNeedsYou(
                request: "AskUserQuestion", words: nil, call: .questions([Screens.lunchAsked]), answered: false,
                answering: ControlRoomAnswering(offer: .questions([Screens.lunchAsked]), state: state)
            ).frame(width: 500))
        }
        let marked = height(failed)
        failed.failed = true
        #expect(height(failed) > marked + 10)

        // The feed's link shows the chat as Open does.
        let ids = Opened()
        let (room, item) = try await make(
            tool: "WebFetch", call: .command("unused"), screens: [Screens.empty], terminal: FakeChatTerminal(), opened: ids
        )
        #expect(room.quickAnswerOffer(for: item) == .terminal)
        ControlRoomAnswering(room, item: item, key: key).openTerminal()
        #expect(ids.ids == ["w"])
    }

    @Test func submitTakesNoClickUntilTheMarksAreComplete() async throws {
        let menu = PermissionMenu(yes: 1, alwaysRule: nil, always: nil, no: 2)
        var marked = QuickAnswer()
        marked.permission = .yes
        for (state, expected) in [(QuickAnswer(), 0), (marked, 1)] {
            let submits = Submits()
            let answering = ControlRoomAnswering(offer: .permission(menu), state: state, submit: { submits.count += 1 })
            let view = VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                ControlRoomPermissionAnswer(menu: menu, answering: answering)
                    .padding(Self.padding)
            }
            .frame(width: Self.width, height: 200, alignment: .bottomLeading)
            try await ControlRoomGridViewsTests.show(view, size: CGSize(width: Self.width, height: 200)) { window in
                await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
                let content = try #require(window.contentView)
                let submit = ControlRoomHosting.size(of: ControlRoomSubmitButton(isEnabled: false) {})
                let capsule = ControlRoomHosting.size(of: ControlRoomOptionCapsule(option: PermissionCapsule.capsules(menu)[0].option, answered: false))
                let height = max(submit.height, capsule.height)
                let point = CGPoint(x: Self.width - Self.padding - submit.width / 2, y: content.bounds.height - Self.padding - height / 2)
                try await ControlRoomComposerViewTests.realClick(at: point, in: window)
                await ControlRoomHosting.poll(timeout: .milliseconds(300)) { submits.count > 0 }
                #expect(submits.count == expected, "marked: \(state.permission != nil)")
            }
        }
    }

    // MARK: Look

    @Test func aMarkedCapsuleIsBlueWithACheck() throws {
        let option = NeedsYouOption(number: 1, label: "Yes", detail: nil)
        let plainSize = ControlRoomHosting.size(of: ControlRoomOptionCapsule(option: option, answered: false))
        let markedSize = ControlRoomHosting.size(of: ControlRoomOptionCapsule(option: option, answered: false, isMarked: true))
        // The check goes before its text.
        #expect(markedSize.width > plainSize.width + 8)
        #expect(markedSize.height == plainSize.height)
        for dark in [true, false] {
            let marked = try #require(ControlRoomPixels(
                ControlRoomOptionCapsule(option: option, answered: false, isMarked: true), width: markedSize.width, dark: dark
            ))
            let plain = try #require(ControlRoomPixels(ControlRoomOptionCapsule(option: option, answered: false), width: plainSize.width, dark: dark))
            // Its line is the system blue; an unmarked capsule's is not.
            #expect(marked.matches(.blue, at: CGPoint(x: 0.5, y: marked.size.height / 2)))
            #expect(!plain.matches(.blue, at: CGPoint(x: 0.5, y: plain.size.height / 2)))
            // Submit is blue once it can send, gray before.
            let submit = ControlRoomHosting.size(of: ControlRoomSubmitButton(isEnabled: true) {})
            let on = try #require(ControlRoomPixels(ControlRoomSubmitButton(isEnabled: true) {}, width: submit.width, dark: dark))
            let off = try #require(ControlRoomPixels(ControlRoomSubmitButton(isEnabled: false) {}, width: submit.width, dark: dark))
            #expect(on.matches(.blue, at: CGPoint(x: 4, y: on.size.height / 2)))
            #expect(!off.matches(.blue, at: CGPoint(x: 4, y: off.size.height / 2)))
        }
    }

    @Test func readOnlyOptionsAreFaded() throws {
        /// The most opaque point the view draws.
        func ink(_ view: some View) throws -> Double {
            let pixels = try #require(ControlRoomPixels(view, width: ControlRoomHosting.size(of: view).width, dark: true))
            var most = 0.0
            for x in stride(from: 0, to: pixels.size.width, by: 0.5) {
                for y in stride(from: 0, to: pixels.size.height, by: 0.5) {
                    most = max(most, pixels.alpha(at: CGPoint(x: x, y: y)))
                }
            }
            return most
        }
        // Drawn at 40 %, as 0K's faded capsules.
        let option = NeedsYouOption(number: 1, label: "Noodles", detail: nil)
        let plain = try ink(ControlRoomOptionCapsule(option: option, answered: false))
        #expect(plain > 0.8)
        #expect(try (0.35...0.45).contains(ink(ControlRoomOptionCapsule(option: option, answered: false).modifier(ControlRoomReadOnly())) / plain))
        #expect(try (0.35...0.45).contains(ink(ControlRoomReadOnlyPermission()) / plain))
        // Outside tmux a permission's choices have no digits: its menu cannot be read there.
        #expect(NeedsYouOption(number: 0, label: "Yes", detail: nil, isNumbered: false).capsule == "Yes")
        #expect(ControlRoomText.permissionAlways(rule: nil) == "Always")
        #expect(ControlRoomText.permissionAlways(rule: "git push *") == "Always: git push *")
        // A rule is screen text: a direction override or another invisible format mark in it is not drawn.
        #expect(ControlRoomText.permissionAlways(rule: "echo a\u{202E}b\u{200B}c *") == "Always: echo abc *")
        #expect(ControlRoomText.permissionAutoMode == "Yes + auto mode")

        // A message adds them under its bubble, or the link where nothing can be marked; nothing while its menu is read.
        func height(_ offer: QuickAnswerOffer?) -> CGFloat {
            ControlRoomHosting.height(of: ControlRoomNeedsYou(
                request: "Bash · Build the app", words: nil, call: .command("npm run build"), answered: false,
                answering: offer.map { ControlRoomAnswering(offer: $0) }
            ).frame(width: 500))
        }
        #expect(height(.readOnly(isPermission: true)) > height(nil) + 10)
        #expect(height(.terminal) > height(nil) + 10)
        #expect(height(.reading) == height(nil))
        #expect(height(.none) == height(nil))
        let menu = PermissionMenu(yes: 1, alwaysRule: "npm run build *", always: 2, no: 3)
        #expect(height(.permission(menu)) > height(nil) + 10)
    }

    // MARK: For a look

    /// `WORKDECK_CONTROL_ROOM_RENDER=<folder>`: 0K's panels 3–6 as drawn here, dark and light, for a look against the
    /// canvas.
    @Test(.enabled(if: ControlRoomHosting.renderFolder != nil))
    func renderQuickAnswersForALook() async throws {
        let folder = try #require(ControlRoomHosting.renderFolder)
        let menu = PermissionMenu(yes: 1, alwaysRule: "npm run migrate *", always: 2, no: 3)
        var yes = QuickAnswer()
        yes.permission = .yes
        let variants = AskedQuestion(header: nil, question: "Which variants go into the test?", options: [
            AskedOption(label: "Big headline", detail: "The headline at 72 points."), AskedOption(label: "Product shot", detail: nil),
            AskedOption(label: "Video", detail: nil),
        ], allowsSeveral: true)
        let ship = AskedQuestion(header: nil, question: "Ship it today?", options: [
            AskedOption(label: "Yes", detail: nil), AskedOption(label: "No", detail: nil),
        ], allowsSeveral: false)
        var two = QuickAnswer()
        two.marks.toggle(question: 0, option: 1, allowsSeveral: true)
        two.marks.toggle(question: 0, option: 2, allowsSeveral: true)
        two.marks.toggle(question: 1, option: 1, allowsSeveral: false)
        var other = QuickAnswer()
        other.marks.toggle(question: 0, option: 3, allowsSeveral: false)
        other.marks.other[0] = "Ship on Monday"
        var sending = two
        sending.isSending = true
        var failed = yes
        failed.failed = true
        let words = AgentWords(text: "The model and the migration are ready. May I run npm run migrate now?")
        let request = "Bash · Run the migration"
        let migrate = PendingCall.command("npm run migrate")
        let questions = PendingCall.questions([variants, ship])
        let line = { (tag: ControlRoomTag) in ControlRoomMessageLine(place: ControlRoomPlace(project: "api-server", title: nil), tag: tag, time: "20:11") }
        let view = ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ControlRoomMessageHeader(line: line(.needsYou))
                ControlRoomNeedsYou(request: request, words: words, call: migrate, answered: false,
                                    answering: ControlRoomAnswering(offer: .permission(menu), state: yes))
                ControlRoomNeedsYou(request: "AskUserQuestion", words: AgentWords(text: "Both variants are built. Two questions before I ship."),
                                    call: questions, answered: false, answering: ControlRoomAnswering(offer: .questions([variants, ship]), state: two))
                ControlRoomNeedsYou(request: "AskUserQuestion", words: nil, call: .questions([ship]), answered: false,
                                    answering: ControlRoomAnswering(offer: .questions([ship]), state: other))
                ControlRoomNeedsYou(request: "AskUserQuestion", words: nil, call: questions, answered: false,
                                    answering: ControlRoomAnswering(offer: .questions([variants, ship]), state: sending))
                ControlRoomMessageHeader(line: line(.answered))
                ControlRoomNeedsYou(request: request, words: words, call: migrate, answered: true,
                                    answering: ControlRoomAnswering(offer: .none, answeredPermission: AnsweredPermission(menu: menu, choice: .no)))
                ControlRoomNeedsYou(request: request, words: words, call: migrate, answered: false,
                                    answering: ControlRoomAnswering(offer: .readOnly(isPermission: true)))
                ControlRoomNeedsYou(request: request, words: words, call: migrate, answered: false,
                                    answering: ControlRoomAnswering(offer: .permission(menu), state: failed))
                ControlRoomNeedsYou(request: request, words: words, call: migrate, answered: false,
                                    answering: ControlRoomAnswering(offer: .terminal))
            }
            .padding(16)
            .frame(width: ControlRoomWindow.feedWidth, alignment: .leading)
        }
        for dark in [true, false] {
            try await ControlRoomHosting.render(
                view, size: CGSize(width: ControlRoomWindow.feedWidth, height: 1500), dark: dark,
                to: folder.appending(path: "quick-answers-\(dark ? "dark" : "light").png")
            )
        }
    }
}
