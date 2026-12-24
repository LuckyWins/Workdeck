import AppKit
import SwiftUI

extension SessionStatus {
    /// The notch's status colors; idle, white on the black notch, is the system's tertiary label here, so it also shows
    /// in a light window.
    var ringColor: Color {
        self == .idle ? Color(nsColor: .tertiaryLabelColor) : notchColor
    }
}

/// A chat's avatar: the agent's mark in a tinted circle, ringed in the notch's status color while the chat is live; the
/// ring of a chat at work has an arc running around it, a waiting chat's breathes (`ControlRoomRing`, spec §12.8).
struct ControlRoomAvatar: View {
    let agent: AgentKind
    /// Once the chat ended there is no ring.
    let state: ControlRoomChatState
    var size: CGFloat = 26

    /// Room for the ring around the circle, on every side.
    static let ringInset: CGFloat = 3

    var body: some View {
        ZStack {
            Circle()
                .fill(agent.color.opacity(0.16))
            AgentIcon(agent: agent, size: size * 0.56)
        }
        .frame(width: size, height: size)
        .padding(Self.ringInset)
        .overlay {
            if let status = state.ring {
                ControlRoomRing(status: status, lineWidth: max(1.5, size / 13))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state == .ended ? agent.name : "\(agent.name), \(state.word)")
    }
}

/// A text as it is, with no Markdown drawn: a prompt as typed, an agent's words made plain (`ControlRoomText.plain`), cut
/// at `ControlRoomText.collapsedLines` unless expanded; a command in a monospaced font.
struct ControlRoomWordsText: View {
    let plain: String
    var isExpanded: Bool
    var isCode = false

    /// Between the words' lines: about 1.45 times the 13 point text, as in the design.
    static let lineSpacing: CGFloat = 3

    var body: some View {
        if isCode {
            text.font(.system(.body, design: .monospaced))
        } else {
            text.lineSpacing(Self.lineSpacing)
        }
    }

    private var text: some View {
        Text(verbatim: plain)
            .lineLimit(isExpanded ? nil : ControlRoomText.collapsedLines)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Where the views get the blocks of an agent's words: in the feed from the controller, which parses each text once;
/// outside one they are parsed on each call.
///
/// Equal by whose it is, not by its closure, as `ControlRoomHold` is: the rows that read it run again only for another
/// feed.
struct ControlRoomMarkdown: Equatable {
    static var uncached: ControlRoomMarkdown {
        ControlRoomMarkdown(owner: ObjectIdentifier(ControlRoomMarkdown.self)) { FeedMarkdown.parse($0) }
    }

    private let owner: ObjectIdentifier
    private let blocks: (String) -> [FeedMarkdownBlock]?

    init(_ controller: ControlRoomController) {
        self.init(owner: ObjectIdentifier(controller)) { controller.markdown(for: $0) }
    }

    private init(owner: ObjectIdentifier, _ blocks: @escaping (String) -> [FeedMarkdownBlock]?) {
        self.owner = owner
        self.blocks = blocks
    }

    static func == (lhs: ControlRoomMarkdown, rhs: ControlRoomMarkdown) -> Bool {
        lhs.owner == rhs.owner
    }

    func callAsFunction(_ text: String) -> [FeedMarkdownBlock]? {
        blocks(text)
    }
}

extension EnvironmentValues {
    @Entry var controlRoomMarkdown = ControlRoomMarkdown.uncached
}

/// The words with "Show more" when they are longer than the cut, six lines: an agent's words drawn from their Markdown,
/// where a heading, a line of code and a table's row are a line each, and a prompt in the blue bubble or a waiting command
/// as written. Opening animates the height (the user, 2026-12-16: the block jumped): the whole is laid out and drawn
/// clipped to a height going from the cut's to the whole's. A text as written that is longer than its measures take opens
/// at once. Closing is at once, with the feed scrolled so Show more comes where Show less was.
struct ControlRoomWords: View {
    enum Look {
        /// An agent's words: drawn from their Markdown, or plain where they cannot be; a link to show more.
        case words
        /// The user's prompt, white on blue: as typed, a white underlined link.
        case prompt
        /// A shell command: as written, monospaced.
        case command
    }

    /// The most characters a cut text as written lays out, its measures too: far more than six lines hold, so a long one is
    /// laid out in full only when shown in full.
    static let collapsedCharacterLimit = 4_000
    /// The same for words drawn from their Markdown (`start(of:)`), fewer: each block is a view of its own, and a feed that
    /// scrolls lays them out as they come into view. More than six lines hold of the narrowest letters in the widest bubble.
    static let startCharacterLimit = 1_500

    /// How tall words drawn from their Markdown show until their lines are measured: six lines of plain text.
    static let collapsedHeight: CGFloat = {
        let line = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: ControlRoomMarkdownMetrics.textSize))
        let lines = CGFloat(ControlRoomText.collapsedLines)
        return lines * line + (lines - 1) * ControlRoomWordsText.lineSpacing
    }()

    let text: String
    var look: Look = .words

    /// Open, or opening.
    @State private var isExpanded = false
    /// The whole text is laid out: from the start of opening until closed.
    @State private var showsAll = false
    /// Show more was clicked on drawn words, whose whole height is not measured yet.
    @State private var isOpening = false
    /// How tall the text shows, kept where a change does not draw the words again: what closing takes away.
    @State private var shown = ControlRoomWordsHeight()
    /// The height of the cut text, measured: of the text as written, or where six lines of the drawn words end.
    @State private var cutHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlRoomHold) private var hold
    @Environment(\.controlRoomMarkdown) private var markdown

