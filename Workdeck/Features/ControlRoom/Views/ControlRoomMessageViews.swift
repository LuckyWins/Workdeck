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

    var body: some View {
        ZStack {
            Circle()
                .fill(agent.color.opacity(0.16))
            AgentIcon(agent: agent, size: size * 0.56)
        }
        .frame(width: size, height: size)
        .padding(3)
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
/// expanded.
struct ControlRoomWordsText: View {
    let plain: String
    var isExpanded: Bool

    var body: some View {
        Text(verbatim: plain)
            .lineLimit(isExpanded ? nil : ControlRoomText.collapsedLines)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The words with "Show more" when they are longer than the cut.
struct ControlRoomWords: View {
    /// The words as plain text, made once per bubble for the text and its two measures.
    private let plain: String

    @State private var isExpanded = false
    @State private var collapsedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    init(text: String) {
        plain = ControlRoomText.plain(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ControlRoomWordsText(plain: plain, isExpanded: isExpanded)
                .textSelection(.enabled)
                // Both heights are measured hidden, so "Show less" stays while the words are open.
                .background {
                    ZStack {
                        measured(ControlRoomWordsText(plain: plain, isExpanded: false)) { collapsedHeight = $0 }
                        measured(ControlRoomWordsText(plain: plain, isExpanded: true)) { fullHeight = $0 }
                    }
                    .hidden()
                }
            if Self.isCut(collapsedHeight: collapsedHeight, fullHeight: fullHeight) {
                Button(isExpanded ? ControlRoomText.showLess : ControlRoomText.showMore) {
                    isExpanded.toggle()
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
    }

    /// "Show more" only for words longer than the cut.
    static func isCut(collapsedHeight: CGFloat, fullHeight: CGFloat) -> Bool {
        fullHeight > collapsedHeight + 1
    }

    private func measured(_ view: some View, _ action: @escaping (CGFloat) -> Void) -> some View {
        view.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { action($0) }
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
                ControlRoomStepsLine(steps: steps, label: showsChat ? chatLabel(chat) : nil)
            case let .needsYou(chat, request, key, _, answered):
                leading(chat, at: key.end) {
                    ControlRoomNeedsYou(request: request, words: controller.words(for: key), answered: answered)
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

    private func title(_ chat: FeedChat) -> String {
        chats[chat.sessionID].map(ControlRoomText.rowTitle) ?? chat.project
    }

    private func chatLabel(_ chat: FeedChat) -> ControlRoomChatLabel {
        ControlRoomChatLabel(agent: chat.agent, title: title(chat))
    }

    /// The agent's side: in Everyone with its chat's avatar and title.
    private func leading(
        _ chat: FeedChat, at time: Date,
        @ViewBuilder content: () -> some View, @ViewBuilder footer: () -> some View
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if showsChat {
                ControlRoomAvatar(agent: chat.agent, status: chats[chat.sessionID]?.status, size: 24)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if showsChat {
                        Text(verbatim: title(chat))
                            .fontWeight(.semibold)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    Text(time, format: .dateTime.hour().minute())
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                content()
                footer()
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 620, alignment: .leading)
            Spacer(minLength: 48)
        }
    }

    /// A new prompt, on the user's side: a marker only, never the prompt.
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
                Text(ControlRoomText.you)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    // Blue as in Messages, whatever the accent: red or orange would read as an alert here.
                    .background(Color.blue, in: UnevenRoundedRectangle(
                        topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4, topTrailingRadius: 14
                    ))
            }
        }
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

/// A turn's steps in one small line; a click lists them.
struct ControlRoomStepsLine: View {
    let steps: [FeedStep]
    let label: ControlRoomChatLabel?

    @State private var isExpanded = false

    var body: some View {
        VStack(spacing: 6) {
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
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: step.summary)
                                .foregroundStyle(.primary)
                            if let detail = ControlRoomText.stepDetail(step) {
                                Text(verbatim: detail)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: 520, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
    }
}

/// What a chat needs from the user: highlighted until the chat moves on.
struct ControlRoomNeedsYou: View {
    let request: String
    let words: AgentWords?
    let answered: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(answered ? ControlRoomText.answered : ControlRoomText.needsYou, systemImage: answered ? "checkmark.bubble" : "exclamationmark.bubble.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(answered ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
            if !request.isEmpty {
                Text(verbatim: request)
                    .fontWeight(.medium)
            }
            if let words {
                ControlRoomWords(text: words.text)
            }
        }
        .bubble(tint: answered ? nil : .orange)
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
