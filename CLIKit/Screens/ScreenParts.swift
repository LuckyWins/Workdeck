import Foundation

/// The columns of a chat row; a `nil` column is left out (narrow terminals drop the age, then the project).
nonisolated struct ChatColumns: Equatable, Sendable {
    /// The most the tags take; longer ones end in `…`, so one tagged chat cannot narrow every title much.
    static let maxTags = 10

    var title: Int
    var project: Int?
    var account: Int
    var age: Int?
    var tags = Self.maxTags
}

/// Pieces the screens share: the box, hint lines, limit figures, chat and session rows, scrolling (spec §5, §8).
nonisolated enum ScreenParts {
    /// The widest a screen draws: the box of spec §5.1.
    static let maxWidth = 64

    /// The columns a screen fills: the terminal's width less its last column, which the renderer never writes so the
    /// terminal never wraps, and at most `maxWidth`.
    static func contentWidth(_ width: Int) -> Int {
        max(0, min(width - 1, maxWidth))
    }

    static let blank = StyledLine(spans: [])

    /// An empty list of chats or projects before the first scan of the transcripts is done.
    static let readingChats = "Reading chats…"

    // MARK: Text

    static func width(_ spans: [StyledSpan]) -> Int {
        CLIText.displayWidth(spans.map(\.text).joined())
    }

    static func spaces(_ count: Int) -> StyledSpan {
        StyledSpan(String(repeating: " ", count: max(0, count)))
    }

    /// Exactly `width` columns: cut (ending in `…`) when wider, padded with spaces when narrower.
    static func fitted(_ spans: [StyledSpan], to width: Int) -> [StyledSpan] {
        let cut = StyledLine(spans: spans).cut(to: max(0, width)).spans
        let used = Self.width(cut)
        return used < width ? cut + [spaces(width - used)] : cut
    }

    /// The spans without trailing spaces, so a row ends where its last column's text does.
    static func trimmed(_ spans: [StyledSpan]) -> [StyledSpan] {
        var result = spans
        while let last = result.last {
            let kept = String(last.text.reversed().drop { $0 == " " }.reversed())
            if kept.isEmpty {
                result.removeLast()
                continue
            }
            result[result.count - 1].text = kept
            break
        }
        return result
    }

    // MARK: Box and hints

    /// A rounded box `width` columns wide: `╭─ title ──╮`, each line between `│ ` and ` │` cut or padded to the
    /// inside, `╰──╯`.
    static func box(title: String, lines: [[StyledSpan]], width: Int, border: StyleRole = .accent) -> [StyledLine] {
        guard width >= 4 else { return [] }
        let inside = width - 4
        let shownTitle = CLIText.truncated(title, to: max(0, width - 6))
        let top: String
        if shownTitle.isEmpty {
            top = "╭" + String(repeating: "─", count: width - 2) + "╮"
        } else {
            let dashes = width - 5 - CLIText.displayWidth(shownTitle)
            top = "╭─ " + shownTitle + " " + String(repeating: "─", count: max(0, dashes)) + "╮"
        }
        var result = [StyledLine(top, border)]
        for line in lines {
            result.append(StyledLine([StyledSpan("│", border), StyledSpan(" ")] + fitted(line, to: inside)
                + [StyledSpan(" "), StyledSpan("│", border)]))
        }
        result.append(StyledLine("╰" + String(repeating: "─", count: width - 2) + "╯", border))
        return result
    }

    /// A hint line: each key bold in the default color, its words dim, ` · ` between them (spec §8). An item without
    /// a key is words alone.
    static func hint(_ items: [(key: String?, words: String)]) -> StyledLine {
        var spans = [StyledSpan(" ")]
        for (index, item) in items.enumerated() {
            if index > 0 { spans.append(StyledSpan(" · ", .dim)) }
            if let key = item.key {
                spans.append(StyledSpan(key, .key))
                spans.append(StyledSpan(" " + item.words, .dim))
            } else {
                spans.append(StyledSpan(item.words, .dim))
            }
        }
        return StyledLine(spans: spans)
    }

    /// The bottom of a screen: its hint line, or while the command menu is open the command being typed after `/`
    /// with the commands it matches under it (spec §5.2), then the message line.
    static func footer(hint: StyledLine, state: InteractiveState) -> [StyledLine] {
        var lines: [StyledLine]
        if let typed = state.commandMenu {
            lines = [StyledLine([StyledSpan(" "), StyledSpan("/" + CLIText.sanitized(typed)), StyledSpan("▏", .accent)])]
                + CommandMenu.lines(typed: typed, selected: state.commandSelection)
        } else {
            lines = [hint]
        }
        return lines + messageLines(state)
    }

    /// The message line, indented like the hints; none without a message. A message of several lines has `\n`
    /// between them, each indented the same.
    static func messageLines(_ state: InteractiveState) -> [StyledLine] {
        guard let message = state.message else { return [] }
        guard message.spans.contains(where: { $0.text.contains("\n") }) else {
            return [StyledLine([StyledSpan(" ")] + message.spans)]
        }
        var lines: [[StyledSpan]] = [[]]
        for span in message.spans {
            for (index, part) in span.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if index > 0 { lines.append([]) }
                if !part.isEmpty { lines[lines.count - 1].append(StyledSpan(String(part), span.role)) }
            }
        }
        return lines.map { StyledLine([StyledSpan(" ")] + $0) }
    }

    // MARK: Accounts

    /// An account's color by the instances' order, main first; a name no instance has draws plain.
    static func accountRole(_ name: String, instances: [ClaudeInstance]) -> StyleRole {
        guard let index = instances.firstIndex(where: { $0.name == name }) else { return .plain }
        return .account(index)
    }

    /// `main+work`: the owner, then each instance it is linked into, each in its color, `+` dim.
    static func accountSpans(_ chat: ChatSummary, instances: [ClaudeInstance]) -> [StyledSpan] {
        var spans = [StyledSpan(CLIText.sanitized(chat.owner), accountRole(chat.owner, instances: instances))]
        for name in chat.linkedInto {
            spans.append(StyledSpan("+", .dim))
            spans.append(StyledSpan(CLIText.sanitized(name), accountRole(name, instances: instances)))
        }
        return spans
    }

    // MARK: Limits

    /// A limit bar of `cells`: its filled cells in the level's color, the rest `.emptyBar`; all empty for a window
    /// that is not running.
    static func bar(_ window: UsageWindow?, cells: Int, level: LimitsLevel) -> [StyledSpan] {
        let filled = window.map { CLILimits.filledCells($0.usedPercent, of: cells) } ?? 0
        return [
            StyledSpan(String(repeating: "█", count: filled), .level(level)),
            StyledSpan(String(repeating: "░", count: max(0, cells - filled)), .emptyBar),
        ].filter { !$0.text.isEmpty }
    }

    /// A separating space, then the whole percentage right-aligned to two columns in the level's color: ` 62%`,
    /// `  8%`, ` 100%` (one column more). A window that is not running gives `  – `, as wide as ` 62%`.
    static func percent(_ window: UsageWindow?, level: LimitsLevel) -> [StyledSpan] {
        guard let window else { return [spaces(2), StyledSpan("–", .dim), spaces(1)] }
        let digits = String(CLILimits.wholePercent(window.usedPercent))
        return [spaces(1 + max(0, 2 - digits.count)), StyledSpan(digits + "%", .level(level))]
    }

    // MARK: Rows

    /// A working session's mark cycles like Claude Code's spinner.
    static let spinnerFrames = ["·", "✢", "✳", "✶", "✻", "✽"]

    static func spinnerMark(_ frame: Int) -> String {
        spinnerFrames[(frame % spinnerFrames.count + spinnerFrames.count) % spinnerFrames.count]
    }

    /// A list row's start: `›` on the selected row in column 1, so every list's rows line up.
    static func marker(isSelected: Bool) -> [StyledSpan] {
        [StyledSpan(" "), isSelected ? StyledSpan("›", .selected) : StyledSpan(" "), StyledSpan(" ")]
    }

    /// A live session in part 1's columns (`CLISessions.row`) within `width`, after the marker, the mark animated
    /// while busy.
    static func sessionRow(_ session: ClaudeSession, isSelected: Bool, spinnerFrame: Int, instances: [ClaudeInstance],
                           width: Int, now: Date) -> StyledLine {
        let account = CLISessions.accountName(session)
        let spans = CLISessions.row(
            session,
            now: now,
            workingMark: spinnerMark(spinnerFrame),
            accountRole: session.agent == .codex ? .codex : accountRole(account, instances: instances),
            projectRole: isSelected ? .bold : .secondary,
            width: width - 3
        )
        return StyledLine(marker(isSelected: isSelected) + spans)
    }

    /// `open` orange, `split` red, `no folder` dim, ` · ` between them.
    static func tagSpans(_ chat: ChatSummary, isOpen: Bool) -> [StyledSpan] {
        var spans: [StyledSpan] = []
        for tag in CLIChats.tags(chat, isOpen: isOpen) {
            if !spans.isEmpty { spans.append(StyledSpan(" · ", .dim)) }
            let role: StyleRole = switch tag {
            case "open": .waiting
            case "split": .split
            default: .dim
            }
            spans.append(StyledSpan(tag, role))
        }
        return spans
    }

    /// A chat: the marker, title, project, account, age and tags (cut to their column), two spaces apart, without
    /// trailing spaces. The selected title is bold; a chat whose folder is gone is dim, since it cannot be continued.
    static func chatRow(_ chat: ChatSummary, project: String, columns: ChatColumns, isSelected: Bool, isOpen: Bool,
                        instances: [ClaudeInstance], now: Date) -> StyledLine {
        let titleRole: StyleRole = !chat.projectExists ? .dim : (isSelected ? .bold : .plain)
        var spans = marker(isSelected: isSelected)
        spans += fitted([StyledSpan(CLIChats.displayTitle(chat), titleRole)], to: columns.title)
        if let width = columns.project {
            spans += [spaces(2)] + fitted([StyledSpan(CLIText.sanitized(project), .secondary)], to: width)
        }
        spans += [spaces(2)] + fitted(accountSpans(chat, instances: instances), to: columns.account)
        if let width = columns.age {
            spans += [spaces(2)] + fitted([StyledSpan(CLIText.age(now.timeIntervalSince(chat.modifiedAt)), .dim)], to: width)
        }
        let tags = StyledLine(tagSpans(chat, isOpen: isOpen)).cut(to: columns.tags).spans
        if !tags.isEmpty {
            spans += [spaces(2)] + tags
        }
        return StyledLine(trimmed(spans))
    }

    // MARK: Scrolling

    /// Rows of a scrolling screen's body that fit (`/limits`, `/help`): the terminal less its spare row, the title and
    /// its blank line, the blank line above the footer, and the footer as `footer(hint:state:)` draws it, a message
    /// line or the open command menu included.
    static func visibleRows(height: Int, state: InteractiveState) -> Int {
        max(0, height - 1 - 2 - 1 - footer(hint: blank, state: state).count)
    }

    /// The rows shown of a list of `count` when only `visible` fit: from the top, moved down just enough to keep
    /// `selected` in view, so rows are dropped from the end first.
    static func visibleRange(count: Int, selected: Int?, visible: Int) -> Range<Int> {
        let shown = max(0, min(count, visible))
        guard shown > 0, let selected, selected >= shown else { return 0..<shown }
        let start = min(selected - shown + 1, count - shown)
        return start..<(start + shown)
    }
}
