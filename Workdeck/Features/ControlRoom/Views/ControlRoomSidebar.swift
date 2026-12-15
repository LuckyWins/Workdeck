import SwiftUI

/// What the list has picked: Everyone or one chat.
nonisolated enum ControlRoomPick: Hashable, Sendable {
    case everyone
    case chat(String)
}

/// Live chats of one project, in the list's order.
nonisolated struct ControlRoomGroup: Identifiable, Equatable, Sendable {
    let project: String
    var chats: [ControlRoomChat]

    var id: String { project }

    /// `live` is ordered with each project's chats together (`ControlRoomChat.grouped`); this splits it by project.
    static func groups(_ live: [ControlRoomChat]) -> [ControlRoomGroup] {
        var groups: [ControlRoomGroup] = []
        for chat in live {
            if groups.last?.project == chat.chat.project {
                groups[groups.count - 1].chats.append(chat)
            } else {
                groups.append(ControlRoomGroup(project: chat.chat.project, chats: [chat]))
            }
        }
        return groups
    }
}

/// The list (spec §4): Everyone, the live chats by project, and the chats that ended in the kept days. As a rail it
/// shows the avatars only. The pick is drawn by the list itself, a neutral gray whatever the accent (spec §12.2): a
/// `List` selection would draw the accent, on which the rings, marks and the account's purple read badly.
struct ControlRoomSidebar: View {
    @Bindable var controller: ControlRoomController
    @Binding var state: ControlRoomWindowState

