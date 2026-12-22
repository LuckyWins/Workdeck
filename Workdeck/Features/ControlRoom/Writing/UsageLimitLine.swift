import Foundation

/// The line Claude Code shows while a chat waits at a plan limit, such as `Usage limit reached · limit resets 3:45pm`
/// (dialogs spec §5). Only whether it is there is asked: the time in it is never read, the account's usage knows it.
nonisolated enum UsageLimitLine {
    static let beginning = "Usage limit reached"
    /// It stands right above the prompt box; further up it is a reply that quotes it.
    static let lastLines = 8

    /// Whether one of the last lines of a screen (`tmux capture-pane -p -e`) that are not blank begins with it.
    static func isShown(in lines: [String]) -> Bool {
        ChatScreen.text(of: lines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(lastLines)
            .contains { $0.hasPrefix(beginning) }
    }
}
