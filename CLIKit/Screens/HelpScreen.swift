import Foundation

/// `/help`: the keys of spec §5 and the commands.
nonisolated enum HelpScreen {
    static let keys: [(key: String, words: String)] = [
        ("↑ ↓", "move"),
        ("⏎", "open or act"),
        ("esc", "go back, or clear the filter"),
        ("tab", "pick the account"),
        ("⇧tab", "cycle the account filter (Chats)"),
        ("→", "a chat's actions (Chats)"),
        ("ctrl-a", "last 30 days or all (Chats)"),
        ("/", "commands"),
        ("1 2 3", "pick a choice in a question"),
        ("ctrl-c", "quit from anywhere"),
        ("type", "filter the list"),
    ]

    /// The text rows; their count is what ↑↓ can scroll (`state.selection` is the first row shown).
    static func rows() -> [StyledLine] {
        var rows = [StyledLine([ScreenParts.spaces(1), StyledSpan("Keys", .bold)])]
        for item in keys {
            rows.append(StyledLine([ScreenParts.spaces(3), StyledSpan(CLIText.padded(item.key, to: 8), .key), StyledSpan(item.words, .dim)]))
        }
        rows += [ScreenParts.blank, StyledLine([ScreenParts.spaces(1), StyledSpan("Commands", .bold)])]
        for command in CommandMenu.commands {
            rows.append(StyledLine([ScreenParts.spaces(3), StyledSpan(CLIText.padded(command.name, to: 8), .key), StyledSpan(command.summary, .dim)]))
        }
        return rows
    }

    static let rowCount = rows().count

    /// Rows of the body that fit, as in `LimitsScreen.visibleRows`.
    static func visibleRows(height: Int) -> Int {
        max(0, height - 1 - 2 - 1 - 1)
    }

    static func lines(_ state: InteractiveState, width: Int, height: Int) -> [StyledLine] {
        let footer = ScreenParts.footer(hint: ScreenParts.hint([("↑↓", "scroll"), ("esc", "back")]), state: state)
        let head = [StyledLine([ScreenParts.spaces(1), StyledSpan("Help", .bold)]), ScreenParts.blank]
        let body = rows()
        let visible = max(0, height - 1 - head.count - footer.count - 1)
        let start = min(max(0, state.selection), max(0, body.count - visible))
        return head + body[start..<min(body.count, start + visible)] + [ScreenParts.blank] + footer
    }
}
