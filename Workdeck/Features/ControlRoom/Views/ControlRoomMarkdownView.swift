import AppKit
import SwiftUI

/// The sizes and colors of an agent's Markdown in its bubble (feed markdown spec): the canvas's on a dark window (a table's
/// box and lines came later), the system's on a light one.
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
    /// Around a table, as around a code block.
    static let tableRadius = codeBlockRadius
    static let cellVertical: CGFloat = 5
    static let cellHorizontal: CGFloat = 10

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
    /// A part of a code block: Xcode's own colors, of its default themes; a diff's lines green and red.
    static func code(_ role: FeedCodeRole, dark: Bool) -> Color {
        let color = switch role {
        case .keyword: dark ? rgb(0xFF, 0x7A, 0xB2) : rgb(0x9B, 0x23, 0x93)
        case .string: dark ? rgb(0xFF, 0x81, 0x70) : rgb(0xC4, 0x1A, 0x16)
        case .number: dark ? rgb(0xD9, 0xC9, 0x7C) : rgb(0x1C, 0x00, 0xCF)
        case .comment: dark ? rgb(0x7F, 0x8C, 0x98) : rgb(0x5D, 0x6C, 0x79)
        case .type: dark ? rgb(0xDA, 0xBA, 0xFF) : rgb(0x6C, 0x36, 0xA9)
        case .call: dark ? rgb(0x78, 0xC2, 0xB3) : rgb(0x32, 0x6D, 0x74)
        case .added: dark ? rgb(0x7E, 0xD6, 0x91) : rgb(0x1A, 0x7F, 0x37)
        case .removed: dark ? rgb(0xFF, 0x8A, 0x84) : rgb(0xC4, 0x1A, 0x16)
        }
        return Color(nsColor: color)
    }

    /// A table's header: `#C7C7CC` on `#34353B`; the secondary label on the quaternary fill.
    static let tableHeader = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0xC7, 0xC7, 0xCC) : .secondaryLabelColor
    }
    static let tableHeaderFill = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x34, 0x35, 0x3B) : .quaternarySystemFill
    }
    /// Around a table and between its cells: `#4A4B53`; the separator. A code block's border would vanish here, on the
    /// bubble's own `#2A2B31`.
    static let tableLine = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x4A, 0x4B, 0x53) : .separatorColor
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        ControlRoomPaneMetrics.isDark(appearance)
    }

    private static func rgb(_ red: Int, _ green: Int, _ blue: Int) -> NSColor {
        ControlRoomPaneMetrics.rgb(red, green, blue)
    }
}

