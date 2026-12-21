import AppKit
import SwiftUI

/// The sizes and colors of an agent's Markdown in its bubble (feed markdown spec): the canvas's on a dark window, the
/// system's on a light one.
nonisolated enum ControlRoomMarkdownMetrics {
    static let textSize: CGFloat = 13.5
    static let codeSize: CGFloat = 12.5
    static let titleSize: CGFloat = 15
    static let titleLineHeight: CGFloat = 1.3
    static let codeBlockSize: CGFloat = 12
    static let tableHeaderSize: CGFloat = 12
    static let tableCellSize: CGFloat = 12.5
    /// Code in a table's cells, as the canvas draws it.
    static let tableCodeSize: CGFloat = 12

    static let blockSpacing: CGFloat = 8
    static let itemSpacing: CGFloat = 2
    /// One list level: the marker's column, which only a wider marker widens.
    static let listIndent: CGFloat = 18
    /// Between a marker and its text.
    static let markerGap: CGFloat = 5
    static let quoteBarWidth: CGFloat = 2
    static let quoteBarGap: CGFloat = 8
    static var quoteIndent: CGFloat { quoteBarWidth + quoteBarGap }
    static let lineWidth: CGFloat = 1
    static let codeBlockRadius: CGFloat = 8
    static let codeBlockPadding = CGSize(width: 10, height: 8)
    static let cellVertical: CGFloat = 4
    static let cellTrailing: CGFloat = 10

    /// Where a list item's marker stands beside a block in a scroll view, which has no first line of its own: at its
    /// first line, or with its middle on a rule.
    static let codeBaseline = codeBlockPadding.height + NSFont.monospacedSystemFont(ofSize: codeBlockSize, weight: .regular).ascender
    static let tableBaseline = cellVertical + NSFont.systemFont(ofSize: tableHeaderSize, weight: .semibold).ascender
    static let ruleBaseline = NSFont.systemFont(ofSize: textSize).capHeight / 2

    /// A link, also one that does not open: `#4DA3FF`; the system's link color.
    static func link(dark: Bool) -> Color {
        dark ? Color(nsColor: rgb(0x4D, 0xA3, 0xFF)) : Color(nsColor: .linkColor)
    }
    /// The bar before a quote: `#48484E`; the separator.
    static let quoteBar = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x48, 0x48, 0x4E) : .separatorColor
    }
    /// A code block's box: `#1B1C20` with a line of `#34353B`; the quaternary fill and the separator.
    static let codeFill = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x1B, 0x1C, 0x20) : .quaternarySystemFill
    }
    static let codeBorder = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x34, 0x35, 0x3B) : .separatorColor
    }
    /// A table's header: `#C7C7CC` over a line of `#45464D`; the secondary label and the separator.
    static let tableHeader = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0xC7, 0xC7, 0xCC) : .secondaryLabelColor
    }
    static let tableHeaderLine = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x45, 0x46, 0x4D) : .separatorColor
    }
    /// Between a table's rows: `#34353B`; the separator.
    static let tableRowLine = codeBorder

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        ControlRoomPaneMetrics.isDark(appearance)
    }

    private static func rgb(_ red: Int, _ green: Int, _ blue: Int) -> NSColor {
        ControlRoomPaneMetrics.rgb(red, green, blue)
    }
}

