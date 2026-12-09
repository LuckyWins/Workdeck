import Darwin
import Foundation

/// Text helpers every command prints with: control characters out, widths in terminal columns.
nonisolated enum CLIText {
    /// Drops control characters, so text from a session or a chat cannot move the cursor or set the title;
    /// a tab or a newline becomes a space.
    static func sanitized(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x09, 0x0A:
                result.append(" ")
            case 0x00...0x1F, 0x7F, 0x80...0x9F:
                continue
            default:
                result.append(scalar)
            }
        }
        return String(result)
    }

    /// Terminal columns the text takes.
    static func displayWidth(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + width(of: $1) }
    }

    /// The text cut to fit `width` columns, ending in `…` when something was cut.
    static func truncated(_ text: String, to width: Int) -> String {
        guard displayWidth(text) > width else { return text }
        guard width > 0 else { return "" }
        var result = String.UnicodeScalarView()
        var used = 0
        for scalar in text.unicodeScalars {
            let columns = Self.width(of: scalar)
            if used + columns > width - 1 { break }
            result.append(scalar)
            used += columns
        }
        return String(result) + "…"
    }

    /// The text followed by spaces up to `width` columns.
    static func padded(_ text: String, to width: Int) -> String {
        text + String(repeating: " ", count: max(0, width - displayWidth(text)))
    }

    /// `now` under a minute, then `12m`, `3h`, `6d`.
    static func age(_ interval: TimeInterval) -> String {
        let seconds = max(0, interval)
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86400 { return "\(Int(seconds / 3600))h" }
        return "\(Int(seconds / 86400))d"
    }

    /// `wcwidth` answers -1 for anything beyond ASCII in the default "C" locale, so a UTF-8 one is set once.
    private static let utf8Locale: Void = { _ = setlocale(LC_CTYPE, "en_US.UTF-8") }()

    private static func width(of scalar: Unicode.Scalar) -> Int {
        _ = utf8Locale
        return max(0, Int(wcwidth(wchar_t(scalar.value))))
    }
}
