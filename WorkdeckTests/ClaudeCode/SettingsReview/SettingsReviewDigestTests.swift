import Foundation
import Testing
@testable import Workdeck

struct SettingsReviewDigestTests {
    private func change(
        account: String = "main",
        path: String = "/tmp/main/settings.json",
        original: Data? = Data("{}".utf8),
        after: String = "{\n  \"x\" : 1\n}"
    ) -> SettingsChange {
        SettingsChange(account: account, url: URL(filePath: path), original: original, before: "{\n}", after: after, isReformatted: false)
    }

    @Test func theSameChangesGiveTheSameDigest() {
        let shown = [change(), change(account: "work", path: "/tmp/work/settings.json")]
        let planned = [change(), change(account: "work", path: "/tmp/work/settings.json")]
        #expect(SettingsReviewDigest.digest(shown) == SettingsReviewDigest.digest(planned))
    }

    @Test func anyFieldChangesTheDigest() {
        let base = SettingsReviewDigest.digest([change()])
        #expect(SettingsReviewDigest.digest([change(account: "work")]) != base)
        #expect(SettingsReviewDigest.digest([change(path: "/tmp/work/settings.json")]) != base)
        #expect(SettingsReviewDigest.digest([change(original: Data("{ }".utf8))]) != base)
        #expect(SettingsReviewDigest.digest([change(original: nil)]) != base)
        #expect(SettingsReviewDigest.digest([change(after: "{\n  \"x\" : 2\n}")]) != base)
    }

    @Test func theOrderCounts() {
        let main = change()
        let work = change(account: "work", path: "/tmp/work/settings.json")
        #expect(SettingsReviewDigest.digest([main, work]) != SettingsReviewDigest.digest([work, main]))
    }

    @Test func fieldsAreKeptApart() {
        // Without each field's length these two would hash the same bytes.
        let one = change(original: Data("ab".utf8), after: "c")
        let other = change(original: Data("a".utf8), after: "bc")
        #expect(SettingsReviewDigest.digest([one]) != SettingsReviewDigest.digest([other]))
    }

    @Test func knownVectors() {
        // SHA-256 over each field as an 8-byte big-endian length, then its bytes.
        #expect(SettingsReviewDigest.digest([change()]) == "a890d9661478161869132d39cee67c850f94004f54b4282c0a47d9a9b644da02")
        // A file that does not exist yet has empty original bytes.
        #expect(SettingsReviewDigest.digest([change(original: nil)]) == "3ed2e37bd9742239135bd7678ab7f9f8d819319618500cdf860c318313a26bdd")
        #expect(SettingsReviewDigest.digest([]) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }
}