/// Where a block sits in the bubble. A quote's bars come first, then the lists' indents: the blocks do not tell a list
/// in a quote from a quote in a list.
nonisolated struct ControlRoomMarkdownPlacement: Equatable {
    /// Above the block: 2 pt between list items, 8 pt between other blocks, none over the first.
    var spaceAbove: CGFloat = 0
    /// The quotes the block above is in too: their bars run on through the space between.
    var continuedQuotes = 0
    /// Where the text starts after the quotes' bars; its marker ends right before it.
    var textIndent: CGFloat = 0

    /// A list's column is as wide as its widest marker needs, so "10." or "1. ☐" keeps its text in line with its
    /// siblings'; 18 pt for the others.
    static func placements(of blocks: [FeedMarkdownBlock]) -> [ControlRoomMarkdownPlacement] {
        // The columns of all lists, and which of them each block is in, the outermost first: a list goes on for as long
        // as blocks are at least as deep.
        var columns: [CGFloat] = []
        var open: [Int] = []
        let lists = blocks.map { block in
            open.removeLast(max(0, open.count - block.listDepth))
            while open.count < block.listDepth {
                open.append(columns.count)
                columns.append(ControlRoomMarkdownMetrics.listIndent)
            }
            if let marker = block.listMarker, let list = open.last {
                columns[list] = max(columns[list], width(of: marker))
            }
            return open
        }
        return blocks.indices.map { index in
            var placement = ControlRoomMarkdownPlacement()
            placement.textIndent = lists[index].reduce(0) { $0 + columns[$1] }
            if index > 0 {
                let above = blocks[index - 1]
                placement.spaceAbove = isNextItem(blocks[index], after: above)
                    ? ControlRoomMarkdownMetrics.itemSpacing : ControlRoomMarkdownMetrics.blockSpacing
                placement.continuedQuotes = min(above.quoteDepth, blocks[index].quoteDepth)
            }
            return placement
        }
    }

    /// Whether `block` is a list item's text right under another's; a code block or a table keeps its room.
    private static func isNextItem(_ block: FeedMarkdownBlock, after above: FeedMarkdownBlock) -> Bool {
        guard block.listMarker != nil, above.listDepth > 0, block.quoteDepth == above.quoteDepth else { return false }
        return !block.kind.isWide && !above.kind.isWide
    }

    /// A marker's column: the marker as drawn and the gap after it. A bullet, a box and a one-digit number fit in 18 pt.
    private static func width(of marker: String) -> CGFloat {
        guard marker.count > 2 else { return ControlRoomMarkdownMetrics.listIndent }
        let font = NSFont.monospacedDigitSystemFont(ofSize: ControlRoomMarkdownMetrics.textSize, weight: .regular)
        return ((marker as NSString).size(withAttributes: [.font: font]).width + ControlRoomMarkdownMetrics.markerGap).rounded(.up)
    }
}

extension FeedMarkdownBlock.Kind {
    /// Drawn across the bubble, not as wide as its words.
    nonisolated var isWide: Bool {
        switch self {
        case .code, .table, .rule: true
        case .heading, .paragraph: false
        }
    }
}

/// An agent's words drawn from their Markdown (`FeedMarkdown.parse`) in a feed bubble (feed markdown spec): headings,
/// text, lists and quotes hug what they say and wrap; code blocks and tables take the width offered and scroll sideways
/// inside it. Each block's text is selected on its own, a list item's without its marker.
struct ControlRoomMarkdownView: View {
    let blocks: [FeedMarkdownBlock]

