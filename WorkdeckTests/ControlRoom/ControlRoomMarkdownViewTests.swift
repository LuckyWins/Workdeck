import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// Markdown drawn in a feed bubble (feed markdown spec). Text, bars and lines are measured by layout and by the pixels
/// SwiftUI's renderer draws; code and tables lie in scroll views, which that renderer leaves out, so they are drawn and
/// scrolled in a window off every screen, their scroll views found in its view hierarchy.
@MainActor @Suite struct ControlRoomMarkdownViewTests {
    /// The chat panel at its narrowest.
    private static let width: CGFloat = 368
    /// Six columns, wider than the panel.
    private static let wideTable = """
        | Step number one | Table to be changed | Rows in the table | Lock that is taken | How to undo it | Who runs it |
        |---|---|---|---|---|---|
        | add the column | users.last_seen | 1.2 million | none at all | drop the column | the deploy job |
        | build the index | users_last_seen_idx | 1.2 million | none at all | drop the index | a person |
        """
    private static let wideCode = "```sql\nCREATE INDEX CONCURRENTLY users_last_seen_idx ON users (last_seen) WHERE last_seen IS NOT NULL;\n```"

    private func blocks(_ text: String) throws -> [FeedMarkdownBlock] {
        try #require(FeedMarkdown.parse(text))
    }

    private func view(_ text: String) throws -> ControlRoomMarkdownView {
        ControlRoomMarkdownView(blocks: try blocks(text))
    }

    private func rgb(_ hex: Int) -> Color {
        Color(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    // MARK: Inline styles

    /// The one run of `part` in `styled`, with its font as drawn.
    private func run(_ part: String, in styled: AttributedString) throws -> (font: Font.Resolved, color: Color?, runs: AttributedString) {
        let range = try #require(styled.range(of: part))
        let piece = AttributedString(styled[range])
        #expect(piece.runs.count == 1, "\(part) is in several runs")
        let font = try #require(piece.runs.first?.font)
        return (font.resolve(in: EnvironmentValues().fontResolutionContext), piece.runs.first?.foregroundColor, piece)
    }

    @Test func inlineStylesBecomeFonts() throws {
        let text = "plain **bold** *slanted* ***both*** ~~gone~~ `code()` **`boldcode`** [site](https://example.com) [file](Sources/a.swift)"
        let paragraph = try #require(try blocks(text).first?.text)
        for dark in [true, false] {
            let styled = ControlRoomMarkdownView.styled(paragraph, dark: dark)
            #expect(String(styled.characters) == String(paragraph.characters))

            let plain = try run("plain", in: styled)
            #expect(plain.font.pointSize == 13.5 && !plain.font.isBold && !plain.font.isItalic && !plain.font.isMonospaced)
            #expect(plain.color == nil)
            let bold = try run("bold", in: styled)
            #expect(bold.font.pointSize == 13.5 && bold.font.isBold && !bold.font.isItalic)
            let slanted = try run("slanted", in: styled)
            #expect(slanted.font.isItalic && !slanted.font.isBold)
            let both = try run("both", in: styled)
            #expect(both.font.isItalic && both.font.isBold)
            #expect(try run("gone", in: styled).runs.runs.first?.strikethroughStyle != nil)
            #expect(plain.runs.runs.first?.strikethroughStyle == nil)
            let code = try run("code()", in: styled)
            #expect(code.font.pointSize == 12.5 && code.font.isMonospaced && !code.font.isBold)
            #expect(code.runs.runs.first?.backgroundColor == nil)
            #expect(try run("boldcode", in: styled).font.isBold)

            let link = dark ? rgb(0x4DA3FF) : Color(nsColor: .linkColor)
            for part in ["site", "file"] {
                let color = try #require(try run(part, in: styled).color)
                var environment = EnvironmentValues()
                environment.colorScheme = dark ? .dark : .light
                let (found, expected) = (color.resolve(in: environment), link.resolve(in: environment))
                #expect(abs(found.red - expected.red) < 0.01 && abs(found.green - expected.green) < 0.01 && abs(found.blue - expected.blue) < 0.01)
            }
            // Only what opens is a link to SwiftUI.
            #expect(try run("site", in: styled).runs.runs.first?.link == URL(string: "https://example.com"))
            #expect(try run("file", in: styled).runs.runs.first?.link == nil)
        }
    }

    @Test func linksAreDrawnInTheLinkColor() throws {
        // Heavy strokes, so a pixel of the pure color is there; the accent color must not win over it.
        for text in ["# [HHHH](https://example.com)", "# [HHHH](Sources/a.swift)"] {
            let dark = try #require(ControlRoomPixels(try view(text), width: 120, dark: true))
            #expect(dark.contains(rgb(0x4DA3FF), inX: 0...60), "\(text), dark")
            let light = try #require(ControlRoomPixels(try view(text), width: 120, dark: false))
            #expect(light.contains(Color(nsColor: .linkColor), inX: 0...60), "\(text), light")
        }
    }

    @Test func headingsAreBold() throws {
        func font(_ level: Int) throws -> Font.Resolved {
            let block = try #require(try blocks(String(repeating: "#", count: level) + " Title").first)
            let styled = ControlRoomMarkdownView.styled(block.text, dark: true, look: .heading(level: level))
            return try run("Title", in: styled).font
        }
        for level in 1...2 {
            #expect(try font(level).pointSize == 15 && font(level).isBold)
        }
        for level in 3...6 {
            #expect(try font(level).pointSize == 13.5 && font(level).isBold)
        }
        // Its lines are 1.3 times 15 pt apart.
        let one = ControlRoomHosting.height(of: try view("One\n==="))
        let three = ControlRoomHosting.height(of: try view("One\nTwo\nThree\n==="))
        #expect(abs(three - one - 39) <= 1, "one \(one), three \(three)")
    }

    /// The roles and words VoiceOver would get for `view`, in order, groups left out for what they hold. The app builds
    /// that tree only for an assistive client, which it is told is there while this runs; nothing else runs on the main
    /// actor meanwhile.
    static func spoken(_ view: some View) -> [(role: NSAccessibility.Role?, words: String)] {
        spoken {
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(x: 0, y: 0, width: 300, height: 600)
            host.layoutSubtreeIfNeeded()
            return host
        }
    }

    /// The same for a view a window shows already.
    static func spoken(in host: NSView) -> [(role: NSAccessibility.Role?, words: String)] {
        spoken { host }
    }

    /// Presses the button `label` in a view a window shows, as VoiceOver does; whether there is one.
    static func press(_ label: String, in host: NSView) -> Bool {
        func find(_ element: NSObject) -> NSObject? {
            if value("accessibilityLabel", of: element) as? String == label { return element }
            return ((value("accessibilityChildren", of: element) as? [NSObject]) ?? []).lazy.compactMap(find).first
        }
        tellApp(true)
        defer { tellApp(false) }
        guard let button = find(host) else { return false }
        button.perform(NSSelectorFromString("accessibilityPerformPress"))
        return true
    }

    /// What `read` makes of each element VoiceOver would get in a view a window shows.
    static func elements<T>(in host: NSView, _ read: (NSObject) -> T?) -> [T] {
        func walk(_ element: NSObject) -> [T] {
            let children = (value("accessibilityChildren", of: element) as? [NSObject]) ?? []
            return (read(element).map { [$0] } ?? []) + children.flatMap(walk)
        }
        tellApp(true)
        defer { tellApp(false) }
        return ((value("accessibilityChildren", of: host) as? [NSObject]) ?? []).flatMap(walk)
    }

    private static func tellApp(_ isAssisted: Bool) {
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: isAssisted), with: "AXEnhancedUserInterface")
    }

