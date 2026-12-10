import Foundation

/// The commands `/` offers (spec §5.2), drawn under the command being typed while the menu is open.
nonisolated enum CommandMenu {
    static let commands: [(name: String, summary: String)] = [
        ("/chats", "Browse chats by project"),
        ("/limits", "Plan limits of every account"),
        ("/new", "Start a chat in a project"),
        ("/help", "Keys and commands"),
        ("/quit", "Leave Workdeck"),
    ]

    /// The commands whose name starts with `/` and what was typed, in the list's order.
    static func matches(_ typed: String) -> [(name: String, summary: String)] {
        let query = "/" + typed.lowercased()
        return commands.filter { $0.name.hasPrefix(query) }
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
