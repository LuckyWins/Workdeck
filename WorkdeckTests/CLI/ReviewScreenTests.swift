import Foundation
import Testing
@testable import Workdeck

/// Made-up reviews: masked blocks, as the app sends them.
enum ReviewFixtures {
    static func review(kind: LinkReviewKind = .statusLine, action: SettingsReviewAction = .connect,
                       changed: Bool = false, files: [LinkReviewFile]? = nil,
                       explanation: String? = "Your own status line keeps running: Workdeck chains it.") -> LinkReview {
        LinkReview(
            kind: kind, action: action,
            files: files ?? [
                LinkReviewFile(account: "main", path: "~/.claude/settings.json", blocks: [
                    .lines([DiffLine(kind: .context, text: "  \"model\": \"opus\","),
                            DiffLine(kind: .removed, text: "  \"old\": 1,"),
                            DiffLine(kind: .added, text: "  \"statusLine\": {}")]),
                    .unchanged(3),
                ], reformatted: false),
                LinkReviewFile(account: "dev", path: "~/.claude-dev/settings.json", blocks: [
                    .lines([DiffLine(kind: .added, text: "{")]), .unchanged(1),
                ], reformatted: true),
            ],
            explanation: explanation, digest: "abc", changedSinceShown: changed)
    }

    /// Enough lines to scroll.
    static func long() -> LinkReview {
        let lines = (0..<60).map { DiffLine(kind: .added, text: "  \"key\($0)\": \($0),") }
        return review(files: [LinkReviewFile(account: "main", path: "~/.claude/settings.json",
                                             blocks: [.lines(lines)], reformatted: false)])
    }
}

struct ReviewScreenTests {
    private typealias F = InteractiveFixtures

    private func text(_ review: LinkReview, width: Int = 80, height: Int = 60) -> [String] {
        var state = F.settingsState()
        InteractiveModel.push(.review(review), &state)
        return InteractiveModel.lines(state, width: width, height: height, now: fixedNow).map(\.plainText)
    }

    @Test func onePartPerFileMainFirst() {
        let lines = text(ReviewFixtures.review())
        let main = lines.firstIndex(of: " main · ~/.claude/settings.json")
        let dev = lines.firstIndex(of: " dev · ~/.claude-dev/settings.json")
        #expect(main != nil && dev != nil && main! < dev!)
    }

    @Test func prefixesAndFoldedRuns() {
        let lines = text(ReviewFixtures.review())
        #expect(lines.contains("     \"model\": \"opus\","))
        #expect(lines.contains(" -   \"old\": 1,"))
        #expect(lines.contains(" +   \"statusLine\": {}"))
        #expect(lines.contains("     ⋯ 3 unchanged lines"))
        #expect(lines.contains("     ⋯ 1 unchanged line"))
    }

    @Test func colorsOfAddedAndRemovedLines() {
        var state = F.settingsState()
        InteractiveModel.push(.review(ReviewFixtures.review()), &state)
        let lines = InteractiveModel.lines(state, width: 80, height: 60, now: fixedNow)
        let added = lines.first { $0.plainText.hasPrefix(" +   \"statusLine") }
        let removed = lines.first { $0.plainText.hasPrefix(" -   \"old") }
        #expect(added?.spans.last?.role == .level(.normal))
        #expect(removed?.spans.last?.role == .error)
    }

