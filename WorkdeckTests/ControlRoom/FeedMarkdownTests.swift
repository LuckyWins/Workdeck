import Testing
import Foundation
@testable import Workdeck

@Suite struct FeedMarkdownTests {
    private func blocks(_ text: String) throws -> [FeedMarkdownBlock] {
        try #require(FeedMarkdown.parse(text))
    }

    private func characters(_ text: AttributedString) -> String {
        String(text.characters)
    }

    /// The runs that hold `part`, the first place it appears in `text`.
    private func runs(of part: String, in text: AttributedString) throws -> [AttributedString.Runs.Run] {
        let range = try #require(text.range(of: part))
        return Array(text[range].runs)
    }

    private func intent(of part: String, in text: AttributedString) throws -> InlinePresentationIntent? {
        let intents = try runs(of: part, in: text).map(\.inlinePresentationIntent)
        #expect(Set(intents).count == 1)
        return intents.first ?? nil
    }

    private struct NotATable: Error {}

    private func table(_ block: FeedMarkdownBlock?) throws -> FeedMarkdownTable {
        guard case let .table(table) = block?.kind else { throw NotATable() }
        return table
    }

    @Test func headingsAndParagraphs() throws {
        let parsed = try blocks("# One\n\nText\n\n### Three")
        #expect(parsed.map(\.kind) == [.heading(level: 1), .paragraph, .heading(level: 3)])
        #expect(parsed.map { characters($0.text) } == ["One", "Text", "Three"])
        #expect(parsed.allSatisfy { $0.listDepth == 0 && $0.listMarker == nil && $0.quoteDepth == 0 })
    }

    @Test func inlineTraitsSurvive() throws {
        let text = try #require(try blocks("**b** *i* ~~s~~ `c`").first).text
        #expect(characters(text) == "b i s c")
        #expect(try intent(of: "b", in: text) == .stronglyEmphasized)
        #expect(try intent(of: "i", in: text) == .emphasized)
        #expect(try intent(of: "s", in: text) == .strikethrough)
        #expect(try intent(of: "c", in: text) == .code)
    }

    @Test func onlyWebLinksOpen() throws {
        let written = try #require(try blocks("[a](https://x.y) [f](Sources/a.swift) [m](mailto:a@b.c)").first).text
        #expect(characters(written) == "a f m")
        let web = try runs(of: "a", in: written)
        #expect(web.map(\.link) == [URL(string: "https://x.y")])
        #expect(web.map { $0[FeedMarkdown.InertLinkAttribute.self] } == [nil])
        let file = try runs(of: "f", in: written)
        #expect(file.map(\.link) == [nil])
        #expect(file.map { $0[FeedMarkdown.InertLinkAttribute.self] } == [URL(string: "Sources/a.swift")])
        let mail = try runs(of: "m", in: written)
        #expect(mail.map(\.link) == [nil])
        #expect(mail.map { $0[FeedMarkdown.InertLinkAttribute.self] } == [URL(string: "mailto:a@b.c")])

        // A bare URL is a link without the sentence's full stop.
        let bare = try #require(try blocks("see https://x.y/z.").first).text
        #expect(characters(bare) == "see https://x.y/z.")
        let linked = bare.runs.filter { $0.link != nil }
        #expect(linked.map { characters(AttributedString(bare[$0.range])) } == ["https://x.y/z"])
        #expect(linked.map(\.link) == [URL(string: "https://x.y/z")])

        // Inside inline code it stays code.
        let code = try #require(try blocks("open `https://x.y`").first).text
        #expect(code.runs.allSatisfy { $0.link == nil && $0[FeedMarkdown.InertLinkAttribute.self] == nil })
        #expect(try intent(of: "https://x.y", in: code) == .code)
    }

    @Test func singleNewlinesStayLineBreaks() throws {
        let parsed = try blocks("one\ntwo")
        #expect(parsed.map(\.kind) == [.paragraph])
        #expect(parsed.map { characters($0.text) } == ["one\ntwo"])
        // Two trailing spaces and a backslash break the line too.
        #expect(try blocks("one  \ntwo").map { characters($0.text) } == ["one\ntwo"])
        #expect(try blocks("one\\\ntwo").map { characters($0.text) } == ["one\ntwo"])
    }

    @Test func listsCarryMarkersAndDepth() throws {
        let parsed = try blocks("- a\n- b\n  1. c\n  2. d\n- [ ] e\n- [x] f")
        #expect(parsed.map(\.listMarker) == ["•", "•", "1.", "2.", "☐", "☑"])
        #expect(parsed.map(\.listDepth) == [1, 1, 2, 2, 1, 1])
        #expect(parsed.map { characters($0.text) } == ["a", "b", "c", "d", "e", "f"])
        #expect(parsed.allSatisfy { $0.kind == .paragraph && $0.quoteDepth == 0 })

        #expect(try blocks("3. x\n4. y").map(\.listMarker) == ["3.", "4."])
    }