    static let animation = Animation.easeInOut(duration: ControlRoomMotion.changeDuration)

    var body: some View {
        let blocks = blocks
        let start = blocks.map(Self.start)
        let collapsedHeight = blocks == nil || cutHeight > 0 ? cutHeight : Self.collapsedHeight
        // What the start leaves out is always there to open, also when what it holds takes no room.
        let isCut = Self.isCut(collapsedHeight: collapsedHeight, fullHeight: fullHeight)
            || start?.count != blocks?.count || start?.last != blocks?.last
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let blocks, let start {
                    drawn(blocks, start: start, isCut: isCut, collapsedHeight: collapsedHeight)
                } else {
                    written
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [shown] in shown.height = $0 }
            if isCut {
                toggle {
                    if isExpanded {
                        close(to: collapsedHeight)
                    } else {
                        open(isMeasured: blocks == nil)
                    }
                }
                .font(.subheadline)
            }
        }
        // A table, a code block or a rule runs across the bubble, also while the cut hides it.
        .frame(maxWidth: blocks.map(ControlRoomMarkdownView.takesFullWidth) == true ? .infinity : nil, alignment: .leading)
    }

    /// What to draw of an agent's words; `nil` where the text shows as it is: a prompt, a command, words too long to parse,
    /// and words Markdown shows nothing of (a link's definition alone).
    private var blocks: [FeedMarkdownBlock]? {
        guard look == .words, let blocks = markdown(text), !blocks.isEmpty else { return nil }
        return blocks
    }

    // MARK: Drawn from Markdown

    private nonisolated struct Measure: Equatable, Sendable {
        var height: CGFloat
        /// Of the whole, not of the start a cut bubble lays out.
        var isWhole: Bool
    }

    /// Clipped at the cut's height; below it the clipped blocks take no clicks from the rows after.
    private func drawn(
        _ blocks: [FeedMarkdownBlock], start: [FeedMarkdownBlock], isCut: Bool, collapsedHeight: CGFloat
    ) -> some View {
        let isWhole = showsAll
        // Cut until its measure says it is not: a short reply is quickly drawn again, a long one is not.
        let showsWhole = isWhole || (!isCut && fullHeight > 0)
        return ControlRoomMarkdownView(blocks: isWhole ? blocks : start, cut: showsWhole ? nil : collapsedHeight)
            // The start's lines stay where they are in the whole, which may have thousands.
            .controlRoomMarkdownCut(after: ControlRoomText.collapsedLines, isMeasured: !isWhole) { cut in
                if ControlRoomMarkdownLines.moves(cut, from: cutHeight) { cutHeight = cut }
            }
            .onGeometryChange(for: Measure.self) { Measure(height: $0.size.height, isWhole: isWhole) } action: { measure in
                fullHeight = measure.height
                guard isOpening, measure.isWhole else { return }
                isOpening = false
                // Held again: laying out a very long reply may outlast the hold its click began.
                hold()
                expand()
            }
            .frame(maxHeight: isExpanded ? fullHeight : collapsedHeight, alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
            .clipped()
            .contentShape(Rectangle())
    }

    /// The start of `blocks` a cut bubble lays out: enough to pass its six lines, and little more, as a feed that scrolls
    /// past long replies drops frames otherwise. A text counts by its characters, up to `startCharacterLimit`. A table's rows
    /// and a code block's lines never wrap, so each counts alike however long it is: 7 make up the limit, a table's header
    /// and 6 rows. A block that says little counts all the same: 14 make it up, twice what the cut needs, as a wide text
    /// after a short list sets the bubble's width before it opens. Only the last block may be cut short.
    static func start(of blocks: [FeedMarkdownBlock]) -> [FeedMarkdownBlock] {
        let line = (startCharacterLimit + 6) / 7
        let least = (startCharacterLimit + 13) / 14
        var left = startCharacterLimit
        var start: [FeedMarkdownBlock] = []
        for var block in blocks {
            guard left > 0 else { break }
            let characters = block.text.characters
            let lines = (left + line - 1) / line
            switch block.kind {
            case .heading, .paragraph:
                if let end = characters.index(characters.startIndex, offsetBy: left, limitedBy: characters.endIndex) {
                    block.text = AttributedString(block.text[..<end])
                    left = 0
                } else {
                    left -= max(characters.count, least)
                }
            case .code:
                var count = 1
                var lineStart = characters.startIndex
                while let end = characters[lineStart...].firstIndex(where: \.isNewline) {
                    if count == lines {
                        block.text = AttributedString(block.text[..<end])
                        break
                    }
                    count += 1
                    lineStart = characters.index(after: end)
                }
                left -= line * count
            case let .table(table):
                // Its header is a row too.
                let start = table.start(rows: lines - 1)
                block.kind = .table(start)
                left -= line * (start.rows.count + 1)
            case .rule:
                left -= least
            }
            start.append(block)
        }
        return start
    }

    // MARK: As written

    private var written: some View {
        let texts = layout(isExpanded: showsAll)
        let isCut = Self.isCut(collapsedHeight: cutHeight, fullHeight: fullHeight)
        // Both heights are measured hidden, so "Show less" stays while the words are open. The measures lie beside the
        // shown text, not in its background, so they take the width the words are offered rather than the cut text's (as
        // wide as its widest six lines). Zero points tall, they add no height; the whole text's measure sets the words'
        // width, which stays as they open.
        return ZStack(alignment: .topLeading) {
            measured(text(texts.measured, isExpanded: true)) { fullHeight = $0 }
                .frame(height: 0, alignment: .top)
                .hidden()
            measured(text(texts.measured, isExpanded: false)) { cutHeight = $0 }
                .frame(height: 0, alignment: .top)
                .hidden()
            text(texts.shown, isExpanded: showsAll)
                .frame(height: isCut && texts.isMeasuredWhole ? (isExpanded ? fullHeight : cutHeight) : nil, alignment: .top)
                .clipped()
                .textSelection(.enabled)
        }
    }

    /// The text as shown where no Markdown is drawn: an agent's words made plain, a prompt and a command as written.
    static func shown(_ text: String, look: Look) -> String {
        switch look {
        case .words: ControlRoomText.plain(text)
        case .prompt, .command: text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// The text as shown, whole.
    var plain: String {
        Self.shown(text, look: look)
    }

    /// Its start, for the cut text and the measures.
    var collapsed: String {
        Self.collapsed(plain)
    }

    /// What is laid out: the words shown, whole only when open, and the text both measures take. Past the limit the
    /// start is still longer than the cut, which is all the measures tell; a height they took of the whole can animate.
    func layout(isExpanded: Bool) -> (shown: String, measured: String, isMeasuredWhole: Bool) {
        let plain = plain
        let collapsed = Self.collapsed(plain)
        return (isExpanded ? plain : collapsed, collapsed, collapsed.endIndex == plain.endIndex)
    }

    /// The start of `plain` the cut text shows: at most `collapsedCharacterLimit` characters.
    static func collapsed(_ plain: String) -> String {
        guard let end = plain.index(plain.startIndex, offsetBy: collapsedCharacterLimit, limitedBy: plain.endIndex) else { return plain }
        return String(plain[..<end])
    }

    private func text(_ text: String, isExpanded: Bool) -> ControlRoomWordsText {
        ControlRoomWordsText(plain: text, isExpanded: isExpanded, isCode: look == .command)
    }

    private func measured(_ view: some View, _ action: @escaping (CGFloat) -> Void) -> some View {
        view.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { action($0) }
    }

    // MARK: Show more

    /// "Show more" only for words longer than the cut.
    static func isCut(collapsedHeight: CGFloat, fullHeight: CGFloat) -> Bool {
        fullHeight > collapsedHeight + 1
    }

    @ViewBuilder
    private func toggle(_ action: @escaping () -> Void) -> some View {
        let title = isExpanded ? ControlRoomText.showLess : ControlRoomText.showMore
        if look == .prompt {
            // The link color would vanish on the blue bubble.
            Button(action: action) {
                Text(title)
                    .underline()
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
        } else {
            Button(title, action: action)
                .buttonStyle(.link)
        }
    }

    /// At once: animated, the rows coming into view above were made only as the height went, and showed blank or over one
    /// another (the user, 2026-12-16).
    private func close(to collapsedHeight: CGFloat) {
        hold(rising: max(0, shown.height - collapsedHeight))
        isExpanded = false
        showsAll = false
    }

    /// `isMeasured`: the whole's height is known already; else the whole is laid out first, still cut, and opens from its
    /// measure.
    private func open(isMeasured: Bool) {
        hold()
        showsAll = true
        if isMeasured {
            expand()
        } else {
            isOpening = true
        }
    }

    private func expand() {
        withAnimation(reduceMotion ? nil : Self.animation) {
            isExpanded = true
        }
    }
}

/// Where `ControlRoomWords` keeps how tall its text shows: a reference, so a change draws nothing again.
final class ControlRoomWordsHeight {
    var height: CGFloat = 0
}

/// "You" on the user's side: the prompt that started the turn, white on blue as in Messages, cut like the agent's
/// words; "You" alone when it was not read.
struct ControlRoomYouBubble: View {
    let prompt: AgentWords?

    var body: some View {
        Group {
            if let prompt, !prompt.text.allSatisfy(\.isWhitespace) {
                ControlRoomWords(text: prompt.text, look: .prompt)
            } else {
                Text(ControlRoomText.you)
            }
        }
        .font(.body)
        .foregroundStyle(.white)
        .padding(.horizontal, ControlRoomMessage.bubbleInsets.width)
        .padding(.vertical, ControlRoomMessage.bubbleInsets.height)
        // Blue whatever the accent: red or orange would read as an alert here.
        .background(Color.blue, in: UnevenRoundedRectangle(
            topLeadingRadius: ControlRoomMessage.bubbleRadius, bottomLeadingRadius: ControlRoomMessage.bubbleRadius,
            bottomTrailingRadius: ControlRoomMessage.bubbleCorner, topTrailingRadius: ControlRoomMessage.bubbleRadius
        ))
    }
}

/// One row of the feed (spec §12.7): the agent's messages on the leading side under their header line, "You" on the
/// trailing side under its caption, event rows for the steps and system lines, and day headers. No avatars: in
/// Everyone the header line and the caption name the chat.
struct ControlRoomMessage: View {
    let row: ControlRoomFeedRow
    let controller: ControlRoomController
    /// The listed chats by session ID, for titles.
    let chats: [String: ControlRoomChat]
    /// Everyone: each message names its chat.
    let showsChat: Bool
    /// Steps groups start expanded (for a look).
    var expandsSteps = false
    /// The row arrived live and is rising in: a "needs you" glows once (spec §12.8).
    var isArriving = false
    /// The row is the steps of a turn that still runs: its latest step's symbol pulses.
    var isRunning = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Between a header line or a caption and its bubble.
    static let captionSpacing: CGFloat = 4
    /// A bubble's text from its edges: 11 points across, 7 down.
    static let bubbleInsets = CGSize(width: 11, height: 7)
    static let bubbleRadius: CGFloat = 14
    /// The corner toward the bubble's side: bottom leading for the agent, bottom trailing for "You".
    static let bubbleCorner: CGFloat = 4

    var body: some View {
        switch row {
        case let .words(chat, key, finished):
            if let words = controller.words(for: key) {
                agent(ControlRoomMessageLine(place: place(chat), tag: finished.map(ControlRoomTag.finished), time: clock(key.end))) {
                    ControlRoomWords(text: words.text)
                        .bubble()
                }
            }
        case let .item(item):
            switch item {
            case let .you(chat, at):
                you(chat, at: at)
            case let .steps(_, steps, _, _):
                ControlRoomStepsRow(steps: steps, isExpanded: expandsSteps, isRunning: isRunning)
            case let .needsYou(chat, request, key, _, answered):
                let motion = ControlRoomMotion(reduceMotion: reduceMotion)
                let answering = ControlRoomAnswering(controller, item: item, key: key)
                // A permission answered from here shows so at once: Claude Code writes nothing until the call ends.
                let isAnswered = answered || answering.answeredPermission != nil
                agent(ControlRoomMessageLine(place: place(chat), tag: .needs(answered: isAnswered), time: clock(key.end))) {
                    ControlRoomNeedsYou(
                        request: request, words: controller.words(for: key), call: controller.call(for: key), answered: isAnswered,
                        answering: answering, glows: isArriving && !isAnswered && motion.glow != nil
                    )
                }
                // Answered: the tag cross-fades to "answered", the tint goes and the capsules dim.
                .animation(motion.change, value: isAnswered)
            case let .system(chat?, .reached(limit), at):
                ControlRoomLimitRow(row: .system(.reached(limit), at: at, place: nil, calendar: .current), sessionID: chat.sessionID)
            case let .system(chat, line, at):
                ControlRoomEventRowView(row: .system(line, at: at, place: chat.flatMap(place), calendar: .current))
            case let .day(day):
                Text(ControlRoomText.dayHeader(day, today: controller.today, calendar: .current))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .accessibilityAddTraits(.isHeader)
            case .words:
                // `ControlRoomFeedRow.rows` gives words their own row.
                EmptyView()
            case let .sent(message):
                sent(message)
            }
        }
    }

    /// The chat a message names in Everyone; `nil` in the chat's own feed.
    private func place(_ chat: FeedChat) -> ControlRoomPlace? {
        guard showsChat else { return nil }
        return ControlRoomPlace(project: chat.project, title: chats[chat.sessionID]?.title)
    }

    private func clock(_ date: Date) -> String {
        ControlRoomText.clock(date, calendar: .current)
    }

    /// The agent's side: the header line over the message. VoiceOver reads its parts one by one, here and on the user's
    /// side: combined into one element, text that can be selected is left out, and only the line over it was read.
    private func agent(_ line: ControlRoomMessageLine, @ViewBuilder content: () -> some View) -> some View {
        ControlRoomSideLayout {
            VStack(alignment: .leading, spacing: Self.captionSpacing) {
                ControlRoomMessageHeader(line: line)
                content()
            }
            .accessibilityElement(children: .contain)
        }
    }

    /// A new prompt, on the user's side: the caption over what the user wrote, when it was read (spec §12.5, §12.7).
    private func you(_ chat: FeedChat, at time: Date) -> some View {
        ControlRoomSideLayout(trailing: true) {
            VStack(alignment: .trailing, spacing: Self.captionSpacing) {
                ControlRoomYouCaptionView(caption: ControlRoomYouCaption(place: place(chat), time: clock(time)))
                ControlRoomYouBubble(prompt: controller.prompt(for: PromptKey(sessionID: chat.sessionID, at: time)))
            }
            .accessibilityElement(children: .contain)
        }
    }

    /// A message sent from the field (part 3 spec §4, 0K), on the user's side as "You" is: the caption says whom it went
    /// to, the text is in the blue bubble as a prompt is, and under it, once a chat it was meant for did not get it, the
    /// `Not sent:` line, filling in as the chats are done.
    private func sent(_ message: SentMessage) -> some View {
        let chat = { (id: String) in ControlRoomSentChat(chats[id]) }
        return ControlRoomSideLayout(trailing: true) {
            VStack(alignment: .trailing, spacing: Self.captionSpacing) {
                ControlRoomSentCaptionView(caption: ControlRoomSentCaption(to: message.to, time: clock(message.at)) { chat($0).name })
                ControlRoomYouBubble(prompt: AgentWords(text: message.text))
                if let line = ControlRoomNotSentLine(message.result, chat: chat) {
                    ControlRoomNotSentView(line: line)
                }
            }
            .accessibilityElement(children: .contain)
        }
    }
}

/// Puts its one view on the agent's side (leading) or the user's (trailing), at most `fraction` of the width offered
/// and never wider than `maxWidth` (spec §12.7: a bubble at most 85 % of the feed). The row itself takes the width
/// offered.
struct ControlRoomSideLayout: Layout {
    var trailing = false

    static let fraction: CGFloat = 0.85
    /// Long lines stay readable in a wide window.
    static let maxWidth: CGFloat = 620

    /// The widest the view gets in a row `width` wide.
    static func limit(for width: CGFloat?) -> CGFloat {
        guard let width, width.isFinite else { return maxWidth }
        return min(width * fraction, maxWidth)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let size = view.sizeThatFits(ProposedViewSize(width: Self.limit(for: proposal.width), height: nil))
        guard let width = proposal.width, width.isFinite else { return size }
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        let frame = frame(of: view, in: bounds)
        view.place(at: frame.origin, proposal: ProposedViewSize(frame.size))
    }

    /// The view's guides, where it is placed: the feed's tests and List-like guides see its text where it is drawn.
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        guard let view = subviews.first else { return nil }
        let frame = frame(of: view, in: bounds)
        return view.dimensions(in: ProposedViewSize(frame.size))[explicit: guide].map { frame.minX + $0 }
    }

    private func frame(of view: LayoutSubview, in bounds: CGRect) -> CGRect {
        let size = view.sizeThatFits(ProposedViewSize(width: Self.limit(for: bounds.width), height: nil))
        let x = trailing ? bounds.maxX - size.width : bounds.minX
        return CGRect(x: x, y: bounds.minY, width: size.width, height: size.height)
    }
}

/// The line above an agent's message (spec §12.7): in Everyone the chat, its project in bold, then the state's tag in
/// its color and the time; in a chat the tag and the time. The title gives way first when the line is narrow.
struct ControlRoomMessageHeader: View {
    let line: ControlRoomMessageLine

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let place = line.place {
                Text(verbatim: place.project)
                    .fontWeight(.semibold)
                    .foregroundStyle(RepositoryColor.textColor(for: place.project))
                    .lineLimit(1)
                    .layoutPriority(1)
                if let title = place.title {
                    ControlRoomSeparator(mark: "›")
                    Text(verbatim: title)
                        .lineLimit(1)
                }
                ControlRoomSeparator()
            }
            if let tag = line.tag {
                Text(verbatim: tag.text)
                    .fontWeight(.semibold)
                    .foregroundStyle(tag.tint.textStyle)
                    .fixedSize()
                    .contentTransition(.opacity)
                ControlRoomSeparator()
            }
            Text(verbatim: line.time)
                .fixedSize()
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.spoken)
    }
}

