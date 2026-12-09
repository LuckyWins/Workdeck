import Foundation

/// The numbered question box every question in the view uses (spec §5.4): a rounded border, the question, choices
/// numbered with `❯` on the selected one, a hint line.
nonisolated enum QuestionBox {
    /// The box's width; a narrower terminal gets its own width.
    static let preferredWidth = 52

    /// The box's width on a terminal `terminalWidth` columns wide: the last column is never written.
    static func width(forTerminal terminalWidth: Int) -> Int {
        max(0, min(preferredWidth, terminalWidth - 1))
    }

    /// `1–2 or ↑↓ ⏎ choose · esc cancel`, the keys bold.
    static func hint(choiceCount: Int) -> [StyledSpan] {
        let digits = choiceCount > 1 ? "1–\(choiceCount)" : "1"
        return [
            StyledSpan(digits, .key), StyledSpan(" or ", .dim), StyledSpan("↑↓", .key), StyledSpan(" ", .dim),
            StyledSpan("⏎", .key), StyledSpan(" choose · ", .dim), StyledSpan("esc", .key), StyledSpan(" cancel", .dim),
        ]
    }

    /// The box: border, the title wrapped by display width, a blank line, the choices (`❯ 1. …` on the selected,
    /// `  2. …` on the others), a blank line, the hint. Every line is `width` columns wide.
    static func lines(title: [StyledSpan], choices: [[StyledSpan]], selected: Int, hint: [StyledSpan], border: StyleRole,
                      width: Int) -> [StyledLine] {
        guard width >= 4 else { return [] }
        var body = wrap(title, to: width - 4)
        body.append([])
        for (index, choice) in choices.enumerated() {
            let marker = index == selected ? StyledSpan("❯", .selected) : StyledSpan(" ")
            body.append([marker, StyledSpan(" \(index + 1). ")] + choice)
        }
        body.append([])
        body.append(hint)
        return ScreenParts.box(title: "", lines: body, width: width, border: border)
    }

    /// The spans broken into lines of at most `width` columns at spaces, each word keeping its style; a word wider
    /// than a line is split.
    static func wrap(_ spans: [StyledSpan], to width: Int) -> [[StyledSpan]] {
        guard width > 0 else { return [] }
        var words: [[StyledSpan]] = []
        var current: [StyledSpan] = []
        for span in spans {
            var piece = ""
            func flushPiece() {
                if !piece.isEmpty { current.append(StyledSpan(piece, span.role)) }
                piece = ""
            }
            for character in span.text {
                if character == " " {
                    flushPiece()
                    if !current.isEmpty { words.append(current) }
                    current = []
                } else {
                    piece.append(character)
                }
            }
            flushPiece()
        }
        if !current.isEmpty { words.append(current) }

        var lines: [[StyledSpan]] = []
        var line: [StyledSpan] = []
        for word in words {
            for part in split(word, to: width) {
                let needed = ScreenParts.width(part) + (line.isEmpty ? 0 : 1)
                if ScreenParts.width(line) + needed > width, !line.isEmpty {
                    lines.append(line)
                    line = []
                }
                line += (line.isEmpty ? [] : [StyledSpan(" ")]) + part
            }
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }

    /// A word cut into pieces of at most `width` columns.
    private static func split(_ word: [StyledSpan], to width: Int) -> [[StyledSpan]] {
        guard ScreenParts.width(word) > width else { return [word] }
        var parts: [[StyledSpan]] = []
        var part: [StyledSpan] = []
        var used = 0
        for span in word {
            var text = ""
            for character in span.text {
                let columns = CLIText.displayWidth(String(character))
                if used + columns > width, used > 0 {
                    if !text.isEmpty { part.append(StyledSpan(text, span.role)) }
                    text = ""
                    parts.append(part)
                    part = []
                    used = 0
                }
                text.append(character)
                used += columns
            }
            if !text.isEmpty { part.append(StyledSpan(text, span.role)) }
        }
        if !part.isEmpty { parts.append(part) }
        return parts
    }
}
