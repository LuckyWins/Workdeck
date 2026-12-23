import Foundation

/// The commands `/` offers (spec §5.2), drawn under the command being typed while the menu is open.
nonisolated enum CommandMenu {
    static let commands: [(name: String, summary: String)] = [
        ("/chats", "Browse chats by project"),
        ("/limits", "Plan limits of every account"),
        ("/lid", "Closed-Lid Mode"),
        ("/settings", "Workdeck settings and accounts"),
        ("/macs", "Other Macs"),
        ("/new", "Start a chat in a project"),
        ("/update", "Install the newest Workdeck"),
        ("/help", "Keys and commands"),
        ("/exit", "Leave Workdeck"),
    ]

    /// Other names a command answers to, as in Claude Code: typing one shows the command's row, not a row of its own.
    static let aliases = ["/quit": "/exit"]

    /// The commands whose name or an alias starts with `/` and what was typed, in the list's order.
    static func matches(_ typed: String) -> [(name: String, summary: String)] {
        let query = "/" + typed.lowercased()
        return commands.filter { command in
            command.name.hasPrefix(query) || aliases.contains { $0.value == command.name && $0.key.hasPrefix(query) }
        }
    }

    /// The widest name: the summaries line up there however much is typed.
    private static let nameWidth = commands.map { CLIText.displayWidth($0.name) }.max() ?? 0

    /// ` › /limits    Plan limits of every account`; the `selected` match is the row ⏎ runs.
    static func lines(typed: String, selected: Int = 0) -> [StyledLine] {
        matches(typed).enumerated().map { index, command in
            let isSelected = index == selected
            return StyledLine(ScreenParts.marker(isSelected: isSelected) + [
                StyledSpan(CLIText.padded(command.name, to: nameWidth), isSelected ? .selected : .plain),
                ScreenParts.spaces(4),
                StyledSpan(command.summary, .dim),
            ])
        }
    }
}