    var body: some View {
        let placements = ControlRoomMarkdownPlacement.placements(of: blocks)
        // The space between is each block's own: it is not the same everywhere, and a quote's bars run through it.
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks.indices, id: \.self) { index in
                ControlRoomMarkdownBlockView(block: blocks[index], placement: placements[index])
            }
        }
    }

    /// Whether the blocks fill the width a bubble may take: a table, a code block or a rule is among them.
    static func takesFullWidth(_ blocks: [FeedMarkdownBlock]) -> Bool {
        blocks.contains { $0.kind.isWide }
    }

    /// What a text is in: its size and weight.
    enum Look {
        case text, heading(level: Int), tableHeader, tableCell

        fileprivate var size: CGFloat {
            switch self {
            case .text: ControlRoomMarkdownMetrics.textSize
            case let .heading(level): level <= 2 ? ControlRoomMarkdownMetrics.titleSize : ControlRoomMarkdownMetrics.textSize
            case .tableHeader: ControlRoomMarkdownMetrics.tableHeaderSize
            case .tableCell: ControlRoomMarkdownMetrics.tableCellSize
            }
        }

        fileprivate var codeSize: CGFloat {
            switch self {
            case .text, .heading: ControlRoomMarkdownMetrics.codeSize
            case .tableHeader, .tableCell: ControlRoomMarkdownMetrics.tableCodeSize
            }
        }

        fileprivate var weight: Font.Weight {
            switch self {
            case .text, .tableCell: .regular
            case .heading: .bold
            case .tableHeader: .semibold
            }
        }
    }

    /// `text` with its inline styles as fonts and colors; its links in the link color, also the inert ones, which carry
    /// no `.link`.
    static func styled(_ text: AttributedString, dark: Bool, look: Look = .text) -> AttributedString {
        var result = AttributedString()
        for run in text.runs {
            var piece = AttributedString(text[run.range])
            let intent = run.inlinePresentationIntent ?? []
            let weight = intent.contains(.stronglyEmphasized) ? .bold : look.weight
            var font = intent.contains(.code)
                ? Font.system(size: look.codeSize, weight: weight, design: .monospaced)
                : Font.system(size: look.size, weight: weight)
            if intent.contains(.emphasized) { font = font.italic() }
            piece.font = font
            if intent.contains(.strikethrough) { piece.strikethroughStyle = .single }
            if run.link != nil || run[FeedMarkdown.InertLinkAttribute.self] != nil {
                piece.foregroundColor = ControlRoomMarkdownMetrics.link(dark: dark)
            }
            // SwiftUI would style the text by it once more.
            piece.inlinePresentationIntent = nil
            result.append(piece)
        }
        return result
    }

    /// Where the links of `text` go when their words do not say it, each target once: SwiftUI's text has no tooltip of
    /// its own per link.
    static func hiddenTargets(_ text: AttributedString) -> [String] {
        var links: [(target: String, words: String)] = []
        var isOpen = false
        for run in text.runs {
            guard let target = (run.link ?? run[FeedMarkdown.InertLinkAttribute.self])?.absoluteString else {
                isOpen = false
                continue
            }
            let words = String(text[run.range].characters)
            // Bold words in a link are a run of their own.
            if isOpen, links.last?.target == target {
                links[links.count - 1].words += words
            } else {
                links.append((target, words))
            }
            isOpen = true
        }
        var seen: Set<String> = []
        return links.filter { $0.words != $0.target && seen.insert($0.target).inserted }.map(\.target)
    }
}

/// One block: the quotes' bars, the lists' indent with the marker at the text's first line, then the block itself.
private struct ControlRoomMarkdownBlockView: View {
    let block: FeedMarkdownBlock
    let placement: ControlRoomMarkdownPlacement

    private typealias Metrics = ControlRoomMarkdownMetrics

    var body: some View {
        indented
            .foregroundStyle(block.quoteDepth > 0 ? .secondary : .primary)
            .padding(.leading, CGFloat(block.quoteDepth) * Metrics.quoteIndent)
            .overlay(alignment: .leading) {
                if block.quoteDepth > 0 { quoteBars }
            }
            .padding(.top, placement.spaceAbove)
    }

