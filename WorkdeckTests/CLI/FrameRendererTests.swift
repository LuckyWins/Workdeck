import Foundation
import Testing
@testable import Workdeck

struct FrameRendererTests {
    private func lines(_ texts: [String]) -> [StyledLine] {
        texts.map { StyledLine($0) }
    }

    private func repeated(_ character: Character, _ count: Int) -> String {
        String(repeating: character, count: count)
    }

    @Test func firstDrawWritesLinesAndLeavesCursorAtLastLine() {
        var renderer = FrameRenderer()
        #expect(renderer.draw(lines(["a", "b"]), width: 80, mode: .none) == "\u{1B}[2Ka\r\n\u{1B}[2Kb\r")
    }

    @Test func redrawRewritesOnlyChangedLines() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a", "b", "c"]), width: 80, mode: .none)
        let output = renderer.draw(lines(["a", "x", "c"]), width: 80, mode: .none)
        #expect(output == "\u{1B}[2A\r\u{1B}[1B\u{1B}[2Kx\u{1B}[1B\r")
        #expect(!output.contains("c"))
        #expect(!output.contains("\n"))
    }

    @Test func consecutiveChangedLinesStartAtTheLeftEdge() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a", "b", "c"]), width: 80, mode: .none)
        #expect(renderer.draw(lines(["a", "x", "y"]), width: 80, mode: .none)
            == "\u{1B}[2A\r\u{1B}[1B\u{1B}[2Kx\u{1B}[1B\r\u{1B}[2Ky\r")
    }

    @Test func unchangedFrameWritesNothing() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a", "b"]), width: 80, mode: .ansi256)
        #expect(renderer.draw(lines(["a", "b"]), width: 80, mode: .ansi256) == "")
    }

    @Test func styleChangeAloneRewritesTheLine() {
        var renderer = FrameRenderer()
        _ = renderer.draw([StyledLine("a", .plain), StyledLine("b", .plain)], width: 80, mode: .ansi256)
        #expect(renderer.draw([StyledLine("a", .plain), StyledLine("b", .selected)], width: 80, mode: .ansi256)
            == "\u{1B}[1A\r\u{1B}[1B\u{1B}[2K\u{1B}[1;38;5;173mb\u{1B}[0m\r")
    }

    @Test func shorterFrameClearsTheRest() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a", "b", "c"]), width: 80, mode: .none)
        let output = renderer.draw(lines(["a"]), width: 80, mode: .none)
        #expect(output == "\u{1B}[2A\r\u{1B}[2Ka\u{1B}[J\r")
        // The cursor is on the only line now.
        #expect(renderer.draw(lines(["z"]), width: 80, mode: .none) == "\r\u{1B}[2Kz\r")
    }

    @Test func longerFrameAddsLinesBelow() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a"]), width: 80, mode: .none)
        #expect(renderer.draw(lines(["a", "b"]), width: 80, mode: .none) == "\r\u{1B}[2Ka\r\n\u{1B}[2Kb\u{1B}[J\r")
    }

    @Test func eraseClearsTheFrame() {
        var renderer = FrameRenderer()
        #expect(renderer.erase(width: 80) == "")
        _ = renderer.draw(lines(["a", "b", "c"]), width: 80, mode: .none)
        #expect(renderer.erase(width: 80) == "\u{1B}[2A\r\u{1B}[J")
        #expect(renderer.erase(width: 80) == "")
        // After an erase, the next frame is drawn where the old one began.
        #expect(renderer.draw(lines(["d"]), width: 80, mode: .none) == "\u{1B}[2Kd\r")
    }

    @Test func eraseAfterANarrowingResizeStartsAtTheRewrappedTop() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines([repeated("a", 70), repeated("b", 70), "hint"]), width: 80, mode: .none)
        // At 40 columns each 70-column line takes 2 rows.
        #expect(renderer.erase(width: 40) == "\u{1B}[4A\r\u{1B}[J")
    }

    @Test func emptyFrameErases() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a", "b"]), width: 80, mode: .none)
        #expect(renderer.draw([], width: 80, mode: .none) == "\u{1B}[1A\r\u{1B}[J")
    }

    @Test func linesAreCutBelowTheWidth() {
        var renderer = FrameRenderer()
        #expect(renderer.draw(lines(["abcdefgh", "abcd", "日本語"]), width: 5, mode: .none)
            == "\u{1B}[2Kabc…\r\n\u{1B}[2Kabcd\r\n\u{1B}[2K日…\r")
    }

    @Test func narrowerTerminalRedrawsFromTheRewrappedTop() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["123456789", "12", "123456"]), width: 20, mode: .none)
        // At 5 columns the lines above the last wrap into 2 and 1 rows; the cursor is at the last line's start.
        #expect(renderer.draw(lines(["a", "b"]), width: 5, mode: .none) == "\u{1B}[3A\r\u{1B}[2Ka\r\n\u{1B}[2Kb\u{1B}[J\r")
    }

    @Test func narrowerTerminalAfterARewrittenLineAboveTheLast() {
        // A session row above an unchanged hint line is rewritten, as the spinner does; the cursor still ends at the
        // last line's start, not at the rewritten line's end column.
        var renderer = FrameRenderer()
        _ = renderer.draw(lines([repeated("a", 70), repeated("b", 70), repeated("h", 20)]), width: 80, mode: .none)
        let diff = renderer.draw(lines([repeated("a", 70), repeated("c", 70), repeated("h", 20)]), width: 80, mode: .none)
        #expect(diff == "\u{1B}[2A\r\u{1B}[1B\u{1B}[2K\(repeated("c", 70))\u{1B}[1B\r")
        #expect(renderer.draw(lines(["x", "y"]), width: 40, mode: .none) == "\u{1B}[4A\r\u{1B}[2Kx\r\n\u{1B}[2Ky\u{1B}[J\r")
    }

    @Test func widerTerminalRedrawsEveryLine() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a", "b"]), width: 20, mode: .none)
        #expect(renderer.draw(lines(["a", "b"]), width: 40, mode: .none) == "\u{1B}[1A\r\u{1B}[2Ka\r\n\u{1B}[2Kb\u{1B}[J\r")
    }

    @Test func trailingSpacesAreNotWrittenNorCountedWhenTheTerminalNarrows() {
        var renderer = FrameRenderer()
        // 30 columns of text padded to 70: only the text is written, and at 40 columns it still takes one row.
        #expect(renderer.draw(lines([repeated("a", 30) + repeated(" ", 40), "hint"]), width: 80, mode: .none)
            == "\u{1B}[2K\(repeated("a", 30))\r\n\u{1B}[2Khint\r")
        #expect(renderer.erase(width: 40) == "\u{1B}[1A\r\u{1B}[J")
    }

    @Test func paddingIsNotCutAsIfItWereText() {
        var renderer = FrameRenderer()
        #expect(renderer.draw(lines(["abc" + repeated(" ", 10)]), width: 5, mode: .none) == "\u{1B}[2Kabc\r")
    }

    @Test func aWideCharacterThatDoesNotFitStartsTheNextRow() {
        var renderer = FrameRenderer()
        // 9 + 5 × 2 + 1 = 20 columns: at 10 columns `日` cannot take the 10th, so the rows are 9, 10 and 1 wide.
        _ = renderer.draw(lines([repeated("a", 9) + repeated("日", 5) + "a", "hint"]), width: 80, mode: .none)
        #expect(renderer.erase(width: 10) == "\u{1B}[3A\r\u{1B}[J")
    }

    @Test func aLineAsWideAsTheTerminalTakesOneRow() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines([repeated("a", 40), "hint"]), width: 80, mode: .none)
        #expect(renderer.erase(width: 40) == "\u{1B}[1A\r\u{1B}[J")
    }
}
