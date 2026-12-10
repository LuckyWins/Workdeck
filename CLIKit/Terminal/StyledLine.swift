import Foundation

/// How many colors the terminal gets (spec §8).
nonisolated enum ColorMode: Equatable {
    case trueColor
    case ansi256
    case none

    /// `NO_COLOR` (no-color.org: any non-empty value) or `TERM=dumb` turn colors off; `COLORTERM=truecolor` or
    /// `24bit` gives true color; anything else 256 colors.
    static func from(_ variables: [String: String]) -> ColorMode {
        if let noColor = variables["NO_COLOR"], !noColor.isEmpty { return .none }
        if variables["TERM"] == "dumb" { return .none }
        switch variables["COLORTERM"]?.lowercased() {
        case "truecolor", "24bit": return .trueColor
        default: return .ansi256
        }
    }
}

/// What a piece of text is, which decides its color and weight (spec §8).
nonisolated enum StyleRole: Equatable, Sendable {
    /// The default color: titles and ordinary text.
    case plain
    /// Idle, ages, resets, `updated …`, the words of hint lines.
    case dim
    /// Project names.
    case secondary
    case bold
    /// A key in a hint line: bold in the default color.
    case key
    /// Boxes, markers, the filter text, project headers' bar.
    case accent
    /// The selected row: bold in the accent.
    case selected
    case working
    /// Waiting sessions and the `open` tag.
    case waiting
    /// Running agents `✦N`.
    case agents
    /// A limit bar's empty cells.
    case emptyBar
    /// A limit bar's filled cells and its percent; `.noData` draws dim.
    case level(LimitsLevel)
    /// An account by the instances' order, main first; the palette repeats after five.
    case account(Int)
    case codex
    case split
    case error
}

/// A run of text in one style.
nonisolated struct StyledSpan: Equatable, Sendable {
    var text: String
    var role: StyleRole
}

nonisolated extension StyledSpan {
    init(_ text: String, _ role: StyleRole = .plain) {
        self.init(text: text, role: role)
    }
}

/// One row of the frame. Screens pass sanitized text (`CLIText.sanitized`); nothing here filters it.
nonisolated struct StyledLine: Equatable, Sendable {
    var spans: [StyledSpan]

    var plainText: String {
        spans.map(\.text).joined()
    }

    /// The line cut to `width` terminal columns: whole spans while they fit, the span that does not ending in `…`.
    func cut(to width: Int) -> StyledLine {
        guard CLIText.displayWidth(plainText) > width else { return self }
        guard width > 0 else { return StyledLine(spans: []) }
        // The line is too wide, so it ends in `…` and its text gets one column less.
        let room = width - 1
        var result: [StyledSpan] = []
        var used = 0
        for span in spans {
            let spanWidth = CLIText.displayWidth(span.text)
            if used + spanWidth <= room {
                result.append(span)
                used += spanWidth
                continue
            }
            result.append(StyledSpan(Self.prefix(of: span.text, fitting: room - used) + "…", span.role))
            break
        }
        return StyledLine(spans: result)
    }

    /// The line without the spaces at its end, and without the spans that held only those.
    func trimmingTrailingSpaces() -> StyledLine {
        var spans = spans
        while var last = spans.popLast() {
            while last.text.last == " " { last.text.removeLast() }
            if !last.text.isEmpty {
                spans.append(last)
                break
            }
        }
        return StyledLine(spans: spans)
    }

    /// The longest start of `text` that takes at most `width` columns, in whole characters, so neither a combining
    /// mark nor a joined emoji is split.
    private static func prefix(of text: String, fitting width: Int) -> String {
        var result = ""
        var used = 0
        for character in text {
            let columns = CLIText.displayWidth(String(character))
            if used + columns > width { break }
            result.append(character)
            used += columns
        }
        return result
    }
}

nonisolated extension StyledLine {
    init(_ spans: [StyledSpan]) {
        self.init(spans: spans)
    }

    init(_ text: String, _ role: StyleRole = .plain) {
        self.init(spans: [StyledSpan(text, role)])
    }
}