/// Where a block sits in the bubble: each list and quote that holds it, from the outermost in, takes its room at the
/// left, a list its marker's column, a quote its bar and the space after it.
nonisolated struct ControlRoomMarkdownPlacement: Equatable {
    nonisolated struct Bar: Equatable {
        /// Its left edge.
        var x: CGFloat
        /// The block above is in the quote too: the bar runs on through the space between.
        var runsOn: Bool
    }

    /// Above the block: 2 pt between list items, 8 pt between other blocks, none over the first.
    var spaceAbove: CGFloat = 0
    /// Where the block itself starts.
    var textIndent: CGFloat = 0
    /// Where the innermost list's column ends: the marker's text or the bar of a quote in the item follows.
    var markerEnd: CGFloat = 0
    /// The marker is in a quote, not only the text after it.
    var isMarkerQuoted = false
    var bars: [Bar] = []

    static func placements(of blocks: [FeedMarkdownBlock]) -> [ControlRoomMarkdownPlacement] {
        let columns = columns(of: blocks)
        return blocks.indices.map { index in
            let block = blocks[index]
            let above = index > 0 ? blocks[index - 1] : nil
            var placement = ControlRoomMarkdownPlacement()
            if let above {
                placement.spaceAbove = isNextItem(block, after: above)
                    ? ControlRoomMarkdownMetrics.itemSpacing : ControlRoomMarkdownMetrics.blockSpacing
            }
            for container in block.containers {
                switch container {
                case .list:
                    placement.textIndent += columns[container] ?? ControlRoomMarkdownMetrics.listIndent
                    placement.markerEnd = placement.textIndent
                    placement.isMarkerQuoted = !placement.bars.isEmpty
                case .quote:
                    placement.bars.append(Bar(x: placement.textIndent, runsOn: above?.containers.contains(container) == true))
                    placement.textIndent += ControlRoomMarkdownMetrics.quoteIndent
                }
            }
            return placement
        }
    }

    /// Each list's column: as wide as its widest marker needs, so "10." or "1. ☐" keeps its text in line with its
    /// siblings', 18 pt for the others.
    private static func columns(of blocks: [FeedMarkdownBlock]) -> [FeedMarkdownBlock.Container: CGFloat] {
        var columns: [FeedMarkdownBlock.Container: CGFloat] = [:]
        for block in blocks {
            guard let marker = block.listMarker, let list = block.containers.last(where: \.isList) else { continue }
            columns[list] = max(columns[list] ?? 0, width(of: marker))
        }
        return columns
    }

    /// Whether `block` starts a list item right under one of the same list, or a list right under its item's text; a list
    /// after another, a code block or a table keeps its room.
    private static func isNextItem(_ block: FeedMarkdownBlock, after above: FeedMarkdownBlock) -> Bool {
        guard block.listMarker != nil, !block.kind.isWide, !above.kind.isWide,
              let list = block.containers.last(where: \.isList) else { return false }
        if above.containers.contains(list) { return true }
        return above.listDepth > 0 && block.containers.starts(with: above.containers)
            && block.containers.dropFirst(above.containers.count).allSatisfy(\.isList)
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
    /// How far down the bubble shows the blocks, `nil` when it shows them all. Cut, their text cannot be selected: most of
    /// it cannot be reached, and a view for each text that can be is most of what a reply costs a feed that scrolls. And
    /// VoiceOver passes over what lies under the cut.
    var cut: CGFloat?

    /// The blocks' own space, from the top of the first.
    fileprivate nonisolated static let space = "ControlRoomMarkdown"

    /// `cut`, where a block can follow it without the others being drawn again.
    @State private var place = ControlRoomMarkdownCut()

    var body: some View {
        let placements = ControlRoomMarkdownPlacement.placements(of: blocks)
        // The space between is each block's own: it is not the same everywhere, and a quote's bars run through it.
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks.indices, id: \.self) { index in
                ControlRoomMarkdownBlockView(block: blocks[index], placement: placements[index]).equatable()
            }
        }
        .coordinateSpace(.named(Self.space))
        .environment(\.controlRoomMarkdownIsCut, cut != nil)
        .environment(\.controlRoomMarkdownCut, place)
        .onChange(of: cut, initial: true) { place.height = $1 }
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
    /// no `.link`, and the one under the pointer underlined.
    static func styled(_ text: AttributedString, dark: Bool, look: Look = .text, underlined: Link? = nil) -> AttributedString {
        var result = AttributedString()
        var offset = 0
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
            if let underlined {
                if underlined.range.contains(offset) { piece.underlineStyle = .single }
                offset += text[run.range].utf16.count
            }
            // SwiftUI would style the text by it once more.
            piece.inlinePresentationIntent = nil
            result.append(piece)
        }
        return result
    }

    /// `code` with the color of each part of it.
    static func colored(_ code: AttributedString, dark: Bool) -> AttributedString {
        var result = code
        for run in code.runs {
            guard let role = run[FeedCodeHighlighter.RoleAttribute.self] else { continue }
            result[run.range].foregroundColor = ControlRoomMarkdownMetrics.code(role, dark: dark)
        }
        return result
    }

    /// A link that opens, as it stands in its text.
    nonisolated struct Link: Equatable {
        var url: URL
        /// Its characters, counted in UTF-16 as the text's layout counts them.
        var range: Range<Int>
        /// Where it goes, when its words do not say it.
        var help: String?
    }

    /// The links of `text` that open, in order.
    static func links(_ text: AttributedString) -> [Link] {
        targets(of: text) { $0.link }.map { target in
            let address = target.url.absoluteString
            return Link(url: target.url, range: target.range, help: target.words == address ? nil : address)
        }
    }

    /// Where the links that do not open point when their words do not say it, each target once: their text's tooltip, as
    /// nothing lies over them (their words, a file's path, are there to select).
    static func inertTargets(_ text: AttributedString) -> [String] {
        var seen: Set<String> = []
        return targets(of: text) { $0[FeedMarkdown.InertLinkAttribute.self] }.compactMap { target in
            let address = target.url.absoluteString
            return target.words != address && seen.insert(address).inserted ? address : nil
        }
    }

    /// The runs of `text` that `link` finds a link in, those of one link joined: bold words in it are a run of their own.
    private static func targets(
        of text: AttributedString, _ link: (AttributedString.Runs.Run) -> URL?
    ) -> [(url: URL, words: String, range: Range<Int>)] {
        var targets: [(url: URL, words: String, range: Range<Int>)] = []
        var offset = 0
        for run in text.runs {
            let words = String(text[run.range].characters)
            let end = offset + words.utf16.count
            defer { offset = end }
            guard let url = link(run) else { continue }
            if let last = targets.last, last.url == url, last.range.upperBound == offset {
                targets[targets.count - 1] = (url, last.words + words, last.range.lowerBound..<end)
            } else {
                targets.append((url, words, offset..<end))
            }
        }
        return targets
    }

    /// Tells where a character of `layout` stands in the text, in UTF-16.
    static func offsets(in layout: Text.Layout) -> (Text.Layout.CharacterIndex) -> Int {
        let first = layout.lazy.compactMap { $0.first?.characterIndices.first }.min()
        return { first?.distance(to: $0) ?? 0 }
    }
}

