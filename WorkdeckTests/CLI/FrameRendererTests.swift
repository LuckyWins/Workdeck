import Foundation
import Testing
@testable import Workdeck

struct FrameRendererTests {
    private func lines(_ texts: [String]) -> [Line] {
        texts.map { Line($0) }
    }

    @Test func firstDrawWritesLinesAndLeavesCursorAtLastLine() {
        var renderer = FrameRenderer()
        #expect(renderer.draw(lines(["a", "b"]), width: 80, mode: .none) == "\u{1B}[2Ka\r\n\u{1B}[2Kb")
    }

    @Test func redrawRewritesOnlyChangedLines() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a", "b", "c"]), width: 80, mode: .none)
        let output = renderer.draw(lines(["a", "x", "c"]), width: 80, mode: .none)
        #expect(output == "\u{1B}[2A\r\u{1B}[1B\u{1B}[2Kx\u{1B}[1B")
        #expect(!output.contains("c"))
        #expect(!output.contains("\n"))
    }

    @Test func consecutiveChangedLinesStartAtTheLeftEdge() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a", "b", "c"]), width: 80, mode: .none)
        #expect(renderer.draw(lines(["a", "x", "y"]), width: 80, mode: .none)
            == "\u{1B}[2A\r\u{1B}[1B\u{1B}[2Kx\u{1B}[1B\r\u{1B}[2Ky")
    }

    @Test func unchangedFrameWritesNothing() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a", "b"]), width: 80, mode: .ansi256)
        #expect(renderer.draw(lines(["a", "b"]), width: 80, mode: .ansi256) == "")
    }

    @Test func styleChangeAloneRewritesTheLine() {
        var renderer = FrameRenderer()
        _ = renderer.draw([Line("a", .plain), Line("b", .plain)], width: 80, mode: .ansi256)
        #expect(renderer.draw([Line("a", .plain), Line("b", .selected)], width: 80, mode: .ansi256)
            == "\u{1B}[1A\r\u{1B}[1B\u{1B}[2K\u{1B}[1;38;5;173mb\u{1B}[0m")
    }

    @Test func shorterFrameClearsTheRest() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a", "b", "c"]), width: 80, mode: .none)
        let output = renderer.draw(lines(["a"]), width: 80, mode: .none)
        #expect(output == "\u{1B}[2A\r\u{1B}[2Ka\u{1B}[J")
        #expect(output.hasSuffix("\u{1B}[J"))
        // The cursor is on the only line now.
        #expect(renderer.draw(lines(["z"]), width: 80, mode: .none) == "\r\u{1B}[2Kz")
    }

    @Test func longerFrameAddsLinesBelow() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a"]), width: 80, mode: .none)
        #expect(renderer.draw(lines(["a", "b"]), width: 80, mode: .none) == "\r\u{1B}[2Ka\r\n\u{1B}[2Kb\u{1B}[J")
    }

    @Test func eraseClearsTheFrame() {
        var renderer = FrameRenderer()
        #expect(renderer.erase() == "")
        _ = renderer.draw(lines(["a", "b", "c"]), width: 80, mode: .none)
        #expect(renderer.erase() == "\u{1B}[2A\r\u{1B}[J")
        #expect(renderer.erase() == "")
        // After an erase, the next frame is drawn where the old one began.
        #expect(renderer.draw(lines(["d"]), width: 80, mode: .none) == "\u{1B}[2Kd")
    }

    @Test func emptyFrameErases() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a", "b"]), width: 80, mode: .none)
        #expect(renderer.draw([], width: 80, mode: .none) == "\u{1B}[1A\r\u{1B}[J")
    }

    @Test func linesAreCutBelowTheWidth() {
        var renderer = FrameRenderer()
        #expect(renderer.draw(lines(["abcdefgh", "abcd", "日本語"]), width: 5, mode: .none)
            == "\u{1B}[2Kabc…\r\n\u{1B}[2Kabcd\r\n\u{1B}[2K日…")
    }

    @Test func narrowerTerminalRedrawsFromTheRewrappedTop() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["123456789", "12", "123456"]), width: 20, mode: .none)
        // At 5 columns the terminal wraps the lines into 2, 1 and 2 rows; the cursor follows the last line's end.
        #expect(renderer.draw(lines(["a", "b"]), width: 5, mode: .none) == "\u{1B}[4A\r\u{1B}[2Ka\r\n\u{1B}[2Kb\u{1B}[J")
    }

    @Test func widerTerminalRedrawsEveryLine() {
        var renderer = FrameRenderer()
        _ = renderer.draw(lines(["a", "b"]), width: 20, mode: .none)
        #expect(renderer.draw(lines(["a", "b"]), width: 40, mode: .none) == "\u{1B}[1A\r\u{1B}[2Ka\r\n\u{1B}[2Kb\u{1B}[J")
    }
}
