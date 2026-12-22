import Foundation

/// An agent's words as blocks to draw in a feed bubble (feed markdown spec): Foundation's Markdown parser with full
/// syntax reads them, and its block structure is laid flat, in reading order, each block with the lists and
/// quotes that hold it. The blocks are words, for display only: never stored or logged.
nonisolated enum FeedMarkdown {
    /// A longer text is shown as plain text (`ControlRoomText.plain`) instead.
    static let characterLimit = 100_000
    /// Lists and quotes nested deeper read as this level.
    static let nestingLimit = 6

    /// A link that does not open (a file path, a relative link, `mailto:`): drawn as a link, its target kept here
    /// instead of in `.link`, which only `http` and `https` links carry.
    nonisolated enum InertLinkAttribute: AttributedStringKey {
        typealias Value = URL
        static let name = "Workdeck.FeedMarkdown.InertLink"
    }

    /// The blocks of `text`, or `nil` when it is longer than `characterLimit` or the parser throws.
    static func parse(_ text: String) -> [FeedMarkdownBlock]? {
        guard text.count <= characterLimit else { return nil }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: keepingFootnoteDefinitions(text), options: options) else {
            return nil
        }
        var builder = BlockBuilder()
        // The runs of one block share its intent, so each range here is one block or one table cell.
        for (intent, range) in parsed.runs[\.presentationIntent] {
            builder.add(AttributedString(parsed[range]), components: intent?.components ?? [])
        }
        return builder.finish()
    }

    /// The parser reads a footnote's definition, `[^label]: words` at a line's start, as a link reference and drops its
    /// words; a backslash before it keeps it a paragraph as written. Fenced code is left as it is.
    private static func keepingFootnoteDefinitions(_ text: String) -> String {
        guard text.contains("[^") else { return text }
        let definition = #/\[\^[^\]]+\]:/#
        var fence: (mark: Character, length: Int)?
        var lines = text.components(separatedBy: "\n")
        for index in lines.indices {
            let line = lines[index]
            let body = line.drop { $0 == " " || $0 == "\t" }
            if let open = fence {
                // Closed by at least as many of its own marks and nothing else.
                let marks = body.prefix { $0 == open.mark }
                if marks.count >= open.length, body.dropFirst(marks.count).allSatisfy(\.isWhitespace) { fence = nil }
                continue
            }
            if let first = body.first, first == "`" || first == "~" {
                let marks = body.prefix { $0 == first }
                if marks.count >= 3 {
                    fence = (first, marks.count)
                    continue
                }
            }
            // Four spaces or a tab make it indented code.
            let indent = line.prefix { $0 == " " }
            let rest = line.dropFirst(indent.count)
            if indent.count <= 3, rest.hasPrefix("[^"), rest.prefixMatch(of: definition) != nil {
                lines[index] = indent + "\\" + rest
            }
        }
        return lines.joined(separator: "\n")
    }

    /// A block's text with its inline styles. The parser turns a single newline into a soft break (a space), while the
    /// feed, like the terminal, shows it as a line break; an image becomes its alt text in brackets, as nothing is
    /// fetched; a link that is not `http` or `https` becomes inert.
    fileprivate static func inline(_ text: AttributedString) -> AttributedString {
        var result = AttributedString()
        for run in text.runs {
            var piece = AttributedString(text[run.range])
            if let intent = run.inlinePresentationIntent, intent.contains(.softBreak) {
                piece = AttributedString("\n", attributes: run.attributes)
                piece.inlinePresentationIntent = intent.subtracting(.softBreak).union(.lineBreak)
            }
            if run.imageURL != nil {
                // Without alt text the parser gives the object replacement character.
                let alt = String(piece.characters).replacingOccurrences(of: "\u{FFFC}", with: "")
                    .trimmingCharacters(in: .whitespaces)
                piece = AttributedString("[\(alt.isEmpty ? "image" : alt)]", attributes: run.attributes)
                piece.imageURL = nil
            }
            if let link = run.link, !opens(link) {
                piece.link = nil
                piece[InertLinkAttribute.self] = link
            }
            piece.presentationIntent = nil
            result.append(piece)
        }
        return result
    }

    private static func opens(_ link: URL) -> Bool {
        ["http", "https"].contains(link.scheme?.lowercased())
    }
}