/// Where a cut reply ends: after a whole line, never through one.
nonisolated enum ControlRoomMarkdownLines {
    /// Midway between the first `count` lines and the next, so a table is cut on the line under a row and a code block's
    /// box ends with it; `nil` when no line comes after them. `lines` are the top and bottom of every text's lines, in any
    /// order: what stands side by side, a marker and its item or a row's cells, is one line.
    static func cut(after count: Int, lines: [ClosedRange<CGFloat>]) -> CGFloat? {
        var found = 0
        var bottom = -CGFloat.infinity
        for line in lines.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if (line.lowerBound + line.upperBound) / 2 > bottom {
                if found == count { return (bottom + line.lowerBound) / 2 }
                found += 1
            }
            bottom = max(bottom, line.upperBound)
        }
        return nil
    }

    /// Whether a cut measured at `new` is another than the one at `old`. SwiftUI rounds each text's place to the screen's
    /// pixels, so the same lines measure parts of a point apart wherever the reply stands. A reply cut again for that moves
    /// the ones around it, whose cuts then differ as well: in a feed that rests on its end that never came to rest.
    static func moves(_ new: CGFloat, from old: CGFloat) -> Bool {
        abs(new - old) > 1
    }
}

extension View {
    /// Tells `action` where the first `count` lines of the texts in this view end (`ControlRoomMarkdownLines`), its whole
    /// height when it has no more; again whenever that changes, while `isMeasured`.
    func controlRoomMarkdownCut(after count: Int, isMeasured: Bool, _ action: @escaping (CGFloat) -> Void) -> some View {
        backgroundPreferenceValue(Text.LayoutKey.self) { texts in
            // SwiftUI runs the geometry closure on the main thread, during layout.
            nonisolated(unsafe) let texts = texts
            // Not a geometry reader: that would run on every step of a feed that scrolls.
            Color.clear.onGeometryChange(for: CGFloat?.self) { proxy in
                guard isMeasured else { return nil }
                return ControlRoomMarkdownLines.cut(after: count, lines: texts.flatMap { text in
                    let top = proxy[text.origin].y
                    return text.layout.map { line in
                        let bounds = line.typographicBounds.rect
                        return (top + bounds.minY)...(top + bounds.maxY)
                    }
                }) ?? proxy.size.height
            } action: { cut in
                if let cut { action(cut) }
            }
        }
    }
}