/// The caption above a "You" bubble (spec §12.7): "you → " and, in Everyone, the repository in its color and the chat in
/// light blue, then the time.
struct ControlRoomYouCaptionView: View {
    let caption: ControlRoomYouCaption

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: "you")
                .fixedSize()
            if let place = caption.place {
                ControlRoomSeparator(mark: "→")
                // The repository in its color from the list, as over the agent's messages; the chat in blue.
                Text("\(Text(verbatim: place.project).fontWeight(.semibold).foregroundStyle(RepositoryColor.textColor(for: place.project)))\(Text(verbatim: place.title.map { " › \($0)" } ?? "").foregroundStyle(chatColor))")
                    .lineLimit(1)
            }
            ControlRoomSeparator()
            Text(verbatim: caption.time)
                .fixedSize()
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption.spoken)
    }

    /// The system blue, lighter on a dark window.
    private var chatColor: Color {
        Self.addressColor(colorScheme)
    }

    /// Whom a caption names, the chat or a sent message's addressees: the system blue, lighter on a dark window.
    static func addressColor(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.blue.mix(with: .white, by: 0.4) : .blue
    }
}

/// The caption above a sent message (part 3 spec §4, 0K): "you → " and whom it went to in light blue, `@all · 4 chats`
/// or the chats' names, then the time; `you · time` in the chat's own feed.
struct ControlRoomSentCaptionView: View {
    let caption: ControlRoomSentCaption

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: "you")
                .fixedSize()
            if let to = caption.to {
                ControlRoomSeparator(mark: "→")
                Text(verbatim: to)
                    .foregroundStyle(ControlRoomYouCaptionView.addressColor(colorScheme))
                    .lineLimit(1)
            }
            ControlRoomSeparator()
            Text(verbatim: caption.time)
                .fixedSize()
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption.spoken)
    }
}