    @Test func anOrderedTaskItemKeepsItsNumber() throws {
        let parsed = try blocks("1. [ ] g\n2. [x] h")
        #expect(parsed.map(\.listMarker) == ["1. ☐", "2. ☑"])
        #expect(parsed.map { characters($0.text) } == ["g", "h"])
    }

    @Test func theSpacesAfterATaskBoxAreTrimmed() throws {
        let parsed = try blocks("- [ ]  two spaces\n- [x]\tafter a tab")
        #expect(parsed.map(\.listMarker) == ["☐", "☑"])
        #expect(parsed.map { characters($0.text) } == ["two spaces", "after a tab"])
    }

    @Test func footnoteDefinitionsKeepTheirWords() throws {
        // The parser would read a definition as a link reference and drop it.
        let parsed = try blocks("text[^1]\n\n[^1]: note\n\n   [^two words]: other")
        #expect(parsed.map { characters($0.text) } == ["text[^1]", "[^1]: note", "[^two words]: other"])
        #expect(parsed.allSatisfy { $0.text.runs.allSatisfy { $0.link == nil && $0[FeedMarkdown.InertLinkAttribute.self] == nil } })
        // Inside a fence it stays code as written; a shorter fence inside a longer one does not close it.
        let fenced = try blocks("````\n```\n[^1]: code\n````\n\n~~~\n[^2]: more\n~~~")
        #expect(fenced.map(\.kind) == [.code, .code])
        #expect(fenced.map(\.text) == [AttributedString("```\n[^1]: code"), AttributedString("[^2]: more")])
    }

    @Test func aLongTableParsesInLinearTime() throws {
        // 45 000 rows (a row needs no pipes once the table has begun): copying the rows for every cell takes seconds.
        let text = "| h |\n|---|\n" + String(repeating: "1\n", count: 45_000)
        var parsed: [FeedMarkdownBlock] = []
        let elapsed = try ContinuousClock().measure { parsed = try blocks(text) }
        #expect(try table(parsed.first).rows.count == 45_000)
        #expect(elapsed < .seconds(2))
    }

    @Test func blocksInsideListsAndQuotesKeepTheirNesting() throws {
        let item = try blocks("- item\n\n  ```\n  let a = 1\n  ```\n- next")
        #expect(item.map(\.kind) == [.paragraph, .code, .paragraph])
        #expect(item.map(\.listDepth) == [1, 1, 1])
        #expect(item.map(\.listMarker) == ["•", nil, "•"])
        #expect(characters(item[1].text) == "let a = 1")

        let quoted = try blocks("> | a | b |\n> |---|---|\n> | 1 | 2 |")
        #expect(quoted.count == 1)
        #expect(quoted.map(\.quoteDepth) == [1])
        #expect(try table(quoted.first).rows.map { $0.map(characters) } == [["1", "2"]])

        #expect(try blocks("> > deep").map(\.quoteDepth) == [2])

        // Past six levels a block reads as the sixth.
        #expect(try blocks("> > > > > > > > deep").map(\.quoteDepth) == [6])
        let deepList = (0..<8).map { String(repeating: "  ", count: $0) + "- l\($0 + 1)" }.joined(separator: "\n")
        #expect(try blocks(deepList).map(\.listDepth) == [1, 2, 3, 4, 5, 6, 6, 6])
    }

    /// The containers of each block, outermost first: "q" a quote, "l" a list.
    private func containers(_ text: String) throws -> [String] {
        try blocks(text).map { block in
            block.containers.map { container in
                switch container {
                case .quote: "q"
                case .list: "l"
                }
            }.joined()
        }
    }

    @Test func containersKeepTheirOrder() throws {
        #expect(try containers("- finding\n\n  > log line") == ["l", "lq"])
        #expect(try containers("> - item") == ["ql"])
        #expect(try containers("> - > x") == ["qlq"])
        #expect(try containers("- a\n  > - b\n\nText") == ["l", "lql", ""])
        #expect(try containers("- a\n\n  > | b |\n  > |---|\n  > | c |") == ["l", "lq"])
        // The outer six of each stay.
        #expect(try containers("> > > > > > > - x") == ["qqqqqql"])
        // The depths follow from them.
        let both = try #require(try blocks("> - > x").first)
        #expect(both.listDepth == 1 && both.quoteDepth == 2 && both.listMarker == "•")
    }

    @Test func containersTellListsAndQuotesApart() throws {
        let lists = try blocks("- a\n- b\n1. c\n2. d").map(\.containers)
        #expect(lists[0] == lists[1] && lists[2] == lists[3] && lists[1] != lists[2])
        let quotes = try blocks("> a\n>\n> b\n\n> c").map(\.containers)
        #expect(quotes[0] == quotes[1] && quotes[1] != quotes[2])
    }

