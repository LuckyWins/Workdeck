import AppKit
import SwiftUI

extension SessionStatus {
    /// The notch's status colors; idle, white on the black notch, is the system's tertiary label here, so it also shows
    /// in a light window.
    var ringColor: Color {
        self == .idle ? Color(nsColor: .tertiaryLabelColor) : notchColor
    }
}

/// A chat's avatar: the agent's mark in a tinted circle, ringed in the notch's status color while the chat is live.
struct ControlRoomAvatar: View {
    let agent: AgentKind
    /// `nil` once the chat ended: no ring.
    let status: SessionStatus?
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
            if let status {
                Circle()
                    .strokeBorder(status.ringColor, lineWidth: max(1.5, size / 13))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.map { "\(agent.name), \(SessionsText.statusText($0))" } ?? agent.name)
    }
}

/// Everyone's avatar in the list and the feed's header.
struct ControlRoomEveryoneAvatar: View {
    var size: CGFloat = 26

    var body: some View {
        ZStack {
            Circle()
                .fill(.quaternary)
            Image(systemName: "person.2.fill")
                .font(.system(size: size * 0.4))
                .foregroundStyle(.secondary)
        }
        .frame(width: size, height: size)
        .padding(3)
        .accessibilityHidden(true)
    }
}

/// An agent's words, already plain text (`ControlRoomText.plain`), cut at `ControlRoomText.collapsedLines` unless
/// expanded; a command in a monospaced font.
struct ControlRoomWordsText: View {
    let plain: String
    var isExpanded: Bool
    var isCode = false

    var body: some View {
        if isCode {
            text.font(.system(.body, design: .monospaced))
        } else {
            text
        }
    }

