import Foundation
import Testing
@testable import Workdeck

struct CLITextTests {
    @Test func sanitizedDropsControlCharacters() {
        #expect(CLIText.sanitized("Fix\u{1B}]0;pwned\u{07} bug\nnow\u{9B}2J") == "Fix]0;pwned bug now2J")
    }

    @Test func widthCountsWideCharacters() {
        #expect(CLIText.displayWidth("日本") == 4)
        #expect(CLIText.displayWidth("é") == 1)
    }

    @Test func truncatedFitsTheWidth() {
        #expect(CLIText.truncated("Migrate auth tokens", to: 10) == "Migrate a…")
    }

    @Test func sanitizedDropsDeleteAndC1() {
        #expect(CLIText.sanitized("a\u{7F}b\u{80}c") == "abc")
    }

    @Test func sanitizedDropsBidirectionalControlsAndBreaksLines() {
        #expect(CLIText.sanitized("a\u{202E}b\u{2066}c\u{200F}d\u{061C}e") == "abcde")
        #expect(CLIText.sanitized("a\u{2028}b\u{2029}c") == "a b c")
    }

    @Test func truncatedNeverExceedsTheWidthOfWideText() {
        for width in 1...9 {
            #expect(CLIText.displayWidth(CLIText.truncated("日本語のタイトル", to: width)) <= width)
        }
    }

    @Test func truncatedKeepsACombiningMarkWithItsBase() {
        let text = "e\u{301}e\u{301}e\u{301}e\u{301}e\u{301}"
        let cut = CLIText.truncated(text, to: 4)
        #expect(cut == "e\u{301}e\u{301}e\u{301}…")
        #expect(CLIText.displayWidth(cut) == 4)
    }

    @Test func paddedUsesDisplayWidth() {
        #expect(CLIText.padded("日本", to: 6) == "日本  ")
    }

    @Test func ages() {
        #expect(CLIText.age(30) == "now")
        #expect(CLIText.age(12 * 60) == "12m")
        #expect(CLIText.age(3 * 3600) == "3h")
        #expect(CLIText.age(6 * 86400) == "6d")
    }
}