/// The `Not sent:` line under a sent bubble (part 3 spec §4, 0K): gray, each chat's project in its repository's color as
/// Everyone's lines name it, wrapping, aligned with the bubble's trailing edge.
struct ControlRoomNotSentView: View {
    let line: ControlRoomNotSentLine

    /// About 1.4 times the 11 point text, as 0K draws it.
    static let lineSpacing: CGFloat = 2

    var body: some View {
        text
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.trailing)
            .lineSpacing(Self.lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(line.text)
    }

    private var text: Text {
        var text = Text(verbatim: ControlRoomText.notSent + " ")
        for (index, entry) in line.entries.enumerated() {
            if index > 0 {
                text = Text("\(text)\(Text(verbatim: " · "))")
            }
            if let project = entry.chat.project {
                text = Text("\(text)\(Text(verbatim: project).foregroundStyle(RepositoryColor.textColor(for: project)))\(Text(verbatim: " › "))")
            }
            text = Text("\(text)\(Text(verbatim: "\(entry.chat.name) — \(ControlRoomText.notSentReason(entry.reason))"))")
        }
        return text
    }
}

/// "·" between the parts of a header line or an event row; never cut.
struct ControlRoomSeparator: View {
    var mark = "·"

    var body: some View {
        Text(verbatim: mark)
            .fixedSize()
            .accessibilityHidden(true)
    }
}