/// How far down the bubble shows its blocks, measured once they are laid out: only what is hidden under the cut reads it,
/// as a reply drawn again for it is what a feed that scrolls pays twice for.
@Observable
private final class ControlRoomMarkdownCut {
    /// `nil` when they all show.
    var height: CGFloat?
}

private extension EnvironmentValues {
    @Entry var controlRoomMarkdownCut: ControlRoomMarkdownCut?
    /// Not all of the reply shows.
    @Entry var controlRoomMarkdownIsCut = false
}

/// Hides from VoiceOver a view that lies wholly under the cut.
private struct ControlRoomMarkdownUnderCut: ViewModifier {
    @State private var top: CGFloat = 0
    @Environment(\.controlRoomMarkdownCut) private var cut

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(ControlRoomMarkdownView.space)).minY } action: { top = $0 }
            .accessibilityHidden(cut?.height.map { top >= $0 } ?? false)
    }
}

/// One block in its place: its quotes' bars, its item's marker at its first line, then the block itself.
private struct ControlRoomMarkdownBlockView: View, Equatable {
    let block: FeedMarkdownBlock
    let placement: ControlRoomMarkdownPlacement

    private typealias Metrics = ControlRoomMarkdownMetrics

    var body: some View {
        marked
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(placement.bars.indices, id: \.self) { index in
                        let bar = placement.bars[index]
                        Color(nsColor: Metrics.quoteBar)
                            .frame(width: Metrics.quoteBarWidth)
                            .padding(.leading, bar.x)
                            .padding(.top, bar.runsOn ? -placement.spaceAbove : 0)
                    }
                }
            }
            .modifier(ControlRoomMarkdownUnderCut())
            .padding(.top, placement.spaceAbove)
    }

    @ViewBuilder
    private var marked: some View {
        if let marker = block.listMarker {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(verbatim: marker)
                    .font(.system(size: Metrics.textSize).monospacedDigit())
                    .foregroundStyle(placement.isMarkerQuoted ? .secondary : .primary)
                    .fixedSize()
                    .padding(.trailing, Metrics.markerGap)
                    .frame(width: placement.markerEnd, alignment: .trailing)
                quoted
                    .padding(.leading, placement.textIndent - placement.markerEnd)
            }
        } else {
            quoted
                .padding(.leading, placement.textIndent)
        }
    }

    private var quoted: some View {
        content
            .foregroundStyle(placement.bars.isEmpty ? .primary : .secondary)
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
                // Combined first: on selectable text itself the trait only changes how the role is described.
                .accessibilityElement(children: .combine)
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

/// A text of the Markdown with its styles, selected on its own. SwiftUI opens a link in a text on a click but gives it no
/// pointer, no hover and no tooltip, so each link that opens has a view over its words for them, which takes the click: a
/// selection starts beside a link, not in it.
private struct ControlRoomMarkdownText: View {
    let text: AttributedString
    let look: ControlRoomMarkdownView.Look

    /// The link under the pointer.
    @State private var hovered: ControlRoomMarkdownView.Link?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let links = ControlRoomMarkdownView.links(text)
        let targets = ControlRoomMarkdownView.inertTargets(text)
        let styled = Text(ControlRoomMarkdownView.styled(text, dark: colorScheme == .dark, look: look, underlined: hovered))
            .modifier(ControlRoomMarkdownSelection())
        if !links.isEmpty {
            styled.overlayPreferenceValue(Text.LayoutKey.self) { texts in
                if let text = texts.first {
                    GeometryReader { proxy in
                        ControlRoomMarkdownLinks(links: links, layout: text.layout, origin: proxy[text.origin], hovered: $hovered)
                    }
                }
            }
            .modifier(ControlRoomMarkdownHelp(targets: targets))
        } else {
            styled.modifier(ControlRoomMarkdownHelp(targets: targets))
        }
    }
}

/// A tooltip with each target on its line; none without targets.
private struct ControlRoomMarkdownHelp: ViewModifier {
    let targets: [String]

