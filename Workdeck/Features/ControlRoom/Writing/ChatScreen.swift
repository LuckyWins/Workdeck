import Foundation

/// What a chat's visible screen shows, read right before Workdeck writes to it (control room part 3 spec §6a): the
/// prompt box, empty or holding a draft, a menu Workdeck knows how to answer, or `unknown`: anything else, a screen
/// caught half drawn and a menu already touched in the terminal included. Nothing is sent to an unknown screen.
///
/// `recognize` reads the lines `tmux capture-pane -p -e` gives: the text with its SGR attributes, which tell a dimmed
/// placeholder from typed text and mark the shown question's tab. Without them a placeholder reads as a draft and a
/// question among several as unknown, so a plain capture fails closed. Verified on Claude Code 2.1.349 and Codex
/// 0.162.1 (2026-12-17). The screen's text is used for the check only: the descriptions and mirrors leave it out, and
/// nothing here logs or keeps it.
nonisolated enum ChatScreen: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The prompt box with nothing typed in it (a dimmed placeholder or suggested message counts as nothing) and no menu
    /// open; the agent may be working.
    case promptEmpty
    /// The prompt box with text typed in it.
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
        let screen = ScreenLine.parse(lines)
        switch agent {
        case .claudeCode: return ClaudeScreen.recognize(screen)
        case .codex: return CodexScreen.recognize(screen)
        }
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
    /// The options' labels in order, without "Type something else".
    var options: [String]
    var allowsSeveral: Bool
    /// The question shown, 0-based, of the message's `count`.
    var index: Int
    var count: Int

    /// Whether this is `asked`'s menu: the same kind, question and option labels. Whitespace is left out of the
    /// comparison, since the screen wraps the text where the transcript does not.
    func shows(_ asked: AskedQuestion) -> Bool {
        allowsSeveral == asked.allowsSeveral && options.count == asked.options.count && Self.same(question, asked.question)
            && zip(options, asked.options).allSatisfy { Self.same($0, $1.label) }
    }

    private static func same(_ shown: String, _ asked: String) -> Bool {
        shown.filter { !$0.isWhitespace } == asked.filter { !$0.isWhitespace }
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
    /// What the "don't ask again" choice would save, as the menu shows it: a command rule (`git push *`) or a folder.
    var alwaysRule: String?
    var always: Int?
    /// Rejects the call; Claude Code then waits at an empty prompt box for what to do instead.
    var no: Int

    var description: String { "PermissionMenu(yes \(yes), always \(always.map(String.init) ?? "none"), no \(no))" }
    var customMirror: Mirror { Mirror(self, children: []) }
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

/// Claude Code 2.1.349's screens. A menu replaces the prompt box at the bottom of the screen: a rule, the menu, its
/// footer last. The prompt box sits between two rules across the pane, `❯` and a no-break space starting its first
/// line (a sent message in the transcript has a plain space), the status lines under it.
private nonisolated enum ClaudeScreen {
    /// The most lines under the prompt box: the status line, the mode line, a note.
    static let maxStatusLines = 8

    static func recognize(_ lines: [ScreenLine]) -> ChatScreen {
        guard let footer = lines.last?.text else { return .unknown }
        let isMenu = footer.hasSuffix("esc to cancel")
        // A prompt box left on the screen beside a menu: caught while redrawn.
        if isMenu, lines.contains(where: isPromptLine) { return .unknown }
        if isMenu, footer.hasPrefix("  ↑/↓ to navigate · ") { return question(lines) }
        if isMenu, footer.hasPrefix(" "), footer.dropFirst().first != " " { return permission(lines) }
        return isMenu ? .unknown : prompt(lines)
    }

    private static func isPromptLine(_ line: ScreenLine) -> Bool { line.characters.starts(with: ["❯", "\u{A0}"]) }

    // MARK: The prompt box

    private static func prompt(_ lines: [ScreenLine]) -> ChatScreen {
        guard let bottom = lines.lastIndex(where: { $0.ruleWidth != nil }), lines.count - bottom - 1 <= maxStatusLines,
              let top = lines[..<bottom].lastIndex(where: { $0.ruleWidth != nil }), bottom - top >= 2,
              lines[top].ruleWidth == lines[bottom].ruleWidth else { return .unknown }
        let box = lines[(top + 1)..<bottom]
        guard let first = box.first, isPromptLine(first),
              box.dropFirst().allSatisfy({ $0.isBlank || $0.text.hasPrefix("  ") }) else { return .unknown }
        let above = lines[..<top]
        guard !above.contains(where: looksLikeMenu), !hasSurvey(above) else { return .unknown }
        if box.count > 1 { return .promptWithDraft }
        let typed = zip(first.characters, first.styles).dropFirst(2).filter { $0.0 != " " }
        return typed.allSatisfy { $0.1.dim } ? .promptEmpty : .promptWithDraft
    }

    /// A menu's highlighted option or footer above the prompt box: its remains while the screen is redrawn.
    private static func looksLikeMenu(_ line: ScreenLine) -> Bool {
        if let option = MenuOption(line, indent: 1) ?? MenuOption(line, indent: 2), option.highlighted { return true }
        return line.text.hasSuffix("esc to cancel")
    }

    /// The session survey above the prompt box (`1: Bad    2: Fine   3: Good   0: Dismiss`) takes the digits typed in
    /// an empty box. Its layout is from earlier versions; 2.1.349 did not show one while it was verified.
    private static func hasSurvey(_ lines: ArraySlice<ScreenLine>) -> Bool {
        lines.suffix(6).contains { line in
            let characters = line.characters
            let choices = characters.indices.filter { index in
                characters[index].isASCII && characters[index].isNumber && (index == 0 || characters[index - 1] == " ")
                    && index + 2 < characters.count && characters[index + 1] == ":" && characters[index + 2] == " "
            }
            return choices.count >= 3 || line.text.contains("How is Claude doing")
        }
    }

    // MARK: Questions

    /// `AskUserQuestion`: a rule, its header (`Ask · <name>` for one question, a tab bar for several), the question,
    /// the numbered options with their descriptions under them, "Type something else" last, a several-choice question's
    /// `Submit` (`Next` among several) row, and the footer.
    private static func question(_ lines: [ScreenLine]) -> ChatScreen {
        let footer = lines[lines.count - 1].text
        let switches = footer.contains(" · ←/→ to switch · ")
        guard let rule = lines.lastIndex(where: { $0.ruleWidth != nil }), rule + 2 < lines.count else { return .unknown }
        let header = lines[rule + 1]
        let body = Array(lines[(rule + 2)..<(lines.count - 1)])
        let shown: Int
        let count: Int
        if header.text.hasPrefix("  Ask · "), !switches {
            (shown, count) = (0, 1)
        } else if switches, let tabs = tabs(header) {
            (shown, count) = tabs
        } else {
            return .unknown
        }
        if shown == count { return review(body, count: count, footer: footer) }
        return question(body, index: shown, count: count, footer: footer)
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

    private static func question(_ body: [ScreenLine], index: Int, count: Int, footer: String) -> ChatScreen {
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
        if several {
            guard submitRow == (count == 1 ? "Submit" : "Next"), footer.contains(" · space to toggle · ") else { return .unknown }
        } else {
            guard submitRow == nil, footer.contains(" · enter to select · ") else { return .unknown }
        }
        return .question(QuestionMenu(question: question.joined(separator: " "), options: labels, allowsSeveral: several,
                                      index: index, count: count))
    }

    /// The review: each question's header in bold with its answer, then `1. Submit answers` and `2. Cancel`.
    private static func review(_ body: [ScreenLine], count: Int, footer: String) -> ChatScreen {
        guard footer.contains(" · enter to select · ") else { return .unknown }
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
        var pieces: [[(text: String, length: Int)]] = []
        var line = ask + 1
        while line < footer, !lines[line].isBlank {
            let row = lines[line]
            if let option = MenuOption(row, indent: 1) {
                options.append(option)
                pieces.append([(option.label, row.characters.count)])
            } else if !options.isEmpty, row.indent == 6 {
                pieces[pieces.count - 1].append((String(row.text.dropFirst(6)), row.characters.count))
            } else {
                return .unknown
            }
            line += 1
        }
        guard lines[line..<footer].allSatisfy(\.isBlank), options.count >= 2, MenuOption.inOrder(options) else { return .unknown }
        let labels = pieces.map { joined($0, width: width) }
        guard labels.first == "Yes", labels.last == "No", labels.dropFirst().dropLast().allSatisfy({ $0.hasPrefix("Yes, ") })
        else { return .unknown }
        let rules = labels.indices.dropFirst().dropLast().compactMap { index in alwaysRule(labels[index]).map { (index + 1, $0) } }
        // Two "don't ask again" choices: neither is offered.
        let always = rules.count == 1 ? rules[0] : nil
        return .permission(PermissionMenu(yes: 1, alwaysRule: always?.1, always: always?.0, no: labels.count))
    }

    /// A choice's lines as one text: a line that filled the menu's width (one column short of the pane's) was cut
    /// mid-word, any other at a space.
    private static func joined(_ pieces: [(text: String, length: Int)], width: Int) -> String {
        var text = ""
        for (index, piece) in pieces.enumerated() {
            if index > 0, pieces[index - 1].length < width - 1 { text += " " }
            text += piece.text
        }
        return text
    }

    /// The rule a "don't ask again" choice would save: `Yes, and don’t ask again for: <rule>` or
    /// `Yes, and always allow access to <folder> from this project`.
    private static func alwaysRule(_ label: String) -> String? {
        var rule: Substring?
        for prefix in ["Yes, and don’t ask again for: ", "Yes, and don't ask again for: "] where label.hasPrefix(prefix) {
            rule = label.dropFirst(prefix.count)
        }
        let access = "Yes, and always allow access to "
        let project = " from this project"
        if label.hasPrefix(access), label.hasSuffix(project), label.count > access.count + project.count {
            rule = label.dropFirst(access.count).dropLast(project.count)
        }
        let trimmed = rule?.trimmingCharacters(in: .whitespaces)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}

// MARK: - Codex

/// Codex 0.162.1's composer: a blank line, `›` (bold, not dimmed: a sent message's `›` in the transcript is dimmed)
/// with the text or a dimmed placeholder, a draft's wrapped lines indented by two, a blank line, then one or two status
/// lines at the bottom. Codex draws its selection menus with `›` too (`› 1. Trust and continue`).
private nonisolated enum CodexScreen {
    static func recognize(_ lines: [ScreenLine]) -> ChatScreen {
        guard let composer = lines.lastIndex(where: { $0.characters.first == "›" && ($0.characters.count == 1 || $0.characters[1] == " ") }),
              composer > 0, lines[composer - 1].isBlank, !lines[composer].styles[0].dim else { return .unknown }
        var end = composer + 1
        while end < lines.count, !lines[end].isBlank, lines[end].indent >= 2 { end += 1 }
        guard end < lines.count, lines[end].isBlank else { return .unknown }
        let status = lines[(end + 1)...]
        let shown = status.filter { !$0.isBlank }
        guard status.count <= 3, (1...2).contains(shown.count),
              shown.allSatisfy({ $0.indent >= 2 && !$0.text.contains("›") }) else { return .unknown }
        let line = lines[composer]
        let typed = Array(zip(line.characters, line.styles).dropFirst(2))
        let text = String(typed.map { $0.0 })
        let number = text.prefix { $0.isASCII && $0.isNumber }
        if !number.isEmpty, text.dropFirst(number.count).hasPrefix(". ") { return .unknown }
        if end > composer + 1 { return .promptWithDraft }
        return typed.filter { $0.0 != " " }.allSatisfy { $0.1.dim } ? .promptEmpty : .promptWithDraft
    }
}