    private static func value(_ name: String, of element: NSObject) -> Any? {
        let selector = NSSelectorFromString(name)
        return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
    }

    private static func spoken(_ makeHost: () -> NSView) -> [(role: NSAccessibility.Role?, words: String)] {
        func read(_ element: NSObject) -> [(role: NSAccessibility.Role?, words: String)] {
            let words = (value("accessibilityLabel", of: element) ?? value("accessibilityValue", of: element)) as? String
            let children = (value("accessibilityChildren", of: element) as? [NSObject]) ?? []
            if words == nil, !children.isEmpty { return children.flatMap(read) }
            return [((value("accessibilityRole", of: element) as? String).map(NSAccessibility.Role.init(rawValue:)), words ?? "")]
        }
        tellApp(true)
        defer { tellApp(false) }
        let host = makeHost()
        return ((value("accessibilityChildren", of: host) as? [NSObject]) ?? []).flatMap(read)
    }

    @Test func headingsAreHeadersToVoiceOver() throws {
        let read = Self.spoken(try view("# One\n\nText\n\n#### Four"))
        #expect(read.map(\.words) == ["One", "Text", "Four"])
        #expect(read.map(\.role) == [NSAccessibility.Role(rawValue: "AXHeading"), .staticText, NSAccessibility.Role(rawValue: "AXHeading")])
    }

    @Test func helpListsTheTargetsTheTextHides() throws {
        func text(_ text: String) throws -> AttributedString {
            try #require(try blocks(text).first?.text)
        }
        // Of links that open each has its own help; an address written out needs none. One with inline styles is one link.
        let links = ControlRoomMarkdownView.links(try text(
            "[the **docs**](https://example.com/docs), [a.swift](Sources/a.swift), https://example.com/a and [again](https://example.com/docs)"
        ))
        #expect(links.map(\.url.absoluteString) == ["https://example.com/docs", "https://example.com/a", "https://example.com/docs"])
        #expect(links.map(\.help) == ["https://example.com/docs", nil, "https://example.com/docs"])
        #expect(links.map(\.range) == [0..<8, 19..<40, 45..<50])
        #expect(ControlRoomMarkdownView.links(try text("no links, but [a.swift](Sources/a.swift)")).isEmpty)
        // Those that do not open share their text's, each target once.
        func targets(_ words: String) throws -> [String] { ControlRoomMarkdownView.inertTargets(try text(words)) }
        #expect(try targets("no links, [docs](https://example.com)") == [])
        #expect(try targets("[a](Sources/a.swift), [b.md](b.md) and [the **same**](Sources/a.swift)") == ["Sources/a.swift"])
    }

    @Test func aLinkUnderThePointerIsUnderlined() throws {
        let text = try #require(try blocks("[one](https://example.com/1) and [two **bold**](https://example.com/2)").first?.text)
        let links = ControlRoomMarkdownView.links(text)
        func underlined(_ link: ControlRoomMarkdownView.Link?) -> String {
            let styled = ControlRoomMarkdownView.styled(text, dark: true, underlined: link)
            return styled.runs.filter { $0.underlineStyle == .single }.map { String(styled[$0.range].characters) }.joined()
        }
        #expect(underlined(nil) == "")
        #expect(underlined(links[0]) == "one")
        #expect(underlined(links[1]) == "two bold")
    }

    /// Where each character of the first text in `blocks` is drawn, by its place in UTF-16, in the window.
    private final class Drawn {
        var characters: [Int: CGPoint] = [:]
        var opened: [String] = []
    }