    func body(content: Content) -> some View {
        if targets.isEmpty {
            content
        } else {
            content.help(targets.joined(separator: "\n"))
        }
    }
}

/// The views over a text's links: a hand, a tooltip that says where the link goes, and the click that opens it.
private struct ControlRoomMarkdownLinks: View {
    let links: [ControlRoomMarkdownView.Link]
    let layout: Text.Layout
    /// The text's own, in this view.
    let origin: CGPoint
    @Binding var hovered: ControlRoomMarkdownView.Link?

    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(places.enumerated()), id: \.offset) { _, place in
                let link = links[place.link]
                // A button, not a tap: it also works on the click that brings the window forward.
                Button {
                    openURL(link.url)
                } label: {
                    Color.clear
                        .frame(width: place.rect.width, height: place.rect.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .pointerStyle(.link)
                .modifier(ControlRoomMarkdownHelp(targets: link.help.map { [$0] } ?? []))
                .onHover { isOver in
                    if isOver {
                        hovered = link
                    } else if hovered == link {
                        hovered = nil
                    }
                }
                .offset(x: origin.x + place.rect.minX, y: origin.y + place.rect.minY)
            }
        }
        // The text reads its links itself.
        .accessibilityHidden(true)
    }

    /// Each link's words on each line they are on.
    private var places: [(link: Int, rect: CGRect)] {
        var places: [(link: Int, rect: CGRect)] = []
        let offset = ControlRoomMarkdownView.offsets(in: layout)
        for line in layout {
            var found: [Int: CGRect] = [:]
            for run in line {
                for glyph in run {
                    guard let character = glyph.characterIndices.first.map(offset),
                          let link = links.firstIndex(where: { $0.range.contains(character) }) else { continue }
                    let bounds = glyph.typographicBounds.rect
                    found[link] = found[link]?.union(bounds) ?? bounds
                }
            }
            places += found.sorted { $0.key < $1.key }.map { (link: $0.key, rect: $0.value) }
        }
        return places
    }
}

/// Lets a text be selected once all of the reply shows.
private struct ControlRoomMarkdownSelection: ViewModifier {
    @Environment(\.controlRoomMarkdownIsCut) private var isCut

    func body(content: Content) -> some View {
        if isCut {
            content
        } else {
            content.textSelection(.enabled)
        }
    }
}

/// A code block in its box, its parts in their colors: its lines never wrap, and scroll sideways when wider than the bubble.
private struct ControlRoomMarkdownCode: View {
    let code: AttributedString

    @Environment(\.colorScheme) private var colorScheme

    private typealias Metrics = ControlRoomMarkdownMetrics

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.codeBlockRadius)
        ScrollView(.horizontal) {
            Text(ControlRoomMarkdownView.colored(code, dark: colorScheme == .dark))
                .font(.system(size: Metrics.codeBlockSize, design: .monospaced))
                .lineSpacing(ControlRoomWordsText.lineSpacing)
                .fixedSize()
                .modifier(ControlRoomMarkdownSelection())
                .padding(.horizontal, Metrics.codeBlockPadding.width)
                .padding(.vertical, Metrics.codeBlockPadding.height)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .background(Color(nsColor: Metrics.codeFill))
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color(nsColor: Metrics.codeBorder), lineWidth: Metrics.lineWidth)
        }
    }
}

/// A table in its box, with a line between every two columns and rows: each column at least as wide as its widest cell and
/// aligned as the Markdown says. Its cells never wrap: narrower than the room it has, its columns share the rest; wider, it
/// scrolls sideways inside the box. A cut table's columns are as wide as the whole's, so they stay where they are as it
/// opens.
private struct ControlRoomMarkdownTableView: View {
    let table: FeedMarkdownTable

    @State private var place = ControlRoomMarkdownTablePlace()

