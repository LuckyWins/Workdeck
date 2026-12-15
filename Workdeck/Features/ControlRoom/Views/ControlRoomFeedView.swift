import SwiftUI

/// One row the feed draws: an item as it is, or an agent's words with the turn's finished line as their footer.
nonisolated enum ControlRoomFeedRow: Identifiable, Equatable, Sendable {
    case item(FeedItem)
    case words(FeedChat, key: TurnKey, finished: TimeInterval?)

    var id: String {
        switch self {
        case let .item(item): item.id
        case let .words(chat, key, _): FeedItem.words(chat, key: key).id
        }
    }

    /// The feed's rows: words that were read take the finished line right after them (same chat) as their footer;
    /// words not read leave their turn with its steps and system lines only (spec §6).
    static func rows(_ items: [FeedItem], hasWords: (TurnKey) -> Bool) -> [ControlRoomFeedRow] {
        var rows: [ControlRoomFeedRow] = []
        var index = items.startIndex
        while index < items.endIndex {
            defer { index += 1 }
            guard case let .words(chat, key) = items[index] else {
                rows.append(.item(items[index]))
                continue
            }
            guard hasWords(key) else { continue }
            var finished: TimeInterval?
            if index + 1 < items.endIndex, case let .system(next?, .finished(duration), _) = items[index + 1], next.sessionID == chat.sessionID {
                finished = duration
                index += 1
            }
            rows.append(.words(chat, key: key, finished: finished))
        }
        return rows
    }
}

/// The feed (spec §5): Everyone's messages or one chat's, oldest at the top. A long feed opens on the bottom; the feed
/// follows the bottom unless scrolled up, and reaches back a day at a time when scrolled to the top.
struct ControlRoomFeedView: View {
    let controller: ControlRoomController

    @State private var position = ScrollPosition(idType: String.self)
    @State private var edges = ScrollEdges(top: false, bottom: true)

    var body: some View {
        let chats = Dictionary((controller.live + controller.ended).map { ($0.id, $0) }) { first, _ in first }
        Group {
            if !controller.items.isEmpty {
                feed(chats: chats)
            } else if let placeholder = Self.placeholder(for: controller) {
                ContentUnavailableView(placeholder, systemImage: "bubble.left.and.bubble.right")
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        // The header stays at the top also over a placeholder.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            ControlRoomFeedHeader(controller: controller, chats: chats)
        }
    }

    private func feed(chats: [String: ControlRoomChat]) -> some View {
        let rows = ControlRoomFeedRow.rows(controller.items) { controller.words(for: $0) != nil }
        let showsChat = controller.filter.chat == nil
        return ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(rows) { row in
                    ControlRoomMessage(row: row, controller: controller, chats: chats, showsChat: showsChat)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        // A long feed opens on its newest; a short one starts at the top, like a page.
        .defaultScrollAnchor(.top, for: .alignment)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollPosition($position)
        .onScrollGeometryChange(for: ScrollEdges.self) { geometry in
            ScrollEdges(
                top: geometry.visibleRect.minY <= Self.edgeSlack,
                bottom: geometry.visibleRect.maxY >= geometry.contentSize.height - Self.edgeSlack
            )
        } action: { _, new in
            edges = new
        }
        .onChange(of: rows.map(\.id)) {
            if edges.bottom {
                position.scrollTo(edge: .bottom)
            }
        }
        .onChange(of: controller.filter) {
            position.scrollTo(edge: .bottom)
        }
        // At the top, the day before; again while the top stays in view (a day with nothing in it, a short feed).
        .task(id: EarlierDays(atTop: edges.top, shownDays: controller.shownDays, items: controller.items.count)) {
            if edges.top, canLoadEarlier {
                controller.loadEarlierDays()
            }
        }
    }

    /// Points from an edge that still count as at it.
    private static let edgeSlack: CGFloat = 24

    private struct ScrollEdges: Equatable {
        var top: Bool
        var bottom: Bool
    }

    private struct EarlierDays: Equatable {
        var atTop: Bool
        var shownDays: Int
        var items: Int
    }

    /// The empty feed's text; `nil` while there are messages, or while the kept days load and may hold some.
    static func placeholder(for controller: ControlRoomController) -> String? {
        controller.items.isEmpty && !controller.isLoading ? ControlRoomText.emptyFeed : nil
    }

    /// More days can be shown: none of "Needs you" (it lists every waiting request) or while the history loads.
    private var canLoadEarlier: Bool {
        controller.isOpen && !controller.isLoading && !controller.filter.needsYouOnly
            && controller.shownDays < ControlRoomController.maxDays
    }
}

/// The feed's header: Everyone, or the picked chat with Open.
struct ControlRoomFeedHeader: View {
    let controller: ControlRoomController
    let chats: [String: ControlRoomChat]

    var body: some View {
        HStack(spacing: 10) {
            if let id = controller.filter.chat {
                picked(id)
            } else {
                ControlRoomEveryoneAvatar(size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ControlRoomText.everyone)
                        .font(.headline)
                    if let summary = ControlRoomText.everyoneSummary(live: controller.live.count, waiting: controller.live.filter { $0.status == .waiting }.count) {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    @ViewBuilder
    private func picked(_ id: String) -> some View {
        let row = chats[id]
        let chat = row?.chat ?? controller.items.lazy.compactMap(\.chat).first { $0.sessionID == id }
        if let chat {
            ControlRoomAvatar(agent: chat.agent, status: row?.status, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: row.map(ControlRoomText.rowTitle) ?? chat.project)
                    .font(.headline)
                    .lineLimit(1)
                Text(verbatim: subtitle(chat, status: row?.status))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if row?.status != nil {
                Button {
                    controller.open(id)
                } label: {
                    Label(ControlRoomText.open, systemImage: "arrow.up.forward.app")
                }
                .help("Bring its terminal forward")
            }
        } else {
            Spacer(minLength: 0)
        }
    }

    /// "api-server · work · waiting for you", "Workdeck · Ended".
    private func subtitle(_ chat: FeedChat, status: SessionStatus?) -> String {
        var parts = [chat.project]
        if let account = chat.account {
            parts.append(account)
        }
        if chat.agent == .codex {
            parts.append(chat.agent.name)
        }
        parts.append(status.map(SessionsText.statusText) ?? ControlRoomText.ended)
        return parts.joined(separator: " · ")
    }
}

nonisolated extension FeedItem {
    /// The chat the item belongs to; `nil` for a day or a limit.
    var chat: FeedChat? {
        switch self {
        case let .you(chat, _), let .steps(chat, _, _), let .words(chat, _), let .needsYou(chat, _, _, _): chat
        case let .system(chat, _, _): chat
        case .day: nil
        }
    }
}
