import Foundation

/// What a chat's visible screen shows, read right before Workdeck writes to it (control room part 3 spec §6a): the
/// prompt box, empty or holding a draft, a menu Workdeck knows how to answer, or `unknown`: anything else, a screen
/// caught half drawn and a menu already touched in the terminal included. Nothing is sent to an unknown screen.
///
/// `recognize` reads the lines `tmux capture-pane -p -e` gives: the text with its SGR attributes, which tell a dimmed
/// placeholder from typed text and mark the shown question's tab. Without them a placeholder reads as a draft and a
/// question among several as unknown, so a plain capture fails closed. Verified on Claude Code 2.1.349 and Codex
/// 0.162.1 (two scratch sessions, 2026-12-17), and Claude Code's box and menus again on 2.1.352 (scratch chats named and
/// not, at 42, 53 and 120 columns, 2026-12-18). The screen's text is used for the check only: the descriptions and
/// mirrors leave it out, and nothing here logs or keeps it.
nonisolated enum ChatScreen: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The prompt box with nothing typed in it (a dimmed placeholder or suggested message right after the marker counts
    /// as nothing), no menu open and the status lines seen while verifying under it; the agent may be working.
    case promptEmpty
    /// The prompt box with text typed in it, a pasted text's or image's chip included.
    case promptWithDraft
    /// Claude Code's `AskUserQuestion` menu as a question first shows: nothing marked, nothing typed under "Type
    /// something else", the first option highlighted.
    case question(QuestionMenu)
    /// The review after the last of several questions: `1. Submit answers`, `2. Cancel`.
    case review(QuestionReview)
    /// Claude Code's permission menu: `1. Yes`, any `Yes, and …` choices, `No` last.
    case permission(PermissionMenu)
    case unknown

    static func recognize(_ lines: [String], agent: AgentKind) -> ChatScreen {
        recognize(parsed: ScreenLine.parse(lines), agent: agent)
    }

    fileprivate static func recognize(parsed screen: [ScreenLine], agent: AgentKind) -> ChatScreen {
        switch agent {
        case .claudeCode: return ClaudeScreen.recognize(screen)
        case .codex: return CodexScreen.recognize(screen)
        }
    }

    /// The lines' text without their attributes and trailing spaces, the blank ones at the bottom left out.
    static func text(of lines: [String]) -> [String] {
        ScreenLine.parse(lines).map(\.text)
    }

    var description: String {
        switch self {
        case .promptEmpty: "ChatScreen.promptEmpty"
        case .promptWithDraft: "ChatScreen.promptWithDraft"
        case .question(let menu): "ChatScreen.question(\(menu))"
        case .review(let review): "ChatScreen.review(\(review))"
        case .permission(let menu): "ChatScreen.permission(\(menu))"
        case .unknown: "ChatScreen.unknown"
        }
    }

    var customMirror: Mirror { Mirror(self, children: []) }
}

/// A question as its menu shows it. A digit picks option `n` (1-based) of a single-choice question and moves on (the
/// next question, the review, or the answer sent), and marks or clears it in a several-choice one; "Type something
/// else", the menu's own last option, is `options.count + 1`.
nonisolated struct QuestionMenu: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The question's text, its wrapped lines joined with spaces.
    var question: String
    /// The options' labels in order, without "Type something else". A label wrapped onto more lines holds its first
    /// line only (its rest cannot be told from a description), so `shows` fails for it.
    var options: [String]
    var allowsSeveral: Bool
    /// The question shown, 0-based, of the message's `count`.
    var index: Int
    var count: Int

    /// Whether this is `asked`'s menu: the same kind, question and option labels. Whitespace is left out of the
    /// comparison, since the screen wraps the text where the transcript does not.
    func shows(_ asked: AskedQuestion) -> Bool {
        allowsSeveral == asked.allowsSeveral && options.count == asked.options.count && sameText(question, asked.question)
            && zip(options, asked.options).allSatisfy { sameText($0, $1.label) }
    }

    var description: String {
        "QuestionMenu(question \(index + 1) of \(count), \(options.count) options\(allowsSeveral ? ", several" : ""))"
    }

    var customMirror: Mirror { Mirror(self, children: []) }
}

