import Foundation

/// `/new` (spec §5.4): the projects of the known chats whose folder still exists, newest first, with a filter.
nonisolated enum NewChatScreen {
    static let maxWidth = 72

    static let hint = ScreenParts.hint([("↑↓", "select"), ("⏎", "new chat"), ("esc", "back")])

    /// A selectable project and its Default Account while it names an instance.
    nonisolated struct Row: Equatable, Sendable {
        var group: ChatGroup
        var defaultAccount: String?

        var key: String {
            "project:" + group.id
        }
    }

    static func rows(_ state: InteractiveState) -> [Row] {
        let titles = ChatGroups.titles(state.data.chats)
        return ChatGroups.grouped(state.data.chats, query: state.filter, titles: titles)
            .filter { ChatGroups.folder(of: $0) != nil }
            .map { group in
                let account = state.data.defaultAccounts[group.id].flatMap { name in
                    state.data.instances.contains { $0.name == name } ? name : nil
                }
                return Row(group: group, defaultAccount: account)
            }
    }

    /// Rows of the list that fit: the terminal less its spare row, the header line and the footer. PgUp and PgDn move
    /// this many rows.
    static func visibleRows(height: Int, state: InteractiveState) -> Int {
        max(0, height - 1 - 1 - ScreenParts.footer(hint: hint, state: state).count)
    }

    static func lines(_ state: InteractiveState, width: Int, height: Int) -> [StyledLine] {
        let contentWidth = max(0, min(width - 1, maxWidth))
        let rows = rows(state)
        var head = [StyledSpan(" "), StyledSpan("New chat", .bold), StyledSpan(" · pick a project", .dim)]
        if !state.filter.isEmpty {
            let right = [StyledSpan("filter: ", .dim), StyledSpan(CLIText.sanitized(state.filter), .accent), StyledSpan("▏", .accent)]
            head += [ScreenParts.spaces(max(2, contentWidth - ScreenParts.width(head) - ScreenParts.width(right)))] + right
        }
        let footer = ScreenParts.footer(hint: hint, state: state)
        let visible = visibleRows(height: height, state: state)
        var lines = [StyledLine(spans: head)]
        if rows.isEmpty {
            let text = state.filter.isEmpty ? "No projects." : "No projects match \"\(CLIText.sanitized(state.filter))\"."
            lines.append(StyledLine([ScreenParts.spaces(3), StyledSpan(text, .dim)]))
        }
        let range = ScreenParts.visibleRange(count: rows.count, selected: state.selection, visible: visible)
        for index in range {
            lines.append(row(rows[index], isSelected: index == state.selection, instances: state.data.instances, width: contentWidth))
        }
        return lines + footer
    }

    /// Marker, project, `default: work` at the right edge.
    private static func row(_ row: Row, isSelected: Bool, instances: [ClaudeInstance], width: Int) -> StyledLine {
        let prefix = ScreenParts.marker(isSelected: isSelected)
        var right: [StyledSpan] = []
        if let account = row.defaultAccount {
            right = [StyledSpan("default: ", .dim),
                     StyledSpan(CLIText.sanitized(account), ScreenParts.accountRole(account, instances: instances))]
        }
        let reserved = right.isEmpty ? 0 : ScreenParts.width(right) + 2
        let name = StyledSpan(CLIText.sanitized(row.group.title), isSelected ? .selected : .secondary)
        let left = ScreenParts.fitted([name], to: min(max(1, width - 3 - reserved), max(1, CLIText.displayWidth(name.text))))
        guard !right.isEmpty else { return StyledLine(spans: ScreenParts.trimmed(prefix + left)) }
        let gap = max(2, width - 3 - ScreenParts.width(left) - ScreenParts.width(right))
        return StyledLine(spans: prefix + left + [ScreenParts.spaces(gap)] + right)
    }
}