/// An event row's time: monospaced, in a column of its own, so the rows' symbols and texts line up. A row without a
/// time (a step listed under its group) keeps the column empty.
struct ControlRoomEventTime: View {
    let time: String

    static let font = Font.subheadline.monospaced()

    var body: some View {
        // An empty column still has a line of text, so the row keeps its baseline and its height.
        Text(verbatim: time.isEmpty ? "00:00" : time)
            .font(Self.font)
            .opacity(time.isEmpty ? 0 : 1)
            .accessibilityHidden(time.isEmpty)
            .frame(width: ControlRoomEventRowView.timeWidth, alignment: .leading)
    }
}

/// One event row (spec §12.7): the time, the symbol in its color, the text (in Everyone after the chat it belongs to)
/// and the lines added and removed. A steps group's row has its disclosure chevron after the text; a step listed under
/// it has its symbol in the same column, with no time and no counts. While its turn runs the symbol pulses, and the count of steps and the lines roll as they
/// change (spec §12.8).
struct ControlRoomEventRowView: View {
    let row: ControlRoomEventRow
    /// A steps group's disclosure: whether it is open; `nil` for a row that does not expand.
    var isExpanded: Bool?
    /// The running turn's latest step: its symbol pulses softly.
    var pulses = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let timeWidth: CGFloat = 36
    static let symbolWidth: CGFloat = 16
    static let symbolHeight: CGFloat = 12
    static let spacing: CGFloat = 8

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.spacing) {
            ControlRoomEventTime(time: row.time)
            ControlRoomFade(runs: pulses && motion.moves, period: ControlRoomMotion.pulsePeriod, opacity: ControlRoomMotion.pulse) {
                Image(systemName: row.symbol)
                    .foregroundStyle(row.tint.style)
            }
            // Lower than the text's line, so a tall symbol leaves the row as tall as its text.
            .frame(width: Self.symbolWidth, height: Self.symbolHeight)
            .accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let place = row.place {
                    Text(verbatim: place.project)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let title = place.title {
                        ControlRoomSeparator(mark: "›")
                        Text(verbatim: title)
                            .lineLimit(1)
                    }
                    ControlRoomSeparator()
                }
                Text(verbatim: row.lead)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(2)
                    .contentTransition(.opacity)
                if let count = row.stepCount {
                    ControlRoomSeparator()
                    Text(verbatim: ControlRoomText.steps(count))
                        .contentTransition(.numericText(value: Double(count)))
                        .fixedSize()
                }
                if let counts = row.counts {
                    ControlRoomSeparator()
                    // A count of zero stays gray: color marks only what changed.
                    Text(verbatim: counts.addedText)
                        .foregroundStyle(counts.added > 0 ? ControlRoomTint.green.textStyle : AnyShapeStyle(.secondary))
                        .contentTransition(.numericText(value: Double(counts.added)))
                        .fixedSize()
                    Text(verbatim: counts.removedText)
                        .foregroundStyle(counts.removed > 0 ? ControlRoomTint.red.textStyle : AnyShapeStyle(.secondary))
                        .contentTransition(.numericText(value: Double(counts.removed)))
                        .fixedSize()
                }
                if let isExpanded {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .animation(motion.change, value: row)
        .accessibilityElement(children: .combine)
    }

    private var motion: ControlRoomMotion {
        ControlRoomMotion(reduceMotion: reduceMotion)
    }
}

