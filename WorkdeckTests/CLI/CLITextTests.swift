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

    @Test func ages() {
        #expect(CLIText.age(30) == "now")
        #expect(CLIText.age(12 * 60) == "12m")
        #expect(CLIText.age(3 * 3600) == "3h")
        #expect(CLIText.age(6 * 86400) == "6d")
    }
}