/// One block of an agent's words (`FeedMarkdown.parse`). A list item's first block carries its marker, its later
/// blocks only its containers. Display-only: the description and the mirror leave the text out.
nonisolated struct FeedMarkdownBlock: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    nonisolated enum Kind: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        case heading(level: Int)
        case paragraph
        case code
        case table(FeedMarkdownTable)
        case rule

        var description: String {
            switch self {
            case let .heading(level): "heading(\(level))"
            case .paragraph: "paragraph"
            case .code: "code"
            case let .table(table): "table(\(table))"
            case .rule: "rule"
            }
        }

        var customMirror: Mirror { Mirror(self, children: []) }
    }

    /// A list or a quote that holds the block. `id` is the same for all blocks of one and differs between two, also when
    /// one follows the other.
    nonisolated enum Container: Hashable, Sendable {
        case list(id: Int)
        case quote(id: Int)

        var isList: Bool {
            if case .list = self { true } else { false }
        }
    }

    var kind: Kind
    /// A heading's or a paragraph's text with its inline styles (`inlinePresentationIntent`; `.link` only for `http`
    /// and `https`, other links `FeedMarkdown.InertLinkAttribute`), a code block's code with what each part of it is
    /// (`FeedCodeHighlighter.RoleAttribute`), empty for a table or a rule.
    var text = AttributedString()
    /// The lists and quotes that hold the block, the outermost first; at most `FeedMarkdown.nestingLimit` of each.
    var containers: [Container] = []
    /// "•", "N." (the item's number) or ☐/☑ for a task: on the first block of an item of the innermost list only.
    var listMarker: String? = nil

    var listDepth: Int { containers.count(where: \.isList) }
    var quoteDepth: Int { containers.count - listDepth }

    var description: String {
        "FeedMarkdownBlock(\(kind), \(text.characters.count) characters, list \(listDepth), quote \(quoteDepth))"
    }

    var customMirror: Mirror { Mirror(self, children: []) }
}

