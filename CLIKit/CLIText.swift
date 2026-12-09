import Foundation

/// Text helpers every command prints with: control characters out, widths in terminal columns.
nonisolated enum CLIText {
    /// Drops control characters, so text from a session or a chat cannot move the cursor or set the title;
    /// a tab or a newline becomes a space.
    static func sanitized(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x09, 0x0A, 0x2028, 0x2029:
                result.append(" ")
            case 0x00...0x1F, 0x7F, 0x80...0x9F:
                continue
            // Bidirectional controls would reorder the line.
            case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069:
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

    /// Swift's Darwin module does not export the xlocale functions, so `newlocale` and `wcwidth_l` are looked up
    /// once (RTLD_DEFAULT is -2). `wcwidth` answers -1 for anything beyond ASCII in the default "C" locale, so the
    /// width is asked through a private UTF-8 locale object and the process's own locale stays as it is.
    /// `nil` when a symbol or the locale is missing. `locale_t` is a pointer; LC_CTYPE_MASK is `1 << 1`
    /// (`_locale_posix2008.h`).
    private typealias WidthFunction = @convention(c) (Int32, OpaquePointer?) -> Int32
    private typealias NewLocaleFunction = @convention(c) (Int32, UnsafePointer<CChar>?, OpaquePointer?) -> OpaquePointer?

    private nonisolated(unsafe) static let widthQuery: (function: WidthFunction, locale: OpaquePointer)? = {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let newlocaleSymbol = dlsym(handle, "newlocale"), let widthSymbol = dlsym(handle, "wcwidth_l") else { return nil }
        let newlocale = unsafeBitCast(newlocaleSymbol, to: NewLocaleFunction.self)
        guard let locale = newlocale(1 << 1, "en_US.UTF-8", nil) else { return nil }
        return (unsafeBitCast(widthSymbol, to: WidthFunction.self), locale)
    }()

    private static func width(of scalar: Unicode.Scalar) -> Int {
        if let query = widthQuery {
            return max(0, Int(query.function(Int32(scalar.value), query.locale)))
        }
        // No locale: every printable scalar takes one column, a combining mark none.
        if scalar.properties.generalCategory == .nonspacingMark || scalar.value < 0x20 { return 0 }
        return 1
    }
}