/// The review that closes a message with several questions. `1` submits every answer, `2` cancels them all.
nonisolated struct QuestionReview: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// How many questions the message has.
    var count: Int
    /// How many of them the review lists as `Not answered`.
    var unanswered: Int

    var description: String { "QuestionReview(\(count) questions, \(unanswered) not answered)" }
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// A permission menu's choices by the numbers it shows them with; a digit picks its choice and confirms at once.
nonisolated struct PermissionMenu: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    var yes: Int
    /// What the "don't ask again" choice would save, as the menu shows it: a command rule (`git push *`) or a folder,
    /// its wrapped lines joined as the screen most likely means them (`readWrapped`, C50). `nil`, and `always` with it,
    /// when the menu has no such choice or two of them.
    var alwaysRule: String?
    var always: Int?
    /// `Yes, and switch to auto mode` (Claude Code 2.1.352): allows the call and puts the chat in auto mode.
    var autoMode: Int? = nil
    /// Rejects the call; Claude Code then waits at an empty prompt box for what to do instead.
    var no: Int
    /// The menu's lines from its title (`Bash command`, `Edit file`, `Create file`…) to its `Do you want to …?`, as
    /// the screen shows them, for `shows(tool:command:fileName:)`: in memory only, out of the description.
    var shown: [String] = []

    /// Whether this menu asks about the call the feed knows (its tool, and a command's text or an edited file's name),
    /// failing closed on anything else. Verified: `Bash` is titled `Bash command`, asks `Do you want to proceed?` and
    /// shows the command between two dashed rules (a long one as a quote, `│ `), compared without whitespace; `Edit`
    /// is `Edit file` and `Write` (a new file) `Create file`, with the file's path under the title and its name in
    /// `Do you want to make this edit to <name>?` / `Do you want to create <name>?`. Other tools are no match.
    func shows(tool: String, command: String?, fileName: String?) -> Bool {
        guard shown.count >= 3, let title = shown.first, let question = shown.last else { return false }
        switch tool {
        case "Bash":
            guard title == "Bash command", question == "Do you want to proceed?", let command,
                  !command.allSatisfy(\.isWhitespace) else { return false }
            let dashed = shown.indices.filter { !shown[$0].isEmpty && shown[$0].allSatisfy { $0 == "╌" } }
            guard dashed.count == 2, dashed[1] - dashed[0] >= 2 else { return false }
            let lines = shown[(dashed[0] + 1)..<dashed[1]].map { $0.hasPrefix("│ ") ? String($0.dropFirst(2)) : $0 }
            return sameText(lines.joined(separator: " "), command)
        case "Edit", "Write":
            guard let fileName, !fileName.isEmpty, !fileName.contains("/") else { return false }
            let expected = tool == "Edit" ? ("Edit file", "Do you want to make this edit to \(fileName)?")
                                          : ("Create file", "Do you want to create \(fileName)?")
            return title == expected.0 && question == expected.1
                && shown[1].split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) == fileName
        default:
            return false
        }
    }

    /// The digit of `choice`; `nil` when the menu does not have it.
    func number(for choice: PermissionChoice) -> Int? {
        switch choice {
        case .yes: yes
        case .always: always
        case .autoMode: autoMode
        case .no: no
        }
    }

    var description: String {
        "PermissionMenu(yes \(yes), always \(always.map(String.init) ?? "none"), auto mode \(autoMode.map(String.init) ?? "none"), no \(no))"
    }
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// Whether two texts are the same, whitespace aside (the screen wraps text where the transcript does not).
private nonisolated func sameText(_ shown: String, _ known: String) -> Bool {
    shown.filter { !$0.isWhitespace } == known.filter { !$0.isWhitespace }
}

/// A pasted text or image held in a prompt box as a chip (`[Pasted text #1 +29 lines]`, `[Image #2]`, Codex's
/// `[Pasted Content 2389 chars]`): typed content, whatever its color.
private nonisolated func hasChip(_ text: String) -> Bool {
    var rest = Substring(text)
    while let open = rest.firstIndex(of: "[") {
        let after = rest[rest.index(after: open)...]
        guard let close = after.firstIndex(of: "]") else { return false }
        let inside = after[..<close]
        if inside.hasPrefix("Pasted") || inside.hasPrefix("Image") || inside.contains("#") { return true }
        rest = after[after.index(after: close)...]
    }
    return false
}

/// The columns `text` takes in the terminal when every character's width is certain (ASCII, Latin, Greek, Cyrillic,
/// general punctuation: one each); `nil` for anything else (wide East Asian characters, emoji, combining marks, and
/// the soft hyphen, line and paragraph separators and direction marks, which may take none).
private nonisolated func displayColumns<Text: StringProtocol>(_ text: Text) -> Int? {
    var columns = 0
    for character in text {
        guard character.unicodeScalars.count == 1, let value = character.unicodeScalars.first?.value,
              (0x20...0x7E).contains(value) || (0xA0...0x2FF).contains(value) || (0x370...0x52F).contains(value)
                || (0x2010...0x205E).contains(value),
              value != 0xAD, !(0x2028...0x202E).contains(value) else { return nil }
        columns += 1
    }
    return columns
}

// MARK: - The captured lines