/// A table's cells with their inline styles, every row as long as the header. Display-only: the description and the
/// mirror leave the text out.
nonisolated struct FeedMarkdownTable: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    nonisolated enum Alignment: Equatable, Sendable {
        case leading, center, trailing
    }

    var alignments: [Alignment]
    var header: [AttributedString]
    var rows: [[AttributedString]]
    /// Each column's longest cell among the rows, by characters: found once, as the table is parsed, so one drawn with its
    /// first rows only can be as wide as the whole.
    fileprivate(set) var longest: [AttributedString] = []
    /// Only the first rows are left: `longest` stands for the others' width.
    private(set) var isCut = false

    /// The table with at most its first `count` rows.
    func start(rows count: Int) -> FeedMarkdownTable {
        guard rows.count > count else { return self }
        var start = self
        start.rows = Array(rows.prefix(count))
        start.isCut = true
        return start
    }

    var description: String { "FeedMarkdownTable(\(alignments.count) columns, \(rows.count) rows)" }
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// Lays the parser's blocks flat, in order. `components` are a run's blocks as the parser gives them, innermost first.
private nonisolated struct BlockBuilder {
    private var blocks: [FeedMarkdownBlock] = []
    /// The list items whose marker is given: an item's first block carries it.
    private var markedItems: Set<Int> = []
    /// The table being read, whose cells come one by one; `block` holds its place (containers, marker) until it is done.
    private var table: (identity: Int, block: FeedMarkdownBlock, table: FeedMarkdownTable)?

    mutating func add(_ text: AttributedString, components: [PresentationIntent.IntentType]) {
        if case let .tableCell(column) = components.first?.kind {
            addCell(text, column: column, components: components)
            return
        }
        finishTable()
        var block = FeedMarkdownBlock(kind: .paragraph)
        switch components.first?.kind {
        case let .header(level):
            block.kind = .heading(level: level)
            block.text = FeedMarkdown.inline(text)
        case let .codeBlock(language):
            block.kind = .code
            var code = String(text.characters)
            if code.hasSuffix("\n") { code.removeLast() }
            block.text = FeedCodeHighlighter.marked(code, language: language)
        case .thematicBreak:
            block.kind = .rule
        default:
            // A paragraph; HTML written as a block has no block of its own (only its list's or quote's, or none) and
            // reads as one too, its text as written.
            block.text = FeedMarkdown.inline(text)
            while block.text.characters.last?.isNewline == true { block.text.characters.removeLast() }
            if block.text.characters.isEmpty { return }
        }
        place(&block, in: components)
        if block.kind == .paragraph, let marker = block.listMarker, let box = Self.takeTaskBox(&block.text) {
            // An ordered item keeps its number before the box.
            block.listMarker = marker == "•" ? box : "\(marker) \(box)"
        }
        blocks.append(block)
    }

    mutating func finish() -> [FeedMarkdownBlock] {
        finishTable()
        return blocks
    }

    /// Adds a cell to its table by its column and row, so cells the parser leaves out (empty ones, or a row of them)
    /// stay empty and every row has the header's columns, no more.
    private mutating func addCell(_ text: AttributedString, column: Int, components: [PresentationIntent.IntentType]) {
        guard let tableIndex = components.firstIndex(where: { if case .table = $0.kind { true } else { false } }),
              case let .table(columns) = components[tableIndex].kind else { return }
        let identity = components[tableIndex].identity
        if table?.identity != identity {
            finishTable()
            var block = FeedMarkdownBlock(kind: .rule)
            place(&block, in: Array(components[tableIndex...]))
            let alignments = columns.map { column -> FeedMarkdownTable.Alignment in
                switch column.alignment {
                case .center: .center
                case .right: .trailing
                default: .leading
                }
            }
            let header = Array(repeating: AttributedString(), count: alignments.count)
            table = (identity, block, FeedMarkdownTable(alignments: alignments, header: header, rows: []))
        }
        guard var current = table else { return }
        // Taken out while it changes, so the rows are changed in place rather than copied for every cell.
        table = nil
        defer { table = current }
        guard column < current.table.alignments.count else { return }
        let cell = FeedMarkdown.inline(text)
        if components.contains(where: { $0.kind == .tableHeaderRow }) {
            current.table.header[column].append(cell)
        } else if let rowIndex = components.lazy.compactMap(Self.rowIndex).first {
            // Body rows count from 1; a row of empty cells has no runs, so a gap is such a row.
            let row = max(rowIndex, 1)
            let empty = Array(repeating: AttributedString(), count: current.table.alignments.count)
            while current.table.rows.count < row { current.table.rows.append(empty) }
            current.table.rows[row - 1][column].append(cell)
        }
    }

    private static func rowIndex(_ component: PresentationIntent.IntentType) -> Int? {
        if case let .tableRow(rowIndex) = component.kind { rowIndex } else { nil }
    }

    private mutating func finishTable() {
        guard var current = table else { return }
        current.table.longest = current.table.header.indices.map { column in
            current.table.rows.lazy.map { $0[column] }.max { $0.characters.count < $1.characters.count } ?? AttributedString()
        }
        current.block.kind = .table(current.table)
        blocks.append(current.block)
        table = nil
    }

    /// Sets the block's containers, and its list item's marker when it is the item's first block.
    private mutating func place(_ block: inout FeedMarkdownBlock, in components: [PresentationIntent.IntentType]) {
        var lists = 0
        var quotes = 0
        for component in components.reversed() {
            switch component.kind {
            case .orderedList, .unorderedList:
                lists += 1
                if lists <= FeedMarkdown.nestingLimit { block.containers.append(.list(id: component.identity)) }
            case .blockQuote:
                quotes += 1
                if quotes <= FeedMarkdown.nestingLimit { block.containers.append(.quote(id: component.identity)) }
            default: break
            }
        }
        guard let itemIndex = components.firstIndex(where: { if case .listItem = $0.kind { true } else { false } }),
              case let .listItem(ordinal) = components[itemIndex].kind,
              markedItems.insert(components[itemIndex].identity).inserted else { return }
        let list = components.indices.contains(itemIndex + 1) ? components[itemIndex + 1].kind : nil
        block.listMarker = list == .orderedList ? "\(ordinal)." : "•"
    }

    /// A task item's box, "[ ]" or "[x]" before its text, which the parser leaves as text: taken off the text with the
    /// spaces after it, and given for the marker.
    private static func takeTaskBox(_ text: inout AttributedString) -> String? {
        let characters = text.characters
        let box: String
        switch String(characters.prefix(3)) {
        case "[ ]": box = "☐"
        case "[x]", "[X]": box = "☑"
        default: return nil
        }
        let rest = characters.dropFirst(3)
        guard rest.first?.isWhitespace ?? true else { return nil }
        let end = rest.firstIndex { !$0.isWhitespace } ?? characters.endIndex
        text.removeSubrange(text.startIndex..<end)
        return box
    }
}
