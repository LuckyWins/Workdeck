import Foundation

/// A chat's actions, the Chats window's `…` menu (spec §5.3).
nonisolated struct ActionItem: Equatable, Sendable {
    nonisolated enum Kind: Equatable, Sendable {
        case continueWith, linkInto, unlinkFrom
    }

    var kind: Kind
    /// The accounts the action's picker offers, in the order it numbers them.
    var choices: [String]

    var label: String {
        switch kind {
        case .continueWith: "Continue with…"
        case .linkInto: "Link into…"
        case .unlinkFrom: "Unlink from…"
        }
    }

    var key: String {
        switch kind {
        case .continueWith: "action:continue"
        case .linkInto: "action:link"
        case .unlinkFrom: "action:unlink"
        }
    }
}

nonisolated enum ActionsScreen {
    static let hint = ScreenParts.hint([("esc", "back")])

    /// `Continue with…` always; `Link into…` while an instance other than the owner has no link; `Unlink from…`
    /// while the chat is linked.
    static func items(for chat: ChatSummary, instances: [ClaudeInstance]) -> [ActionItem] {
        let names = instances.map(\.name)
        var items = [ActionItem(kind: .continueWith, choices: names)]
        let targets = names.filter { $0 != chat.owner && !chat.linkedInto.contains($0) }
        if !targets.isEmpty { items.append(ActionItem(kind: .linkInto, choices: targets)) }
        let linked = chat.linkedInto.filter { $0 != chat.owner }
        if !linked.isEmpty { items.append(ActionItem(kind: .unlinkFrom, choices: linked)) }
        return items
    }

    static func lines(_ state: InteractiveState, chat: ChatSummary, width: Int, height: Int) -> [StyledLine] {
        let items = items(for: chat, instances: state.data.instances)
        // The labels' column, so the accounts line up, ten spaces after the widest label (spec §5.3).
        let labelWidth = (items.map { CLIText.displayWidth($0.label) }.max() ?? 0) + 10
        var lines = [StyledLine([StyledSpan(" "), StyledSpan(CLIChats.displayTitle(chat), .bold)])]
        for (index, item) in items.enumerated() {
            var spans = ScreenParts.marker(isSelected: index == state.selection)
            spans.append(StyledSpan(item.label, index == state.selection ? .bold : .plain))
            if item.kind != .continueWith {
                spans.append(ScreenParts.spaces(labelWidth - CLIText.displayWidth(item.label)))
                for (position, name) in item.choices.enumerated() {
                    if position > 0 { spans.append(StyledSpan(", ", .dim)) }
                    spans.append(StyledSpan(CLIText.sanitized(name), ScreenParts.accountRole(name, instances: state.data.instances)))
                }
            }
            lines.append(StyledLine(spans: spans))
        }
        return lines + ScreenParts.footer(hint: hint, state: state)
    }
}
