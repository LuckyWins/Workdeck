import Foundation
import Testing
@testable import Workdeck

struct StyledLineTests {
    private func encoded(_ role: StyleRole, _ mode: ColorMode) -> String {
        ANSI.encode(StyledLine("X", role), mode: mode)
    }

    @Test func colorModeFromEnvironment() {
        #expect(ColorMode.from(["NO_COLOR": "1", "COLORTERM": "truecolor"]) == .none)
        #expect(ColorMode.from(["NO_COLOR": "yes"]) == .none)
        #expect(ColorMode.from(["TERM": "dumb", "COLORTERM": "truecolor"]) == .none)
        #expect(ColorMode.from(["COLORTERM": "truecolor"]) == .trueColor)
        #expect(ColorMode.from(["COLORTERM": "24bit"]) == .trueColor)
        #expect(ColorMode.from(["TERM": "xterm-256color"]) == .ansi256)
        #expect(ColorMode.from([:]) == .ansi256)
    }

    @Test func encodesRolesInEachMode() {
        let line = StyledLine([StyledSpan("Fix ", .plain), StyledSpan("2m", .dim)])
        #expect(ANSI.encode(line, mode: .none) == "Fix 2m")
        #expect(ANSI.encode(line, mode: .ansi256) == "Fix \u{1B}[38;5;245m2m\u{1B}[0m")
        #expect(ANSI.encode(line, mode: .trueColor) == "Fix \u{1B}[38;2;139;139;144m2m\u{1B}[0m")

        #expect(encoded(.plain, .trueColor) == "X")
        #expect(encoded(.level(.critical), .none) == "X")
        #expect(encoded(.account(0), .trueColor) == "\u{1B}[38;2;122;162;247mX\u{1B}[0m")
        #expect(encoded(.account(0), .ansi256) == "\u{1B}[38;5;111mX\u{1B}[0m")
        #expect(encoded(.account(5), .ansi256) == encoded(.account(0), .ansi256))
        #expect(encoded(.account(4), .ansi256) == "\u{1B}[38;5;187mX\u{1B}[0m")
        #expect(encoded(.codex, .trueColor) == "\u{1B}[38;2;79;195;161mX\u{1B}[0m")
        #expect(encoded(.codex, .ansi256) == "\u{1B}[38;5;79mX\u{1B}[0m")
        #expect(encoded(.level(.critical), .trueColor) == "\u{1B}[1;38;2;255;107;94mX\u{1B}[0m")
        #expect(encoded(.level(.critical), .ansi256) == "\u{1B}[1;38;5;203mX\u{1B}[0m")
        #expect(encoded(.key, .trueColor) == "\u{1B}[1mX\u{1B}[0m")
        #expect(encoded(.key, .ansi256) == "\u{1B}[1mX\u{1B}[0m")
        #expect(encoded(.selected, .ansi256) == "\u{1B}[1;38;5;173mX\u{1B}[0m")
        #expect(encoded(.working, .trueColor) == "\u{1B}[38;2;217;119;87mX\u{1B}[0m")
        #expect(encoded(.level(.normal), .ansi256) == "\u{1B}[38;5;78mX\u{1B}[0m")
        #expect(encoded(.level(.warning), .ansi256) == "\u{1B}[38;5;214mX\u{1B}[0m")
        #expect(encoded(.level(.noData), .ansi256) == encoded(.dim, .ansi256))
        #expect(encoded(.emptyBar, .trueColor) == "\u{1B}[38;2;62;62;68mX\u{1B}[0m")
        #expect(encoded(.error, .ansi256) == "\u{1B}[38;5;203mX\u{1B}[0m")
        #expect(encoded(.split, .ansi256) == "\u{1B}[38;5;203mX\u{1B}[0m")
        #expect(encoded(.agents, .ansi256) == "\u{1B}[38;5;117mX\u{1B}[0m")
        #expect(encoded(.secondary, .trueColor) == "\u{1B}[38;2;180;180;186mX\u{1B}[0m")
    }

    @Test func linesAreCutToWidth() {
        let line = StyledLine([StyledSpan("Fix bug", .plain), StyledSpan("  ", .plain), StyledSpan("Workdeck", .secondary)])
        #expect(line.cut(to: 17) == line)
        #expect(line.cut(to: 30) == line)
        #expect(line.cut(to: 12) == StyledLine([StyledSpan("Fix bug", .plain), StyledSpan("  ", .plain), StyledSpan("Wo…", .secondary)]))
        #expect(line.cut(to: 9) == StyledLine([StyledSpan("Fix bug", .plain), StyledSpan(" …", .plain)]))
        // A span that fits only without room for `…` is cut too.
        #expect(line.cut(to: 8).plainText == "Fix bug…")
        #expect(line.cut(to: 1).plainText == "…")
        #expect(line.cut(to: 0).plainText == "")
    }

    @Test func cutKeepsGraphemeClustersWhole() {
        let family = "👨\u{200D}👩\u{200D}👧"
        #expect(StyledLine([StyledSpan("ab\(family)xyz", .plain)]).cut(to: 5).plainText == "ab…")
        let accents = "e\u{301}e\u{301}e\u{301}e\u{301}"
        #expect(StyledLine([StyledSpan(accents, .plain)]).cut(to: 3).plainText == "e\u{301}e\u{301}…")
        // Flags are never split into lone regional indicators, whatever width the locale gives them.
        let flags = StyledLine([StyledSpan("🇫🇷🇩🇪🇮🇹", .plain)]).cut(to: 5).plainText
        #expect(flags.hasSuffix("…"))
        #expect(CLIText.displayWidth(flags) <= 5)
        #expect(flags.dropLast().allSatisfy { ["🇫🇷", "🇩🇪", "🇮🇹"].contains($0) })
    }

    @Test func wideTitleIsCutByDisplayWidth() {
        let cut = StyledLine([StyledSpan("日本語のタイトル", .plain)]).cut(to: 9)
        #expect(cut.plainText == "日本語の…")
        #expect(CLIText.displayWidth(cut.plainText) == 9)
        #expect(StyledLine([StyledSpan("日本語のタイトル", .plain)]).cut(to: 16).plainText == "日本語のタイトル")
        for width in 1...16 {
            #expect(CLIText.displayWidth(StyledLine([StyledSpan("ab", .dim), StyledSpan("日本語のタイトル", .plain)]).cut(to: width).plainText) <= width)
        }
    }

    @Test func trimmingTrailingSpacesDropsSpansOfOnlySpaces() {
        let line = StyledLine([StyledSpan("a b ", .plain), StyledSpan("dev  ", .account(0)), StyledSpan("   ", .dim)])
        #expect(line.trimmingTrailingSpaces() == StyledLine([StyledSpan("a b ", .plain), StyledSpan("dev", .account(0))]))
        #expect(StyledLine("   ").trimmingTrailingSpaces() == StyledLine(spans: []))
        #expect(StyledLine(" x").trimmingTrailingSpaces() == StyledLine(" x"))
    }
}
