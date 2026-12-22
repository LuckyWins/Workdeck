import Foundation
import Testing
@testable import Workdeck

private typealias Screens = ChatScreenFixtures

struct UsageLimitLineTests {
    private static let line = "Usage limit reached · set to continue automatically at 3:45pm"
    private let line = Self.line

    /// The screen of a chat with `lines` above its empty box.
    private func screen(_ lines: String...) -> [String] {
        Screens.claudeBox("❯" + Screens.nbsp, above: Screens.history + lines + [""])
    }

    /// Claude Code's menu at a limit, its rows as given.
    private func menu(_ rows: String...) -> [String] {
        Screens.history + [Screens.rule, " What do you want to do?", ""] + rows + ["", " Enter to confirm · Esc to cancel"] + Screens.padding
    }

    // MARK: The line

    /// As Claude Code 2.1.354's own texts and its docs have it.
    @Test(arguments: [
        "Usage limit reached · set to continue automatically at 3:45pm",
        "Usage limit reached · set to continue automatically shortly",
        "Usage limit reached again · set to continue automatically when the limit resets",
        "Usage limit reached · limit resets 3:45pm",
    ])
    func everyWordingIsFound(text: String) {
        #expect(UsageLimitLine.isShown(in: screen(text)))
        #expect(UsageLimitLine.isShown(in: screen("  " + text)))
        #expect(!UsageLimitLine.isShown(in: screen("⏺ " + text)))
    }

    @Test(arguments: ["⎿  ", "  ⎿  ", "✻ ", "· ", "  ✻ ", "⚠ ", "│ ", "⚠️  ", "* "])
    func aMarkMayStandBeforeTheLine(mark: String) {
        #expect(UsageLimitLine.isShown(in: screen(mark + line)), "\(mark)")
        // Also right under a reply, with a sign Claude Code draws before a line of its own.
        #expect(UsageLimitLine.isShown(in: screen("⏺ I'll run the tests.", "", "✻ " + line)))
        #expect(UsageLimitLine.isShown(in: screen("⏺ I'll run the tests.", "  ⎿  " + line)))
    }

    @Test func theLineIsFoundUnderColorsAndNotInAReplyAbove() {
        #expect(UsageLimitLine.isShown(in: screen("\u{1B}[38;5;220mUsage \u{1B}[1mlimit\u{1B}[22m reached\u{1B}[39m\u{1B}[2m · limit resets 3:45pm\u{1B}[0m")))
        #expect(UsageLimitLine.isShown(in: screen("\u{1B}[38;5;174m✻\u{1B}[39m " + Screens.gray(line))))
        #expect(UsageLimitLine.isShown(in: Screens.limitReached))
        // Among the lines under the box.
        #expect(UsageLimitLine.isShown(in: Screens.claudeBox("❯" + Screens.nbsp, footer: ["  " + line])))

        // A line further up, more than the last lines away.
        #expect(!UsageLimitLine.isShown(in: screen(line, "one", "two", "three")))
        // Said in a sentence, or in other letters.
        #expect(!UsageLimitLine.isShown(in: screen("The line says: " + line)))
        #expect(!UsageLimitLine.isShown(in: screen("usage limit reached")))
    }

    // MARK: The menu

    @Test(arguments: ["at 3:45pm", "shortly", "when the limit resets"])
    func theMenusRowIsFound(when: String) {
        let wait = "1. Wait here, then continue automatically " + when
        #expect(UsageLimitLine.isShown(in: menu(" ❯ " + wait, "   2. Stop")))
        #expect(UsageLimitLine.isShown(in: menu("  \u{1B}[38;5;153m❯ \u{1B}[38;5;248m1. \u{1B}[38;5;153mWait here, then continue automatically \(when)\u{1B}[39m", "    2. Stop")))
        // Another row picked, the numbers another way round.
        #expect(UsageLimitLine.isShown(in: menu("   " + wait, " ❯ 2. Stop")))
        #expect(UsageLimitLine.isShown(in: menu(" ❯ 1. Stop", "   2. Wait here, then continue automatically " + when)))
        // Not a row of a menu.
        #expect(!UsageLimitLine.isShown(in: screen("Wait here, then continue automatically " + when)))
        #expect(!UsageLimitLine.isShown(in: screen("❯ Wait here, then continue automatically " + when)))
        #expect(!UsageLimitLine.isShown(in: screen("⏺ " + wait)))
        #expect(!UsageLimitLine.isShown(in: menu(" ❯ 1. Yes", "   2. No")))
    }

    // MARK: The same words in a chat

    @Test func anAgentsReplyThatSaysTheWordsIsNoSign() {
        #expect(!UsageLimitLine.isShown(in: screen("⏺ " + line)))
        // Wrapped lines, a paragraph, a list, a quote, a table and numbered rows of it.
        for said in ["  " + line, "  - " + line, "  • " + line, "  \"" + line, "  `" + line, "    " + line, "  │ " + line,
                     "  1. Wait here, then continue automatically at 3:45pm", "  ❯ 1. Wait here, then continue automatically shortly"] {
            #expect(!UsageLimitLine.isShown(in: screen("⏺ Claude Code then shows", said)), "\(said)")
            #expect(!UsageLimitLine.isShown(in: screen("⏺ Claude Code then shows this:", "", said)), "\(said)")
            #expect(!UsageLimitLine.isShown(in: screen("⏺ It stops.", "", "  Then it shows", "  this:", said, "  and waits.")), "\(said)")
        }
        // A reply that begins above the screen.
        let long = (1...20).map { "  line \($0) of a long reply" }
        #expect(!UsageLimitLine.isShown(in: Screens.claudeBox("❯" + Screens.nbsp, above: long + ["  " + line, ""])))
        // A reply before the line does not hide it.
        #expect(UsageLimitLine.isShown(in: screen("⏺ Claude Code then waits.", "", line)))
    }

    @Test func aPromptThatSaysTheWordsIsNoSign() {
        for mark in ["❯ ", "> ", "❯" + Screens.nbsp] {
            #expect(!UsageLimitLine.isShown(in: screen(mark + line)))
            #expect(!UsageLimitLine.isShown(in: screen(mark + "What does this mean:", "  " + line)))
            // Typed in the box, in its first line or a later one.
            #expect(!UsageLimitLine.isShown(in: Screens.claudeBox(mark + line)))
            #expect(!UsageLimitLine.isShown(in: Screens.history + [Screens.rule, mark + "What is", "  " + line, Screens.rule] + Screens.claudeFooter))
        }
    }

    // MARK: Where it is looked for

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