/// Escape sequences the view writes.
nonisolated enum ANSI {
    static let hideCursor = "\u{1B}[?25l"
    static let showCursor = "\u{1B}[?25h"
    static let reset = "\u{1B}[0m"
    /// Asks the terminal where the cursor is; it answers on the input as `ESC[row;columnR`.
    static let reportCursorPosition = "\u{1B}[6n"
    /// Turns off the input modes a program killed before its own cleanup may leave on, which would change the bytes
    /// keys send: the kitty keyboard protocol, xterm's modifyOtherKeys, bracketed paste, focus reports and mouse
    /// reports. Never the alternate screen (`?1049l`): outside it, that moves the cursor to a position saved earlier.
    static let resetInputModes = "\u{1B}[=0;1u\u{1B}[>4;0m\u{1B}[?2004l\u{1B}[?1004l\u{1B}[?1000;1002;1003;1006l"

    /// The line's text with each styled span wrapped in its SGR and a reset; plain spans and `.none` carry no codes.
    static func encode(_ line: StyledLine, mode: ColorMode) -> String {
        var result = ""
        for span in line.spans where !span.text.isEmpty {
            if let parameters = parameters(for: span.role, mode: mode) {
                result += "\u{1B}[" + parameters + "m" + span.text + reset
            } else {
                result += span.text
            }
        }
        return result
    }

    /// The SGR parameters, `nil` when the span draws in the terminal's own style.
    private static func parameters(for role: StyleRole, mode: ColorMode) -> String? {
        guard mode != .none else { return nil }
        let style = TerminalPalette.style(for: role)
        var parameters: [String] = []
        if style.bold { parameters.append("1") }
        if let color = style.color {
            switch mode {
            case .trueColor: parameters.append("38;2;\(color.red);\(color.green);\(color.blue)")
            case .ansi256: parameters.append("38;5;\(color.index)")
            case .none: break
            }
        }
        return parameters.isEmpty ? nil : parameters.joined(separator: ";")
    }
}

/// Spec §8's colors: the hex for true color, the number for 256 colors.
private nonisolated enum TerminalPalette {
    struct Color {
        var red: Int
        var green: Int
        var blue: Int
        var index: Int

        init(_ hex: Int, _ index: Int) {
            red = hex >> 16 & 0xFF
            green = hex >> 8 & 0xFF
            blue = hex & 0xFF
            self.index = index
        }
    }

    static let accent = Color(0xD97757, 173)
    static let normal = Color(0x4FD08B, 78)
    static let warning = Color(0xFF9F0A, 214)
    static let critical = Color(0xFF6B5E, 203)
    static let emptyBar = Color(0x3E3E44, 238)
    static let cyan = Color(0x7DCFFF, 117)
    static let dim = Color(0x8B8B90, 245)
    static let secondary = Color(0xB4B4BA, 250)
    static let codex = Color(0x4FC3A1, 79)
    /// By the instances' order, main first: blue, purple, cyan, pink, sand.
    static let accounts = [
        Color(0x7AA2F7, 111), Color(0xBB9AF7, 141), cyan, Color(0xF5A3D0, 218), Color(0xD7C49E, 187),
    ]

    static func style(for role: StyleRole) -> (bold: Bool, color: Color?) {
        switch role {
        case .plain: (false, nil)
        case .dim: (false, dim)
        case .secondary: (false, secondary)
        case .bold, .key: (true, nil)
        case .accent, .working: (false, accent)
        case .selected: (true, accent)
        case .waiting: (false, warning)
        case .agents: (false, cyan)
        case .emptyBar: (false, emptyBar)
        case .level(.noData): (false, dim)
        case .level(.normal): (false, normal)
        case .level(.warning): (false, warning)
        case .level(.critical): (true, critical)
        case .account(let index): (false, accounts[(index % accounts.count + accounts.count) % accounts.count])
        case .codex: (false, codex)
        case .split, .error: (false, critical)
        }
    }
}
