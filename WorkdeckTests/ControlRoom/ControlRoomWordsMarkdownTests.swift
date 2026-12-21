import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// An agent's words in the feed's bubbles, drawn from their Markdown and cut at six lines' height, and prompts as they
/// were typed (feed markdown spec). In windows far off every screen where something is clicked, one test at a time.
@MainActor @Suite(.serialized) struct ControlRoomWordsMarkdownTests {
    let fixture = ControlRoomFixture()
    private let chat = FeedChat(sessionID: "cx1", agent: .codex, project: "Workdeck", account: nil)
    /// The chat's finished turn.
    private var key: TurnKey {
        TurnKey(sessionID: "cx1", end: fixture.now.addingTimeInterval(-120 * 60))
    }

    /// The fixture's window open, the finished turn's words being `text`.
    private func open(words text: String) async -> ControlRoomController {
        await fixture.fill()
        await fixture.source.script(text, at: key.end)
        let controller = fixture.makeController()
        controller.isOpen = true
        await controller.settle()
        return controller
    }

    private func table(rows: Int) -> String {
        "| Step | State |\n|---|---|\n" + (1...rows).map { "| step \($0) | done |" }.joined(separator: "\n")
    }

    private func blocks(_ text: String) throws -> [FeedMarkdownBlock] {
        try #require(FeedMarkdown.parse(text))
    }

    /// "Show more" under a cut reply, and the space before it.
    private var toggleHeight: CGFloat {
        4 + ControlRoomHosting.height(of: Button(ControlRoomText.showMore) {}.buttonStyle(.link).font(.subheadline))
    }

    private func height(of blocks: [FeedMarkdownBlock], width: CGFloat) -> CGFloat {
        ControlRoomHosting.height(of: ControlRoomMarkdownView(blocks: blocks).frame(width: width))
    }

    // MARK: In the feed

    @Test func agentsWordsAreDrawnFromMarkdown() async throws {
        let text = "**Done**\n\n| a | b |\n|-|-|\n| 1 | 2 |"
        let controller = await open(words: text)
        defer { controller.isOpen = false }
        #expect(controller.words(for: key)?.text == text)
        let message = ControlRoomMessage(row: .words(chat, key: key, finished: 600), controller: controller, chats: [:], showsChat: true)
        try await ControlRoomGridViewsTests.show(message.frame(width: 500), size: CGSize(width: 500, height: 400)) { window in
            let content = try #require(window.contentView)
            await ControlRoomHosting.poll { !ControlRoomGridViewsTests.views(NSScrollView.self, in: content).isEmpty }
            // The table is a grid in a scroll view of its own, as wide as a bubble may be.
            let tables = ControlRoomGridViewsTests.views(NSScrollView.self, in: content)
            #expect(tables.map(\.frame.width) == [ControlRoomSideLayout.limit(for: 500) - 2 * ControlRoomMessage.bubbleInsets.width])
        }
        // What is drawn: the words without their marks.
        let read = ControlRoomMarkdownViewTests.spoken(message).map(\.words)
        #expect(Array(read.dropFirst()) == ["Done", "a", "b", "1", "2"], "\(read)")
    }

    /// The bubble's width in a feed 500 pt wide: its fill's right edge.
    private func bubbleWidth(_ text: String) throws -> CGFloat {
        let row = ControlRoomSideLayout {
            ControlRoomWords(text: text).padding(10).background(Color.red)
        }
        let pixels = try #require(ControlRoomPixels(row, width: 500))
        return try #require(stride(from: CGFloat(499.5), to: 0, by: -0.5).first { pixels.alpha(at: CGPoint(x: $0, y: 2)) > 0.9 }) + 0.5
    }

    @Test func onlyWideBlocksTakeTheWholeBubble() throws {
        let limit = ControlRoomSideLayout.limit(for: 500)
        #expect(try bubbleWidth("Done\n\n---\n\nNext") == limit)
        #expect(try bubbleWidth("```\nls\n```") == limit)
        #expect(try bubbleWidth(table(rows: 1)) == limit)
        #expect(try bubbleWidth("**Done**\n\n- one\n- two") < 100)
    }

