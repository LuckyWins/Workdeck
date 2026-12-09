import Foundation

/// The commands `/` offers (spec §5.2), drawn above the footer while the menu is open.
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

    /// The first match is the selected row, the one ⏎ runs.
    static func lines(typed: String) -> [StyledLine] {
        let matches = matches(typed)
        let width = matches.map { CLIText.displayWidth($0.name) }.max() ?? 0
        return matches.enumerated().map { index, command in
            let selected = index == 0
            return StyledLine(ScreenParts.marker(isSelected: selected) + [
                StyledSpan(CLIText.padded(command.name, to: width), selected ? .selected : .plain),
                ScreenParts.spaces(3),
                StyledSpan(command.summary, .dim),
            ])
        }
    }
}
