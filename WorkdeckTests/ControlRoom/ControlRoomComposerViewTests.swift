import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Workdeck

/// The composer as drawn (control room part 3 spec §3, artboards 0 and 0K), in windows far off every screen that report
/// themselves key without the app being active: its states, its height, its keys, and the window's shortcuts while it
/// has the keyboard. One test at a time: they drive keys, clicks and input methods, and a press held in one window must
/// not meet another test's click.
@MainActor
@Suite(.serialized)
struct ControlRoomComposerViewTests {
    let fixture = ControlRoomFixture()

    /// The fixture's controller over chats in the project Workdeck, opened; those `inTmux` run in Workdeck's tmux under
    /// their own names.
    private func make(_ chats: [(id: String, status: SessionStatus, inTmux: Bool)]) async -> ControlRoomController {
        fixture.lists.claude = chats.enumerated().map { index, chat in
            let time = fixture.now.addingTimeInterval(-Double(index) * 60)
            return ClaudeSession(id: chat.id, cwd: "/p/Workdeck", status: chat.status, since: time, lastEventAt: time)
        }
        fixture.tmux.names = Dictionary(uniqueKeysWithValues: chats.filter(\.inTmux).map { ($0.id, $0.id) })
        let room = fixture.makeController()
        room.isOpen = true
        await room.settle()
        return room
    }

    static func field(in window: NSWindow) -> ControlRoomComposerText.Field? {
        window.contentView.flatMap { ControlRoomGridViewsTests.views(ControlRoomComposerText.Field.self, in: $0).first }
    }