/// One captured line: its characters, each with the attributes it was drawn with. Escape sequences are dropped and
/// trailing spaces trimmed; a no-break space stays (Claude Code's prompt marker is followed by one).
private nonisolated struct ScreenLine {
    struct Style: Equatable {
        var bold = false
        var dim = false
        var inverse = false

        /// An SGR sequence's parameters (`1`, `2`, `0;2`, `38;5;248`…).
        mutating func apply(_ parameters: String) {
            let codes = parameters.split(separator: ";", omittingEmptySubsequences: false).map { parameter in
                (code: Int(parameter.prefix { $0.isASCII && $0.isNumber }) ?? 0, hasSubparameters: parameter.contains(":"))
            }
            var index = 0
            while index < codes.count {
                switch codes[index].code {
                case 0: self = Style()
                case 1: bold = true
                case 2: dim = true
                case 22: bold = false; dim = false
                case 7: inverse = true
                case 27: inverse = false
                case 38, 48, 58:
                    // A color's own numbers: `5;n` or `2;r;g;b` (none to skip in the `38:5:n` form).
                    if !codes[index].hasSubparameters, index + 1 < codes.count {
                        index += codes[index + 1].code == 5 ? 2 : codes[index + 1].code == 2 ? 4 : 1
                    }
                default: break
                }
                index += 1
            }
        }
    }

    let characters: [Character]
    let styles: [Style]
    let text: String

    init(characters: [Character], styles: [Style]) {
        self.characters = characters
        self.styles = styles
        text = String(characters)
    }

    var isBlank: Bool { characters.isEmpty }
    var indent: Int { characters.prefix { $0 == " " }.count }
    /// The pane's width, for a rule drawn across it.
    var ruleWidth: Int? { characters.count >= 10 && characters.allSatisfy { $0 == "─" } ? characters.count : nil }

    /// The prompt box's top: a rule, or (seen on Claude Code 2.1.352, once a chat is named) a rule with the chat's name
    /// in it, `──── name ─`: dashes, the name between two spaces, dashes again. The name is not kept.
    var boxTopWidth: Int? {
        if let ruleWidth { return ruleWidth }
        let lead = characters.prefix { $0 == "─" }.count
        let trail = characters.reversed().prefix { $0 == "─" }.count
        guard characters.count >= 10, lead > 0, trail > 0, lead + trail >= 10, lead + trail < characters.count else {
            return nil
        }
        let name = characters[lead..<(characters.count - trail)]
        guard name.count >= 3, name.first == " ", name.last == " ", name.contains(where: { $0 != " " }) else { return nil }
        return characters.count
    }

    /// The screen's lines without the blank ones tmux pads it with at the bottom. Attributes carry from one line to
    /// the next, as tmux writes them.
    static func parse(_ raw: [String]) -> [ScreenLine] {
        var style = Style()
        var lines = raw.map { parse($0, style: &style) }
        while lines.last?.isBlank == true { lines.removeLast() }
        return lines
    }

    private static func parse(_ raw: String, style: inout Style) -> ScreenLine {
        let input = Array(raw)
        var characters: [Character] = []
        var styles: [Style] = []
        var index = 0
        while index < input.count {
            let character = input[index]
            if character == "\u{1B}" {
                index = skipEscape(input, at: index, style: &style)
            } else {
                if let ascii = character.asciiValue, ascii < 0x20 || ascii == 0x7F {
                    // Another control character draws nothing.
                } else {
                    characters.append(character)
                    styles.append(style)
                }
                index += 1
            }
        }
        while characters.last == " " {
            characters.removeLast()
            styles.removeLast()
        }
        return ScreenLine(characters: characters, styles: styles)
    }

    /// The index after the escape sequence at `start`, applying it when it is an SGR one.
    private static func skipEscape(_ input: [Character], at start: Int, style: inout Style) -> Int {
        var index = start + 1
        guard index < input.count else { return index }
        switch input[index] {
        case "[":
            index += 1
            var parameters = ""
            while index < input.count, let value = input[index].asciiValue, !(0x40...0x7E).contains(value) {
                parameters.append(input[index])
                index += 1
            }
            guard index < input.count else { return index }
            if input[index] == "m" { style.apply(parameters) }
            return index + 1
        case "]", "P", "_", "^":
            // A string (a hyperlink, a title): up to BEL or ST.
            index += 1
            while index < input.count {
                if input[index] == "\u{07}" { return index + 1 }
                if input[index] == "\u{1B}", index + 1 < input.count, input[index + 1] == "\\" { return index + 2 }
                index += 1
            }
            return index
        default:
            return index + 1
        }
    }
}

/// A menu's numbered option: `<indent><❯ or a space> <number>. <label>`.
private nonisolated struct MenuOption {
    let number: Int
    let label: String
    let highlighted: Bool

    init?(_ line: ScreenLine, indent: Int) {
        let characters = line.characters
        guard characters.count > indent + 5, characters[..<indent].allSatisfy({ $0 == " " }),
              characters[indent] == "❯" || characters[indent] == " ", characters[indent + 1] == " " else { return nil }
        var end = indent + 2
        while end < characters.count, characters[end].isASCII, characters[end].isNumber { end += 1 }
        guard (1...2).contains(end - indent - 2), end + 2 < characters.count, characters[end] == ".",
              characters[end + 1] == " ", characters[end + 2] != " ",
              let number = Int(String(characters[(indent + 2)..<end])) else { return nil }
        self.number = number
        label = String(characters[(end + 2)...])
        highlighted = characters[indent] == "❯"
    }

    /// Whether `options` are numbered 1, 2, 3… with exactly one highlighted.
    static func inOrder(_ options: [MenuOption]) -> Bool {
        options.enumerated().allSatisfy { $0.element.number == $0.offset + 1 } && options.filter(\.highlighted).count == 1
    }
}

// MARK: - Claude Code