/// A turn's steps as one event row that a click expands into a row per step, each with its kind's symbol in the
/// group's column and its summary (spec §12.3, §12.7). A single step is its own row, with nothing to expand.
struct ControlRoomStepsRow: View {
    let steps: [FeedStep]
    /// The turn still runs: the latest step's symbol pulses (spec §12.8).
    let isRunning: Bool

    @State private var isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlRoomHold) private var hold

    /// Between the group's row and each listed step.
    static let rowSpacing: CGFloat = 4

    init(steps: [FeedStep], isExpanded: Bool = false, isRunning: Bool = false) {
        self.steps = steps
        self.isRunning = isRunning
        _isExpanded = State(initialValue: isExpanded)
    }

    var body: some View {
        if steps.count > 1 {
            VStack(alignment: .leading, spacing: Self.rowSpacing) {
                Button {
                    hold()
                    // The steps fade in as the row opens, as Show more opens words (the user, 2026-12-16).
                    withAnimation(reduceMotion ? nil : ControlRoomWords.animation) {
                        isExpanded.toggle()
                    }
                } label: {
                    ControlRoomEventRowView(row: .group(steps, calendar: .current), isExpanded: isExpanded, pulses: isRunning)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(ControlRoomText.expansion(isExpanded))
                .accessibilityHint(isExpanded ? "Hides the steps" : "Shows the steps")
                if isExpanded {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                        ControlRoomEventRowView(row: .listed(step))
                    }
                    .transition(.opacity)
                }
            }
        } else if let step = steps.first {
            ControlRoomEventRowView(row: .step(step, calendar: .current), pulses: isRunning)
        }
    }
}