    @Test func codeBlocks() throws {
        let fenced = try blocks("```swift\nlet a = 1\n\nlet b = 2\n```")
        #expect(fenced.map(\.kind) == [.code])
        // The code exactly: no language, no fence; what its parts are, by the language.
        #expect(fenced.first?.text == FeedCodeHighlighter.marked("let a = 1\n\nlet b = 2", language: "swift"))
        #expect(fenced.first.map { String($0.text.characters) } == "let a = 1\n\nlet b = 2")
        #expect(fenced.first?.text.runs.contains { $0[FeedCodeHighlighter.RoleAttribute.self] == .keyword } == true)

        let indented = try blocks("Text\n\n    indented\n      more")
        #expect(indented.map(\.kind) == [.paragraph, .code])
        #expect(indented.last?.text == AttributedString("indented\n  more"))
    }

    @Test func anUnclosedFenceRunsToTheEnd() throws {
        let parsed = try blocks("Text\n```\nlet a = 1\nlet b")
        #expect(parsed.map(\.kind) == [.paragraph, .code])
        #expect(parsed.last?.text == AttributedString("let a = 1\nlet b"))
    }

    @Test func tables() throws {
        let parsed = try blocks("| a | b | c |\n|:-|:-:|-:|\n| 1 | **2** | `3` |\n| x \\| y | a<br>b | |")
        #expect(parsed.count == 1)
        #expect(parsed.first.map { characters($0.text) } == "")
        let table = try table(parsed.first)
        #expect(table.alignments == [.leading, .center, .trailing])
        #expect(table.header.map(characters) == ["a", "b", "c"])
        #expect(table.rows.map { $0.map(characters) } == [["1", "2", "3"], ["x | y", "a<br>b", ""]])
        #expect(try intent(of: "2", in: table.rows[0][1]) == .stronglyEmphasized)
        #expect(try intent(of: "3", in: table.rows[0][2]) == .code)
    }

    @Test func aRaggedTableIsSquaredToItsHeader() throws {
        let parsed = try blocks("| | b | c |\n|---|---|---|\n| 1 |\n| 1 | 2 | 3 | 4 |\n|  |  |  |\n| 5 | | 6 |")
        let table = try table(parsed.first)
        #expect(table.alignments.count == 3)
        #expect(table.header.map(characters) == ["", "b", "c"])
        #expect(table.rows.map { $0.map(characters) } == [["1", "", ""], ["1", "2", "3"], ["", "", ""], ["5", "", "6"]])
    }

    @Test func imagesAndHTML() throws {
        let image = try #require(try blocks("![chart](a.png) and ![](a.png)").first).text
        #expect(characters(image) == "[chart] and [image]")
        #expect(image.runs.allSatisfy { $0.imageURL == nil })

        #expect(try blocks("<b>x</b> here").map { characters($0.text) } == ["<b>x</b> here"])
        let block = try blocks("<div>\nx\n</div>\n\nafter")
        #expect(block.map(\.kind) == [.paragraph, .paragraph])
        #expect(block.map { characters($0.text) } == ["<div>\nx\n</div>", "after"])
    }

    @Test func rules() throws {
        let parsed = try blocks("a\n\n---\n\nb")
        #expect(parsed.map(\.kind) == [.paragraph, .rule, .paragraph])
        #expect(parsed.map { characters($0.text) } == ["a", "", "b"])
    }

    @Test func fallbackOverTheLimit() {
        #expect(FeedMarkdown.parse(String(repeating: "a", count: FeedMarkdown.characterLimit + 1)) == nil)
        #expect(FeedMarkdown.parse(String(repeating: "a", count: FeedMarkdown.characterLimit)) != nil)
    }

    @Test func noTextInDescriptions() throws {
        let parsed = try blocks("# Zebra\n\n- quokka [wombat](https://x.y)\n\n| narwhal |\n|---|\n| okapi |\n\n```\naxolotl\n```")
        #expect(parsed.count == 4)
        let things: [Any] = parsed.map { $0 as Any } + parsed.map { $0.kind as Any } + [try table(parsed[2]) as Any]
        for thing in things {
            var dumped = ""
            dump(thing, to: &dumped)
            for described in [String(describing: thing), String(reflecting: thing), dumped] {
                for word in ["Zebra", "quokka", "wombat", "narwhal", "okapi", "axolotl", "x.y"] {
                    #expect(!described.contains(word), "\(word) in \(described)")
                }
            }
        }
    }

    @Test func aTableKnowsItsLongestCells() throws {
        let block = try #require(FeedMarkdown.parse("| a long header | b |\n|---|---|\n| one | two |\n| three | **fourth** |\n| x |  |")?.first)
        guard case let .table(table) = block.kind else {
            Issue.record("not a table")
            return
        }
        // Of the rows; the header is always drawn. With their styles, as they are drawn.
        #expect(table.longest == [AttributedString("three"), table.rows[1][1]])
        let bare = try #require(FeedMarkdown.parse("| a | b |\n|---|---|")?.first)
        guard case let .table(empty) = bare.kind else { return }
        #expect(empty.longest == [AttributedString(), AttributedString()])
    }
}