    var body: some View {
        let picked = Self.pick(for: controller.filter)
        ScrollViewReader { proxy in
            List {
                everyone
                    .modifier(ControlRoomPickedRow(pick: .everyone, picked: picked, onPick: { pick(.everyone) }, onOpen: nil))
                if let line = Self.emptyLine(live: controller.live, isRail: state.isRail) {
                    Text(line)
                        .foregroundStyle(.secondary)
                }
                ForEach(ControlRoomGroup.groups(controller.live)) { group in
                    Section {
                        ForEach(group.chats) { chat in
                            row(chat, picked: picked)
                        }
                    } header: {
                        if !state.isRail {
                            Text(verbatim: group.project)
                        }
                    }
                }
                if !controller.ended.isEmpty {
                    if state.isRail {
                        if state.showsEnded {
                            Section {
                                ForEach(controller.ended) { chat in
                                    row(chat, picked: picked)
                                }
                            }
                        }
                    } else {
                        Section(ControlRoomText.ended, isExpanded: $state.showsEnded) {
                            ForEach(controller.ended) { chat in
                                row(chat, picked: picked)
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            // The list takes the keyboard as a selection would: ↑↓ move the pick, Return opens a live chat.
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { move(by: -1, proxy) }
            .onKeyPress(.downArrow) { move(by: 1, proxy) }
            .onKeyPress(.return) {
                if case let .chat(id) = Self.pick(for: controller.filter), isLive(id) {
                    controller.open(id)
                }
                return .handled
            }
        }
    }

    /// The line in place of the live chats when none runs; the rail has no room for it.
    static func emptyLine(live: [ControlRoomChat], isRail: Bool) -> String? {
        live.isEmpty && !isRail ? ControlRoomText.noAgents : nil
    }

    /// The list's pick is the feed's filter: Everyone for none.
    static func pick(for filter: FeedFilter) -> ControlRoomPick {
        filter.chat.map(ControlRoomPick.chat) ?? .everyone
    }

    /// The rows ↑↓ walk, in the list's order: Everyone, the live chats in their groups' order, then Ended when it shows.
    static func picks(live: [ControlRoomChat], ended: [ControlRoomChat], showsEnded: Bool) -> [ControlRoomPick] {
        let chats = ControlRoomGroup.groups(live).flatMap(\.chats) + (showsEnded ? ended : [])
        return [.everyone] + chats.map { .chat($0.id) }
    }

    /// The pick `offset` rows from `pick`, held at both ends; a pick the list no longer shows steps from the top.
    static func step(from pick: ControlRoomPick, by offset: Int, in picks: [ControlRoomPick]) -> ControlRoomPick {
        guard !picks.isEmpty else { return pick }
        let index = picks.firstIndex(of: pick) ?? 0
        return picks[min(max(index + offset, 0), picks.count - 1)]
    }

    private func pick(_ pick: ControlRoomPick) {
        switch pick {
        case .everyone: controller.filter.chat = nil
        case let .chat(id): controller.filter.chat = id
        }
    }

    private func move(by offset: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let picks = Self.picks(live: controller.live, ended: controller.ended, showsEnded: state.showsEnded)
        let next = Self.step(from: Self.pick(for: controller.filter), by: offset, in: picks)
        pick(next)
        proxy.scrollTo(next)
        return .handled
    }

    private func isLive(_ id: String) -> Bool {
        controller.live.contains { $0.id == id }
    }

    @ViewBuilder
    private var everyone: some View {
        if state.isRail {
            ControlRoomEveryoneAvatar()
                .frame(maxWidth: .infinity)
                .help(ControlRoomText.everyone)
                .accessibilityElement()
                .accessibilityLabel(ControlRoomText.everyone)
        } else {
            let waiting = controller.live.filter { $0.status == .waiting }.count
            HStack(spacing: 8) {
                ControlRoomEveryoneAvatar()
                Text(ControlRoomText.everyone)
                    .fontWeight(.medium)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .badge(waiting)
        }
    }

    private func row(_ chat: ControlRoomChat, picked: ControlRoomPick) -> some View {
        let preview = chat.preview.flatMap(controller.words(for:)).map { ControlRoomText.previewLine($0.text) }
        let open: (() -> Void)? = chat.status != nil ? { controller.open(chat.id) } : nil
        let rowPick = ControlRoomPick.chat(chat.id)
        return ControlRoomChatRow(chat: chat, preview: preview, isRail: state.isRail, onOpen: open)
            .modifier(ControlRoomPickedRow(pick: rowPick, picked: picked, onPick: { pick(rowPick) }, onOpen: open))
    }
}

/// A row the list picks itself (spec §12.2): the gray highlight and VoiceOver's selected state when picked, a click
/// picks, and on a live chat a double-click and the context menu's Open bring its terminal forward.
struct ControlRoomPickedRow: ViewModifier {
    let pick: ControlRoomPick
    let picked: ControlRoomPick
    let onPick: () -> Void
    /// `nil` for Everyone and an ended chat.
    let onOpen: (() -> Void)?

    /// The one decision the highlight and VoiceOver's selected state share.
    var isPicked: Bool {
        pick == picked
    }

    var traits: AccessibilityTraits {
        isPicked ? .isSelected : []
    }

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            // Simultaneous, so a click picks at once instead of waiting to see whether a second click follows.
            .onTapGesture(perform: onPick)
            .simultaneousGesture(TapGesture(count: 2).onEnded { onOpen?() })
            .contextMenu {
                if let onOpen {
                    Button(ControlRoomText.open, action: onOpen)
                }
            }
            .listRowBackground(isPicked ? ControlRoomPickedHighlight() : nil)
            .accessibilityAddTraits(traits)
            .accessibilityAction { onPick() }
            // What ↑↓ scroll to.
            .id(pick)
    }
}

/// The picked row's background: a translucent system gray over the sidebar, the same with every accent.
private struct ControlRoomPickedHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(.quaternary)
            .padding(.horizontal, 10)
    }
}

/// One chat in the list: avatar, title, account and the last words; Open on hover while it runs.
struct ControlRoomChatRow: View {
    let chat: ControlRoomChat
    let preview: String?
    let isRail: Bool
    /// `nil` for an ended chat.
    let onOpen: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        let title = ControlRoomText.rowTitle(chat)
        if isRail {
            ControlRoomAvatar(agent: chat.chat.agent, status: chat.status)
                .opacity(chat.status == nil ? 0.6 : 1)
                .frame(maxWidth: .infinity)
                .help(title)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Self.railLabel(title: title, agent: chat.chat.agent, status: chat.status))
        } else {
            HStack(spacing: 8) {
                ControlRoomAvatar(agent: chat.chat.agent, status: chat.status)
                    .opacity(chat.status == nil ? 0.6 : 1)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(verbatim: title)
                            .fontWeight(chat.status == .waiting ? .semibold : .regular)
                            .lineLimit(1)
                        if chat.inTmux {
                            Image(systemName: "terminal")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .help(ControlRoomText.inTmux)
                                .accessibilityLabel(ControlRoomText.inTmux)
                        }
                    }
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if isHovered, let onOpen {
                    Button(action: onOpen) {
                        Label(ControlRoomText.open, systemImage: "arrow.up.forward.app")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Bring its terminal forward")
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
        }
    }

    /// A rail row has its avatar only; its label keeps what the full row shows: "Fix the limiter, Claude Code, working".
    static func railLabel(title: String, agent: AgentKind, status: SessionStatus?) -> String {
        "\(title), \(agent.name), \(status.map(SessionsText.statusText) ?? ControlRoomText.ended.lowercased())"
    }

    /// The account in the notch's purple, then the last words, else what the chat is doing.
    private var detail: AttributedString {
        var text = AttributedString()
        if let account = chat.chat.account {
            var name = AttributedString(account)
            name.foregroundColor = .purple
            text += name
            text += AttributedString(" · ")
        }
        if let preview, !preview.isEmpty {
            text += AttributedString(preview)
        } else {
            text += AttributedString(chat.status.map(SessionsText.statusText) ?? ControlRoomText.ended)
        }
        return text
    }
}
