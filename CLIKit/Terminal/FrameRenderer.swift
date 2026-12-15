import Foundation

/// Draws the frame inline below the prompt and redraws it in place: only changed lines are rewritten while the
/// width and the line count stay, otherwise the whole frame. After each draw the cursor rests at the start of the
/// frame's last line, so its row is known even after the terminal rewraps the frame; no newline is ever written
/// after the last line, so the frame never scrolls by itself.
nonisolated struct FrameRenderer {
    private struct Frame {
        /// The lines as written, escape codes included, so a change of style alone also counts as a change.
        var encoded: [String]
        /// Each line's text as shown, to find the frame's top after the terminal rewraps it.
        var texts: [String]
        var terminalWidth: Int
    }

    private var drawn: Frame?

    /// The output that turns the frame on screen into `lines`. Each line loses its trailing spaces, which show
    /// nothing, and is cut to `width - 1` columns, so the terminal never wraps it and a narrower terminal rewraps
    /// only what is shown.
    mutating func draw(_ lines: [StyledLine], width: Int, mode: ColorMode) -> String {
        guard !lines.isEmpty else { return erase(width: width) }
        let cut = lines.map { $0.trimmingTrailingSpaces().cut(to: max(0, width - 1)) }
        let frame = Frame(
            encoded: cut.map { ANSI.encode($0, mode: mode) },
            texts: cut.map(\.plainText),
            terminalWidth: width
        )
        defer { drawn = frame }
        guard let previous = drawn else { return Self.lines(frame.encoded) + "\r" }
        if previous.terminalWidth == width, previous.encoded.count == frame.encoded.count {
            return Self.changes(from: previous.encoded, to: frame.encoded)
        }
        return Self.up(Self.rowsAboveCursor(previous, width: width)) + "\r" + Self.lines(frame.encoded)
            + Self.clearBelow + "\r"
    }

    /// The output that removes the frame and leaves the cursor where its first line began. `width` is the
    /// terminal's width now, which may differ from the last draw's after a resize.
    mutating func erase(width: Int) -> String {
        guard let previous = drawn else { return "" }
        drawn = nil
        return Self.up(Self.rowsAboveCursor(previous, width: width)) + "\r" + Self.clearBelow
    }

    private static let clearLine = "\u{1B}[2K"
    private static let clearBelow = "\u{1B}[J"

    private static func up(_ rows: Int) -> String {
        rows > 0 ? "\u{1B}[\(rows)A" : ""
    }

    private static func down(_ rows: Int) -> String {
        rows > 0 ? "\u{1B}[\(rows)B" : ""
    }

    /// Every line from the cursor's row down, each cleared first.
    private static func lines(_ encoded: [String]) -> String {
        encoded.map { clearLine + $0 }.joined(separator: "\r\n")
    }

    /// Rewrites only the lines that differ; the same number of lines at the same width.
    private static func changes(from old: [String], to new: [String]) -> String {
        guard old != new else { return "" }
        var output = up(new.count - 1) + "\r"
        var atLineStart = true
        var skipped = 0
        for index in new.indices {
            if old[index] != new[index] {
                output += down(skipped)
                skipped = 0
                if !atLineStart { output += "\r" }
                output += clearLine + new[index]
                atLineStart = new[index].isEmpty
            }
            if index < new.count - 1 { skipped += 1 }
        }
        return output + down(skipped) + "\r"
    }

    /// How far the frame's first row is above the cursor, which rests at the start of the last line. At the drawn
    /// width each line takes one row; narrower, the terminal rewraps each line above into as many rows as it now
    /// needs, and the last line's start stays on that line's first row.
    private static func rowsAboveCursor(_ frame: Frame, width: Int) -> Int {
        guard width > 0, width < frame.terminalWidth else { return frame.texts.count - 1 }
        return frame.texts.dropLast().reduce(0) { $0 + rows(of: $1, width: width) }
    }

    /// The rows a terminal `width` columns wide wraps `text` into: a character that does not fit at the end of a
    /// row, a wide one included, starts the next.
    private static func rows(of text: String, width: Int) -> Int {
        var rows = 1
        var used = 0
        for character in text {
            let columns = CLIText.displayWidth(String(character))
            if used > 0, used + columns > width {
                rows += 1
                used = 0
            }
            used += columns
        }
        return rows
    }
}