    private typealias Metrics = ControlRoomMarkdownMetrics

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.tableRadius)
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                row(table.header, index: 0, look: .tableHeader)
                    .foregroundStyle(Color(nsColor: Metrics.tableHeader))
                line
                    .anchorPreference(key: ControlRoomMarkdownTableEdges.self, value: .bounds) { .init(header: $0) }
                ForEach(table.rows.indices, id: \.self) { index in
                    row(table.rows[index], index: index + 1, look: .tableCell)
                    if index < table.rows.count - 1 {
                        line
                    }
                }
                if table.isCut {
                    GridRow {
                        ForEach(table.longest.indices, id: \.self) { column in
                            cell(table.longest[column], look: .tableCell)
                                .frame(height: 0)
                                .hidden()
                                // No line of the table's.
                                .transformPreference(Text.LayoutKey.self) { $0 = [] }
                        }
                    }
                }
                // Each column from edge to edge, whatever the width and the side its cells take.
                GridRow {
                    ForEach(table.header.indices, id: \.self) { _ in
                        Color.clear
                            .frame(height: 0)
                            .gridCellUnsizedAxes(.horizontal)
                            .anchorPreference(key: ControlRoomMarkdownTableEdges.self, value: .bounds) { .init(columns: [$0]) }
                    }
                }
                // As wide as the scroll view, across all columns: the grid shares among them what they leave.
                Color.clear
                    .containerRelativeFrame(.horizontal)
                    .frame(height: 0)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ControlRoomMarkdownView.space)) } action: { place.frame = $0 }
            .backgroundPreferenceValue(ControlRoomMarkdownTableEdges.self) { edges in
                GeometryReader { proxy in
                    if let header = edges.header {
                        Color(nsColor: Metrics.tableHeaderFill)
                            .frame(height: proxy[header].minY)
                    }
                    ForEach(edges.columns.indices.dropFirst(), id: \.self) { column in
                        Color(nsColor: Metrics.tableLine)
                            .frame(width: Metrics.lineWidth)
                            .offset(x: proxy[edges.columns[column]].minX)
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color(nsColor: Metrics.tableLine), lineWidth: Metrics.lineWidth)
        }
    }

    private func row(_ cells: [AttributedString], index: Int, look: ControlRoomMarkdownView.Look) -> some View {
        GridRow {
            ForEach(cells.indices, id: \.self) { column in
                cell(cells[column], look: look)
                    .gridColumnAlignment(alignment(of: column))
                    .modifier(ControlRoomMarkdownRowUnderCut(row: index, rows: table.rows.count + 1, place: place))
            }
        }
    }

    private func cell(_ text: AttributedString, look: ControlRoomMarkdownView.Look) -> some View {
        ControlRoomMarkdownText(text: text, look: look)
            .fixedSize()
            .padding(.vertical, Metrics.cellVertical)
            .padding(.horizontal, Metrics.cellHorizontal)
    }

    private var line: some View {
        Color(nsColor: Metrics.tableLine)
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

/// Where a table lies among the blocks: read by its cells alone, as the cut is.
@Observable
private final class ControlRoomMarkdownTablePlace {
    var frame = CGRect.zero
}

/// Hides from VoiceOver a cell of a row that lies wholly under the cut. The rows are alike tall, each with a line under it
/// but the last.
private struct ControlRoomMarkdownRowUnderCut: ViewModifier {
    /// The header is the first.
    let row: Int
    let rows: Int
    let place: ControlRoomMarkdownTablePlace

    @Environment(\.controlRoomMarkdownCut) private var cut

    func body(content: Content) -> some View {
        let height = (place.frame.height + ControlRoomMarkdownMetrics.lineWidth) / CGFloat(rows)
        content.accessibilityHidden(cut?.height.map { place.frame.minY + height * CGFloat(row) >= $0 } ?? false)
    }
}

/// Where a table's columns and its header end, for the lines between and the header's fill.
private struct ControlRoomMarkdownTableEdges: PreferenceKey {
    struct Value {
        /// The line under the header.
        var header: Anchor<CGRect>?
        var columns: [Anchor<CGRect>] = []
    }

    static var defaultValue: Value { Value() }

    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.header = value.header ?? next.header
        value.columns += next.columns
    }
}