    @Test func promptsAndSentBubblesShowAsTyped() async {
        func width(_ view: some View) -> CGFloat {
            ControlRoomHosting.size(of: view).width
        }
        let typed = "Run the **full** suite, then `make` the _release_ [notes](https://example.com)"
        let bubble = width(Text(verbatim: typed).font(.body)) + 2 * ControlRoomMessage.bubbleInsets.width
        #expect(width(ControlRoomYouBubble(prompt: AgentWords(text: "  \(typed)\n"))) == bubble)
        #expect(ControlRoomWords.shown("- one\n* two\n", look: .prompt) == "- one\n* two")

        await fixture.fill()
        let start = fixture.now.addingTimeInterval(-130 * 60)
        await fixture.source.scriptPrompt(typed, at: start)
        let controller = fixture.makeController()
        controller.isOpen = true
        await controller.settle()
        defer { controller.isOpen = false }
        let sent = SentMessage(id: 1, text: typed, to: .chat, feed: .chat("cx1"), sessionIDs: ["cx1"], at: start)
        for item in [FeedItem.you(chat, at: start), .sent(sent)] {
            #expect(width(ControlRoomMessage(row: .item(item), controller: controller, chats: [:], showsChat: false)) == bubble)
        }
    }

    @Test func voiceOverReadsAReplyBlockByBlock() async throws {
        let controller = await open(words: "# Done\n\nBoth **tests** pass.\n\n- one")
        defer { controller.isOpen = false }
        // Combined into one element, as a message was, its selectable texts are left out: only the header line was read.
        func read(_ row: ControlRoomFeedRow) -> [String] {
            ControlRoomMarkdownViewTests.spoken(
                ControlRoomMessage(row: row, controller: controller, chats: [:], showsChat: false).frame(width: 300)
            ).map(\.words)
        }
        let words = read(.words(chat, key: key, finished: 600))
        #expect(words.first?.hasPrefix("finished in 10m") == true)
        #expect(Array(words.dropFirst()) == ["Done", "Both tests pass.", "•", "one"], "\(words)")
        // The words of a "needs you" too, before what it asks.
        let migrate = FeedChat(sessionID: "migrate", agent: .claudeCode, project: "api-server", account: "work")
        let asked = TurnKey(sessionID: "migrate", end: fixture.now.addingTimeInterval(-3 * 60))
        let needs = read(.item(.needsYou(migrate, request: "Bash · Run npm run migrate", key: asked, call: "migrate-3.05", answered: false)))
        #expect(needs.dropFirst().first == "The model and the migration are ready. May I run npm run migrate now?", "\(needs)")
        #expect(needs.contains("Bash · Run npm run migrate"))
    }

    // MARK: The cut

    /// Where a view shows, in its window.
    @Observable
    final class Place {
        var frame = CGRect.zero
    }