    @Test func noLineNumbers() {
        let lines = text(ReviewFixtures.review()).filter { $0.contains("\"") }
        for line in lines { #expect(!line.contains(where: \.isNumber) || line.contains("\"old\": 1")) }
        #expect(!lines.contains { $0.trimmingCharacters(in: .whitespaces).first?.isNumber == true })
    }

    @Test func perFileNotes() {
        let tooLarge = LinkReviewFile(account: "main", path: "~/.claude/settings.json", blocks: nil, reformatted: false)
        let lines = text(ReviewFixtures.review(files: [tooLarge]))
        #expect(lines.contains(" File too large to preview"))
        let reformatted = text(ReviewFixtures.review())
        let header = reformatted.firstIndex(of: " dev · ~/.claude-dev/settings.json")!
        #expect(reformatted[header + 1] == " Workdeck also sorts the keys and re-indents this file.")
    }

    @Test func theExplanationOnceAtTheEnd() {
        let lines = text(ReviewFixtures.review())
        let at = lines.indices.filter { lines[$0].contains("Your own status line keeps running") }
        #expect(at.count == 1)
        let last = lines.lastIndex { $0.contains("unchanged line") }!
        #expect(at[0] > last)
        #expect(!text(ReviewFixtures.review(explanation: nil)).contains { $0.contains("keeps running") })
    }

    @Test func titlesAndHints() {
        let expected: [(LinkReviewKind, SettingsReviewAction, String)] = [
            (.statusLine, .connect, "Connect the status line"), (.statusLine, .disconnect, "Disconnect the status line"),
            (.claudeHooks, .connect, "Connect session hooks"), (.claudeHooks, .disconnect, "Disconnect session hooks"),
            (.codexHooks, .connect, "Connect Codex session hooks"), (.codexHooks, .disconnect, "Disconnect Codex session hooks"),
        ]
        for (kind, action, title) in expected {
            let lines = text(ReviewFixtures.review(kind: kind, action: action))
            #expect(lines.first == " " + title)
            #expect(lines.contains(" ↑↓ scroll · ⏎ \(action == .connect ? "connect" : "disconnect") · esc cancel"))
            var state = F.settingsState()
            InteractiveModel.push(.confirmReview(ReviewFixtures.review(kind: kind, action: action)), &state)
            let box = InteractiveModel.lines(state, width: 80, height: 30, now: fixedNow).map(\.plainText)
            #expect(box.contains { $0.contains(title + "?") })
            #expect(box.contains { $0.contains("1. " + (action == .connect ? "Connect" : "Disconnect")) })
            #expect(box.contains { $0.contains("2. Cancel") })
        }
    }

    /// The lines from the third (after the title and a blank line) up to the next blank one, joined.
    private func topNote(_ lines: [String]) -> String {
        lines.dropFirst(2).prefix { !$0.isEmpty }.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
    }

    @Test func changedSinceShownOnTop() {
        #expect(topNote(text(ReviewFixtures.review(changed: true)))
            == "settings.json changed since this preview. Review the new changes.")
        let codex = ReviewFixtures.review(kind: .codexHooks, changed: true, files: [
            LinkReviewFile(account: "main", path: "~/.codex/hooks.json", blocks: [.unchanged(1)], reformatted: false)])
        #expect(topNote(text(codex)) == "hooks.json changed since this preview. Review the new changes.")
        #expect(topNote(text(ReviewFixtures.review(changed: true, files: [])))
            == "settings.json changed since this preview. Review the new changes.")
        #expect(topNote(text(ReviewFixtures.review())).hasPrefix("main"))
    }

    @Test func controlCharactersAreRemoved() {
        let file = LinkReviewFile(account: "ma\u{1B}in", path: "~/.claude/\u{07}settings.json",
                                  blocks: [.lines([DiffLine(kind: .added, text: "\u{1B}[31mred")])], reformatted: false)
        let lines = text(ReviewFixtures.review(files: [file], explanation: "A\u{1B}B"))
        #expect(lines.contains(" main · ~/.claude/settings.json"))
        #expect(lines.contains(" + [31mred"))
        #expect(lines.contains(" AB"))
    }

    @Test func scrollingStartsAtTheSelection() {
        var state = F.settingsState()
        InteractiveModel.push(.review(ReviewFixtures.long()), &state)
        state.selection = 5
        let lines = InteractiveModel.lines(state, width: 80, height: 12, now: fixedNow).map(\.plainText)
        #expect(lines.count <= 11)
        #expect(lines.first == " Connect the status line")
        #expect(lines.contains { $0.contains("\"key4\"") })
        #expect(!lines.contains { $0.contains("\"key3\"") })
    }

    /// On a narrow terminal the notes wrap to it: no line is cut, and the scroll limit counts the wrapped rows.
    @Test func notesWrapToANarrowTerminal() {
        let review = ReviewFixtures.review(changed: true)
        var state = F.settingsState()
        InteractiveModel.push(.review(review), &state)
        state.viewWidth = 40
        let lines = InteractiveModel.lines(state, width: 40, height: 80, now: fixedNow).map(\.plainText)
        #expect(lines.allSatisfy { CLIText.displayWidth($0) <= 39 })
        let joined = lines.joined(separator: " ").split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        for note in ["settings.json changed since this preview. Review the new changes.",
                     SettingsReviewText.reformatted, "Your own status line keeps running: Workdeck chains it."] {
            #expect(joined.contains(note))
        }
        state.viewHeight = 12
        let rows = ReviewScreen.rows(review, instances: state.data.instances, width: 40).count
        #expect(rows > ReviewScreen.rows(review, instances: state.data.instances, width: 80).count)
        for _ in 0..<40 { _ = InteractiveModel.handle(.down, &state, now: fixedNow) }
        #expect(state.selection == rows - ScreenParts.visibleRows(height: 12, state: state))
    }
}