/// Claude Code 2.1.349's screens, as 2.1.352 still draws them. A menu replaces the prompt box at the bottom of the
/// screen: a rule, the menu, its footer last (a named chat's name under it on 2.1.352, `withoutNameRule`). The prompt
/// box sits between two rules across the pane, `❯` and a no-break space starting its first line (a sent message in the
/// transcript has a plain space), the status lines under it.
private nonisolated enum ClaudeScreen {
    /// The most lines under the prompt box: the status line, the mode line, a note.
    static let maxStatusLines = 8

    static func recognize(_ screen: [ScreenLine]) -> ChatScreen {
        let lines = withoutNameRule(screen)
        guard let footer = lines.last?.text else { return .unknown }
        let isMenu = footer.hasSuffix("esc to cancel")
        // A prompt box left on the screen beside a menu: caught while redrawn.
        if isMenu, lines.contains(where: isPromptLine) { return .unknown }
        // A question's footer is indented by two, a permission's by one.
        if isMenu, footer.hasPrefix("  "), footer.dropFirst(2).first != " " { return question(lines) }
        if isMenu, footer.hasPrefix(" "), footer.dropFirst().first != " " { return permission(lines) }
        return isMenu ? .unknown : prompt(lines)
    }

    /// The screen without the name of a named chat under a menu, as Claude Code 2.1.352 draws it: a rule with the name
    /// in it (`──── name ─`, `ScreenLine.boxTopWidth`'s shape, not a plain rule) as wide as the menu's rule, at the very
    /// bottom, right under the menu's footer or under the blank lines a menu shorter than the one before it leaves (the
    /// review keeps the question's height). Any other screen is left as it is. The name is not kept.
    static func withoutNameRule(_ lines: [ScreenLine]) -> [ScreenLine] {
        guard let last = lines.last, last.ruleWidth == nil, let width = last.boxTopWidth else { return lines }
        var rest = lines.dropLast()
        while rest.last?.isBlank == true { rest.removeLast() }
        guard rest.last?.text.hasSuffix("esc to cancel") == true,
              rest.last(where: { $0.ruleWidth != nil })?.ruleWidth == width else { return lines }
        return Array(rest)
    }

    private static func isPromptLine(_ line: ScreenLine) -> Bool { line.characters.starts(with: ["❯", "\u{A0}"]) }

    // MARK: The prompt box

    private static func prompt(_ lines: [ScreenLine]) -> ChatScreen {
        guard let bottom = lines.lastIndex(where: { $0.ruleWidth != nil }),
              lines.count - bottom - 1 <= maxStatusLines + 1 + maxAgentRows,
              let top = lines[..<bottom].lastIndex(where: { $0.boxTopWidth != nil }), bottom - top >= 2,
              lines[top].boxTopWidth == lines[bottom].ruleWidth else { return .unknown }
        let box = lines[(top + 1)..<bottom]
        guard let first = box.first, isPromptLine(first),
              box.dropFirst().allSatisfy({ $0.isBlank || $0.text.hasPrefix("  ") }) else { return .unknown }
        let above = lines[..<top]
        guard !above.contains(where: looksLikeMenu), !hasSurvey(above) else { return .unknown }
        let content = Array(zip(first.characters, first.styles).dropFirst(2))
        if box.count > 1 || hasChip(String(content.map { $0.0 })) || content.contains(where: { $0.0 != " " && !$0.1.dim }) {
            return .promptWithDraft
        }
        // Nothing typed, as verified: nothing after the marker, or the dimmed placeholder or suggestion right after it;
        // and the mode line last under the box (the status lines above it are the user's own), no vim mode.
        let under = lines[(bottom + 1)...]
        let status = under.prefix { !$0.isBlank }
        guard content.first?.0 != " ", status.count <= maxStatusLines, let mode = status.last?.text, mode.hasPrefix("  "),
              isModeLine(String(mode.dropFirst(2))), isAgentsPanel(under.dropFirst(status.count)),
              !under.contains(where: { line in vimModes.contains { line.text.contains($0) } }) else { return .unknown }
        return .promptEmpty
    }

    /// What may follow the mode line: nothing, or (seen on Claude Code 2.1.352 while background agents run) one blank
    /// line and the agents, one a row, each a status glyph and a name (`⏺ main`, `◯ general-purpose …`). The rows say
    /// nothing about the box; a row that starts with a letter, a digit, `❯` or a rule is not one of them.
    private static func isAgentsPanel(_ lines: ArraySlice<ScreenLine>) -> Bool {
        guard let blank = lines.first else { return true }
        let rows = lines.dropFirst()
        guard blank.isBlank, !rows.isEmpty, rows.count <= maxAgentRows else { return false }
        return rows.allSatisfy { row in
            let text = row.text
            guard text.hasPrefix("  "), let glyph = text.dropFirst(2).first, text.dropFirst(3).first == " " else { return false }
            return !glyph.isASCII && !glyph.isLetter && !glyph.isNumber && glyph != "❯" && glyph != "─"
        }
    }

    /// The agents Claude Code lists under the mode line at most (the main one and the ones it runs).
    static let maxAgentRows = 9

    /// Whether `line` is a mode line: one of the modes Shift+Tab cycles through, with or without its
    /// `(shift+tab to cycle)` (Claude Code leaves it out once shown, or when the line is short of room), then nothing or
    /// hints after ` · ` (`esc to interrupt`, `← for agents`, background agents, a tip, a remote session: they change
    /// from one version to the next and say nothing about the box). A hint that asks to cancel, confirm or press again
    /// means something waits on a key, and makes the line unknown. Bypass permissions is not in the cycle and stays
    /// unknown.
    private static func isModeLine(_ line: String) -> Bool {
        guard let stem = modeLines.first(where: { line.hasPrefix($0) }) else { return false }
        var rest = Substring(line.dropFirst(stem.count))
        if rest.hasPrefix(cycleHint) { rest = rest.dropFirst(cycleHint.count) }
        guard rest.isEmpty || rest.hasPrefix(" · ") else { return false }
        return !waitingHints.contains(where: { rest.localizedCaseInsensitiveContains($0) })
    }

    private static let modeLines = ["⏸ manual mode on", "⏵⏵ accept edits on", "⏸ plan mode on", "⏵⏵ auto mode on"]
    private static let cycleHint = " (shift+tab to cycle)"
    /// Hints that mean a key is awaited (a press to confirm, cancel or exit), whatever comes before them.
    private static let waitingHints = ["to cancel", "to confirm", "again to"]
    /// Vim mode's markers (not seen while verifying; what a paste does there is not known).
    private static let vimModes = ["-- NORMAL --", "-- INSERT --", "-- VISUAL"]

    /// A menu's highlighted option (`❯` then a number, at any indent) or footer above the prompt box: its remains while
    /// the screen is redrawn. A sent message that starts with a number reads as one too, which only fails closed.
    static func looksLikeMenu(_ line: ScreenLine) -> Bool {
        let text = line.text.drop { $0 == " " }
        if text.first == "❯", let gap = text.dropFirst().first, gap == " " || gap == "\u{A0}",
           let next = text.dropFirst().drop(while: { $0 == " " || $0 == "\u{A0}" }).first, next.isASCII, next.isNumber {
            return true
        }
        return text.hasSuffix("to cancel") || text.hasSuffix("to confirm")
    }

    /// The session survey above the prompt box (`1: Bad    2: Fine   3: Good   0: Dismiss`) takes the digits typed in
    /// an empty box. Its layout is from earlier versions; 2.1.349 did not show one while it was verified.
    static func hasSurvey(_ lines: ArraySlice<ScreenLine>) -> Bool {
        lines.suffix(6).contains { line in
            let characters = line.characters
            let choices = characters.indices.filter { index in
                characters[index].isASCII && characters[index].isNumber && (index == 0 || characters[index - 1] == " ")
                    && index + 2 < characters.count && characters[index + 1] == ":" && characters[index + 2] == " "
            }
            return choices.count >= 3 || line.text.contains("How is Claude doing")
        }
    }

    /// The prompt box's lines, between its two rules (the screen's last two, of the same width); `nil` without them.
    /// Unlike `prompt`, any marker and any lines under it: a box in bash mode, a list Claude Code shows under it.
    static func boxLines(_ lines: [ScreenLine]) -> Range<Int>? {
        guard let bottom = lines.lastIndex(where: { $0.ruleWidth != nil }),
              let top = lines[..<bottom].lastIndex(where: { $0.boxTopWidth != nil }), bottom - top >= 2,
              lines[top].boxTopWidth == lines[bottom].ruleWidth else { return nil }
        return (top + 1)..<bottom
    }

    // MARK: Questions

    /// Whether the screen shows `asked`'s menu as question `index` of `count` with words typed in its "Type something
    /// else" field, as verified on Claude Code 2.1.351 after the field's digit (single-choice) or Down to it
    /// (several-choice) and a paste: the last rule, the header right under it (`Ask · …` for one question; the tab bar
    /// with this question's tab shown among `count` for several), the question's text, then its options numbered in
    /// order, `asked`'s and the field last, the field highlighted and holding words that are not dimmed (its empty
    /// placeholder is), after `[✔] ` in a several-choice question (a paste marks it); no prompt box. The footer is not
    /// read (it names the user's editor). Empty, the field takes no Enter: it does nothing in a single-choice question
    /// and moves to `Submit` or `Next` with "Other" unmarked in a several-choice one.
    static func showsOtherTyped(_ lines: [ScreenLine], index: Int, count: Int, asked: AskedQuestion) -> Bool {
        guard !lines.contains(where: isPromptLine), let rule = lines.lastIndex(where: { $0.ruleWidth != nil }),
              rule + 2 < lines.count else { return false }
        let header = lines[rule + 1]
        if count == 1 {
            guard index == 0, header.text.hasPrefix("  Ask · ") else { return false }
        } else {
            guard let tabs = tabs(header), tabs.shown == index, tabs.count == count else { return false }
        }
        var line = rule + 2
        while line < lines.count, lines[line].isBlank { line += 1 }
        var question: [String] = []
        while line < lines.count, !lines[line].isBlank, MenuOption(lines[line], indent: 2) == nil {
            guard lines[line].indent == 2 else { return false }
            let text = lines[line].text.dropFirst(2)
            question.append(String(text.hasPrefix("│ ") ? text.dropFirst(2) : text))
            line += 1
        }
        guard !question.isEmpty, sameText(question.joined(separator: " "), asked.question) else { return false }
        // The options, and the row each starts on; descriptions, wrapped words and `Submit` / `Next` are indented.
        var options: [(option: MenuOption, row: ScreenLine)] = []
        while line < lines.count, !lines[line].isBlank {
            if let option = MenuOption(lines[line], indent: 2) {
                options.append((option, lines[line]))
            } else if options.isEmpty || lines[line].indent < 7 {
                return false
            }
            line += 1
        }
        guard options.count == asked.options.count + 1, MenuOption.inOrder(options.map(\.option)),
              let field = options.last, field.option.highlighted else { return false }
        // The field's words: where its label starts on the row, past a several-choice question's mark.
        var start = field.row.characters.count - field.option.label.count
        if asked.allowsSeveral {
            guard field.option.label.hasPrefix("[✔] ") else { return false }
            start += 4
        }
        return zip(field.row.characters[start...], field.row.styles[start...]).contains { $0 != " " && !$1.dim }
    }

    /// `AskUserQuestion`: a rule, its header (`Ask · <name>` for one question, a tab bar for several), the question,
    /// the numbered options with their descriptions under them, "Type something else" last, a several-choice question's
    /// `Submit` (`Next` among several) row, and the footer.
    private static func question(_ lines: [ScreenLine]) -> ChatScreen {
        let footer = lines[lines.count - 1].text.dropFirst(2).components(separatedBy: " · ")
        guard let rule = lines.lastIndex(where: { $0.ruleWidth != nil }), rule + 2 < lines.count else { return .unknown }
        let header = lines[rule + 1]
        let body = Array(lines[(rule + 2)..<(lines.count - 1)])
        let shown: Int
        let count: Int
        if header.text.hasPrefix("  Ask · ") {
            (shown, count) = (0, 1)
        } else if let tabs = tabs(header) {
            (shown, count) = tabs
        } else {
            return .unknown
        }
        if shown == count { return review(body, count: count, footer: footer) }
        return question(body, index: shown, count: count, footer: footer)
    }

    /// Whether `footer`'s hints are a question's or the review's: `↑/↓ to navigate`, `←/→ to switch` among several
    /// questions, `action` (`enter to select` or `space to toggle`) and `esc to cancel`, in that order. On a narrow
    /// pane Claude Code 2.1.352 leaves hints out from the front (`↑/↓ to navigate` at 53 columns, `←/→ to switch` too at
    /// 42); the action is never left out here, and any other hint makes the footer no question's.
    private static func isQuestionFooter(_ footer: [String], count: Int, action: String) -> Bool {
        let hints = ["↑/↓ to navigate"] + (count > 1 ? ["←/→ to switch"] : []) + [action, "esc to cancel"]
        return footer.count >= 2 && hints.suffix(footer.count).elementsEqual(footer)
    }

    /// The tab bar of a message with several questions, `  Ask  First ✔   Second   Submit`, the shown tab drawn
    /// inverse: which tab shows (the last, `Submit`, is the review) and how many questions there are.
    private static func tabs(_ header: ScreenLine) -> (shown: Int, count: Int)? {
        let characters = header.characters
        guard characters.starts(with: Array("  Ask")) else { return nil }
        // Tabs are separated by two or more spaces; a single space belongs to the name (`First ✔`).
        var tabs: [(name: String, range: Range<Int>)] = []
        var index = 5
        while index < characters.count {
            let separator = index
            while index < characters.count, characters[index] == " " { index += 1 }
            guard index - separator >= 2 else { return nil }
            let start = index
            while index < characters.count,
                  !(characters[index] == " " && (index + 1 == characters.count || characters[index + 1] == " ")) {
                index += 1
            }
            tabs.append((String(characters[start..<index]), start..<index))
        }
        guard tabs.count >= 3, tabs.last?.name == "Submit" else { return nil }
        let shown = tabs.indices.filter { tab in tabs[tab].range.contains { header.styles[$0].inverse } }
        guard shown.count == 1 else { return nil }
        return (shown[0], tabs.count - 1)
    }

    private static func question(_ body: [ScreenLine], index: Int, count: Int, footer: [String]) -> ChatScreen {
        var line = 0
        while line < body.count, body[line].isBlank { line += 1 }
        // The question: lines indented by two, a long one drawn as a quote (`│ `).
        var question: [String] = []
        var quoted: Bool?
        while line < body.count, !body[line].isBlank, MenuOption(body[line], indent: 2) == nil {
            guard body[line].indent == 2 else { return .unknown }
            var text = String(body[line].text.dropFirst(2))
            let isQuote = text.hasPrefix("│ ")
            guard quoted == nil || quoted == isQuote else { return .unknown }
            quoted = isQuote
            if isQuote { text = String(text.dropFirst(2)) }
            question.append(text)
            line += 1
        }
        // The options, each with its description under it, then a several-choice question's `Submit` or `Next`.
        var options: [MenuOption] = []
        var several = false
        var submitRow: String?
        while line < body.count, !body[line].isBlank {
            let row = body[line]
            if let option = MenuOption(row, indent: 2), submitRow == nil {
                if options.isEmpty { several = option.label.hasPrefix("[") }
                options.append(option)
            } else if several, !options.isEmpty, submitRow == nil, row.indent == 7 {
                submitRow = String(row.text.dropFirst(7))
            } else if !options.isEmpty, submitRow == nil, row.indent >= (several ? 11 : 7) {
                // A description, or the rest of a wrapped label.
            } else {
                return .unknown
            }
            line += 1
        }
        guard !question.isEmpty, body[line...].allSatisfy(\.isBlank), options.count >= 2, MenuOption.inOrder(options),
              options[0].highlighted else { return .unknown }
        var labels: [String] = []
        for option in options {
            if several {
                guard option.label.hasPrefix("[ ] ") else { return .unknown }
                labels.append(String(option.label.dropFirst(4)))
            } else {
                guard !option.label.hasPrefix("["), !option.label.hasSuffix(" ✔") else { return .unknown }
                labels.append(option.label)
            }
        }
        guard labels.removeLast() == "Type something else" else { return .unknown }
        guard submitRow == (several ? (count == 1 ? "Submit" : "Next") : nil),
              isQuestionFooter(footer, count: count, action: several ? "space to toggle" : "enter to select") else {
            return .unknown
        }
        return .question(QuestionMenu(question: question.joined(separator: " "), options: labels, allowsSeveral: several,
                                      index: index, count: count))
    }

    /// The review: each question's header in bold with its answer, then `1. Submit answers` and `2. Cancel`.
    private static func review(_ body: [ScreenLine], count: Int, footer: [String]) -> ChatScreen {
        guard isQuestionFooter(footer, count: count, action: "enter to select") else { return .unknown }
        var line = 0
        while line < body.count, body[line].isBlank { line += 1 }
        var answers = 0
        var unanswered = 0
        while line < body.count, !body[line].isBlank {
            let row = body[line]
            guard row.indent >= 2, MenuOption(row, indent: 2) == nil else { return .unknown }
            if row.indent == 2, row.styles[2].bold, let colon = row.text.firstIndex(of: ":") {
                answers += 1
                if row.text[row.text.index(after: colon)...].trimmingCharacters(in: .whitespaces) == "Not answered" {
                    unanswered += 1
                }
            }
            line += 1
        }
        while line < body.count, body[line].isBlank { line += 1 }
        guard answers == count, line + 1 < body.count, let submit = MenuOption(body[line], indent: 2),
              let cancel = MenuOption(body[line + 1], indent: 2), MenuOption.inOrder([submit, cancel]),
              submit.label == "Submit answers", cancel.label == "Cancel",
              body[(line + 2)...].allSatisfy(\.isBlank) else { return .unknown }
        return .review(QuestionReview(count: count, unanswered: unanswered))
    }

    // MARK: Permissions

    /// A permission: a rule, the tool's title (`Bash command`, `Edit file`…), what it would do, `Do you want to …?`,
    /// the numbered choices (a long one wrapped onto lines indented by six), and the footer.
    private static func permission(_ lines: [ScreenLine]) -> ChatScreen {
        let footer = lines.count - 1
        guard let ask = lines.lastIndex(where: { $0.text.hasPrefix(" Do you want to ") && $0.text.hasSuffix("?") }),
              let rule = lines[..<ask].lastIndex(where: { $0.ruleWidth != nil }), let width = lines[rule].ruleWidth,
              lines[rule + 1].indent == 1 else { return .unknown }
        var options: [MenuOption] = []
        // Each choice's lines: the text and the columns before it (`   2. `, or the six of a wrapped line).
        var pieces: [[(text: String, prefix: Int)]] = []
        var line = ask + 1
        while line < footer, !lines[line].isBlank {
            let row = lines[line]
            if let option = MenuOption(row, indent: 1) {
                options.append(option)
                pieces.append([(option.label, row.characters.count - option.label.count)])
            } else if !options.isEmpty, row.indent == 6 {
                pieces[pieces.count - 1].append((String(row.text.dropFirst(6)), 6))
            } else {
                return .unknown
            }
            line += 1
        }
        guard lines[line..<footer].allSatisfy(\.isBlank), options.count >= 2, MenuOption.inOrder(options) else { return .unknown }
        // Good enough to check how each choice begins; the rule is read with `readWrapped`.
        let labels = pieces.map { $0.map(\.text).joined(separator: " ") }
        guard labels.first == "Yes", labels.last == "No", labels.dropFirst().dropLast().allSatisfy({ $0.hasPrefix("Yes, ") })
        else { return .unknown }
        let candidates = labels.indices.dropFirst().dropLast().filter { alwaysRule(labels[$0]) != nil }
        // Two "don't ask again" choices: no choice is offered.
        let always = candidates.count == 1 ? candidates[0] : nil
        let saved = always.flatMap { alwaysRule(readWrapped(pieces[$0], width: width)) }
        let switches = labels.indices.dropFirst().dropLast().filter { labels[$0].hasPrefix(autoModeChoice) }
        let shown = lines[(rule + 1)...ask].map { String($0.text.dropFirst($0.text.hasPrefix(" ") ? 1 : 0)) }
        return .permission(PermissionMenu(yes: 1, alwaysRule: saved, always: saved == nil ? nil : always.map { $0 + 1 },
                                          autoMode: switches.count == 1 ? switches[0] + 1 : nil, no: labels.count,
                                          shown: shown))
    }

    /// Claude Code 2.1.352's choice that allows the call and switches the chat to auto mode; ` · auto mode handles
    /// these prompts for you` follows it.
    private static let autoModeChoice = "Yes, and switch to auto mode"

    /// A choice's lines as one text, as the screen most likely means it (C50). Claude Code wraps a menu's text one
    /// column short of the pane and cuts a word only when it is longer than the text's width (the pane less seven
    /// columns): a line ending short of that broke at a space; a full one broke at a space too when the words on
    /// either side fit that width together; a full one whose words do not was cut inside one long word (a path, a long
    /// command), joined without a space: in the rare case of a word that ended at the very edge, a space is lost. The
    /// choice's own words before and after its rule always end at a space, and so does a line whose width is not
    /// certain (wide or invisible characters), as most lines do.
    private static func readWrapped(_ pieces: [(text: String, prefix: Int)], width: Int) -> String {
        let full = width - 1
        let columns = full - 6
        var text = pieces[0].text
        for index in pieces.indices.dropFirst() {
            let previous = pieces[index - 1]
            let next = pieces[index].text
            let rest = pieces[index...].map(\.text).joined(separator: " ")
            var isCut = false
            if !ruleOpenings.contains(text), rest != ruleClosing,
               let used = displayColumns(previous.text).map({ $0 + previous.prefix }), used >= full,
               let end = displayColumns(String(previous.text.reversed().prefix { $0 != " " })),
               let start = displayColumns(next.prefix { $0 != " " }) {
                isCut = end + start > columns
            }
            text += (isCut ? "" : " ") + next
        }
        return text
    }

    /// The words before a "don't ask again" choice's rule, and after a folder's.
    private static let ruleOpenings = ["Yes, and don’t ask again for:", "Yes, and don't ask again for:", "Yes, and always allow access to"]
    private static let ruleClosing = "from this project"

    /// The rule a "don't ask again" choice would save: `Yes, and don’t ask again for: <rule>` or
    /// `Yes, and always allow access to <folder> from this project`.
    private static func alwaysRule(_ label: String) -> String? {
        var rule: Substring?
        for prefix in ruleOpenings.prefix(2).map({ $0 + " " }) where label.hasPrefix(prefix) {
            rule = label.dropFirst(prefix.count)
        }
        let access = ruleOpenings[2] + " "
        let project = " " + ruleClosing
        if label.hasPrefix(access), label.hasSuffix(project), label.count > access.count + project.count {
            rule = label.dropFirst(access.count).dropLast(project.count)
        }
        let trimmed = rule?.trimmingCharacters(in: .whitespaces)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}

// MARK: - Codex

/// Codex 0.162.1's composer: a blank line, `›` (bold; a sent message's `›` in the transcript is dimmed, a menu's
/// highlighted row inverse) with the text or a dimmed placeholder, a draft's wrapped lines indented by two, a blank
/// line, then one or two status lines at the bottom, the last `? for shortcuts` while the composer is empty (idle or
/// working). Codex draws its selection menus with `›` too (`› 1. Trust and continue`, `enter continue · esc skip`).
private nonisolated enum CodexScreen {
    static func recognize(_ lines: [ScreenLine]) -> ChatScreen {
        guard let composer = lines.lastIndex(where: { $0.indent == 0 && isMarkerRow($0) }), composer > 0,
              lines[composer - 1].isBlank, !lines[composer].styles[0].dim, !lines[composer].styles[0].inverse,
              // Another `›` row that is no sent message (a menu or a popup), or a menu's footer.
              !lines[..<composer].contains(where: { isMarkerRow($0) && !$0.styles[$0.indent].dim }),
              !lines.contains(where: isMenuFooter) else { return .unknown }
        var end = composer + 1
        while end < lines.count, !lines[end].isBlank, lines[end].indent >= 2 { end += 1 }
        // One blank line, then the status lines together at the bottom.
        guard end < lines.count, lines[end].isBlank else { return .unknown }
        let status = lines[(end + 1)...]
        guard (1...2).contains(status.count), status.allSatisfy({ !$0.isBlank && $0.indent >= 2 && !$0.text.contains("›") })
        else { return .unknown }
        let line = lines[composer]
        let content = Array(zip(line.characters, line.styles).dropFirst(2))
        let text = String(content.map { $0.0 })
        let number = text.prefix { $0.isASCII && $0.isNumber }
        if !number.isEmpty, text.dropFirst(number.count).hasPrefix(". ") { return .unknown }
        if end > composer + 1 || hasChip(text) || content.contains(where: { $0.0 != " " && !$0.1.dim }) {
            return .promptWithDraft
        }
        // Nothing typed, as verified: nothing after the marker or the dimmed placeholder right after it, and the hint.
        guard content.first?.0 != " ", status.last?.text.hasPrefix("  ? for shortcuts") == true else { return .unknown }
        return .promptEmpty
    }

    /// The composer's lines: its `›` row and a draft's lines under it; `nil` without one.
    static func composerLines(_ lines: [ScreenLine]) -> Range<Int>? {
        guard let composer = lines.lastIndex(where: { $0.indent == 0 && isMarkerRow($0) }) else { return nil }
        var end = composer + 1
        while end < lines.count, !lines[end].isBlank, lines[end].indent >= 2 { end += 1 }
        return composer..<end
    }

    /// `›` at the line's indent, alone or followed by a space.
    static func isMarkerRow(_ line: ScreenLine) -> Bool {
        let at = line.indent
        return at < line.characters.count && line.characters[at] == "›"
            && (at + 1 == line.characters.count || line.characters[at + 1] == " ")
    }

    static func isMenuFooter(_ line: ScreenLine) -> Bool {
        line.text.hasSuffix("to cancel") || line.text.hasSuffix("to confirm") || line.text.contains("enter continue")
    }
}

// MARK: - Before a paste's Enter

nonisolated extension ChatScreen {
    /// The screen a capture taken after a paste shows, when the pasted text waits in `field` for its Enter (C47);
    /// `nil` when Enter must not go out. A paste can land in a menu that opened after the check before it (a working
    /// chat may ask at any moment), and Enter would then confirm the menu's highlighted choice.
    ///
    /// - `promptBox`: the box (two rules for Claude Code, the `›` composer for Codex) with no menu: not one the
    ///   recognizers know, and no line outside the box that looks like one (a highlighted numbered option, a footer
    ///   ending `to cancel` or `to confirm`, Codex's `enter continue`), no survey above it. The box's own lines hold the
    ///   pasted words and are not read for that. Normally `promptWithDraft`; `unknown` passes too (a text starting with
    ///   `!` turns Claude Code's box to bash mode); a box still read as empty has not shown the paste and does not.
    /// - `otherField`: Claude Code's question still shows with words typed in its "Type something else" field
    ///   (`ClaudeScreen.showsOtherTyped`, verified on 2.1.351); the menu as it first showed (the digit or the paste did
    ///   not take: Enter would pick option 1) or the field still empty does not.
    static func holdingPaste(_ raw: [String], agent: AgentKind, in field: PasteField) -> ChatScreen? {
        let lines = ScreenLine.parse(raw)
        let screen = recognize(parsed: lines, agent: agent)
        switch field {
        case .promptBox:
            switch screen {
            case .promptWithDraft, .unknown: break
            case .promptEmpty, .question, .review, .permission: return nil
            }
            let box = agent == .claudeCode ? ClaudeScreen.boxLines(lines) : CodexScreen.composerLines(lines)
            guard let box else { return nil }
            let outside = lines[..<box.lowerBound] + lines[box.upperBound...]
            guard !outside.contains(where: { ClaudeScreen.looksLikeMenu($0) || CodexScreen.isMenuFooter($0) }) else {
                return nil
            }
            if agent == .claudeCode, ClaudeScreen.hasSurvey(lines[..<(box.lowerBound - 1)]) { return nil }
            return screen
        case .otherField(let index, let count, let asked):
            guard agent == .claudeCode, screen == .unknown,
                  ClaudeScreen.showsOtherTyped(lines, index: index, count: count, asked: asked) else { return nil }
            return screen
        }
    }
}