    /// `text`'s reply alone in a window, 400 pt wide, for `body`, which gets where it shows and what it told the feed as
    /// it opened and closed (how far its end rises).
    private func show(
        _ text: String, _ body: (_ place: Place, _ window: NSWindow, _ holds: Holds) async throws -> Void
    ) async throws {
        let place = Place()
        let holds = Holds()
        let view = VStack(alignment: .leading, spacing: 0) {
            ControlRoomWords(text: text)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place.frame = $0 }
                .environment(\.controlRoomHold, ControlRoomHold(owner: ObjectIdentifier(holds)) { holds.risings.append($0) })
            Spacer(minLength: 0)
        }
        .frame(width: 400, alignment: .leading)
        try await ControlRoomGridViewsTests.show(view, size: CGSize(width: 400, height: 1_200)) { window in
            await ControlRoomHosting.poll { place.frame.height > 0 }
            try await body(place, window, holds)
        }
    }

    final class Holds {
        var risings: [CGFloat] = []
    }

    /// Clicks Show more or Show less once it has come to rest: it moves with the end of the reply as that opens.
    private func clickToggle(_ place: Place, in window: NSWindow) async throws {
        try await Task.sleep(for: .seconds(ControlRoomMotion.changeDuration + 0.1))
        ControlRoomGridViewsTests.click(at: CGPoint(x: place.frame.minX + 12, y: place.frame.maxY - 6), in: window)
    }

    @Test func theCutIsSixLinesTall() throws {
        let six = height(of: try blocks((1...6).map { "Line \($0)" }.joined(separator: "\n")), width: 300)
        #expect(ControlRoomWords.collapsedHeight == six)
    }

    @Test func aLongTableIsCutAtSixLinesWithShowMore() async throws {
        let text = table(rows: 20)
        let whole = height(of: try blocks(text), width: 400)
        let cut = ControlRoomWords.collapsedHeight + toggleHeight
        try await show(text) { place, window, holds in
            await ControlRoomHosting.poll { abs(place.frame.height - cut) <= 1 }
            #expect(abs(place.frame.height - cut) <= 1, "\(place.frame.height), not \(cut)")
            #expect(holds.risings.isEmpty)
            try await clickToggle(place, in: window)
            await ControlRoomHosting.poll { abs(place.frame.height - whole - toggleHeight) <= 1 }
            #expect(abs(place.frame.height - whole - toggleHeight) <= 1, "\(place.frame.height), not \(whole + toggleHeight)")
            // The feed was held still as it opened, and closing it, was told how far Show more rises.
            #expect(!holds.risings.isEmpty && holds.risings.allSatisfy { $0 == 0 })
            holds.risings = []
            try await clickToggle(place, in: window)
            await ControlRoomHosting.poll { abs(place.frame.height - cut) <= 1 }
            #expect(abs(place.frame.height - cut) <= 1, "\(place.frame.height), not \(cut)")
            try #require(holds.risings.count == 1)
            #expect(abs(holds.risings[0] - (whole - ControlRoomWords.collapsedHeight)) <= 1)
        }
    }

    @Test func anythingIsCutWhereItFalls() async throws {
        let code = "```\n" + (1...30).map { "line \($0)" }.joined(separator: "\n") + "\n```"
        let list = (1...30).map { "- item \($0)" }.joined(separator: "\n")
        let prose = "# Title\n\n" + String(repeating: "Some words that wrap over many lines. ", count: 40)
        for text in [code, list, prose] {
            let height = await ControlRoomHosting.fittingHeight(ControlRoomWords(text: text), width: 400) {
                abs($0 - ControlRoomWords.collapsedHeight - toggleHeight) <= 1
            }
            #expect(abs(height - ControlRoomWords.collapsedHeight - toggleHeight) <= 1, "\(text.prefix(8)): \(height)")
        }
    }

    @Test func shortWordsHaveNoShowMore() async throws {
        for text in ["**One**\n\n- two", (1...6).map { "Line \($0)" }.joined(separator: "\n"), table(rows: 2)] {
            let whole = height(of: try blocks(text), width: 400)
            #expect(whole <= ControlRoomWords.collapsedHeight + 1)
            try await show(text) { place, _, _ in
                // Its measure is taken by then: nothing comes under it.
                try await Task.sleep(for: .milliseconds(100))
                #expect(abs(place.frame.height - whole) <= 1, "\(text.prefix(8)): \(place.frame.height), not \(whole)")
            }
        }
    }

    @Test func cutRepliesAreAsWideAsTheWhole() throws {
        // As plain text is: a wider line past the cut sets the bubble's width from the start.
        let text = (1...8).map { "- item \($0)" }.joined(separator: "\n") + "\n\nA line much wider than any of the items before it."
        let cut = ControlRoomHosting.size(of: ControlRoomWords(text: text)).width
        let whole = ControlRoomHosting.size(of: ControlRoomMarkdownView(blocks: try blocks(text))).width
        #expect(whole > 200 && abs(cut - whole) <= 1, "cut \(cut), whole \(whole)")
    }

    @Test func aCutReplyDrawsOnlyWhatCanReachTheCut() throws {
        func start(_ text: String) throws -> [FeedMarkdownBlock] {
            ControlRoomWords.start(of: try blocks(text))
        }
        // Short ones whole.
        for text in ["Done", "# A\n\n- b\n- c\n\n> d\n\n---\n\n```\ne\nf\n```", table(rows: 5)] {
            #expect(try start(text) == blocks(text))
        }
        // A table's rows and a code block's lines: enough to pass the cut, whatever they hold.
        guard case let .table(rows)? = try start(table(rows: 1_000)).first?.kind else { throw NotDrawn() }
        #expect(rows.rows.count >= ControlRoomText.collapsedLines && rows.rows.count <= 2 * ControlRoomText.collapsedLines)
        #expect(rows.rows.last?.first.map { String($0.characters) } == "step \(rows.rows.count)")
        let code = try #require(try start("```\n" + (1...5_000).map { "line \($0)" }.joined(separator: "\n") + "\n```").first)
        let lines = String(code.text.characters).components(separatedBy: "\n")
        #expect(lines.count <= 14 && lines.last == "line \(lines.count)")
        // A paragraph's first characters, with their styles.
        let prose = try start(String(repeating: "some **bold** words ", count: 1_000))
        #expect(prose.count == 1 && prose[0].text.characters.count == ControlRoomWords.collapsedCharacterLimit)
        #expect(prose[0].text.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
        // Blocks that hold little: each has its own height.
        #expect(try start(String(repeating: "- a\n", count: 5_000)).count <= 40)
        #expect(try start(String(repeating: "---\n\n", count: 5_000)).count <= 40)
        // Whatever is left out, the start alone is taller than the cut: the message still reads as cut.
        for text in [
            table(rows: 1_000), String(repeating: "- a\n", count: 5_000), String(repeating: "---\n\n", count: 5_000),
            "```\n" + String(repeating: "\n", count: 5_000) + "x\n```", String(repeating: "i", count: 5_000),
        ] {
            #expect(height(of: try start(text), width: ControlRoomSideLayout.maxWidth) > ControlRoomWords.collapsedHeight + 1, "\(text.prefix(4))")
        }
        // One line of code or one row as long as the limit takes no height, so what follows it is not lost.
        for wide in ["```\n\(String(repeating: "x", count: 5_000))\n```", "| \(String(repeating: "x", count: 5_000)) |\n|---|\n| b |"] {
            #expect(try start(wide + "\n\nAfter").last.map { String($0.text.characters) } == "After")
        }
    }

    private struct NotDrawn: Error {}

    @Test func aReplyLongerThanTheLimitOpensWhenItsHeightStays() async throws {
        // One character past the limit, on the last line of what the cut bubble lays out: the whole is as tall.
        let text = String(repeating: "word ", count: 800) + "."
        let whole = height(of: try blocks(text), width: 400)
        #expect(height(of: ControlRoomWords.start(of: try blocks(text)), width: 400) == whole)
        #expect(ControlRoomWords.start(of: try blocks(text)) != (try blocks(text)))
        try await show(text) { place, window, _ in
            await ControlRoomHosting.poll { abs(place.frame.height - ControlRoomWords.collapsedHeight - toggleHeight) <= 1 }
            try await clickToggle(place, in: window)
            let opens = await ControlRoomHosting.poll { abs(place.frame.height - whole - toggleHeight) <= 1 }
            #expect(opens, "\(place.frame.height), not \(whole + toggleHeight)")
        }
    }

    @Test func whatTheCutHidesTakesNoClicks() async throws {
        let text = (1...12).map { "Paragraph \($0), with a [link](https://example.com)." }.joined(separator: "\n\n") + "\n\n" + table(rows: 4)
        try await show(text) { place, window, _ in
            await ControlRoomHosting.poll { abs(place.frame.height - ControlRoomWords.collapsedHeight - toggleHeight) <= 1 }
            let content = try #require(window.contentView)
            let frame = try #require(content.superview)
            func isText(_ y: CGFloat) -> Bool {
                let hit = frame.hitTest(frame.convert(content.convert(CGPoint(x: place.frame.minX + 40, y: y), to: nil), from: nil))
                // SwiftUI's own view for text that can be selected, or a table's scroll view.
                return hit.map { $0 !== content } ?? false
            }
            #expect(isText(place.frame.minY + 8))
            for y in stride(from: place.frame.maxY + 1, to: place.frame.maxY + 400, by: 4) {
                #expect(!isText(y), "\(y - place.frame.maxY) pt under the reply")
            }
        }
    }

    // MARK: The parse

    @Test func newWordsAreParsedAfresh() async throws {
        let controller = await open(words: "First")
        // Parsed as they were read, before any view asks: each text read once.
        let read = controller.heldMarkdownCount
        #expect(read > 0)
        #expect(controller.markdown(for: "First") == FeedMarkdown.parse("First"))
        #expect(controller.heldMarkdownCount == read)
        let longer = try #require(controller.markdown(for: "First\n\n- second"))
        #expect(longer.map { String($0.text.characters) } == ["First", "second"])
        #expect(controller.heldMarkdownCount == read + 1)
        controller.isOpen = false
        #expect(controller.heldMarkdownCount == 0)
        // A view that asks as the window goes leaves nothing behind.
        #expect(controller.markdown(for: "First") == FeedMarkdown.parse("First"))
        #expect(controller.heldMarkdownCount == 0)
    }

    @Test func theFeedAsksTheControllerForItsBlocks() async throws {
        let controller = await open(words: "- one\n- two")
        defer { controller.isOpen = false }
        controller.filter.chat = "cx1"
        await controller.settle()
        let read = controller.heldMarkdownCount
        #expect(controller.markdownLookups == 0)
        try await ControlRoomGridViewsTests.show(ControlRoomFeedView(controller: controller), size: CGSize(width: 500, height: 700)) { _ in
            let asked = await ControlRoomHosting.poll { controller.markdownLookups > 0 }
            #expect(asked, "the feed's words parse on their own")
        }
        // All of them were there.
        #expect(controller.heldMarkdownCount == read)
    }

    @Test func droppedWordsTakeTheirBlocksAlong() async {
        let source = FakeWordsSource()
        await source.script("- old", at: key.end)
        let later = TurnKey(sessionID: "cx1", end: key.end.addingTimeInterval(60))
        await source.script("- new", at: later.end)
        let reader = ControlRoomReader(source: source, sleep: { _ in })
        reader.readWords([key, later], of: chat, events: [])
        await reader.settle()
        #expect(reader.words.count == 2 && reader.markdownCount == 2)
        reader.prune(before: later.end, keeping: ["cx1"])
        #expect(reader.words.count == 1 && reader.markdownCount == 1)
        reader.reset()
        #expect(reader.markdownCount == 0)
    }

    @Test func overTheLimitShowsPlainText() async throws {
        let text = "**Long** " + String(repeating: "word ", count: 20_000)
        #expect(text.count > FeedMarkdown.characterLimit)
        let controller = await open(words: text)
        defer { controller.isOpen = false }
        #expect(controller.markdown(for: text) == nil)
        // Cut after six lines of plain text, as before.
        let plain = ControlRoomHosting.height(of: ControlRoomWordsText(plain: ControlRoomText.plain(String(text.prefix(2_000))), isExpanded: false).frame(width: 300))
        let cut = await ControlRoomHosting.fittingHeight(ControlRoomWords(text: text)) { abs($0 - plain - toggleHeight) <= 1 }
        #expect(abs(cut - plain - toggleHeight) <= 1, "\(cut), not \(plain + toggleHeight)")
        #expect(ControlRoomWords(text: text).collapsed.hasPrefix("Long word"))
    }

    @Test func wordsTheParserDrawsNothingOfShowPlain() {
        // A link's definition alone: Markdown shows nothing for it.
        let text = "[docs]: https://example.com/docs"
        #expect(FeedMarkdown.parse(text) == [])
        let plain = ControlRoomHosting.size(of: ControlRoomWordsText(plain: text, isExpanded: true))
        #expect(ControlRoomHosting.size(of: ControlRoomWords(text: text)) == plain)
    }
}
