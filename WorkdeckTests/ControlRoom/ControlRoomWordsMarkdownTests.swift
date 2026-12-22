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

    @Test func voiceOverReadsEveryMessagesText() async throws {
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

        // What you wrote, typed in the chat or sent from here.
        let start = fixture.now.addingTimeInterval(-130 * 60)
        let prompt = try #require(controller.prompt(for: PromptKey(sessionID: "cx1", at: start))).text
        #expect(read(.item(.you(chat, at: start))).dropFirst() == [prompt])
        let sent = SentMessage(id: 1, text: "Commit it.", to: .chat, feed: .chat("cx1"), sessionIDs: ["cx1"], at: start)
        #expect(read(.item(.sent(sent))).dropFirst() == ["Commit it."])
        // A "needs you" without words: an answered question before its options, and a waiting command, whole.
        let review = FeedChat(sessionID: "review", agent: .claudeCode, project: "Workdeck", account: nil)
        let question = TurnKey(sessionID: "review", end: fixture.now.addingTimeInterval(-(24 * 60 + 47.9) * 60))
        #expect(controller.words(for: question) == nil && controller.call(for: question) != nil)
        let answered = read(.item(.needsYou(review, request: "AskUserQuestion", key: question, call: "review-ask", answered: true)))
        #expect(answered.dropFirst().first == "Where should a long hunk fold?", "\(answered)")
        #expect(answered.contains("Which checks should run when it is done?"))
        #expect(answered.contains { $0.hasPrefix("Option 1, After 40 lines") })
    }

    @Test func voiceOverReadsAWaitingCommandWithoutWords() async throws {
        await fixture.fill()
        let asked = TurnKey(sessionID: "migrate", end: fixture.now.addingTimeInterval(-3 * 60))
        // The chat said nothing before it asked.
        await fixture.source.script("", at: asked.end, fromAttempt: 100)
        let controller = fixture.makeController()
        controller.isOpen = true
        await controller.settle()
        defer { controller.isOpen = false }
        #expect(controller.words(for: asked) == nil)
        guard case let .command(command)? = controller.call(for: asked) else { throw NotDrawn() }
        let migrate = FeedChat(sessionID: "migrate", agent: .claudeCode, project: "api-server", account: "work")
        for answered in [false, true] {
            let item = FeedItem.needsYou(migrate, request: "Bash · Run npm run migrate", key: asked, call: "migrate-3.05", answered: answered)
            let read = ControlRoomMarkdownViewTests.spoken(
                ControlRoomMessage(row: .item(item), controller: controller, chats: [:], showsChat: false).frame(width: 300)
            ).map(\.words)
            #expect(read.dropFirst().prefix(2) == ["Bash · Run npm run migrate", command], "\(read)")
        }
    }

    // MARK: The cut

    /// Where a view shows, in its window.
    @Observable
    final class Place {
        var frame = CGRect.zero
        /// The space over it, where a test moves it.
        var top: CGFloat = 0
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
        .background(Color.white)
        .environment(\.colorScheme, .light)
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

    /// How tall `text`'s reply shows while cut: its first six lines, told by a reply that ends midway to the seventh.
    private func cut(_ text: String, width: CGFloat = 400) async throws -> CGFloat {
        let blocks = ControlRoomWords.start(of: try blocks(text))
        var found: CGFloat = 0
        let view = ControlRoomMarkdownView(blocks: blocks, cut: 0)
            .controlRoomMarkdownCut(after: ControlRoomText.collapsedLines, isMeasured: true) { found = $0 }
            .frame(width: width, alignment: .leading)
        _ = await ControlRoomHosting.fittingHeight(view, width: width) { _ in found > 0 }
        return found
    }

    @Test func theCutFallsBetweenLines() {
        func cut(_ lines: [ClosedRange<CGFloat>], after count: Int = 2) -> CGFloat? {
            ControlRoomMarkdownLines.cut(after: count, lines: lines)
        }
        // Midway between the last line shown and the next, whatever the space is.
        #expect(cut([0...16, 20...36, 40...56]) == 38)
        #expect(cut([0...16, 20...36, 60...76, 80...96]) == 48)
        // What stands side by side is one line: a marker and its text, a row's cells, in any order.
        #expect(cut([40...56, 1...15, 0...16, 21...35, 20...36, 41...55]) == 38)
        // No line after them: nothing to cut.
        #expect(cut([0...16, 20...36]) == nil)
        #expect(cut([]) == nil)
        // An empty line of code has no height of its own and still is one.
        #expect(cut([0...16, 28...28, 40...56]) == 34)
    }

    /// The rows between `ys` with ink, each run of them one line of text.
    private func inkedLines(_ pixels: ControlRoomPixels, xs: ClosedRange<CGFloat>, ys: ClosedRange<CGFloat>) -> [ClosedRange<CGFloat>] {
        var lines: [ClosedRange<CGFloat>] = []
        for y in stride(from: ys.lowerBound, to: ys.upperBound, by: 0.5) {
            let inked = stride(from: xs.lowerBound, through: xs.upperBound, by: 0.5).contains { pixels.color(at: CGPoint(x: $0, y: y)).red < 0.6 }
            guard inked else { continue }
            if let last = lines.last, y - last.upperBound <= 1.5 {
                lines[lines.count - 1] = last.lowerBound...y
            } else {
                lines.append(y...y)
            }
        }
        return lines
    }

    @Test func aCutReplyShowsSixWholeLines() async throws {
        // "Hg" reaches from the top of a line to its bottom, so a line cut through is shorter than its sisters.
        let paragraphs = (1...12).map { _ in "Hg" }.joined(separator: "\n\n")
        let mixed = "## Hg\n\nHg\n\n- Hg\n- Hg\n\nHg\n\nHg\n\nHg\n\nHg"
        let wrapped = "# Hg\n\n" + String(repeating: "Hg ", count: 400)
        let code = "```\n" + String(repeating: "Hg\n", count: 20) + "```"
        let quoted = "Hg\n\n> Hg\n> Hg\n\nHg\n\n1. Hg\n2. Hg\n3. Hg\n4. Hg"
        for (name, text) in [("paragraphs", paragraphs), ("mixed", mixed), ("wrapped", wrapped), ("code", code), ("quoted", quoted)] {
            try await show(text) { place, window, _ in
                let expected = try await cut(text)
                await ControlRoomHosting.poll { abs(place.frame.height - expected - toggleHeight) <= 1 }
                #expect(abs(place.frame.height - expected - toggleHeight) <= 1, "\(name): \(place.frame.height), not \(expected + toggleHeight)")
                let pixels = try ControlRoomMarkdownViewTests.pixels(of: try #require(window.contentView), dark: false)
                // The first letters of every line, however far in; the bars and the box's border are too light to count.
                let lines = inkedLines(pixels, xs: 0...36, ys: place.frame.minY...(place.frame.maxY - toggleHeight))
                try #require(lines.count == 6, "\(name): \(lines)")
                let heights = lines.map { $0.upperBound - $0.lowerBound }
                let lastText = heights[5]
                #expect(lastText >= (heights[1...].min() ?? 0) - 0.5 && lastText > 9, "\(name): the sixth line is cut through: \(heights)")
            }
        }
    }

    /// A reply under a space `place.top` tall.
    private struct Lowered: View {
        let text: String
        let place: Place

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear
                    .frame(height: place.top)
                ControlRoomWords(text: text)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place.frame = $0 }
                Spacer(minLength: 0)
            }
            .frame(width: 400, alignment: .leading)
        }
    }

    /// SwiftUI rounds a text's place to the screen's pixels, so where its lines end differs by parts of a point as the reply
    /// moves. Two replies cut again for that over a feed that rests on its end moved each other without end, and the feed
    /// took long to show or never did (the user, 2026-12-22).
    @Test func aCutReplyIsAsTallWhereverItStands() async throws {
        let list = "Done.\n\n" + (1...9).map { "- item \($0)" }.joined(separator: "\n")
        let title = "## Title\n\n" + String(repeating: "Some words of the agent. ", count: 30)
        let code = "Look:\n\n```swift\n" + (1...9).map { "let value\($0) = \($0)\n" }.joined() + "```"
        for (name, text) in [("list", list), ("title", title), ("code", code)] {
            let place = Place()
            try await ControlRoomGridViewsTests.show(Lowered(text: text, place: place), size: CGSize(width: 400, height: 600)) { _ in
                await ControlRoomHosting.poll { place.frame.height > 0 }
                var heights: Set<CGFloat> = []
                for step in 0...20 {
                    place.top = CGFloat(step) * 0.15
                    for _ in 0..<3 {
                        ControlRoomHosting.spin(0.01)
                        await Task.yield()
                    }
                    heights.insert((place.frame.height * 100).rounded() / 100)
                }
                #expect(heights.count == 1, "\(name): \(heights.sorted())")
            }
        }
    }

    @Test func aReplyOfSixLinesIsNotCut() async throws {
        // Taller than six lines of plain text, and still six.
        let six = "# Title\n\n" + (2...6).map { "Paragraph \($0)" }.joined(separator: "\n\n")
        let whole = height(of: try blocks(six), width: 400)
        #expect(whole > ControlRoomWords.collapsedHeight + 20)
        try await show(six) { place, _, _ in
            try await Task.sleep(for: .milliseconds(100))
            #expect(abs(place.frame.height - whole) <= 1, "\(place.frame.height), not \(whole)")
        }
    }

    @Test func aLongTableIsCutAtSixLinesWithShowMore() async throws {
        let text = table(rows: 20)
        let whole = height(of: try blocks(text), width: 400)
        let shown = try await self.cut(text)
        // The header and five rows, to the middle of the line under the fifth.
        #expect(abs(shown - (whole + 1) / 21 * 6) <= 1, "\(shown) of \(whole)")
        let cut = shown + toggleHeight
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
            #expect(abs(holds.risings[0] - (whole - shown)) <= 1)
        }
    }

    @Test func shortWordsHaveNoShowMore() async throws {
        for text in ["**One**\n\n- two", (1...6).map { "Line \($0)" }.joined(separator: "\n"), table(rows: 5)] {
            let whole = height(of: try blocks(text), width: 400)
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

    @Test func aCutReplyDrawsOnlyWhatCanReachTheCut() async throws {
        func start(_ text: String) throws -> [FeedMarkdownBlock] {
            ControlRoomWords.start(of: try blocks(text))
        }
        // Short ones whole.
        for text in ["Done", "# A\n\n- b\n- c\n\n> d\n\n---\n\n```\ne\nf\n```", table(rows: 5)] {
            #expect(try start(text) == blocks(text))
        }
        // A table's rows and a code block's lines: enough to pass the cut, whatever they hold.
        guard case let .table(table)? = try start(table(rows: 1_000)).first?.kind else { throw NotDrawn() }
        #expect(table.rows.count == 6 && table.rows.last?.first.map { String($0.characters) } == "step 6")
        let code = try #require(try start("```\n" + (1...5_000).map { "line \($0)" }.joined(separator: "\n") + "\n```").first)
        #expect(String(code.text.characters) == (1...7).map { "line \($0)" }.joined(separator: "\n"))
        // A paragraph's first characters, with their styles.
        let prose = try start(String(repeating: "some **bold** words ", count: 1_000))
        #expect(prose.count == 1 && prose[0].text.characters.count == ControlRoomWords.startCharacterLimit)
        #expect(prose[0].text.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
        // Blocks that hold little: each has its own height.
        #expect(try start(String(repeating: "- a\n", count: 5_000)).count == 14)
        #expect(try start(String(repeating: "---\n\n", count: 5_000)).count == 14)
        // Whatever is left out, the start alone has more than six lines: the message still shows six.
        for text in [
            self.table(rows: 1_000), String(repeating: "- a\n", count: 5_000), "```\n" + String(repeating: "\n", count: 5_000) + "x\n```",
            String(repeating: "# a\n\nb\n\n---\n\n", count: 100), "a\n\n" + self.table(rows: 1_000),
        ] + ["i", "l", ".", "'", "|", "j", "I", ":"].map({ String(repeating: $0, count: 5_000) }) {
            let width = ControlRoomSideLayout.maxWidth
            let cut = try await cut(text, width: width)
            #expect(height(of: try start(text), width: width) > cut + 1, "\(text.prefix(4))")
        }
        // One line of code or one row as long as the limit takes no height, so what follows it is not lost.
        for wide in ["```\n\(String(repeating: "x", count: 5_000))\n```", "| \(String(repeating: "x", count: 5_000)) |\n|---|\n| b |"] {
            #expect(try start(wide + "\n\nAfter").last.map { String($0.text.characters) } == "After")
        }
    }

    private struct NotDrawn: Error {}

    @Test func aRichCutReplyLaysOutLittle() async throws {
        // A reply as agents write them, with something of everything, several times over: a feed lays out a screenful of
        // these again and again as it scrolls.
        let section = """
            ## Findings

            The limiter **drops** a request when `reset()` runs first, see [the docs](https://example.com).

            - It holds the lock while it waits
              - and the timer needs the same one
            - Nothing logs it

            ```swift
            let limiter = RateLimiter()
            limiter.reset()
            ```

            | File | Lines | State |
            |---|--:|---|
            | RateLimiter.swift | 12 | done |
            | Clock.swift | 3 | done |

            """
        for text in [String(repeating: section + "\n", count: 6), table(rows: 30) + "\n\n" + section] {
            let start = ControlRoomWords.start(of: try blocks(text))
            var rows = 0
            var characters = 0
            for block in start {
                characters += block.text.characters.count
                if case let .table(table) = block.kind { rows += table.rows.count }
            }
            #expect(start.count <= 14 && rows <= 6 && characters <= ControlRoomWords.startCharacterLimit, "\(start)")
            let cut = try await cut(text)
            #expect(height(of: start, width: 400) > cut + 1)
        }
    }

    @Test func whatIsLeftOutIsAlwaysOffered() async throws {
        // Characters that take no room fill the start without its reaching the cut: Show more is there all the same.
        let text = "Start" + String(repeating: "\u{200B}", count: 2_000) + "\n\nEnd"
        #expect(height(of: ControlRoomWords.start(of: try blocks(text)), width: 400) < ControlRoomWords.collapsedHeight)
        let whole = height(of: try blocks(text), width: 400)
        try await show(text) { place, window, _ in
            try await clickToggle(place, in: window)
            let opens = await ControlRoomHosting.poll { abs(place.frame.height - whole - toggleHeight) <= 1 }
            #expect(opens, "\(place.frame.height), not \(whole + toggleHeight)")
        }
    }

    @Test func aReplyLongerThanTheLimitOpensWhenItsHeightStays() async throws {
        // One character past the limit, on the last line of what the cut bubble lays out: the whole is as tall.
        let text = String(repeating: "word ", count: ControlRoomWords.startCharacterLimit / 5) + "."
        let whole = height(of: try blocks(text), width: 400)
        #expect(height(of: ControlRoomWords.start(of: try blocks(text)), width: 400) == whole)
        #expect(ControlRoomWords.start(of: try blocks(text)) != (try blocks(text)))
        try await show(text) { place, window, _ in
            let shown = try await cut(text)
            await ControlRoomHosting.poll { abs(place.frame.height - shown - toggleHeight) <= 1 }
            try await clickToggle(place, in: window)
            let opens = await ControlRoomHosting.poll { abs(place.frame.height - whole - toggleHeight) <= 1 }
            #expect(opens, "\(place.frame.height), not \(whole + toggleHeight)")
        }
    }

    /// Whether the point `y` down the reply belongs to a view of its own, SwiftUI's for text that can be selected or a
    /// block's scroll view, rather than to what holds the reply.
    private func hasOwnView(_ y: CGFloat, _ place: Place, in window: NSWindow) -> Bool {
        guard let content = window.contentView, let frame = content.superview else { return false }
        let point = content.convert(CGPoint(x: place.frame.minX + 40, y: place.frame.minY + y), to: nil)
        return frame.hitTest(frame.convert(point, from: nil)).map { $0 !== content } ?? false
    }

    @Test func aRepliesTextIsSelectedOnceAllOfItShows() async throws {
        let text = (1...12).map { "Paragraph \($0) of a reply" }.joined(separator: "\n\n")
        let whole = height(of: try blocks(text), width: 400)
        try await show(text) { place, window, _ in
            let shown = try await cut(text)
            await ControlRoomHosting.poll { abs(place.frame.height - shown - toggleHeight) <= 1 }
            // Text that can be selected has a view of its own: what costs the most as the feed scrolls.
            #expect(!hasOwnView(8, place, in: window))
            try await clickToggle(place, in: window)
            let selects = await ControlRoomHosting.poll { hasOwnView(8, place, in: window) && hasOwnView(whole - 8, place, in: window) }
            #expect(selects)
            try await clickToggle(place, in: window)
            let closes = await ControlRoomHosting.poll { !hasOwnView(8, place, in: window) }
            #expect(closes)
        }
        // Nothing is cut: at once.
        try await show("A short reply\n\n- with a list") { place, window, _ in
            let selects = await ControlRoomHosting.poll { hasOwnView(8, place, in: window) }
            #expect(selects)
        }
    }

    @Test func whatTheCutHidesTakesNoClicks() async throws {
        // Tables at the top and under the cut, whose scroll views would take the wheel.
        let text = table(rows: 1) + "\n\n" + (1...4).map { "Paragraph \($0), with a [link](https://example.com)." }.joined(separator: "\n\n")
            + "\n\n" + table(rows: 2)
        #expect(ControlRoomWords.start(of: try blocks(text)).last?.kind.isWide == true)
        try await show(text) { place, window, _ in
            let shown = try await cut(text)
            await ControlRoomHosting.poll { abs(place.frame.height - shown - toggleHeight) <= 1 }
            #expect(hasOwnView(8, place, in: window))
            for y in stride(from: place.frame.height + 1, to: place.frame.height + 300, by: 4) {
                #expect(!hasOwnView(y, place, in: window), "\(y - place.frame.height) pt under the reply")
            }
        }
    }

    @Test func voiceOverReadsWhatACutReplyShows() async throws {
        func read(_ window: NSWindow) throws -> [String] {
            ControlRoomMarkdownViewTests.spoken(in: try #require(window.contentView)).map(\.words).filter { !$0.isEmpty }
        }
        // Six lines: six paragraphs, or a table's header with five rows.
        let paragraphs = (1...12).map { "Paragraph \($0)" }
        let cells = ["Step", "State"] + (1...20).flatMap { ["step \($0)", "done"] }
        for (text, all, count) in [(paragraphs.joined(separator: "\n\n"), paragraphs, 6), (table(rows: 20), cells, 12)] {
            let whole = height(of: try blocks(text), width: 400)
            try await show(text) { place, window, _ in
                let shown = try await cut(text)
                await ControlRoomHosting.poll { abs(place.frame.height - shown - toggleHeight) <= 1 }
                try await Task.sleep(for: .milliseconds(50))
                #expect(try read(window) == Array(all.prefix(count)) + [ControlRoomText.showMore])
                try await clickToggle(place, in: window)
                await ControlRoomHosting.poll { abs(place.frame.height - whole - toggleHeight) <= 1 }
                try await Task.sleep(for: .milliseconds(50))
                #expect(try read(window) == all + [ControlRoomText.showLess])
            }
        }
    }

    @Test func aCutTablesColumnsStayAsItOpens() async throws {
        // The widest cell far under the cut, in a row a cut table leaves out.
        let text = "| HH | HH |\n|---|---|\n" + (1...20).map { "| \($0 == 16 ? "a much wider cell than all the others" : "HHH") | HH |" }.joined(separator: "\n")
        let whole = height(of: try blocks(text), width: 400)
        try await show(text) { place, window, _ in
            let content = try #require(window.contentView)
            /// Where each column's words start in the first body row.
            @MainActor func columns() throws -> [CGFloat] {
                let pixels = try ControlRoomMarkdownViewTests.pixels(of: content, dark: false)
                return ControlRoomMarkdownViewTests.words(
                    in: pixels, ys: (place.frame.minY + 29)...(place.frame.minY + 42), page: .white
                ).map(\.lowerBound)
            }
            let shown = try await cut(text)
            await ControlRoomHosting.poll { abs(place.frame.height - shown - toggleHeight) <= 1 }
            let cut = try columns()
            try #require(cut.count == 2, "\(cut)")
            #expect(cut[1] > 210, "\(cut)")
            try await clickToggle(place, in: window)
            await ControlRoomHosting.poll { abs(place.frame.height - whole - toggleHeight) <= 1 }
            try await Task.sleep(for: .seconds(ControlRoomMotion.changeDuration + 0.1))
            #expect(try columns() == cut)
        }
        // The row that holds the width takes no height.
        guard case let .table(start)? = ControlRoomWords.start(of: try blocks(text)).first?.kind else { throw NotDrawn() }
        #expect(height(of: ControlRoomWords.start(of: try blocks(text)), width: 400) == height(of: try blocks(table(rows: start.rows.count)), width: 400))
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
