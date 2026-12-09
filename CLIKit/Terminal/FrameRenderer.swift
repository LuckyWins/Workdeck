import Foundation

/// Draws the frame inline below the prompt and redraws it in place: only changed lines are rewritten while the
/// width and the line count stay, otherwise the whole frame. After each draw the cursor rests on the frame's last
/// line; no newline is ever written after it, so the frame never scrolls by itself.
nonisolated struct FrameRenderer {
    private struct Frame {
        /// The lines as written, escape codes included, so a change of style alone also counts as a change.
        var encoded: [String]
        /// Each line's width in columns, to find the frame's top after the terminal rewraps it.
        var widths: [Int]
        var terminalWidth: Int
    }

    private var drawn: Frame?

    /// The output that turns the frame on screen into `lines`. Each line is cut to `width - 1` columns, so the
    /// terminal never wraps it.
    mutating func draw(_ lines: [Line], width: Int, mode: ColorMode) -> String {
        guard !lines.isEmpty else { return erase() }
        let cut = lines.map { $0.cut(to: max(0, width - 1)) }
        let frame = Frame(
            encoded: cut.map { ANSI.encode($0, mode: mode) },
            widths: cut.map { CLIText.displayWidth($0.plainText) },
            terminalWidth: width
        )
        defer { drawn = frame }
        guard let previous = drawn else { return Self.lines(frame.encoded) }
        if previous.terminalWidth == width, previous.encoded.count == frame.encoded.count {
            return Self.changes(from: previous.encoded, to: frame.encoded)
        }
        return Self.up(Self.rowsAboveCursor(previous, width: width)) + "\r" + Self.lines(frame.encoded) + Self.clearBelow
    }

    /// The output that removes the frame and leaves the cursor where its first line began.
    mutating func erase() -> String {
        guard let previous = drawn else { return "" }
        drawn = nil
        return Self.up(Self.rowsAboveCursor(previous, width: previous.terminalWidth)) + "\r" + Self.clearBelow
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
        return output + down(skipped)
    }

    /// How far the frame's first row is above the cursor. At the drawn width each line takes one row; narrower, the
    /// terminal rewraps each line into as many rows as it now needs, and the cursor follows the last line's end.
    private static func rowsAboveCursor(_ frame: Frame, width: Int) -> Int {
        guard width > 0, width < frame.terminalWidth else { return frame.widths.count - 1 }
        let above = frame.widths.dropLast().reduce(0) { $0 + max(1, ($1 + width - 1) / width) }
        let last = frame.widths.last ?? 0
        return above + max(0, last - 1) / width
    }
}