    @Test func aClickOpensTheLinkUnderIt() async throws {
        // Characters of two units and of several before them, and a link that wraps to the next line.
        let text = "👍🏽 é [first](https://example.com/1) 🇪🇸 [second](https://example.com/2) and [a third one that wraps far on](https://example.com/3)"
        let blocks = try blocks(text)
        let words = String(blocks[0].text.characters)
        for cut in [nil, CGFloat(1_000)] {
            let drawn = Drawn()
            let view = ControlRoomMarkdownView(blocks: blocks, cut: cut)
                .environment(\.openURL, OpenURLAction { drawn.opened.append($0.absoluteString); return .handled })
                .backgroundPreferenceValue(Text.LayoutKey.self) { texts in
                    GeometryReader { proxy in
                        let places = texts.first.map { text in
                            let start = proxy.frame(in: .global).origin
                            let origin = proxy[text.origin]
                            let offset = ControlRoomMarkdownView.offsets(in: text.layout)
                            return text.layout.flatMap { $0 }.flatMap { $0 }.reduce(into: [Int: CGPoint]()) { places, glyph in
                                let bounds = glyph.typographicBounds.rect
                                guard let character = glyph.characterIndices.first else { return }
                                places[offset(character)] = CGPoint(x: start.x + origin.x + bounds.midX, y: start.y + origin.y + bounds.midY)
                            }
                        }
                        Color.clear.onChange(of: places, initial: true) { drawn.characters = $1 ?? [:] }
                    }
                }
                .frame(width: 200)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            try await ControlRoomGridViewsTests.show(view, size: CGSize(width: 240, height: 200)) { window in
                await ControlRoomHosting.poll { !drawn.characters.isEmpty }
                let lines = Set(drawn.characters.values.map { $0.y.rounded() })
                #expect(lines.count >= 2, "the third link does not wrap")
                for (word, url) in [("first", 1), ("second", 2), ("third", 3), ("wraps", 3), ("on", 3)] {
                    drawn.opened = []
                    let range = try #require(words.range(of: word, options: word == "on" ? .backwards : []))
                    let middle = words.utf16.distance(from: words.startIndex, to: range.lowerBound) + word.utf16.count / 2
                    ControlRoomGridViewsTests.click(at: try #require(drawn.characters[middle]), in: window)
                    await ControlRoomHosting.poll { !drawn.opened.isEmpty }
                    #expect(drawn.opened == ["https://example.com/\(url)"], "\(word), cut \(String(describing: cut))")
                }
                // Between them nothing opens.
                drawn.opened = []
                let and = try #require(words.range(of: "and"))
                ControlRoomGridViewsTests.click(at: try #require(drawn.characters[words.utf16.distance(from: words.startIndex, to: and.lowerBound) + 1]), in: window)
                try await Task.sleep(for: .milliseconds(100))
                #expect(drawn.opened.isEmpty)
            }
        }
    }

    // MARK: Layout

    @Test func blocksAreEightPointsApartAndListItemsTwo() throws {
        func height(_ text: String) throws -> CGFloat {
            ControlRoomHosting.height(of: try view(text).frame(width: 300))
        }
        let line = try height("One")
        #expect(try height("One\n\nTwo") == 2 * line + 8)
        #expect(try height("- One\n- Two\n- Three") == 3 * line + 4)
        // Around a list, and between an item's own paragraphs, blocks are apart as elsewhere.
        #expect(try height("One\n\n- Two\n- Three\n\nFour") == 4 * line + 18)
        #expect(try height("- One\n\n  Two") == 2 * line + 8)
        // Nested items too are items.
        #expect(try height("- One\n  - Two\n- Three") == 3 * line + 4)
        // Two lists in a row are two blocks, at the same depth as deeper.
        #expect(try height("- One\n- Two\n1. Three\n2. Four") == 4 * line + 12)
        #expect(try height("- One\n  - Two\n  1. Three\n- Four") == 4 * line + 12)
        // Items are items with a quote in them too; a quote itself is a block of its own.
        #expect(try height("- One\n\n  > Two\n- Three") == 3 * line + 10)
        #expect(try height("> - One\n> - > Two") == 2 * line + 2)
        #expect(try height("- One\n\n  > - Two") == 2 * line + 8)
        // A code block between items keeps its room.
        #expect(try height("- One\n\n  ```\n  code\n  ```\n- Two") == height("One\n\n```\ncode\n```\n\nTwo"))
    }

    /// `view` drawn at 200 pt, against the left edge.
    private func drawn(_ view: some View, dark: Bool = false) throws -> ControlRoomPixels {
        try #require(ControlRoomPixels(view.frame(maxWidth: .infinity, alignment: .leading), width: 200, dark: dark))
    }

    /// The first column with anything drawn at or after `x`.
    private func firstInk(from x: CGFloat, in pixels: ControlRoomPixels) -> CGFloat? {
        stride(from: x, to: pixels.size.width, by: 0.5).first { pixels.hasInk(inX: $0...$0) }
    }

    /// Where the text of `view` starts, looked for from `x`: its first ink less the "H"'s own space before it, which the
    /// same text alone shows.
    private func textStart(_ view: ControlRoomMarkdownView, from x: CGFloat) throws -> CGFloat {
        let bearing = try #require(firstInk(from: 0, in: try drawn(try self.view("HHH"))))
        return try #require(firstInk(from: x, in: try drawn(view))) - bearing
    }

    private func textStart(_ text: String, from x: CGFloat) throws -> CGFloat {
        try textStart(try view(text), from: x)
    }

    @Test func quotesAndListsIndent() throws {
        // One item alone in each view, its marker before the point searched from.
        let nested = try #require(FeedMarkdown.parse("- a\n  - HHH")?.last)
        #expect(nested.listDepth == 2)
        let item = ControlRoomMarkdownView(blocks: [nested])
        #expect(abs(try textStart(item, from: 32) - 36) <= 0.5)
        let pixels = try drawn(item)
        #expect(pixels.hasInk(inX: 18...32), "no marker in its column")
        #expect(!pixels.hasInk(inX: 0...17))
        #expect(abs(try textStart("- HHH", from: 14) - 18) <= 0.5)
        #expect(abs(try textStart("1. HHH", from: 14) - 18) <= 0.5)
        #expect(abs(try textStart("- [x] HHH", from: 14) - 18) <= 0.5)

        // A quote: the 2 pt bar, 8 pt, the text. Nested quotes add bars; the bars go before a list's marker.
        for dark in [true, false] {
            let bar = dark ? rgb(0x48484E) : Color(nsColor: .separatorColor)
            let quote = try drawn(try view("> > HHH").background(dark ? Color.black : .white), dark: dark)
            let middle = quote.size.height / 2
            if dark {
                #expect(quote.matches(bar, at: CGPoint(x: 1, y: middle), tolerance: 0.02))
                #expect(quote.matches(bar, at: CGPoint(x: 11, y: middle), tolerance: 0.02))
            } else {
                #expect(quote.color(at: CGPoint(x: 1, y: middle)).red < 0.95)
                #expect(quote.color(at: CGPoint(x: 11, y: middle)).red < 0.95)
            }
            #expect(quote.matches(dark ? .black : .white, at: CGPoint(x: 5, y: middle), tolerance: 0.02))
        }
        #expect(abs(try textStart("> HHH", from: 4) - 10) <= 0.5)
        #expect(abs(try textStart("> > HHH", from: 14) - 20) <= 0.5)
        #expect(abs(try textStart("> - HHH", from: 24) - 28) <= 0.5)
    }

    /// The columns of the 2 pt bars in the row `y` points down, by their left edges.
    private func bars(in pixels: ControlRoomPixels, at y: CGFloat) -> [CGFloat] {
        stride(from: CGFloat(0), to: pixels.size.width, by: 1).filter { pixels.matches(rgb(0x48484E), at: CGPoint(x: $0, y: y), tolerance: 0.02) && pixels.matches(rgb(0x48484E), at: CGPoint(x: $0 + 1.5, y: y), tolerance: 0.02) }
    }

    @Test func quotesAndListsKeepTheirOrder() throws {
        // Under the finding's text, inside its item: the bar 8 pt left of the log line, nothing at the bubble's edge.
        let inList = try drawn(try view("- finding\n\n  > HHH"), dark: true)
        #expect(bars(in: inList, at: inList.size.height - 1) == [18])
        let alone = try #require(FeedMarkdown.parse("- a\n\n  > HHH")?.last)
        #expect(abs(try textStart(ControlRoomMarkdownView(blocks: [alone]), from: 21) - 28) <= 0.5)
        // The item's marker stays before the quote it starts with.
        let first = try drawn(try view("- > HHH"), dark: true)
        #expect(bars(in: first, at: 1) == [18])
        #expect(first.hasInk(inX: 5...14) && !first.hasInk(inX: 0...4))
        // A list in a quote: the bar, then the marker, then the text.
        let inQuote = try drawn(try view("> - HHH"), dark: true)
        #expect(bars(in: inQuote, at: 1) == [0])
        #expect(inQuote.hasInk(inX: 15...24))
        // All three in turn.
        let turns = try drawn(try view("> - > HHH"), dark: true)
        #expect(bars(in: turns, at: 1) == [0, 28])
        #expect(turns.hasInk(inX: 15...24))
        #expect(abs(try textStart("> - > HHH", from: 31) - 38) <= 0.5)
    }

    @Test func aQuotesBarRunsOnBetweenItsParagraphs() throws {
        #expect(try drawn(try view("> HHH\n>\n> HHH"), dark: true).isInked(x: 1))
        // Only the quotes both share: the inner one starts with its own text.
        let nested = try drawn(try view("> HHH\n>\n> > HHH"), dark: true)
        #expect(nested.alpha(at: CGPoint(x: 1, y: nested.size.height / 2)) > 0.9)
        #expect(nested.alpha(at: CGPoint(x: 11, y: nested.size.height / 2)) < 0.1)
        // In an item too, but not from one item's quote, or one quote, to the next.
        #expect(try drawn(try view("- > HHH\n  >\n  > HHH"), dark: true).isInked(x: 19))
        #expect(try !drawn(try view("- > HHH\n- > HHH"), dark: true).isInked(x: 19))
        #expect(try !drawn(try view("> HHH\n\n> HHH"), dark: true).isInked(x: 1))
    }

    @Test func aWideMarkerMovesItsWholeListAndNoMore() throws {
        func placements(_ text: String) throws -> [ControlRoomMarkdownPlacement] {
            ControlRoomMarkdownPlacement.placements(of: try blocks(text))
        }
        #expect(try placements("- a\n- b\n  - c").map(\.textIndent) == [18, 18, 36])
        #expect(try placements("1. a\n2. b").map(\.textIndent) == [18, 18])
        // "10." is wider than its column: every item of the list moves with it, as far as it needs, and the list after
        // a paragraph is on its own.
        let long = (1...10).map { "\($0). a" }.joined(separator: "\n")
        let moved = try placements("\(long)\n\nText\n\n- b")
        #expect(Set(moved.prefix(10).map(\.textIndent)).count == 1)
        #expect(moved[0].textIndent > 18 && moved[0].textIndent <= 28)
        #expect(moved.suffix(2).map(\.textIndent) == [0, 18])
        // An ordered task's marker, with its sibling and an item's later paragraph in line; a nested list starts there.
        let tasks = try placements("1. [ ] a\n\n   more\n2. b\n   - c")
        #expect(tasks[0].textIndent > 28 && tasks[0].textIndent <= 34)
        #expect(tasks[1].textIndent == tasks[0].textIndent && tasks[2].textIndent == tasks[0].textIndent)
        #expect(tasks[3].textIndent == tasks[0].textIndent + 18)
        // Numbers after bullets are another list, whose wide markers do not move the bullets, also when both are nested.
        let two = try placements("- a\n- b\n1. [ ] c")
        #expect(two[0].textIndent == 18 && two[1].textIndent == 18 && two[2].textIndent > 28)
        let deeper = try placements("- a\n  - b\n  1. [ ] c")
        #expect(deeper[1].textIndent == 36 && deeper[2].textIndent > 46)
        // Drawn on one line in it.
        let marker = try drawn(try view("1. [ ] HHH"))
        #expect(marker.size.height == ControlRoomHosting.height(of: try view("HHH")))
    }

    @Test func aLongWordWrapsInsideTheBubble() throws {
        let word = String(repeating: "abcdefghij", count: 12)
        for text in [word, "- \(word)", "> \(word)", "# \(word)", "`\(word)`"] {
            for offered in [Self.width, 200] {
                // On a wider canvas, where ink past the offered width would show.
                let canvas = try view(text).frame(width: offered, alignment: .leading).frame(width: offered + 400, alignment: .leading)
                let pixels = try #require(ControlRoomPixels(canvas, width: offered + 400))
                #expect(!pixels.hasInk(inX: offered...(offered + 399)), "\(text.prefix(3)) runs past \(offered)")
                #expect(pixels.hasInk(inX: (offered - 20)...offered), "\(text.prefix(3)) stops short of \(offered)")
                #expect(pixels.size.height > 40, "\(text.prefix(3)) did not wrap")
            }
        }
        // Text alone hugs what it says.
        #expect(ControlRoomHosting.size(of: try view("Short").frame(maxWidth: Self.width, alignment: .leading).fixedSize()).width < 60)
    }

    @Test func takesFullWidthOnlyForWideKinds() throws {
        #expect(try ControlRoomMarkdownView.takesFullWidth(blocks("Text\n\n| a |\n|---|\n| b |")))
        #expect(try ControlRoomMarkdownView.takesFullWidth(blocks("```\ncode\n```")))
        #expect(try ControlRoomMarkdownView.takesFullWidth(blocks("One\n\n---\n\nTwo")))
        #expect(try !ControlRoomMarkdownView.takesFullWidth(blocks("# One\n\nText `code`\n\n- a\n- b\n\n> quote")))
        #expect(!ControlRoomMarkdownView.takesFullWidth([]))
    }

    @Test func aRuleRunsAcrossTheBubble() throws {
        let pixels = try #require(ControlRoomPixels(try view("---").background(Color.white), width: 200))
        #expect(pixels.size.height == 1)
        for x in [CGFloat(1), 100, 199] {
            #expect(pixels.color(at: CGPoint(x: x, y: 0.5)).red < 0.95)
        }
    }

    // MARK: Code and tables, in a window

    /// Says it is on a screen while it stays off every one: a SwiftUI scroll view takes no wheel events in a window
    /// without a screen, whose refresh it scrolls by.
    private final class ScreenedWindow: OffscreenWindow {
        override var screen: NSScreen? { NSScreen.screens.first }
        override var deepestScreen: NSScreen? { NSScreen.screens.first }
        override var occlusionState: NSWindow.OcclusionState { [.visible] }
    }

    /// Shows `content` at `size` in a window off every screen, for `body`.
    private func show(_ content: some View, size: CGSize, dark: Bool = true, _ body: (NSView) async throws -> Void) async throws {
        let host = NSHostingView(rootView: content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.sizingOptions = []
        try await Self.withWindow(host, size: size) {
            await ControlRoomHosting.poll { !Self.sideways(in: host).isEmpty }
            host.layoutSubtreeIfNeeded()
            try await body(host)
        }
    }

    /// Runs `body` with `content` in a window off every screen.
    private static func withWindow(_ content: NSView, size: CGSize, _ body: () async throws -> Void) async throws {
        let window = ScreenedWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.orderFrontRegardless()
        defer {
            window.close()
            window.contentView = nil
        }
        content.layoutSubtreeIfNeeded()
        try await body()
    }

    /// The scroll views of the blocks (not the feed's own around them).
    private static func sideways(in host: NSView) -> [NSScrollView] {
        ControlRoomGridViewsTests.views(NSScrollView.self, in: host).filter { ($0.documentView?.frame.height ?? 0) <= $0.frame.height + 1 }
    }

    private struct NotDrawn: Error {}

    /// `host` as drawn in its window.
    static func pixels(of host: NSView, dark: Bool) throws -> ControlRoomPixels {
        let scale = ControlRoomPixels.scale
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * scale), pixelsHigh: Int(host.bounds.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )?.retagging(with: .sRGB) else { throw NotDrawn() }
        rep.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let image = rep.cgImage, let pixels = ControlRoomPixels(image, dark: dark) else { throw NotDrawn() }
        return pixels
    }

    @Test func aCodeBlockHasItsBackgroundAndScrolls() async throws {
        for dark in [true, false] {
            let page = dark ? Color.black : .white
            try await show(try view(Self.wideCode).background(page), size: CGSize(width: Self.width, height: 80), dark: dark) { host in
                let scrolls = Self.sideways(in: host)
                try #require(scrolls.count == 1)
                let document = try #require(scrolls[0].documentView)
                #expect(scrolls[0].frame.width == Self.width)
                #expect(document.frame.width > Self.width + 100, "the line wrapped")
                // One line of 12 pt SF Mono and 8 pt over and under it (a scroll bar that always shows lies under that).
                let height = scrolls[0].contentView.frame.height
                #expect(abs(height - 31) <= 1, "\(height)")

                let pixels = try Self.pixels(of: host, dark: dark)
                // Between the border and the text, at both ends of the box, and its border.
                for x in [CGFloat(5), 200, Self.width - 5] {
                    let fill = CGPoint(x: x, y: 4)
                    let border = CGPoint(x: x + (x < 10 ? 5 : 0) - (x > 300 ? 5 : 0), y: 0.5)
                    if dark {
                        #expect(pixels.matches(rgb(0x1B1C20), at: fill, tolerance: 0.02), "\(pixels.color(at: fill))")
                        #expect(pixels.matches(rgb(0x34353B), at: border, tolerance: 0.02), "\(pixels.color(at: border))")
                    } else {
                        let expected = Self.over(white: .quaternarySystemFill)
                        #expect(abs(pixels.color(at: fill).red - expected) < 0.02, "\(pixels.color(at: fill)), expected \(expected)")
                        #expect(pixels.color(at: border).red < expected - 0.02)
                    }
                }
                // Radius 8: the corner is the page's.
                #expect(pixels.matches(page, at: CGPoint(x: 0.5, y: 0.5), tolerance: 0.05))
            }
        }
    }

    @Test func codeHasItsColors() throws {
        let code = try #require(try blocks("```swift\nlet a = \"b\" // c\n```").first?.text)
        for dark in [true, false] {
            let colored = ControlRoomMarkdownView.colored(code, dark: dark)
            #expect(String(colored.characters) == String(code.characters))
            for (part, role) in [("let", FeedCodeRole.keyword), ("\"b\"", .string), ("// c", .comment)] {
                let range = try #require(colored.range(of: part))
                #expect(colored[range].runs.map(\.foregroundColor) == [ControlRoomMarkdownMetrics.code(role, dark: dark)], "\(part)")
            }
            // The rest is the text's own color.
            let rest = try #require(colored.range(of: "a ="))
            #expect(colored[rest].runs.allSatisfy { $0.foregroundColor == nil })
        }
        // Without a language nothing has a color, and a cut block keeps what it has.
        let plain = try #require(try blocks("```\nlet a = 1\n```").first?.text)
        #expect(ControlRoomMarkdownView.colored(plain, dark: true) == plain)
        let long = try blocks("```swift\n" + String(repeating: "let a = 1\n", count: 50) + "```")
        let start = try #require(ControlRoomWords.start(of: long).first?.text)
        #expect(start.runs.filter { $0[FeedCodeHighlighter.RoleAttribute.self] == .keyword }.count == 7)
    }

    /// The red of `color` drawn on white in the light appearance.
    private static func over(white color: NSColor) -> Double {
        var parts = (red: 0.0, alpha: 0.0)
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            guard let srgb = color.usingColorSpace(.sRGB) else { return }
            parts = (srgb.redComponent, srgb.alphaComponent)
        }
        return parts.red * parts.alpha + 1 - parts.alpha
    }

    /// The runs of `xs` with ink in the points `ys`: words, whose letters are less than `gap` apart.
    static func words(in pixels: ControlRoomPixels, ys: ClosedRange<CGFloat>, page: Color, gap: CGFloat = 8) -> [ClosedRange<CGFloat>] {
        var found: [ClosedRange<CGFloat>] = []
        for x in stride(from: CGFloat(0), to: pixels.size.width, by: 0.5) {
            let inked = stride(from: ys.lowerBound, through: ys.upperBound, by: 0.5).contains { !pixels.matches(page, at: CGPoint(x: x, y: $0), tolerance: 0.3) }
            guard inked else { continue }
            if let last = found.last, x - last.upperBound < gap {
                found[found.count - 1] = last.lowerBound...x
            } else {
                found.append(x...x)
            }
        }
        return found
    }

    @Test func aTableLinesUpItsColumns() async throws {
        let table = """
            | HH | Middle | Right |
            |---|:-:|--:|
            | HHHHHHHHHH | HH | HH |
            | HHH | HHHHHHHH | HHHHHHHH |
            """
        // "HH" and "HHH…" start with the same letter, so a column's words start (or end) at the same x.
        try await show(try view(table).background(Color.black), size: CGSize(width: Self.width, height: 100)) { host in
            let pixels = try Self.pixels(of: host, dark: true)
            let line = rgb(0x4A4B53)
            let height = try #require(Self.sideways(in: host).first).contentView.frame.height
            // Each line is 1 pt, two pixels: around the table, under the header and under the first row.
            let ys = stride(from: CGFloat(0), to: height, by: 0.5).filter { y in
                [CGFloat(20), 60, 120, 340].allSatisfy { pixels.matches(line, at: CGPoint(x: $0, y: y), tolerance: 0.02) }
            }
            try #require(ys.count == 8, "\(ys)")
            #expect(ys[0] == 0 && ys[7] == height - 0.5)
            let (header, row) = (ys[2], ys[4])
            #expect(header < row && row < height - 15 && height < 90)
            // Between the columns from top to bottom, and at both sides, the last column's reaching the right edge.
            let middle = header + 6
            let xs = stride(from: CGFloat(0), to: Self.width, by: 0.5).filter { x in
                [CGFloat(10), middle, height - 10].allSatisfy { pixels.matches(line, at: CGPoint(x: x, y: $0), tolerance: 0.02) }
            }
            try #require(xs.count == 8, "\(xs)")
            #expect(xs[0] == 0 && xs[7] == Self.width - 0.5)
            // The header has a fill, the rows the bubble's own.
            #expect(pixels.matches(rgb(0x34353B), at: CGPoint(x: 4, y: header - 3), tolerance: 0.02))
            #expect(pixels.matches(.black, at: CGPoint(x: 4, y: header + 4), tolerance: 0.02))
            // Radius 8: the corner is the bubble's.
            #expect(pixels.matches(.black, at: CGPoint(x: 0.5, y: 0.5), tolerance: 0.05))

            // The words of each column, between its lines.
            let columns = [2...(xs[2] - 2), (xs[3] + 2)...(xs[4] - 2), (xs[5] + 2)...(Self.width - 3)]
            @MainActor func words(_ ys: ClosedRange<CGFloat>, page: Color) -> [ClosedRange<CGFloat>] {
                let all = Self.words(in: pixels, ys: ys, page: page)
                return columns.compactMap { column in all.first { column.contains($0.lowerBound) && column.contains($0.upperBound) } }
            }
            let lines = [
                words(3...(header - 1), page: rgb(0x34353B)), words((header + 1.5)...(row - 1), page: .black),
                words((row + 1.5)...(height - 3), page: .black),
            ]
            try #require(lines.allSatisfy { $0.count == 3 }, "\(lines)")
            #expect(lines.allSatisfy { abs($0[0].lowerBound - 11) <= 1.5 && abs($0[2].upperBound - (Self.width - 10)) <= 2 }, "\(lines)")
            // The header's letters are #C7C7CC at their heaviest, the rows' brighter.
            #expect(abs(brightest(in: pixels, ys: 0...(header - 1)) - Double(0xC7) / 255) <= 0.02)
            #expect(brightest(in: pixels, ys: (header + 1.5)...(row - 1)) > 0.82)
            func spread(_ values: [CGFloat]) -> CGFloat { (values.max() ?? 0) - (values.min() ?? 0) }
            #expect(spread(lines.map { $0[0].lowerBound }) <= 0.5, "\(lines)")
            // Centered, and against the right: the last cells' ends, the header's "t" a little off an "H".
            #expect(spread(lines.map { ($0[1].lowerBound + $0[1].upperBound) / 2 }) <= 1, "\(lines)")
            #expect(spread(lines.map { $0[2].upperBound }) <= 1.5, "\(lines)")
        }
        // On a light window: the separator over the page, between all four rows and around them.
        let leading = "| HH | HH |\n|---|---|\n| HHHHHHHHHH | HHHH |\n| HHH | HHHHHHHH |\n| H | H |"
        try await show(try view(leading).background(Color.white), size: CGSize(width: Self.width, height: 130), dark: false) { host in
            let pixels = try Self.pixels(of: host, dark: false)
            let height = try #require(Self.sideways(in: host).first).contentView.frame.height
            let separator = Self.over(white: .separatorColor)
            let ruled = stride(from: CGFloat(0), to: height, by: 0.5).filter { y in
                [CGFloat(20), 170, 340].allSatisfy { abs(pixels.color(at: CGPoint(x: $0, y: y)).red - separator) <= 0.03 }
            }
            // Three lines, the bottom of the box and its top, which lies over the header's fill.
            #expect(ruled.count >= 8 && ruled.last == height - 0.5, "\(ruled), expected \(separator)")
        }
    }

    /// The red of the brightest pixel in the rows `ys`.
    private func brightest(in pixels: ControlRoomPixels, ys: ClosedRange<CGFloat>) -> Double {
        var found = 0.0
        for y in stride(from: ys.lowerBound, through: ys.upperBound, by: 0.5) {
            for x in stride(from: CGFloat(0), to: pixels.size.width, by: 0.5) {
                found = max(found, pixels.color(at: CGPoint(x: x, y: y)).red)
            }
        }
        return found
    }

    @Test func aTableInAListFillsWhatTheItemLeaves() async throws {
        for (text, start) in [("- | HH | HH |\n  |---|--:|\n  | HHH | HHH |", CGFloat(18)), ("- a\n\n  > | HH | HH |\n  > |---|--:|\n  > | HHH | HHH |", 28)] {
            try await show(try view(text).background(Color.black), size: CGSize(width: 240, height: 100)) { host in
                let scroll = try #require(Self.sideways(in: host).first)
                let table = scroll.convert(scroll.bounds, to: host)
                #expect(table.minX == start)
                #expect(scroll.frame.width == 240 - start)
                // SwiftUI's first pass gives the table the window's width.
                let fills = await ControlRoomHosting.poll { abs((scroll.documentView?.frame.width ?? 0) - scroll.frame.width) <= 0.5 }
                #expect(fills, "the table is \(scroll.documentView?.frame.width ?? 0) wide in \(scroll.frame.width)")
                let pixels = try Self.pixels(of: host, dark: true)
                let line = stride(from: CGFloat(0), to: pixels.size.height, by: 0.5).filter { y in
                    // Not the box's own top and bottom.
                    y > table.minY + 5 && y < table.maxY - 5
                        && [start + 0.5, 100, 239.5].allSatisfy { pixels.matches(rgb(0x4A4B53), at: CGPoint(x: $0, y: y), tolerance: 0.02) }
                }
                #expect(line.count == 2, "the header's line does not run from the item's text to the right edge")
            }
        }
    }

    @Test func aBlockThatFitsDoesNotBounceSideways() async throws {
        for text in ["```\nshort\n```", "| a | b |\n|---|---|\n| c | d |"] {
            try await show(try view(text), size: CGSize(width: Self.width, height: 100)) { host in
                let scroll = try #require(Self.sideways(in: host).first)
                #expect(scroll.horizontalScrollElasticity == .none, "\(text.prefix(8))")
            }
        }
    }

    @Test func aMarkerStandsAtTheFirstLineOfCodeAndTables() async throws {
        for (text, letterX) in [("1. ```\n   HHH\n   HHH\n   ```", CGFloat(30)), ("1. | HH | HH |\n   |---|---|\n   | HH | HH |", 18)] {
            try await show(try view(text).background(Color.white), size: CGSize(width: 200, height: 60), dark: false) { host in
                let pixels = try Self.pixels(of: host, dark: false)
                /// Where the ink of the first line in `xs` ends: the line both stand on.
                @MainActor func bottom(_ xs: ClosedRange<CGFloat>) -> CGFloat? {
                    let inked = stride(from: CGFloat(3), to: 24, by: 0.5).filter { y in
                        stride(from: xs.lowerBound, through: xs.upperBound, by: 0.5).contains { pixels.color(at: CGPoint(x: $0, y: y)).red < 0.7 }
                    }
                    return inked.last
                }
                let marker = try #require(bottom(1...9), "no marker by the first line")
                let line = try #require(bottom(letterX...(letterX + 12)))
                #expect(abs(marker - line) <= 0.5, "\(marker), the text at \(line)")
            }
        }
    }

    @Test func tableTextIsSmallerAndItsHeaderSemibold() throws {
        let block = try #require(try blocks("| Name | Is |\n|---|---|\n| cell `mono` | **b** |").first)
        guard case let .table(table) = block.kind else { throw NotDrawn() }
        let header = try run("Name", in: ControlRoomMarkdownView.styled(table.header[0], dark: true, look: .tableHeader)).font
        let semibold = Font.system(size: 12, weight: .semibold).resolve(in: EnvironmentValues().fontResolutionContext)
        #expect(header == semibold)
        let cell = ControlRoomMarkdownView.styled(table.rows[0][0], dark: true, look: .tableCell)
        #expect(try run("cell", in: cell).font.pointSize == 12.5)
        // As the canvas draws code in a cell.
        #expect(try run("mono", in: cell).font.pointSize == 12 && run("mono", in: cell).font.isMonospaced)
    }

    @Test func aWideTableScrollsInsideTheBubble() async throws {
        try await show(try view(Self.wideTable), size: CGSize(width: Self.width, height: 100)) { host in
            let scrolls = Self.sideways(in: host)
            try #require(scrolls.count == 1)
            #expect(scrolls[0].frame.width == Self.width)
            let document = try #require(scrolls[0].documentView)
            #expect(document.frame.width > Self.width + 100)
            // No cell wraps: three lines of text, their padding and the lines between.
            let height = scrolls[0].contentView.frame.height
            #expect(height < 80, "\(height)")
        }
    }

    // MARK: Scrolling inside the feed

    /// A wheel event as a mouse sends it, or as a trackpad does (`phase`).
    private func wheel(x: Int32 = 0, y: Int32 = 0, phase: CGScrollPhase? = nil) throws -> NSEvent {
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: phase == nil ? .line : .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0
        ))
        if let phase {
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        }
        return try #require(NSEvent(cgEvent: event))
    }

    /// The view in `host` under the middle of `scroll`, which the window would send a wheel event to.
    private func viewUnderPointer(over scroll: NSScrollView, in host: NSView) throws -> NSView {
        let middle = scroll.convert(CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
        let superview = try #require(host.superview)
        let target = try #require(host.hitTest(superview.convert(middle, from: nil)))
        #expect(target.isDescendant(of: scroll), "the pointer is over \(type(of: target))")
        return target
    }

    /// Which of some scroll views the user scrolls, by AppKit's own notifications.
    @MainActor private final class LiveScrolls: NSObject {
        private var began: [NSScrollView] = []
        private var running: Set<ObjectIdentifier> = []

        init(of scrolls: [NSScrollView]) {
            super.init()
            for scroll in scrolls {
                let center = NotificationCenter.default
                center.addObserver(self, selector: #selector(willStart), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
                center.addObserver(self, selector: #selector(didEnd), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            }
        }

        @objc private func willStart(_ notification: Notification) {
            guard let scroll = notification.object as? NSScrollView else { return }
            began.append(scroll)
            running.insert(ObjectIdentifier(scroll))
        }

        @objc private func didEnd(_ notification: Notification) {
            guard let scroll = notification.object as? NSScrollView else { return }
            running.remove(ObjectIdentifier(scroll))
        }

        /// The views that began to scroll since the last call, once all have ended.
        func take() async -> [NSScrollView] {
            await ControlRoomHosting.poll { running.isEmpty }
            defer { began = [] }
            return began
        }
    }

    /// In the feed's own scroll view a vertical wheel over a wide table or code block scrolls the feed, and a horizontal
    /// one the block. SwiftUI's scroll views move with the display's refresh, which a sleeping display does not give, so
    /// this asks which of them begins to scroll; `aVerticalWheelOverABlockMovesWhatHoldsIt` sees one move.
    @Test(arguments: [false, true]) func aSidewaysScrollLeavesTheFeedItsWheel(trackpad: Bool) async throws {
        let markdown = try view("\(Self.wideTable)\n\n\(Self.wideCode)")
        let content = ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 8) {
                Color.clear.frame(height: 60)
                markdown
                Color.clear.frame(height: 2_000)
            }
        }
        try await show(content, size: CGSize(width: Self.width, height: 400)) { host in
            let feed = try #require(ControlRoomGridViewsTests.views(NSScrollView.self, in: host).first {
                ($0.documentView?.frame.height ?? 0) > 1_000
            })
            let blocks = Self.sideways(in: host)
            try #require(blocks.count == 2)
            let scrolls = LiveScrolls(of: [feed] + blocks)
            @MainActor func send(x: Int32 = 0, y: Int32 = 0, over block: NSScrollView) async throws -> [NSScrollView] {
                let target = try viewUnderPointer(over: block, in: host)
                if trackpad {
                    for phase in [CGScrollPhase.began, .changed, .changed] {
                        target.scrollWheel(with: try wheel(x: x * 10, y: y * 10, phase: phase))
                    }
                    target.scrollWheel(with: try wheel(phase: .ended))
                } else {
                    target.scrollWheel(with: try wheel(x: x, y: y))
                }
                return await scrolls.take()
            }
            for block in blocks {
                #expect((block.documentView?.frame.width ?? 0) > block.contentView.bounds.width + 100, "nothing to scroll sideways")
                let vertical = try await send(y: -3, over: block)
                #expect(vertical.contains(feed), "a vertical wheel did not reach the feed")
                let sideways = try await send(x: -3, over: block)
                #expect(sideways.contains(block), "a horizontal wheel did not scroll the block")
                #expect(!sideways.contains(feed), "a horizontal wheel went to the feed")
            }
        }
    }

    /// An AppKit scroll view, which moves off every screen too; it asks for the wheel events the views in it do not use,
    /// as SwiftUI's do of one another.
    private final class AppKitFeed: NSScrollView {
        final class Document: NSView {
            override var isFlipped: Bool { true }
        }

        override func wantsForwardedScrollEvents(for axis: NSEvent.GestureAxis) -> Bool {
            axis == .vertical
        }
    }

    /// The same blocks where the feed can be seen to move: a vertical wheel over one does move it.
    @Test func aVerticalWheelOverABlockMovesWhatHoldsIt() async throws {
        let markdown = try view("\(Self.wideTable)\n\n\(Self.wideCode)")
        let host = NSHostingView(rootView: markdown.frame(width: Self.width))
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        let feed = AppKitFeed(frame: CGRect(x: 0, y: 0, width: Self.width, height: 400))
        feed.hasVerticalScroller = true
        let document = AppKitFeed.Document(frame: CGRect(x: 0, y: 0, width: Self.width, height: 2_000))
        document.addSubview(host)
        feed.documentView = document
        try await Self.withWindow(feed, size: feed.frame.size) {
            await ControlRoomHosting.poll { Self.sideways(in: host).count == 2 }
            let blocks = Self.sideways(in: host)
            try #require(blocks.count == 2)
            for block in blocks {
                let before = feed.contentView.bounds.minY
                let target = try viewUnderPointer(over: block, in: host)
                let event = try wheel(y: -3)
                // Sent until it moves: AppKit loses the first events of a window that never scrolled.
                let moved = await ControlRoomHosting.poll {
                    target.scrollWheel(with: event)
                    return feed.contentView.bounds.minY > before + 1
                }
                #expect(moved, "a vertical wheel over a block did not move the feed")
                #expect(block.contentView.bounds.origin == .zero)
            }
        }
    }
}

private extension ControlRoomPixels {
    /// Whether the column at `x` is drawn from top to bottom.
    func isInked(x: CGFloat) -> Bool {
        stride(from: CGFloat(0.5), to: size.height, by: 0.5).allSatisfy { alpha(at: CGPoint(x: x, y: $0)) > 0.9 }
    }
}