/// A small rounded tile (spec §12.7): Everyone's `#` on blue, or a repository's initial on the repository's color.
struct ControlRoomTile: View {
    enum Kind: Hashable {
        case everyone
        case repository(String)
    }

    let kind: Kind
    var size: CGFloat = 24

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
            .fill(fill)
            .frame(width: size, height: size)
            .overlay {
                Text(verbatim: mark)
                    .font(.system(size: max(10, size * 0.5), weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }

    private var fill: Color {
        switch kind {
        case .everyone: .blue
        case let .repository(project): RepositoryColor.color(for: project)
        }
    }

    private var mark: String {
        switch kind {
        case .everyone: "#"
        case let .repository(project): ControlRoomText.initial(project)
        }
    }
}

/// What a chat needs from the user, as a message (spec §12.4): an ordinary agent bubble, orange-tinted until the chat
/// moves on, with the agent's words and then what it asks (a command under the request line, else the request); the
/// state is the tag in the header line (`ControlRoomMessageHeader`). An `AskUserQuestion` gives each question its own
/// bubble with its options as capsules under it, so every row of capsules follows its question; the words lead the
/// first. Answered from here (part 3 spec §5, 0K): options to mark with Submit at the end, a permission menu's choices
/// under its bubble, options for reading only outside Workdeck's tmux, `Answer in the terminal`, and the line saying
/// an answer could not go.
struct ControlRoomNeedsYou: View {
    let request: String
    let words: AgentWords?
    let call: PendingCall?
    let answered: Bool
    /// What it offers to answer it here and what clicks do; `nil` draws it as part 1 does.
    let answering: ControlRoomAnswering?

    /// The border's glow: 1 as a new request rises in, settling to 0 (spec §12.8).
    @State private var glow: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Between a bubble and the capsules under it.
    static let capsuleSpacing: CGFloat = 5

    /// `glows`: a request that just arrived, whose border brightens and settles once.
    init(request: String, words: AgentWords?, call: PendingCall?, answered: Bool, answering: ControlRoomAnswering? = nil, glows: Bool = false) {
        self.request = request
        self.words = words
        self.call = call
        self.answered = answered
        self.answering = answering
        _glow = State(initialValue: glows ? 1 : 0)
    }

    var body: some View {
        let lines = NeedsYouLine.lines(request: request, call: call, answered: answered)
        let questions = Self.questions(lines)
        VStack(alignment: .leading, spacing: Self.capsuleSpacing) {
            if questions.isEmpty {
                if words != nil || !lines.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        wordsText
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            self.line(line)
                        }
                    }
                    .bubble(tint: tint, glow: glow)
                }
                permissionAnswer
            } else {
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    VStack(alignment: .leading, spacing: 6) {
                        if index == 0 {
                            wordsText
                        }
                        Text(verbatim: question.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .bubble(tint: tint, glow: glow)
                    options(question, index: index, isLast: index == questions.count - 1)
                        // The next question's bubble stands a little apart from these capsules.
                        .padding(.bottom, index < questions.count - 1 ? 4 : 0)
                        // A hint below a capsule goes over the next question.
                        .modifier(ControlRoomRaisedForHint())
                }
            }
            footer
        }
        .onAppear {
            guard glow > 0 else { return }
            withAnimation(ControlRoomMotion(reduceMotion: reduceMotion).glow) {
                glow = 0
            }
        }
    }

    private var tint: Color? {
        answered ? nil : .orange
    }

    /// A question's options: to mark (in Workdeck's tmux), for reading only (outside it), or as part 1 shows them.
    @ViewBuilder
    private func options(_ question: NeedsYouQuestion, index: Int, isLast: Bool) -> some View {
        if !answered, let answering, let asked = answering.questions, asked.indices.contains(index) {
            ControlRoomQuestionAnswer(question: question, index: index, asked: asked[index], answering: answering, isLast: isLast)
        } else if !answered, case .readOnly? = answering?.offer {
            ControlRoomOptionCapsules(question: question, answered: false)
                .modifier(ControlRoomReadOnly())
        } else {
            ControlRoomOptionCapsules(question: question, answered: answered)
        }
    }

    /// A permission's choices under its bubble: answered from here, to mark, or for reading only.
    @ViewBuilder
    private var permissionAnswer: some View {
        if let answered = answering?.answeredPermission {
            ControlRoomAnsweredPermission(answered: answered)
        } else if !answered, let answering {
            switch answering.offer {
            case let .permission(menu):
                ControlRoomPermissionAnswer(menu: menu, answering: answering)
            case .readOnly(isPermission: true):
                ControlRoomReadOnlyPermission()
            case .none, .readOnly, .reading, .terminal, .questions:
                EmptyView()
            }
        }
    }

    /// Under the message: why an answer could not go, with the link; or the link alone where nothing can be marked.
    @ViewBuilder
    private var footer: some View {
        if !answered, let answering {
            if answering.state.failed {
                ControlRoomAnswerFailed(openTerminal: answering.openTerminal)
            } else if answering.offer == .terminal {
                ControlRoomTerminalLink(action: answering.openTerminal)
            }
        }
    }

    @ViewBuilder
    private var wordsText: some View {
        if let words {
            ControlRoomWords(text: words.text)
        }
    }

    private static func questions(_ lines: [NeedsYouLine]) -> [NeedsYouQuestion] {
        lines.compactMap { line in
            if case let .question(question) = line {
                return question
            }
            return nil
        }
    }

