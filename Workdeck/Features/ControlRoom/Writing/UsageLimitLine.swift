import Foundation

/// What Claude Code shows while a chat waits at a plan limit (dialogs spec §5): the line `Usage limit reached · set to
/// continue automatically at 3:45pm`, also `reached again`, or the row `Wait here, then continue automatically at …` of
/// its menu. Only whether it is there is asked: the time in it is never read, the account's usage knows it.
nonisolated enum UsageLimitLine {
    static let beginning = "Usage limit reached"
    static let waitingRow = "Wait here, then continue automatically"
    /// It stands right above the prompt box; further up it is a reply that quotes it.
    static let lastLines = 8

    /// An agent's text and a prompt stand this far in from their mark, on every line after the first.
    private static let textIndent = 2
    /// Signs Claude Code puts before lines of its own, which may stand as far in: a result's corner and its spinner's.
    private static let ownSigns: Set<Character> = ["⎿", "✻", "✶", "✳", "✢", "✽", "·"]

    /// Whether one of the last lines of a screen (`tmux capture-pane -p -e`) that are not blank is such a line or row,
    /// and not text of a reply or a prompt that says the same.
    static func isShown(in lines: [String]) -> Bool {
        let text = ChatScreen.text(of: lines)
        return text.indices
            .filter { first(text[$0]) != nil }
            .suffix(lastLines)
            .contains { (isLine(text[$0]) || isWaitingRow(text[$0])) && !isSaid(at: $0, in: text) }
    }

    /// The line, after spaces and any marks but the agent's and a prompt's.
    private static func isLine(_ line: String) -> Bool {
        line.drop { !$0.isLetter && !$0.isNumber && $0 != "⏺" && !isPromptMark($0) }.hasPrefix(beginning)
    }

    /// The menu's row, picked or not: `❯ 1. Wait here, then continue automatically at 3:45pm`.
    private static func isWaitingRow(_ line: String) -> Bool {
        menuRow(line)?.hasPrefix(waitingRow) == true
    }

    /// The text of a menu's numbered row.
    private static func menuRow(_ line: String) -> Substring? {
        var rest = line.drop(while: \.isWhitespace)
        if rest.first == "❯" {
            rest = rest.dropFirst().drop(while: \.isWhitespace)
        }
        let number = rest.prefix { $0.isASCII && $0.isNumber }
        rest = rest.dropFirst(number.count)
        guard !number.isEmpty, rest.first == "." else { return nil }
        return rest.dropFirst().drop(while: \.isWhitespace)
    }

    /// Whether the line at `index` is a further line of an agent's text or a prompt: one that stands in, under the
    /// agent's or a prompt's mark, or under none when the text began above the screen.
    private static func isSaid(at index: Int, in text: [String]) -> Bool {
        guard indent(text[index]) >= textIndent, let sign = first(text[index]), !ownSigns.contains(sign) else { return false }
        guard let start = text[..<index].last(where: { first($0) != nil && indent($0) < textIndent }), let mark = first(start) else {
            return true
        }
        return mark == "⏺" || (isPromptMark(mark) && menuRow(start) == nil)
    }

    private static func isPromptMark(_ character: Character) -> Bool { character == ">" || character == "❯" }

    private static func indent(_ line: String) -> Int { line.prefix(while: \.isWhitespace).count }

    /// The first character that is no space; `nil` for a blank line.
    private static func first(_ line: String) -> Character? { line.first { !$0.isWhitespace } }
}