    private var text: some View {
        Text(verbatim: plain)
            .lineLimit(isExpanded ? nil : ControlRoomText.collapsedLines)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The words with "Show more" when they are longer than the cut: an agent's words, a prompt in the blue bubble, or a
/// waiting command.
struct ControlRoomWords: View {
    enum Look {
        /// An agent's words: Markdown as plain text, a link to show more.
        case words
        /// The user's prompt, white on blue: Markdown as plain text, a white underlined link.
        case prompt
        /// A shell command: as written, monospaced.
        case command
    }

    /// The most characters the cut text and the two measures lay out: far more than six lines hold, so a long prompt
    /// is laid out in full only when shown in full.
    static let collapsedCharacterLimit = 4_000

    /// The words as shown, made once per bubble; `collapsed` is their start, for the cut text and the measures.
    let plain: String
    let collapsed: String
    private let look: Look

    @State private var isExpanded = false
    @State private var collapsedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    init(text: String, look: Look = .words) {
        plain = Self.shown(text, look: look)
        collapsed = Self.collapsed(plain)
        self.look = look
    }

    var body: some View {
        let texts = layout(isExpanded: isExpanded)
        VStack(alignment: .leading, spacing: 4) {
            text(texts.shown, isExpanded: isExpanded)
                .textSelection(.enabled)
                // Both heights are measured hidden, so "Show less" stays while the words are open.
                .background {
                    ZStack {
                        measured(text(texts.measured, isExpanded: false)) { collapsedHeight = $0 }
                        measured(text(texts.measured, isExpanded: true)) { fullHeight = $0 }
                    }
                    .hidden()
                }
            if Self.isCut(collapsedHeight: collapsedHeight, fullHeight: fullHeight) {
                toggle
                    .font(.caption)
            }
        }
    }

    /// The text as shown: Markdown as plain text, a command as written.
    static func shown(_ text: String, look: Look) -> String {
        switch look {
        case .words, .prompt: ControlRoomText.plain(text)
        case .command: text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// What is laid out: the words shown, whole only when open, and the text both measures take. Past the limit the
    /// start is still longer than the cut, which is all the measures tell.
    func layout(isExpanded: Bool) -> (shown: String, measured: String) {
        (isExpanded ? plain : collapsed, collapsed)
    }

    /// The start of `plain` the cut text shows: at most `collapsedCharacterLimit` characters.
    static func collapsed(_ plain: String) -> String {
        guard let end = plain.index(plain.startIndex, offsetBy: collapsedCharacterLimit, limitedBy: plain.endIndex) else { return plain }
        return String(plain[..<end])
    }

    /// "Show more" only for words longer than the cut.
    static func isCut(collapsedHeight: CGFloat, fullHeight: CGFloat) -> Bool {
        fullHeight > collapsedHeight + 1
    }

    private func text(_ text: String, isExpanded: Bool) -> ControlRoomWordsText {
        ControlRoomWordsText(plain: text, isExpanded: isExpanded, isCode: look == .command)
    }

    @ViewBuilder
    private var toggle: some View {
        let title = isExpanded ? ControlRoomText.showLess : ControlRoomText.showMore
        if look == .prompt {
            // The link color would vanish on the blue bubble.
            Button {
                isExpanded.toggle()
            } label: {
                Text(title)
                    .underline()
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
        } else {
            Button(title) {
                isExpanded.toggle()
            }
            .buttonStyle(.link)
        }
    }

    private func measured(_ view: some View, _ action: @escaping (CGFloat) -> Void) -> some View {
        view.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { action($0) }
    }
}

/// "You" on the user's side: the prompt that started the turn, white on blue as in Messages, cut like the agent's
/// words; "You" alone when it was not read.
struct ControlRoomYouBubble: View {
    let prompt: AgentWords?

    var body: some View {
        Group {
            if let prompt, !prompt.text.allSatisfy(\.isWhitespace) {
                ControlRoomWords(text: prompt.text, look: .prompt)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(ControlRoomText.you)
            } else {
                Text(ControlRoomText.you)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        // Blue whatever the accent: red or orange would read as an alert here.
        .background(Color.blue, in: UnevenRoundedRectangle(
            topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4, topTrailingRadius: 14
        ))
    }
}

/// One row of the feed.
struct ControlRoomMessage: View {
    let row: ControlRoomFeedRow
    let controller: ControlRoomController
    /// The listed chats by session ID, for titles and states.
    let chats: [String: ControlRoomChat]
    /// Everyone: each message names its chat.
    let showsChat: Bool

    var body: some View {
        switch row {
        case let .words(chat, key, finished):
            if let words = controller.words(for: key) {
                leading(chat, at: key.end) {
                    ControlRoomWords(text: words.text)
                        .bubble()
                } footer: {
                    if let finished {
                        Text(ControlRoomText.finished(finished))
                    }
                }
            }
        case let .item(item):
            switch item {
            case let .you(chat, at):
                you(chat, at: at)
            case let .steps(chat, steps, _, _):
                ControlRoomStepsLine(steps: steps, label: showsChat ? chatLabel(chat) : nil, inset: Self.agentInset(showsChat: showsChat))
            case let .needsYou(chat, request, key, _, answered):
                leading(chat, at: key.end, answered: answered) {
                    ControlRoomNeedsYou(request: request, words: controller.words(for: key), call: controller.call(for: key), answered: answered)
                } footer: {
                    EmptyView()
                }
            case let .system(chat, line, at):
                ControlRoomSystemLine(line: line, at: at, label: showsChat ? chat.map(chatLabel) : nil)
            case let .day(day):
                Text(ControlRoomText.dayHeader(day, today: controller.today, calendar: .current))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .accessibilityAddTraits(.isHeader)
            case .words:
                // `ControlRoomFeedRow.rows` gives words their own row.
                EmptyView()
            }
        }
    }

    /// The avatar's size beside Everyone's messages.
    static let avatarSize: CGFloat = 24
    /// Between the avatar and its message.
    static let avatarSpacing: CGFloat = 8
    /// The widest an agent's message, or a prompt, gets.
    static let messageWidth: CGFloat = 620
    /// Kept free beside a message, on the other side's edge.
    static let otherSideRoom: CGFloat = 48

    /// Where the agent's messages start: past the avatar's column in Everyone, at the edge in one chat. The steps line
    /// starts there too.
    static func agentInset(showsChat: Bool) -> CGFloat {
        showsChat ? avatarSize + 2 * ControlRoomAvatar.ringInset + avatarSpacing : 0
    }

    private func title(_ chat: FeedChat) -> String {
        chats[chat.sessionID].map(ControlRoomText.rowTitle) ?? chat.project
    }

    private func chatLabel(_ chat: FeedChat) -> ControlRoomChatLabel {
        ControlRoomChatLabel(agent: chat.agent, title: title(chat))
    }

    /// The agent's side: in Everyone with its chat's avatar and title; a "needs you" message's state (`answered`) as
    /// a tag in its header line.
    private func leading(
        _ chat: FeedChat, at time: Date, answered: Bool? = nil,
        @ViewBuilder content: () -> some View, @ViewBuilder footer: () -> some View
    ) -> some View {
        HStack(alignment: .top, spacing: Self.avatarSpacing) {
            if showsChat {
                ControlRoomAvatar(agent: chat.agent, status: chats[chat.sessionID]?.status, size: Self.avatarSize)
            }
            VStack(alignment: .leading, spacing: 3) {
                ControlRoomMessageHeader(title: showsChat ? title(chat) : nil, answered: answered, time: time)
                content()
                footer()
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: Self.messageWidth, alignment: .leading)
            Spacer(minLength: Self.otherSideRoom)
        }
    }

    /// A new prompt, on the user's side: what the user wrote, when it was read (spec §12.5).
    private func you(_ chat: FeedChat, at time: Date) -> some View {
        HStack {
            Spacer(minLength: 120)
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 6) {
                    if showsChat {
                        Text(verbatim: title(chat))
                            .lineLimit(1)
                    }
                    Text(time, format: .dateTime.hour().minute())
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
                ControlRoomYouBubble(prompt: controller.prompt(for: PromptKey(sessionID: chat.sessionID, at: time)))
            }
            .frame(maxWidth: Self.messageWidth, alignment: .trailing)
        }
    }
}

/// The line above an agent's message: in Everyone the chat's title, then a "needs you" message's state as a small
/// tag ("Needs you" in orange, "Answered" in gray), then the time.
struct ControlRoomMessageHeader: View {
    let title: String?
    /// A "needs you" message's state: whether the chat moved on; `nil` for the agent's words.
    let answered: Bool?
    let time: Date

    var body: some View {
        HStack(spacing: 6) {
            if let title {
                Text(verbatim: title)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            if let answered {
                Text(NeedsYouLine.tag(answered: answered))
                    .fontWeight(.semibold)
                    .foregroundStyle(answered ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                    .fixedSize()
            }
            Text(time, format: .dateTime.hour().minute())
                .fixedSize()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

/// A chat named in Everyone's small lines: the agent's mark and the title.
struct ControlRoomChatLabel: View {
    let agent: AgentKind
    let title: String

    var body: some View {
        HStack(spacing: 4) {
            AgentIcon(agent: agent, size: 11)
            Text(verbatim: title)
                .fontWeight(.medium)
                .lineLimit(1)
        }
    }
}

/// A turn's steps in one small line on the agent's side; a click lists them, one per line with its kind's symbol.
struct ControlRoomStepsLine: View {
    let steps: [FeedStep]
    let label: ControlRoomChatLabel?
    /// Where the agent's messages start (`ControlRoomMessage.agentInset`).
    let inset: CGFloat

    @State private var isExpanded: Bool

    /// Between the listed steps.
    static let rowSpacing: CGFloat = 4

    init(steps: [FeedStep], label: ControlRoomChatLabel?, inset: CGFloat = 0, isExpanded: Bool = false) {
        self.steps = steps
        self.label = label
        self.inset = inset
        _isExpanded = State(initialValue: isExpanded)
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    isExpanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .accessibilityHidden(true)
                        if let label {
                            label
                            Text(verbatim: "·")
                        }
                        Text(verbatim: ControlRoomText.stepsLine(steps))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(isExpanded ? "Hides the steps" : "Shows the steps")
                if isExpanded {
                    VStack(alignment: .leading, spacing: Self.rowSpacing) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                            ControlRoomStepRow(step: step)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    // As wide as the messages.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .frame(maxWidth: ControlRoomMessage.messageWidth, alignment: .leading)
            Spacer(minLength: ControlRoomMessage.otherSideRoom)
        }
        .padding(.leading, inset)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// One listed step: its kind's symbol, its summary, its counts (`+A` green, `−R` red) and the files its summary does
/// not name.
struct ControlRoomStepRow: View {
    let step: FeedStep

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: step.kind.symbol)
                // One column for every symbol, so the summaries line up.
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(verbatim: step.summary)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            if let counts = ControlRoomText.stepCounts(step) {
                // A count of zero stays gray: color marks only what changed.
                Text(verbatim: counts.added)
                    .foregroundStyle((step.added ?? 0) > 0 ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                Text(verbatim: counts.removed)
                    .foregroundStyle((step.removed ?? 0) > 0 ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            }
            if let files = ControlRoomText.stepFiles(step) {
                Text(verbatim: files)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

/// What a chat needs from the user, as a message (spec §12.4): an ordinary agent bubble, orange-tinted until the chat
/// moves on, with the agent's words and then what it asks (a command under the request line, else the request); the
/// state is the tag in the header line (`ControlRoomMessageHeader`). An `AskUserQuestion` gives each question its own
/// bubble with its options as capsules under it, so every row of capsules follows its question; the words lead the
/// first.
struct ControlRoomNeedsYou: View {
    let request: String
    let words: AgentWords?
    let call: PendingCall?
    let answered: Bool

    /// Between a bubble and the capsules under it.
    static let capsuleSpacing: CGFloat = 5

    var body: some View {
        let lines = NeedsYouLine.lines(request: request, call: call)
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
                    .bubble(tint: tint)
                }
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
                    .bubble(tint: tint)
                    ControlRoomOptionCapsules(question: question, answered: answered)
                        // The next question's bubble stands a little apart from these capsules.
                        .padding(.bottom, index < questions.count - 1 ? 4 : 0)
                }
            }
        }
    }

    private var tint: Color? {
        answered ? nil : .orange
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

/// A small centered line: finished, interrupted, failed, compacting, ended, or a limit.
struct ControlRoomSystemLine: View {
    let line: FeedSystemLine
    let at: Date
    let label: ControlRoomChatLabel?

    var body: some View {
        HStack(spacing: 6) {
            if let label {
                label
                Text(verbatim: "·")
            }
            Image(systemName: symbol)
                .foregroundStyle(color)
            Text(verbatim: ControlRoomText.system(line))
            Text(verbatim: "·")
            Text(at, format: .dateTime.hour().minute())
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch line {
        case .finished: "checkmark.circle"
        case .interrupted: "stop.circle"
        case .failed: "exclamationmark.triangle"
        case .compacting: "arrow.down.right.and.arrow.up.left"
        case .ended: "xmark.circle"
        case .limit: "gauge.with.dots.needle.67percent"
        }
    }

    private var color: Color {
        switch line {
        case .finished: .green
        case .failed: .red
        case .limit: .orange
        case .compacting: SessionStatus.compacting.ringColor
        case .interrupted, .ended: .secondary
        }
    }
}

extension View {
    /// A message bubble on the agent's side, in a system material; tinted for "needs you".
    func bubble(tint: Color? = nil) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4, bottomTrailingRadius: 14, topTrailingRadius: 14)
        return padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                shape.fill(.regularMaterial)
                if let tint {
                    shape.fill(tint.opacity(0.12))
                } else {
                    // A material over the plain window barely shows; the system fill lifts it, in light and dark.
                    shape.fill(.quaternary.opacity(0.7))
                }
            }
            .overlay(shape.strokeBorder(tint?.opacity(0.55) ?? Color.primary.opacity(0.06), lineWidth: 1))
    }
}