    @ViewBuilder
    private var indented: some View {
        if let marker = block.listMarker {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(verbatim: marker)
                    .font(.system(size: Metrics.textSize).monospacedDigit())
                    .fixedSize()
                    .padding(.trailing, Metrics.markerGap)
                    .frame(width: placement.textIndent, alignment: .trailing)
                content
            }
        } else {
            content
                .padding(.leading, placement.textIndent)
        }
    }

    private var quoteBars: some View {
        HStack(spacing: Metrics.quoteBarGap) {
            ForEach(0..<block.quoteDepth, id: \.self) { quote in
                Color(nsColor: Metrics.quoteBar)
                    .frame(width: Metrics.quoteBarWidth)
                    .padding(.top, quote < placement.continuedQuotes ? -placement.spaceAbove : 0)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch block.kind {
        case let .heading(level):
            let isTitle = level <= 2
            ControlRoomMarkdownText(text: block.text, look: .heading(level: level))
                .lineSpacing(isTitle ? 0 : ControlRoomWordsText.lineSpacing)
                .lineHeight(isTitle ? .multiple(factor: Metrics.titleLineHeight) : nil)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        case .paragraph:
            ControlRoomMarkdownText(text: block.text, look: .text)
                .lineSpacing(ControlRoomWordsText.lineSpacing)
                .fixedSize(horizontal: false, vertical: true)
        case .code:
            ControlRoomMarkdownCode(code: block.text)
                .alignmentGuide(.firstTextBaseline) { _ in Metrics.codeBaseline }
        case let .table(table):
            ControlRoomMarkdownTableView(table: table)
                .alignmentGuide(.firstTextBaseline) { _ in Metrics.tableBaseline }
        case .rule:
            Color(nsColor: .separatorColor)
                .frame(height: Metrics.lineWidth)
                .alignmentGuide(.firstTextBaseline) { _ in Metrics.ruleBaseline }
        }
    }
}

/// A text of the Markdown with its styles, selected on its own; its tooltip says where its links go.
private struct ControlRoomMarkdownText: View {
    let text: AttributedString
    let look: ControlRoomMarkdownView.Look

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let targets = ControlRoomMarkdownView.hiddenTargets(text)
        let styled = Text(ControlRoomMarkdownView.styled(text, dark: colorScheme == .dark, look: look))
            .textSelection(.enabled)
        if targets.isEmpty {
            styled
        } else {
            styled.help(targets.joined(separator: "\n"))
        }
    }
}

/// A code block in its box: its lines never wrap, and scroll sideways when wider than the bubble.
private struct ControlRoomMarkdownCode: View {
    let code: AttributedString

    private typealias Metrics = ControlRoomMarkdownMetrics

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.codeBlockRadius)
        ScrollView(.horizontal) {
            Text(code)
                .font(.system(size: Metrics.codeBlockSize, design: .monospaced))
                .lineSpacing(ControlRoomWordsText.lineSpacing)
                .fixedSize()
                .textSelection(.enabled)
                .padding(.horizontal, Metrics.codeBlockPadding.width)
                .padding(.vertical, Metrics.codeBlockPadding.height)
        }
        .background(Color(nsColor: Metrics.codeFill))
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color(nsColor: Metrics.codeBorder), lineWidth: Metrics.lineWidth)
        }
    }
}

/// A table: each column as wide as its widest cell and aligned as the Markdown says, a line under every row but the
/// last; its cells never wrap, and it scrolls sideways when wider than the bubble.
private struct ControlRoomMarkdownTableView: View {
    let table: FeedMarkdownTable

    private typealias Metrics = ControlRoomMarkdownMetrics

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                row(table.header, look: .tableHeader)
                    .foregroundStyle(Color(nsColor: Metrics.tableHeader))
                line(Metrics.tableHeaderLine)
                ForEach(table.rows.indices, id: \.self) { index in
                    row(table.rows[index], look: .tableCell)
                    if index < table.rows.count - 1 {
                        line(Metrics.tableRowLine)
                    }
                }
            }
        }
    }

    private func row(_ cells: [AttributedString], look: ControlRoomMarkdownView.Look) -> some View {
        GridRow {
            ForEach(cells.indices, id: \.self) { column in
                ControlRoomMarkdownText(text: cells[column], look: look)
                    .fixedSize()
                    .padding(.vertical, Metrics.cellVertical)
                    .padding(.trailing, Metrics.cellTrailing)
                    .gridColumnAlignment(alignment(of: column))
            }
        }
    }

    private func line(_ color: NSColor) -> some View {
        Color(nsColor: color)
            .frame(height: Metrics.lineWidth)
            .gridCellUnsizedAxes(.horizontal)
    }

    private func alignment(of column: Int) -> HorizontalAlignment {
        switch table.alignments[column] {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}