    @ViewBuilder
    private func line(_ line: NeedsYouLine) -> some View {
        switch line {
        case let .request(text):
            Text(verbatim: text)
                .fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
        case let .question(question):
            // `body` gives questions bubbles of their own.
            Text(verbatim: question.text)
        case let .command(text):
            ControlRoomWords(text: text, look: .command)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

extension ControlRoomTint {
    /// The system's color for the tint, for a symbol; compacting's is the notch's.
    var style: AnyShapeStyle {
        switch self {
        case .secondary: AnyShapeStyle(.secondary)
        case .green: AnyShapeStyle(.green)
        case .orange: AnyShapeStyle(.orange)
        case .red: AnyShapeStyle(.red)
        case .blue: AnyShapeStyle(.blue)
        case .cyan: AnyShapeStyle(SessionStatus.compacting.ringColor)
        case .otherMac: AnyShapeStyle(Terminal.otherMac)
        }
    }

    /// The tint for text (a tag, the list's waiting line, line counts): darker than `style` on a light window, where
    /// the system's green and orange read at about 2:1 (`ControlRoomTextColor`).
    var textStyle: AnyShapeStyle {
        switch self {
        case .secondary: AnyShapeStyle(.secondary)
        case .green: AnyShapeStyle(Color(nsColor: ControlRoomTextColor.green))
        case .orange: AnyShapeStyle(Color(nsColor: ControlRoomTextColor.orange))
        case .red: AnyShapeStyle(Color(nsColor: ControlRoomTextColor.red))
        case .blue: AnyShapeStyle(Color(nsColor: ControlRoomTextColor.blue))
        case .otherMac: AnyShapeStyle(Color(nsColor: ControlRoomMacBadge.text))
        // No text is drawn in it.
        case .cyan: style
        }
    }
}

/// A status color as small text (spec §12.7): the system's color on a dark window, where it reads well; on a light one
/// darkened toward black so it reads at 4.5:1 or better on the window's white (the system's green and orange give
/// about 2:1 there), and further with Increase Contrast.
nonisolated enum ControlRoomTextColor {
    /// How far toward black text goes on a light window: green and orange read at about 5.5:1 on white, 4.8:1 on a
    /// light gray.
    static let lightDarkening: CGFloat = 0.4
    /// The same with Increase Contrast: about 8.5:1 on white.
    static let increasedContrastDarkening: CGFloat = 0.55

    static let green = dynamic(.systemGreen)
    static let orange = dynamic(.systemOrange)
    static let red = dynamic(.systemRed)
    static let blue = dynamic(.systemBlue)

    /// `base` as text, following the appearance it is drawn in.
    static func dynamic(_ base: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            resolved(base, in: appearance)
        }
    }

    /// `base` as text drawn in `appearance`. With Increase Contrast on, the window's appearance matches the
    /// high-contrast names best.
    static func resolved(_ base: NSColor, in appearance: NSAppearance) -> NSColor {
        var color = base
        appearance.performAsCurrentDrawingAppearance {
            color = base.usingColorSpace(.sRGB) ?? base
        }
        let name = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
        return darkened(color, by: darkening(for: name))
    }

    /// How far toward black text goes in the appearance named `name`: not at all on a dark window.
    static func darkening(for name: NSAppearance.Name?) -> CGFloat {
        switch name {
        case .darkAqua?, .accessibilityHighContrastDarkAqua?: 0
        case .accessibilityHighContrastAqua?: increasedContrastDarkening
        default: lightDarkening
        }
    }

    /// `color` blended toward black by `fraction`, in sRGB (`blended(withFraction:of:)` blends in Generic RGB, which
    /// darkens less).
    static func darkened(_ color: NSColor, by fraction: CGFloat) -> NSColor {
        guard fraction > 0, let srgb = color.usingColorSpace(.sRGB) else { return color }
        let kept = 1 - fraction
        return NSColor(srgbRed: srgb.redComponent * kept, green: srgb.greenComponent * kept, blue: srgb.blueComponent * kept, alpha: srgb.alphaComponent)
    }
}

extension View {
    /// A message bubble on the agent's side (spec §12.7): radius 14 with a 4 point corner at the bottom leading, 13 point
    /// text on the system fill; orange-tinted with a thin orange border while it waits ("needs you"). `glow` (0 to 1)
    /// brightens and widens the border with a soft halo, as a new request arrives (spec §12.8).
    func bubble(tint: Color? = nil, glow: Double = 0) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: ControlRoomMessage.bubbleRadius, bottomLeadingRadius: ControlRoomMessage.bubbleCorner,
            bottomTrailingRadius: ControlRoomMessage.bubbleRadius, topTrailingRadius: ControlRoomMessage.bubbleRadius
        )
        return font(.body)
            .padding(.horizontal, ControlRoomMessage.bubbleInsets.width)
            .padding(.vertical, ControlRoomMessage.bubbleInsets.height)
            .background {
                if let tint {
                    shape.fill(tint.opacity(0.13))
                } else {
                    shape.fill(.fill.secondary)
                }
            }
            .overlay {
                if let tint {
                    shape.strokeBorder(tint.opacity(0.5 + 0.5 * glow), lineWidth: 1 + glow)
                        .shadow(color: tint.opacity(0.6 * glow), radius: 6 * glow)
                }
            }
    }
}
