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
/// shows the avatars only.
struct ControlRoomSidebar: View {
    @Bindable var controller: ControlRoomController
    @Binding var state: ControlRoomWindowState

    var body: some View {
        List(selection: pick) {
            everyone
                .tag(ControlRoomPick.everyone)
            if let line = Self.emptyLine(live: controller.live, isRail: state.isRail) {
                Text(line)
                    .foregroundStyle(.secondary)
                    .selectionDisabled()
            }
            ForEach(ControlRoomGroup.groups(controller.live)) { group in
                Section {
                    ForEach(group.chats) { chat in
                        row(chat)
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
                                row(chat)
                            }
                        }
                    }
                } else {
                    Section(ControlRoomText.ended, isExpanded: $state.showsEnded) {
                        ForEach(controller.ended) { chat in
                            row(chat)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: ControlRoomPick.self) { picks in
            if let id = liveChat(in: picks) {
                Button(ControlRoomText.open) {
                    controller.open(id)
                }
            }
        } primaryAction: { picks in
            // A double-click or Return brings the chat's terminal forward.
            if let id = liveChat(in: picks) {
                controller.open(id)
            }
        }
    }

    /// The line in place of the live chats when none runs; the rail has no room for it.
    static func emptyLine(live: [ControlRoomChat], isRail: Bool) -> String? {
        live.isEmpty && !isRail ? ControlRoomText.noAgents : nil
    }

    /// The list's pick is the feed's filter; a click on empty space keeps it.
    private var pick: Binding<ControlRoomPick?> {
        Binding {
            controller.filter.chat.map(ControlRoomPick.chat) ?? .everyone
        } set: { pick in
            switch pick {
            case .everyone: controller.filter.chat = nil
            case let .chat(id): controller.filter.chat = id
            case nil: break
            }
        }
    }

    private func liveChat(in picks: Set<ControlRoomPick>) -> String? {
        guard picks.count == 1, case let .chat(id)? = picks.first, controller.live.contains(where: { $0.id == id }) else { return nil }
        return id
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
            .badge(waiting)
        }
    }

    private func row(_ chat: ControlRoomChat) -> some View {
        let preview = chat.preview.flatMap(controller.words(for:)).map { ControlRoomText.previewLine($0.text) }
        let isLive = chat.status != nil
        return ControlRoomChatRow(chat: chat, preview: preview, isRail: state.isRail, onOpen: isLive ? { controller.open(chat.id) } : nil)
            .tag(ControlRoomPick.chat(chat.id))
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
