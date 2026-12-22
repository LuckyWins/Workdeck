import Foundation
import Testing
@testable import Workdeck

private typealias Screens = ChatScreenFixtures

struct UsageLimitLineTests {
    private let line = "Usage limit reached · limit resets 3:45pm"

    /// The screen of a chat that waits at its limit: `line` above the empty box.
    private func screen(_ line: String) -> [String] {
        Screens.claudeBox("❯" + Screens.nbsp, above: Screens.history + [line, ""])
    }

    @Test func theLineIsFoundUnderColorsAndNotInAReplyAbove() {
        #expect(UsageLimitLine.isShown(in: screen(line)))
        #expect(UsageLimitLine.isShown(in: screen("\u{1B}[38;5;220mUsage \u{1B}[1mlimit\u{1B}[22m reached\u{1B}[39m\u{1B}[2m · limit resets 3:45pm\u{1B}[0m")))
        #expect(UsageLimitLine.isShown(in: screen("  " + Screens.gray(line))))
        #expect(UsageLimitLine.isShown(in: Screens.limitReached))

        // A reply further up that quotes the line, more than the last lines away.
        let reply = ["⏺ It shows this line:", "", "  " + line, "", "  Then it waits.", "  The reset comes later.", "  Nothing is lost."]
        #expect(!UsageLimitLine.isShown(in: Screens.claudeBox("❯" + Screens.nbsp, above: Screens.history + reply)))
        // Near the end, but said in a sentence, asked for, or typed in the box.
        #expect(!UsageLimitLine.isShown(in: screen("⏺ " + line)))
        #expect(!UsageLimitLine.isShown(in: screen("  The line says: " + line)))
        #expect(!UsageLimitLine.isShown(in: Screens.claudeBox("❯" + Screens.nbsp + line)))
        #expect(!UsageLimitLine.isShown(in: screen("usage limit reached")))
    }

    @Test func theLastEightLinesThatAreNotBlankCount() {
        let after = (1...7).map { "line \($0)" }
        #expect(UsageLimitLine.isShown(in: [line] + after))
        #expect(!UsageLimitLine.isShown(in: [line] + after + ["line 8"]))
        // Blank lines, colored ones too, do not count.
        #expect(UsageLimitLine.isShown(in: [line] + after.flatMap { [$0, "", "   ", "\u{1B}[2m\u{1B}[0m", Screens.nbsp] }))
        #expect(!UsageLimitLine.isShown(in: []))
        #expect(!UsageLimitLine.isShown(in: Screens.empty))
        #expect(!UsageLimitLine.isShown(in: Screens.working("✻ Pondering…")))
    }
}
