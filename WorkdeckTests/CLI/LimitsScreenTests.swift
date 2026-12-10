import Foundation
import Testing
@testable import Workdeck

struct LimitsScreenTests {
    private typealias F = InteractiveFixtures

    private func limitsState(_ data: InteractiveData = F.data()) -> InteractiveState {
        var state = F.state(data)
        state.stack.append(.limits)
        state.selection = 0
        return state
    }

    private func screen(_ state: InteractiveState, width: Int = 80, height: Int = 40) -> [StyledLine] {
        InteractiveModel.lines(state, width: width, height: height, now: fixedNow)
    }

    /// Spec §5.7: part 1's text under the header, then the legend.
    @Test func limitsMatchTheSpecMock() {
        let lines = LimitsScreen.lines(limitsState(), width: 80, height: 40, now: fixedNow, calendar: F.utc).map(\.plainText)
        let expected = CLILimits.lines(F.limits(), now: fixedNow, calendar: F.utc).map { $0.isEmpty ? "" : " " + $0 }
            // The interactive view names Codex `codex` (spec 5.1/5.7); the plain command keeps `Codex`.
            .map { $0.replacingOccurrences(of: " Codex", with: " codex") }
        #expect(lines == [" Limits", ""] + expected + ["", " ■ under 80%   ■ 80–95%   ■ 95% and over      esc back"])
        #expect(lines.contains(" main                                       updated 2m ago"))
        #expect(lines.contains("   5h    ██████████░░░░░░  62%   resets in 1h 20m"))
        #expect(lines.contains { $0.hasPrefix("   week  ██░░░░░░░░░░░░░░  15%   resets Mon") })
    }

    @Test func colorsFollowTheLevelsAndAccounts() throws {
        var data = F.data(limits: F.limits(mainFiveHour: 97, workFiveHour: 85))
        data.thresholds = [80, 95]
        let lines = screen(limitsState(data))
        let main = try #require(lines.first { $0.plainText.hasPrefix(" main") })
        #expect(main.role(of: "main") == .account(0))
        #expect(main.role(of: "updated 2m ago") == .dim)
        let five = try #require(lines.line(containing: "5h    █"))
        #expect(five.role(of: "97%") == .level(.critical))
        #expect(five.spans.contains { $0.role == .level(.critical) && $0.text.allSatisfy { $0 == "█" } })
        #expect(try #require(lines.line(containing: " 85%")).spans.contains { $0.role == .emptyBar })
        #expect(five.spans.last?.role == .dim)
        let work = try #require(lines.first { $0.plainText.hasPrefix(" work") })
        #expect(work.role(of: "work") == .account(1))
        #expect(try #require(lines.line(containing: " 85%")).role(of: "85%") == .level(.warning))
        #expect(try #require(lines.first { $0.plainText.hasPrefix(" codex") }).role(of: "codex") == .codex)
        let week = try #require(lines.line(containing: "  15%"))
        #expect(week.role(of: "15%") == .level(.normal))
    }

    @Test func codexShowsOnlyItsReportedKinds() {
        let text = screen(limitsState()).map(\.plainText)
        let codex = text.drop { !$0.hasPrefix(" codex") }
        #expect(codex.count >= 2)
        #expect(!codex.dropFirst().first!.contains("5h"))
    }

    @Test func legendUsesTheSettingsThresholdsInLevelColors() throws {
        var data = F.data()
        data.thresholds = [70, 90]
        let legend = try #require(screen(limitsState(data)).last)
        #expect(legend.plainText == " ■ under 70%   ■ 70–90%   ■ 90% and over      esc back")
        let squares = legend.spans.filter { $0.text == "■" }.map(\.role)
        #expect(squares == [.level(.normal), .level(.warning), .level(.critical)])
    }

    @Test func noDataAndNotStartedWindows() {
        let blocks = [
            CLILimitsBlock(name: "main", age: nil, windows: nil),
            CLILimitsBlock(name: "work", age: 60, windows: []),
        ]
        let lines = screen(limitsState(F.data(limits: blocks))).map(\.plainText)
        #expect(lines.contains("   no data yet"))
        #expect(lines.contains("   5h    starts with your next message"))
    }

    @Test func scrollsWhenTallerThanTheTerminal() {
        var state = limitsState()
        state.viewHeight = 8
        let top = screen(state, height: 8).map(\.plainText)
        #expect(top.count == 7)
        #expect(top[2] == " main                                       updated 2m ago")
        for _ in 0..<3 { _ = InteractiveModel.handle(.down, &state, now: fixedNow) }
        let scrolled = screen(state, height: 8).map(\.plainText)
        #expect(scrolled[2] != top[2])
        #expect(scrolled.last == top.last)
        #expect(scrolled.count == 7)
    }

    @Test func escapeGoesBackAndSlashOpensTheMenu() {
        var state = limitsState()
        _ = InteractiveModel.handle(.character("/"), &state, now: fixedNow)
        #expect(state.commandMenu == "")
        _ = InteractiveModel.handle(.escape, &state, now: fixedNow)
        _ = InteractiveModel.handle(.escape, &state, now: fixedNow)
        #expect(state.screen == .home)
    }

    @Test func pageKeysScrollLimitsAndHelpByAPage() {
        var state = limitsState()
        state.viewHeight = 8
        let page = ScreenParts.visibleRows(height: 8, state: state)
        #expect(page == 3)
        _ = InteractiveModel.handle(.pageDown, &state, now: fixedNow)
        #expect(state.selection == page)
        _ = InteractiveModel.handle(.pageDown, &state, now: fixedNow)
        _ = InteractiveModel.handle(.pageDown, &state, now: fixedNow)
        // Ten rows, three shown: the last page starts at row 7.
        #expect(state.selection == 7)
        _ = InteractiveModel.handle(.pageUp, &state, now: fixedNow)
        #expect(state.selection == 4)

        _ = InteractiveModel.runCommand("help", &state)
        _ = InteractiveModel.handle(.pageDown, &state, now: fixedNow)
        #expect(state.selection == page)
        #expect(screen(state, height: 8).map(\.plainText)[2] == HelpScreen.rows()[page].plainText)
    }

    /// A message line takes a row of the body, and the scroll stops one row later for it.
    @Test func messageCountsInTheVisibleRows() {
        var state = limitsState()
        state.viewHeight = 8
        #expect(ScreenParts.visibleRows(height: 8, state: state) == 3)
        state.message = StyledLine("Something.", .error)
        #expect(ScreenParts.visibleRows(height: 8, state: state) == 2)
        #expect(InteractiveModel.itemKeys(state).count == 9)
        #expect(screen(state, height: 8).count == 7)
    }

    /// ↓ stops at the last row, so the first ↑ after reaching the end moves the view.
    @Test func scrollStopsAtTheLastRow() {
        var state = limitsState()
        state.viewHeight = 8
        for _ in 0..<30 { _ = InteractiveModel.handle(.down, &state, now: fixedNow) }
        let bottom = screen(state, height: 8).map(\.plainText)
        #expect(bottom.contains { $0.hasPrefix("   week  ██░░░░░░░░░░░░░░  15%   resets") })
        _ = InteractiveModel.handle(.up, &state, now: fixedNow)
        #expect(screen(state, height: 8).map(\.plainText) != bottom)
    }
}