    /// The window's content as drawn now.
    static func snapshot(_ window: NSWindow) throws -> NSBitmapImageRep {
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        let rep = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: rep)
        return rep
    }

    /// The share of points in `rect` (the content's points, top-left origin) whose color differs between `a` and `b`.
    static func changed(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, in rect: CGRect, scale: CGFloat) -> Double {
        var differing = 0
        var total = 0
        for y in stride(from: rect.minY, to: rect.maxY, by: 4) {
            for x in stride(from: rect.minX, to: rect.maxX, by: 4) {
                total += 1
                guard let first = a.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB),
                      let second = b.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) else { continue }
                let delta = max(abs(first.redComponent - second.redComponent), abs(first.greenComponent - second.greenComponent),
                                abs(first.blueComponent - second.blueComponent))
                if delta > 0.04 { differing += 1 }
            }
        }
        return total == 0 ? 0 : Double(differing) / Double(total)
    }

    /// The field's top edge in the content's points from the content's top.
    static func fieldTop(_ field: NSView, in window: NSWindow) throws -> CGFloat {
        let content = try #require(window.contentView)
        let frame = field.convert(field.bounds, to: content)
        return content.isFlipped ? frame.minY : content.bounds.height - frame.maxY
    }

    /// Whether `↑` is drawn in the system blue: beside its arrow, 22 pt from the trailing edge and 25 pt from the top of a
    /// one-line composer.
    static func sendIsBlue(_ room: ControlRoomController) -> Bool {
        guard let pixels = ControlRoomPixels(ControlRoomComposer(controller: room), width: ControlRoomWindow.feedWidth, dark: true) else {
            return false
        }
        return pixels.matches(.blue, at: CGPoint(x: ControlRoomWindow.feedWidth - 22, y: 25))
    }

    /// `isARepeat`: the key is held, and this is its auto-repeat.
    private static func press(
        _ code: Int, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], isARepeat: Bool = false, in window: NSWindow
    ) {
        ControlRoomGridViewsTests.press(
            characters, characters: characters, modifiers: modifiers, keyCode: UInt16(code), isARepeat: isARepeat, in: window
        )
    }

    /// The share of pixels in `rect` (the content's points, top-left origin) whose color differs between `a` and `b`,
    /// every pixel counted: for text, whose strokes a coarse sample misses.
    static func inkChanged(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, in rect: CGRect, scale: CGFloat) -> Double {
        var differing = 0
        var total = 0
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                total += 1
                guard let first = a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      let second = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let delta = max(abs(first.redComponent - second.redComponent), abs(first.greenComponent - second.greenComponent),
                                abs(first.blueComponent - second.blueComponent))
                if delta > 0.1 { differing += 1 }
            }
        }
        return total == 0 ? 0 : Double(differing) / Double(total)
    }

    /// A click at `point` (the content's points, top-left origin) as AppKit gives it to an active app's window: the view
    /// under it becomes first responder when it accepts that, then the press, a pause in which the views update, and the
    /// release. Synchronous: SwiftUI drops a click in one window while a button of another is held down, which one
    /// pointer cannot do but two tests can, when the pause gives the main actor to a test that clicks.
    static func realClick(at point: CGPoint, in window: NSWindow) throws {
        let content = try #require(window.contentView)
        let frame = try #require(content.superview)
        let local = CGPoint(x: point.x, y: content.isFlipped ? point.y : content.bounds.height - point.y)
        let location = content.convert(local, to: nil)
        if let hit = frame.hitTest(frame.convert(location, from: nil)), hit.acceptsFirstResponder {
            window.makeFirstResponder(hit)
        }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            ))
            // Taken from the event queue first, as a user's is: AppKit ends the gestures under way two seconds after the
            // last release it saw there, and a press it did not see there does not stop that.
            NSApp.postEvent(event, atStart: true)
            window.sendEvent(try #require(NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: .now, inMode: .default, dequeue: true)))
            if type == .leftMouseDown {
                ControlRoomHosting.spin(0.15)
            }
        }
    }

    /// `↑` of a one-line composer at the window's bottom, sent to the window as AppKit delivers it to an
    /// inactive app's window: nothing else becomes first responder.
    private static func clickSend(in window: NSWindow) {
        guard let content = window.contentView else { return }
        let fromBottom = ControlRoomComposerMetrics.outerBottom + ControlRoomComposerMetrics.innerVertical
            + ControlRoomComposerMetrics.buttonSize.height / 2
        let x = content.bounds.width - ControlRoomComposerMetrics.outerSides - ControlRoomComposerMetrics.innerTrailing
            - ControlRoomComposerMetrics.buttonSize.width / 2
        let point = CGPoint(x: x, y: content.isFlipped ? content.bounds.height - fromBottom : fromBottom)
        let location = content.convert(point, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            ) else { continue }
            window.sendEvent(event)
        }
    }

    private static func type(_ text: String, into field: NSTextView) {
        field.insertText(text, replacementRange: field.selectedRange())
    }

    /// Two seconds after a release taken from the event queue AppKit ends every gesture under way, unless a press came from
    /// the queue meanwhile. Another test's drag leaves such a release (`ControlRoomRowDragTests.send`); a click held as that
    /// time ends still counts.
    @Test func aRealClickOutlivesAnotherTestsRelease() async throws {
        var clicks = 0
        let view = Button { clicks += 1 } label: { Color.gray.frame(width: 100, height: 100) }.buttonStyle(.plain)
        try await ControlRoomGridViewsTests.show(view, size: CGSize(width: 100, height: 100)) { window in
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            let other = OffscreenWindow(
                contentRect: CGRect(x: -21_000, y: -21_000, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false
            )
            other.isReleasedWhenClosed = false
            other.orderFrontRegardless()
            defer { other.close() }
            // An earlier release's time runs out first: another one does not begin it anew.
            ControlRoomHosting.spin(2.1)
            let point = CGPoint(x: 50, y: 50)
            ControlRoomRowDragTests.send([ControlRoomRowDragTests.event(.leftMouseDown, point, other), ControlRoomRowDragTests.event(.leftMouseUp, point, other)], to: other)
            ControlRoomHosting.spin(1.92)
            try Self.realClick(at: CGPoint(x: 50, y: 60), in: window)
            await ControlRoomGridViewsTests.expectSoon("the click was lost") { clicks == 1 }
        }
    }

    // MARK: Look

    @Test func theFieldGrowsToAboutFiveLinesThenScrolls() async {
        let room = await make([("a", .idle, true)])
        room.filter.chat = "a"
        var heights: [CGFloat] = []
        for lines in [1, 2, 3, 4, 5, 6, 9] {
            let text = (1...lines).map { "line \($0)" }.joined(separator: "\n")
            room.composer.edit(text, caret: 0, in: .chat("a"))
            heights.append(await ControlRoomHosting.fittingHeight(ControlRoomComposer(controller: room), width: ControlRoomWindow.feedWidth))
        }
        // One line is artboard 0's pill, 34 pt, with 8 pt over it and 10 pt under it.
        #expect(abs(heights[0] - 52) <= 2, "one line is \(heights[0]) tall")
        for index in 1..<5 {
            #expect(heights[index] > heights[index - 1], "line \(index + 1) did not grow the field: \(heights)")
        }
        // Past about five lines it scrolls.
        #expect(heights[5] == heights[4] && heights[6] == heights[4], "\(heights)")
        // A long line wraps into lines that count the same.
        room.composer.edit(String(repeating: "word ", count: 200), caret: 0, in: .chat("a"))
        #expect(await ControlRoomHosting.fittingHeight(ControlRoomComposer(controller: room), width: ControlRoomWindow.feedWidth) == heights[4])
        // A large paste is measured as far as five lines go, not laid out whole on every key.
        let width: CGFloat = 270
        let words = String(repeating: "word ", count: 200_000)
        let lines = String(repeating: "line\n", count: 200_000)
        #expect(ControlRoomComposerText.measured(words, width: width).count == ControlRoomComposerText.measuredLimit)
        #expect(ControlRoomComposerText.measured(lines, width: width) == String(repeating: "line\n", count: 5) + "line")
        #expect(ControlRoomComposerText.measured("short\ntext", width: width) == "short\ntext")
        let five = ControlRoomComposerText.height(of: "1\n2\n3\n4\n5", width: width)
        #expect(ControlRoomComposerText.height(of: words, width: width) == five)
        #expect(ControlRoomComposerText.height(of: lines, width: width) == five)
        // No glyph width is assumed: narrow glyphs still fill five lines, and characters with no width stay on one,
        // however many are pasted.
        let one = ControlRoomComposerText.height(of: "1", width: width)
        #expect(ControlRoomComposerText.height(of: String(repeating: "i.", count: 100_000), width: width) == five)
        #expect(ControlRoomComposerText.height(of: String(repeating: "\u{200B}", count: 100_000), width: width) == one)
    }

    @Test func theFieldSaysWhyAChatCannotBeWrittenTo() async throws {
        let room = await make([("idle", .idle, true), ("waiting", .waiting, true), ("outside", .idle, false)])
        room.composer.edit("a draft", caret: 7, in: .chat("waiting"))
        room.composer.edit("my words", caret: 8, in: .chat("idle"))
        let view = ControlRoomComposer(controller: room).frame(width: ControlRoomWindow.feedWidth, height: 300, alignment: .bottom)
        try await ControlRoomGridViewsTests.show(view, size: CGSize(width: ControlRoomWindow.feedWidth, height: 300)) { window in
            let states: [(feed: String?, editable: Bool, text: String, placeholder: String)] = [
                ("idle", true, "my words", "Message this chat…"),
                // Disabled, it shows its reason and keeps its draft aside.
                ("waiting", false, "", "Answer the question above first"),
                ("outside", false, "", "Not in Workdeck's tmux"),
                ("gone", false, "", "This chat ended"),
                (nil, true, "", "Message @all, or @chat…"),
            ]
            for state in states {
                room.filter.chat = state.feed
                await ControlRoomGridViewsTests.expectSoon("\(state.feed ?? "Everyone") did not show") {
                    Self.field(in: window)?.accessibilityPlaceholderValue() == state.placeholder
                }
                let field = try #require(Self.field(in: window))
                #expect(field.isEditable == state.editable, "\(state.feed ?? "Everyone")")
                #expect(field.string == state.text, "\(state.feed ?? "Everyone")")
                // ↑ is blue only while it sends: Everyone needs an address first.
                #expect(Self.sendIsBlue(room) == (state.feed == "idle"), "\(state.feed ?? "Everyone")")
            }
            #expect(room.composer.text(in: .chat("waiting")) == "a draft")
            // Never the keyboard on its own: the feed changing leaves it where it was.
            #expect(window.firstResponder !== Self.field(in: window))
        }
    }

    @Test func thePickerShowsAboveTheField() async throws {
        let room = await make([("review", .idle, true), ("migrate", .waiting, true)])
        let height: CGFloat = 400
        let view = ControlRoomComposer(controller: room).frame(width: ControlRoomWindow.feedWidth, height: height, alignment: .bottom)
        try await ControlRoomGridViewsTests.show(view, size: CGSize(width: ControlRoomWindow.feedWidth, height: height)) { window in
            await ControlRoomGridViewsTests.expectSoon { Self.field(in: window) != nil }
            let field = try #require(Self.field(in: window))
            let scale = window.backingScaleFactor
            let before = try Self.snapshot(window)
            let top = try Self.fieldTop(field, in: window)
            // Three lines of 40 pt over the pill's top edge, 6 pt over the text.
            let above = CGRect(x: 20, y: top - 6 - 100, width: ControlRoomWindow.feedWidth - 40, height: 90)
            window.makeFirstResponder(field)
            Self.type("@", into: field)
            #expect(room.composer.picker(in: .everyone, caret: 1, chats: room.composerChats) != nil)
            var after = before
            await ControlRoomGridViewsTests.expectSoon("the picker did not show above the field") {
                after = (try? Self.snapshot(window)) ?? before
                return Self.changed(before, after, in: above, scale: scale) > 0.3
            }
            // Over the panel, not under the field.
            #expect(Self.changed(before, after, in: CGRect(x: 20, y: 10, width: 300, height: 40), scale: scale) < 0.05,
                    "the picker reaches the panel's top")
            // Only while the field has the keyboard: a click elsewhere closes it, back in the field it shows again.
            window.makeFirstResponder(nil)
            await ControlRoomGridViewsTests.expectSoon("the picker stayed without the keyboard") {
                ((try? Self.snapshot(window)).map { Self.changed(before, $0, in: above, scale: scale) } ?? 1) < 0.05
            }
            window.makeFirstResponder(field)
            await ControlRoomGridViewsTests.expectSoon("the picker did not come back with the keyboard") {
                ((try? Self.snapshot(window)).map { Self.changed(before, $0, in: above, scale: scale) } ?? 0) > 0.3
            }
            // Esc closes it.
            Self.press(kVK_Escape, "\u{1B}", in: window)
            await ControlRoomGridViewsTests.expectSoon("the picker did not close") {
                ((try? Self.snapshot(window)).map { Self.changed(before, $0, in: above, scale: scale) } ?? 1) < 0.05
            }
        }
    }

    // MARK: Keys

    @Test func enterSendsAndShiftEnterBreaksTheLine() async throws {
        let room = await make([("review", .idle, true)])
        room.filter.chat = "review"
        let view = ControlRoomComposer(controller: room).frame(width: ControlRoomWindow.feedWidth, height: 300, alignment: .bottom)
        try await ControlRoomGridViewsTests.show(view, size: CGSize(width: ControlRoomWindow.feedWidth, height: 300)) { window in
            await ControlRoomGridViewsTests.expectSoon { Self.field(in: window)?.isEditable == true }
            let field = try #require(Self.field(in: window))
            window.makeFirstResponder(field)
            Self.type("Ship it", into: field)
            Self.press(kVK_Return, "\r", .shift, in: window)
            Self.type("today", into: field)
            #expect(field.string == "Ship it\ntoday")
            #expect(room.composer.text(in: .chat("review")) == "Ship it\ntoday")
            #expect(room.sentMessages.isEmpty)
            Self.press(kVK_Return, "\r", in: window)
            #expect(room.sentMessages.map(\.text) == ["Ship it\ntoday"])
            await ControlRoomGridViewsTests.expectSoon("the field was not cleared") { field.string.isEmpty }
            // Nothing to send: Enter types no line break either.
            Self.press(kVK_Return, "\r", in: window)
            #expect(field.string.isEmpty && room.sentMessages.count == 1)
            // A held Return sends once: its repeats send nothing.
            Self.type("Again", into: field)
            Self.press(kVK_Return, "\r", isARepeat: true, in: window)
            #expect(room.sentMessages.count == 1 && field.string == "Again")
            await room.settle()
        }
    }

    @Test func theSendButtonConfirmsACompositionAndSendsItWhole() async throws {
        let room = await make([("review", .idle, true)])
        room.filter.chat = "review"
        let size = CGSize(width: ControlRoomWindow.feedWidth, height: 300)
        let view = ControlRoomComposer(controller: room).frame(width: size.width, height: size.height, alignment: .bottom)
        try await ControlRoomGridViewsTests.show(view, size: size) { window in
            await ControlRoomGridViewsTests.expectSoon { Self.field(in: window)?.accessibilityPlaceholderValue() == "Message this chat…" }
            let field = try #require(Self.field(in: window))
            window.makeFirstResponder(field)
            Self.type("ab", into: field)
            field.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(field.hasMarkedText())
            // ↑ while an input method composes: confirmed first, then the whole text goes.
            Self.clickSend(in: window)
            await ControlRoomGridViewsTests.expectSoon("↑ sent nothing") { !room.sentMessages.isEmpty }
            #expect(room.sentMessages.map(\.text) == ["ab日本"])
            await ControlRoomGridViewsTests.expectSoon("the field was not cleared") { field.string.isEmpty }
            #expect(!field.hasMarkedText())
            #expect(room.composer.text(in: .chat("review")) == "")
            await room.settle()
        }
    }

    @Test func aCancelledCompositionThatReplacedASelectionReachesTheModel() async throws {
        let room = await make([("review", .idle, true)])
        room.filter.chat = "review"
        let size = CGSize(width: ControlRoomWindow.feedWidth, height: 300)
        let view = ControlRoomComposer(controller: room).frame(width: size.width, height: size.height, alignment: .bottom)
        try await ControlRoomGridViewsTests.show(view, size: size) { window in
            await ControlRoomGridViewsTests.expectSoon { Self.field(in: window)?.accessibilityPlaceholderValue() == "Message this chat…" }
            let field = try #require(Self.field(in: window))
            window.makeFirstResponder(field)
            Self.type("ab", into: field)
            let none = NSRange(location: NSNotFound, length: 0)
            // The composition replaces the selected "ab", then the input method cancels it: the field is empty, and no
            // text change is posted.
            field.setSelectedRange(NSRange(location: 0, length: 2))
            field.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
            field.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
            #expect(field.string == "" && !field.hasMarkedText())
            #expect(room.composer.text(in: .chat("review")) == "", "the model kept the text the field no longer has")
            Self.press(kVK_Return, "\r", in: window)
            #expect(room.sentMessages.isEmpty)
        }
    }

    @Test func anotherFeedDropsACompositionWhateverItsDraftOrState() async throws {
        let room = await make([("review", .idle, true), ("docs", .idle, true), ("waiting", .waiting, true)])
        room.composer.edit("ab", caret: 2, in: .chat("review"))
        room.composer.edit("ab", caret: 2, in: .chat("docs"))
        room.filter.chat = "review"
        let size = CGSize(width: ControlRoomWindow.feedWidth, height: 300)
        let view = ControlRoomComposer(controller: room).frame(width: size.width, height: size.height, alignment: .bottom)
        try await ControlRoomGridViewsTests.show(view, size: size) { window in
            await ControlRoomGridViewsTests.expectSoon { Self.field(in: window)?.string == "ab" }
            let field = try #require(Self.field(in: window))
            window.makeFirstResponder(field)
            let none = NSRange(location: NSNotFound, length: 0)
            field.setSelectedRange(NSRange(location: 2, length: 0))
            // A feed whose draft reads the same: the composition goes with the feed it was typed in.
            field.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
            room.filter.chat = "docs"
            await ControlRoomGridViewsTests.expectSoon("the composition stayed in another feed") { !field.hasMarkedText() }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(field.string == "ab")
            #expect(room.composer.text(in: .chat("review")) == "ab")
            #expect(room.composer.text(in: .chat("docs")) == "ab")
            // A feed whose field is off: turning it off confirms nothing into its draft.
            room.filter.chat = "review"
            await ControlRoomGridViewsTests.expectSoon { field.isEditable && field.string == "ab" }
            window.makeFirstResponder(field)
            field.setSelectedRange(NSRange(location: 2, length: 0))
            field.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
            room.filter.chat = "waiting"
            await ControlRoomGridViewsTests.expectSoon { !field.isEditable }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(!field.hasMarkedText() && field.string == "")
            #expect(room.composer.text(in: .chat("waiting")) == "")
            #expect(room.composer.text(in: .chat("review")) == "ab")
        }
    }

    @Test func aCompositionIsContentForThePlaceholderTheHeightAndTheSendButton() async throws {
        let room = await make([("review", .idle, true)])
        room.filter.chat = "review"
        let size = CGSize(width: ControlRoomWindow.feedWidth, height: 300)
        let view = ControlRoomComposer(controller: room).frame(width: size.width, height: size.height, alignment: .bottom)
        try await ControlRoomGridViewsTests.show(view, size: size) { window in
            await ControlRoomGridViewsTests.expectSoon { Self.field(in: window)?.accessibilityPlaceholderValue() == "Message this chat…" }
            let field = try #require(Self.field(in: window))
            let scroll = try #require(field.enclosingScrollView)
            window.makeFirstResponder(field)
            let scale = window.backingScaleFactor
            let top = try Self.fieldTop(field, in: window)
            let before = try Self.snapshot(window)
            let oneLine = scroll.frame.height
            // The placeholder hides: past the composed character, where "Message this chat…" was, nothing is drawn.
            let none = NSRange(location: NSNotFound, length: 0)
            field.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
            let band = CGRect(x: ControlRoomComposerMetrics.outerSides + ControlRoomComposerMetrics.innerLeading + 30, y: top + 2,
                              width: 80, height: 12)
            await ControlRoomGridViewsTests.expectSoon("the placeholder stayed under a composition") {
                ((try? Self.snapshot(window)).map { Self.inkChanged(before, $0, in: band, scale: scale) } ?? 0) > 0.03
            }
            // A composition that wraps grows the field.
            field.setMarkedText(String(repeating: "にほんご", count: 40), selectedRange: NSRange(location: 160, length: 0), replacementRange: none)
            await ControlRoomGridViewsTests.expectSoon("the field did not grow with the composition") { scroll.frame.height > oneLine + 10 }
            // `↑` takes a composition alone: confirmed, then sent.
            field.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(room.composer.text(in: .chat("review")) == "")
            Self.clickSend(in: window)
            await ControlRoomGridViewsTests.expectSoon("↑ did not send a composition alone") { room.sentMessages.map(\.text) == ["日本"] }
            await room.settle()
        }
    }

    @Test func typingAtAllAndASpaceInTheFieldMakesItsChip() async throws {
        let room = await make([("review", .idle, true)])
        let size = CGSize(width: ControlRoomWindow.feedWidth, height: 300)
        let view = ControlRoomComposer(controller: room).frame(width: size.width, height: size.height, alignment: .bottom)
        try await ControlRoomGridViewsTests.show(view, size: size) { window in
            await ControlRoomGridViewsTests.expectSoon { Self.field(in: window)?.accessibilityPlaceholderValue() == "Message @all, or @chat…" }
            let field = try #require(Self.field(in: window))
            window.makeFirstResponder(field)
            // Typed a character at a time, as keys reach the field. After a word, `@all` and a space stay text.
            for character in ["x", " ", "@", "a", "l", "l", " "] {
                Self.type(character, into: field)
            }
            #expect(field.string == "x @all " && room.composer.addresses(in: .everyone).isEmpty)
            // At the start (spaces before it only) the space after `@all` makes the chip: the field, the caret and the
            // model agree.
            field.setSelectedRange(NSRange(location: 0, length: (field.string as NSString).length))
            for character in [" ", "@", "a", "l", "l"] {
                Self.type(character, into: field)
            }
            #expect(field.string == " @all" && room.composer.addresses(in: .everyone).isEmpty)
            Self.type(" ", into: field)
            #expect(room.composer.addresses(in: .everyone) == [.all])
            #expect(field.string == " " && room.composer.text(in: .everyone) == " ")
            #expect(field.selectedRange() == NSRange(location: 1, length: 0))
            Self.type("y", into: field)
            #expect(field.string == " y" && room.composer.text(in: .everyone) == " y")
            #expect(field.selectedRange() == NSRange(location: 2, length: 0))
            #expect(room.composer.addresses(in: .everyone) == [.all])
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            // After the view updates too.
            #expect(field.string == " y" && field.selectedRange() == NSRange(location: 2, length: 0))
        }
    }

    /// Whether the field's layout matches its text: as many glyphs as characters (no ligatures in what these tests
    /// type), and the line laid out from the field's leading edge.
    static func layoutMatchesText(_ field: NSTextView) -> Bool {
        guard let layout = field.layoutManager, let container = field.textContainer, let storage = field.textStorage,
              layout.numberOfGlyphs == storage.length else { return false }
        layout.ensureLayout(for: container)
        return storage.length == 0 || layout.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil).minX == 0
    }

    /// The chip `@all ` makes is made while the text view is still in its own edit (the selection moves before the
    /// edit ends): its layout must still follow the text, so what is typed next shows and the caret sits at the start
    /// once the chip goes.
    @Test func theChipTypedAtAllLeavesTheFieldsLayoutWhole() async throws {
        let room = await make([("review", .idle, true)])
        let size = CGSize(width: ControlRoomWindow.feedWidth, height: 300)
        let view = ControlRoomComposer(controller: room).frame(width: size.width, height: size.height, alignment: .bottom)
        try await ControlRoomGridViewsTests.show(view, size: size) { window in
            await ControlRoomGridViewsTests.expectSoon { Self.field(in: window) != nil }
            let field = try #require(Self.field(in: window))
            window.makeFirstResponder(field)
            for character in ["@", "a", "l", "l", " "] {
                Self.type(character, into: field)
            }
            #expect(room.composer.addresses(in: .everyone) == [.all])
            #expect(Self.layoutMatchesText(field), "the chip left the field's layout behind its text")
            for character in ["h", "i"] {
                Self.type(character, into: field)
            }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(field.string == "hi" && Self.layoutMatchesText(field), "typed text is not laid out")
            // ⌫ twice, then ⌫ at the start takes the chip: the caret at the field's start, laid out there.
            for _ in 0..<3 {
                Self.press(kVK_Delete, "\u{7F}", in: window)
            }
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(room.composer.addresses(in: .everyone).isEmpty && field.string.isEmpty)
            #expect(field.selectedRange() == NSRange(location: 0, length: 0))
            #expect(Self.layoutMatchesText(field))
            Self.type("h", into: field)
            #expect(Self.layoutMatchesText(field), "typing after the chip went is not laid out")
        }
    }

    @Test func aClickOnAPickerLinePicksIt() async throws {
        let room = await make([("review", .idle, true)])
        let height: CGFloat = 400
        let size = CGSize(width: ControlRoomWindow.feedWidth, height: height)
        let view = ControlRoomComposer(controller: room).frame(width: size.width, height: size.height, alignment: .bottom)
        try await ControlRoomGridViewsTests.show(view, size: size) { window in
            await ControlRoomGridViewsTests.expectSoon { Self.field(in: window) != nil }
            let field = try #require(Self.field(in: window))
            window.makeFirstResponder(field)
            Self.type("@", into: field)
            let picker = try #require(room.composerPicker(in: .everyone, caret: 1))
            #expect(picker.entries.map(\.address) == [.all, .chat("review")])
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            // The picker stands on the composer's top edge, 17 pt over a one-line text; its first line is @all.
            let composerTop = try Self.fieldTop(field, in: window) - ControlRoomComposerMetrics.outerTop
                - ControlRoomComposerMetrics.innerVertical - (ControlRoomComposerMetrics.buttonSize.height - ControlRoomComposerText.lineHeight) / 2
            let pickerTop = composerTop - ControlRoomComposerPicker.height(of: picker)
            let first = CGPoint(x: size.width / 2, y: pickerTop + ControlRoomComposerMetrics.pickerPadding + ControlRoomComposerMetrics.pickerRowHeight / 2)
            try Self.realClick(at: first, in: window)
            await ControlRoomGridViewsTests.expectSoon("a click on @all did not pick it") { room.composer.addresses(in: .everyone) == [.all] }
            #expect(field.string == "")
            #expect(window.firstResponder === field)
        }
    }

    // MARK: Other Macs' chats

    private static func there(_ id: String) -> String { MacChatID.make(.mini, id)! }

    /// Everyone's field in Control Room's chat panel, "@" typed, with this Mac's `here` and Mac mini's "c1", in its tmux, and
    /// "c2", in none; `hovered` is under the pointer.
    private func showOthers(
        hovered: String, typing: String = "@", here: [String] = ["review"],
        _ body: (ControlRoomController, ControlRoomGridController, NSWindow, ControlRoomComposerText.Field) async throws -> Void
    ) async throws {
        let link = ManualClock()
        let others = OtherMacs(clock: link)
        let time = fixture.now
        fixture.lists.claude = here.map { ClaudeSession(id: $0, cwd: "/p/Workdeck", status: .idle, since: time, lastEventAt: time) }
        fixture.tmux.names = Dictionary(uniqueKeysWithValues: here.map { ($0, $0) })
        let room = fixture.makeController(otherMacs: others)
        // Its panes are kept empty, so none has a chat before Open.
        let defaults = makeTestDefaults()
        ControlRoomGridStore(defaults: defaults).save(ControlRoomGrid(layout: .twoByOne, slots: [], pinned: [0, 1]))
        let grid = fixture.makeGrid(for: room, defaults: defaults)
        others.onChange = { room.otherMacChanged($0) }
        others.update([SeenMac(id: .mini, name: "mini", fullName: "Mac mini", version: "1.6.0", status: .connected(since: time))])
        room.isOpen = true
        await room.settle()
        link.advance(by: .seconds(1))
        others.receive(.made([.made("c1", title: "Tidy the queue", tmuxSession: "x"), .made("c2", title: "Tidy in an editor")]), from: .mini)
        let size = CGSize(width: ControlRoomWindow.feedWidth, height: 400)
        let view = ControlRoomComposer(controller: room, hoveredOther: hovered)
            .environment(\.controlRoomOpenOther, ControlRoomOpenOther(open: grid.openOtherMacsChat))
            .frame(width: size.width, height: size.height, alignment: .bottom)
        try await ControlRoomGridViewsTests.show(view, size: size) { window in
            await ControlRoomGridViewsTests.expectSoon { Self.field(in: window) != nil }
            let field = try #require(Self.field(in: window))
            window.makeFirstResponder(field)
            Self.type(typing, into: field)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            try await body(room, grid, window, field)
        }
        room.isOpen = false
    }

    /// The middle of the row `fromEnd` rows over the picker's last, where Open is when it shows.
    private static func openPoint(fromEnd: Int, field: NSView, in window: NSWindow) throws -> CGPoint {
        let metrics = ControlRoomComposerMetrics.self
        let composerTop = try fieldTop(field, in: window) - metrics.outerTop - metrics.innerVertical
            - (metrics.buttonSize.height - ControlRoomComposerText.lineHeight) / 2
        let row = metrics.pickerRowHeight + metrics.pickerRowSpacing
        return CGPoint(x: ControlRoomWindow.feedWidth - metrics.outerSides - metrics.pickerPadding - 7 - 22,
                       y: composerTop - metrics.pickerPadding - metrics.pickerRowHeight / 2 - CGFloat(fromEnd) * row)
    }

    /// The chat comes to a pane, which gets the keyboard; what was typed stays, and the picker closes.
    @Test func openShowsAnotherMacsChatInAPane() async throws {
        try await showOthers(hovered: Self.there("c1"), typing: "Ship it @Tid") { room, grid, window, field in
            #expect(grid.grid.slot(of: Self.there("x")) == nil)
            try Self.realClick(at: Self.openPoint(fromEnd: 1, field: field, in: window), in: window)
            await ControlRoomGridViewsTests.expectSoon("Open did not open it") { grid.grid.slot(of: Self.there("x")) != nil }
            #expect(grid.focusRequest != nil && grid.focusRequest == grid.grid.slot(of: Self.there("x")))
            #expect(field.string == "Ship it @Tid" && room.composer.text(in: .everyone) == "Ship it @Tid")
            #expect(room.composer.addresses(in: .everyone).isEmpty && room.composerPicker(in: .everyone, caret: 12) == nil)
        }
    }

    /// Neither the row itself nor the place of the Open it lacks does anything: the picker stays, with the keyboard in the field.
    @Test func aClickOnAnotherMacsRowDoesNothing() async throws {
        try await showOthers(hovered: Self.there("c2")) { room, grid, window, field in
            let end = try Self.openPoint(fromEnd: 0, field: field, in: window)
            let shown = room.composerPicker(in: .everyone, caret: 1)
            for point in [end, CGPoint(x: 80, y: end.y), CGPoint(x: 80, y: try Self.openPoint(fromEnd: 1, field: field, in: window).y)] {
                try Self.realClick(at: point, in: window)
                await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
                #expect(window.firstResponder === field && field.string == "@")
                #expect(room.composerPicker(in: .everyone, caret: 1) == shown && shown?.others.first?.chats.count == 2)
                #expect(grid.grid.onScreen.isEmpty && room.picked == .everyone)
            }
        }
    }

    /// ↓ to this Mac's last of many brings it into view, no further: the other Mac's lie below.
    @Test func theLineReturnPicksStaysInView() async throws {
        try await showOthers(hovered: "", here: (1...9).map { "h\($0)" }) { room, _, window, field in
            for _ in 0..<12 {
                Self.press(kVK_DownArrow, String(UnicodeScalar(NSDownArrowFunctionKey)!), in: window)
            }
            let picker = try #require(room.composerPicker(in: .everyone, caret: 1))
            #expect(picker.highlighted == picker.entries.last?.address && picker.entries.count == 10)
            let metrics = ControlRoomComposerMetrics.self
            let last = 10 * (metrics.pickerRowHeight + metrics.pickerRowSpacing) - metrics.pickerRowSpacing
            let content = try #require(window.contentView)
            await ControlRoomGridViewsTests.expectSoon("the picked line is out of view") {
                let scroll = ControlRoomGridViewsTests.views(NSScrollView.self, in: content).first { $0 !== field.enclosingScrollView }
                guard let shown = scroll?.documentVisibleRect else { return false }
                return shown.minY <= last - metrics.pickerRowHeight && abs(shown.maxY - last) < 2
            }
        }
    }

    /// An @word within a Mac's name finds nothing: the first Return sends the message.
    @Test func aWordWithinAMacsNameIsSentAtOnce() async throws {
        try await showOthers(hovered: "") { room, _, window, field in
            Self.press(kVK_Return, "\r", in: window)
            #expect(room.composer.addresses(in: .everyone) == [.all])
            Self.type("ask @ini", into: field)
            #expect(room.composer.text(in: .everyone) == "ask @ini")
            Self.press(kVK_Return, "\r", in: window)
            #expect(room.sentMessages.count == 1 && room.composer.text(in: .everyone).isEmpty)
        }
    }

    /// Return and Tab with only another Mac's chats found address nobody and send nothing; ↑↓ reach `@all` at most.
    @Test func noKeyAddressesAnotherMacsChat() async throws {
        try await showOthers(hovered: "", typing: "@Tidy") { room, _, window, field in
            #expect(room.composerPicker(in: .everyone, caret: 5)?.others.first?.chats.count == 2)
            Self.press(kVK_Return, "\r", in: window)
            #expect(field.string == "@Tidy" && room.composer.addresses(in: .everyone).isEmpty && room.sentMessages.isEmpty)
            #expect(room.composerPicker(in: .everyone, caret: 5) == nil)
            Self.type(" @Tidy", into: field)
            Self.press(kVK_Tab, "\t", in: window)
            #expect(room.composer.addresses(in: .everyone).isEmpty && room.sentMessages.isEmpty)
            Self.type("@Tidy", into: field)
            Self.press(kVK_DownArrow, String(UnicodeScalar(NSDownArrowFunctionKey)!), in: window)
            Self.press(kVK_DownArrow, String(UnicodeScalar(NSDownArrowFunctionKey)!), in: window)
            Self.press(kVK_Return, "\r", in: window)
            #expect(room.composer.addresses(in: .everyone) == [.all] && room.sentMessages.isEmpty)
        }
    }

    @Test func anInputMethodsCompositionSurvivesRendersAndReturnConfirmsIt() async throws {
        let room = await make([("review", .idle, true), ("docs", .idle, true)])
        room.filter.chat = "review"
        let view = ControlRoomComposer(controller: room).frame(width: ControlRoomWindow.feedWidth, height: 300, alignment: .bottom)
        try await ControlRoomGridViewsTests.show(view, size: CGSize(width: ControlRoomWindow.feedWidth, height: 300)) { window in
            await ControlRoomGridViewsTests.expectSoon { Self.field(in: window)?.accessibilityPlaceholderValue() == "Message this chat…" }
            let field = try #require(Self.field(in: window))
            window.makeFirstResponder(field)
            Self.type("ab", into: field)
            let none = NSRange(location: NSNotFound, length: 0)
            // An input method composes: marked text the model has not seen, the caret moving in it.
            field.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
            // The composer renders again: the caret moved, and the model changes elsewhere.
            room.composer.edit("other", caret: 5, in: .chat("docs"))
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(field.hasMarkedText(), "a render ended the composition")
            #expect(field.string == "abにほ")
            #expect(room.composer.text(in: .chat("review")) == "ab")
            // A conversion with its clause selected stays so too.
            field.setMarkedText("日本", selectedRange: NSRange(location: 0, length: 2), replacementRange: none)
            room.composer.edit("other two", caret: 9, in: .chat("docs"))
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
            #expect(field.hasMarkedText() && field.selectedRange() == NSRange(location: 2, length: 2))
            // Return while it composes confirms the composition and sends nothing.
            Self.press(kVK_Return, "\r", in: window)
            #expect(room.sentMessages.isEmpty)
            #expect(!field.hasMarkedText() && field.string == "ab日本")
            #expect(room.composer.text(in: .chat("review")) == "ab日本")
            // Then Return sends it.
            Self.press(kVK_Return, "\r", in: window)
            #expect(room.sentMessages.map(\.text) == ["ab日本"])
            await room.settle()
        }
    }

    @Test func thePickerTakesItsKeysAndDeleteRemovesTheLastChip() async throws {
        let room = await make([("review", .idle, true), ("docs", .working, true)])
        let view = ControlRoomComposer(controller: room).frame(width: ControlRoomWindow.feedWidth, height: 400, alignment: .bottom)
        try await ControlRoomGridViewsTests.show(view, size: CGSize(width: ControlRoomWindow.feedWidth, height: 400)) { window in
            await ControlRoomGridViewsTests.expectSoon { Self.field(in: window) != nil }
            let field = try #require(Self.field(in: window))
            window.makeFirstResponder(field)
            Self.type("@", into: field)
            // A held Return's repeat picks nothing.
            Self.press(kVK_Return, "\r", isARepeat: true, in: window)
            #expect(room.composer.addresses(in: .everyone).isEmpty && field.string == "@")
            // ↓ from @all to the newest chat, Return picks it: a chip, and the @ leaves the text.
            Self.press(kVK_DownArrow, String(UnicodeScalar(NSDownArrowFunctionKey)!), in: window)
            Self.press(kVK_Return, "\r", in: window)
            #expect(room.composer.addresses(in: .everyone) == [.chat("review")])
            await ControlRoomGridViewsTests.expectSoon { field.string.isEmpty }
            #expect(room.sentMessages.isEmpty)
            // ↑ and Return: @all.
            Self.type("@", into: field)
            Self.press(kVK_DownArrow, String(UnicodeScalar(NSDownArrowFunctionKey)!), in: window)
            Self.press(kVK_UpArrow, String(UnicodeScalar(NSUpArrowFunctionKey)!), in: window)
            Self.press(kVK_Return, "\r", in: window)
            #expect(room.composer.addresses(in: .everyone) == [.chat("review"), .all])
            // ⌫ at the start removes the last chip, then the one before.
            Self.press(kVK_Delete, "\u{7F}", in: window)
            #expect(room.composer.addresses(in: .everyone) == [.chat("review")])
            // Esc closes the picker and leaves the mention as text. (The chats have no titles: "new chat".)
            Self.type("@ne", into: field)
            #expect(room.composer.picker(in: .everyone, caret: 3, chats: room.composerChats) != nil)
            Self.press(kVK_Escape, "\u{1B}", in: window)
            #expect(room.composer.picker(in: .everyone, caret: 3, chats: room.composerChats) == nil)
            #expect(field.string == "@ne")
            #expect(room.composer.addresses(in: .everyone) == [.chat("review")])
            // ⌫ inside the text deletes text.
            Self.press(kVK_Delete, "\u{7F}", in: window)
            #expect(field.string == "@n")
            #expect(room.composer.addresses(in: .everyone) == [.chat("review")])
        }
    }

    @Test func theWindowsKeysStillWorkWhileTheFieldHasTheKeyboard() async throws {
        let room = await make([("review", .idle, true), ("docs", .working, true)])
        let grid = fixture.makeGrid(for: room)
        let view = ControlRoomWindow(controller: room, grid: grid)
        try await ControlRoomGridViewsTests.show(view, size: CGSize(width: 1400, height: 900)) { window in
            await ControlRoomGridViewsTests.expectSoon { Self.field(in: window) != nil }
            let field = try #require(Self.field(in: window))
            // The window opening does not give the field the keyboard.
            #expect(window.firstResponder !== field)
            room.filter.chat = "review"
            await ControlRoomGridViewsTests.expectSoon { field.accessibilityPlaceholderValue() == "Message this chat…" }
            window.makeFirstResponder(field)
            Self.type("a draft", into: field)
            // ⌥Z zooms and types nothing.
            Self.press(kVK_ANSI_Z, "Ω", .option, in: window)
            await ControlRoomGridViewsTests.expectSoon("⌥Z did not zoom") { grid.zoomedSlot != nil }
            Self.press(kVK_ANSI_Z, "Ω", .option, in: window)
            await ControlRoomGridViewsTests.expectSoon { grid.zoomedSlot == nil }
            #expect(field.string == "a draft")
            // ⌥⌘0 hides the chat panel, and the field with it; back, the draft is still there.
            ControlRoomGridViewsTests.press("0", characters: "º", modifiers: [.command, .option], keyCode: UInt16(kVK_ANSI_0), in: window)
            await ControlRoomGridViewsTests.expectSoon("⌥⌘0 did not hide the chat panel") { grid.isChatPanelHidden }
            await ControlRoomGridViewsTests.expectSoon("the field shows without the chat panel") { Self.field(in: window) == nil }
            ControlRoomGridViewsTests.press("0", characters: "º", modifiers: [.command, .option], keyCode: UInt16(kVK_ANSI_0), in: window)
            await ControlRoomGridViewsTests.expectSoon("the field did not come back with its draft") {
                Self.field(in: window)?.string == "a draft"
            }
            #expect(room.composer.text(in: .chat("review")) == "a draft")
        }
    }
}
