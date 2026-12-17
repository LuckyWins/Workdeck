import Foundation
import Testing
@testable import Workdeck

struct CLILimitsTests {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// fixedNow is Monday 12:00 UTC; +2 days 21 h is Thursday 09:00.
    private var thursdayNine: Date { fixedNow.addingTimeInterval(2 * 86_400 + 21 * 3600) }

    @Test func blockShowsBarsPercentAndReset() {
        let lines = CLILimits.lines([CLILimitsBlock(name: "main", age: 120, windows: [
            UsageWindow(kind: .fiveHour, usedPercent: 62, resetsAt: fixedNow.addingTimeInterval(80 * 60)),
            UsageWindow(kind: .sevenDay, usedPercent: 41, resetsAt: thursdayNine),
        ])], now: fixedNow, calendar: utc)
        #expect(lines == [
            "main                                       updated 2m ago",
            "  5h    ██████████░░░░░░  62%   resets in 1h 20m",
            "  week  ███████░░░░░░░░░  41%   resets Thu 09:00",
        ])
    }

    @Test func endedWindowsStartWithNextMessage() {
        let lines = CLILimits.lines([CLILimitsBlock(name: "main", age: 0, windows: [
            UsageWindow(kind: .sevenDay, usedPercent: 41, resetsAt: thursdayNine),
        ])], now: fixedNow, calendar: utc)
        #expect(lines[1] == "  5h    starts with your next message")
        #expect(lines[2].hasPrefix("  week  "))
    }

    @Test func longNamesKeepASpaceBeforeUpdated() {
        let name = String(repeating: "n", count: 50)
        let lines = CLILimits.lines([CLILimitsBlock(name: name, age: 120, windows: [])], now: fixedNow, calendar: utc)
        #expect(lines[0] == name + " updated 2m ago")
    }

    @Test func accountWithoutDataSaysSo() {
        #expect(CLILimits.lines([CLILimitsBlock(name: "work", age: nil, windows: nil)], now: fixedNow) == ["work", "  no data yet"])
    }

    @Test func blocksAreSeparatedByABlankLine() {
        let lines = CLILimits.lines([
            CLILimitsBlock(name: "a", age: nil, windows: nil),
            CLILimitsBlock(name: "b", age: nil, windows: nil),
        ], now: fixedNow)
        #expect(lines == ["a", "  no data yet", "", "b", "  no data yet"])
    }

    @Test @MainActor func mainSnapshotIsRead() throws {
        let environment = CLIEnvironment.test()
        try UsageSnapshotFile.write(UsageSnapshot(capturedAt: fixedNow.addingTimeInterval(-120), fiveHour: window(.fiveHour, 62), sevenDay: nil),
                                    to: environment.paths.snapshotURL(for: nil))
        let blocks = CLILimits.blocks(in: environment)
        #expect(blocks == [CLILimitsBlock(name: "main", age: 120, windows: [window(.fiveHour, 62)])])
    }

    @Test @MainActor func anotherAccountsSnapshotIsHidden() throws {
        let environment = CLIEnvironment.test()
        try UsageSnapshotFile.write(UsageSnapshot(capturedAt: fixedNow, fiveHour: window(.fiveHour, 4), sevenDay: nil, account: "acc-2"),
                                    to: environment.paths.snapshotURL(for: nil))
        writeAccountFile("acc-1", to: environment.home.appending(path: ".claude.json"))
        let blocks = CLILimits.blocks(in: environment)
        #expect(blocks.count == 1)
        #expect(blocks.first?.windows == nil)
    }

    @Test @MainActor func codexBlockOnlyWhenCodexIsThere() throws {
        let environment = CLIEnvironment.test()
        #expect(CLILimits.blocks(in: environment).map(\.name) == ["main"])

        let folder = environment.codexRoot.appending(path: "2026/10/15")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let line = CodexRateLimitsTests.line(primary: (41, 300, Int(fixedNow.timeIntervalSince1970) + 3600),
                                             secondary: (12, 10080, Int(fixedNow.timeIntervalSince1970) + 86_400 * 3))
        try Data((line + "\n").utf8).write(to: folder.appending(path: "rollout-a.jsonl"))
        let blocks = CLILimits.blocks(in: environment)
        #expect(blocks.map(\.name) == ["main", "Codex"])
        #expect(blocks[1].windows?.map(\.usedPercent) == [41, 12])
    }

    @Test @MainActor func codexWithOnlyAWeeklyWindowHasNoFiveHourRow() throws {
        let environment = CLIEnvironment.test()
        let folder = environment.codexRoot.appending(path: "2026/10/15")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let line = CodexRateLimitsTests.line(primary: (3, 10080, Int(fixedNow.timeIntervalSince1970) + 86_400 * 3))
        try Data((line + "\n").utf8).write(to: folder.appending(path: "rollout-a.jsonl"))
        let blocks = CLILimits.blocks(in: environment)
        let codex = try #require(blocks.last)
        #expect(codex.name == "Codex")
        let lines = CLILimits.lines([codex], now: fixedNow, calendar: utc)
        #expect(lines.count == 2)
        #expect(lines[1].hasPrefix("  week  "))
        #expect(!lines.contains { $0.contains("5h") })
    }

    @Test @MainActor func codexFolderWithoutLimitsHasNoDataYet() throws {
        let environment = CLIEnvironment.test()
        try FileManager.default.createDirectory(at: environment.codexRoot, withIntermediateDirectories: true)
        let blocks = CLILimits.blocks(in: environment)
        #expect(CLILimits.lines([try #require(blocks.last)], now: fixedNow) == ["Codex", "  no data yet"])
    }

    @Test @MainActor func claudeWindowsThatAllEndedStartWithTheNextMessage() throws {
        let environment = CLIEnvironment.test()
        let past = fixedNow.addingTimeInterval(-60)
        try UsageSnapshotFile.write(UsageSnapshot(
            capturedAt: fixedNow.addingTimeInterval(-3600),
            fiveHour: UsageWindow(kind: .fiveHour, usedPercent: 50, resetsAt: past),
            sevenDay: UsageWindow(kind: .sevenDay, usedPercent: 20, resetsAt: past)
        ), to: environment.paths.snapshotURL(for: nil))
        let lines = CLILimits.lines(CLILimits.blocks(in: environment), now: fixedNow, calendar: utc)
        #expect(lines.suffix(2) == ["  5h    starts with your next message", "  week  starts with your next message"])
    }

    @Test @MainActor func endedWindowMarksTheBlockOutdated() throws {
        let environment = CLIEnvironment.test()
        try UsageSnapshotFile.write(UsageSnapshot(
            capturedAt: fixedNow.addingTimeInterval(-3 * 3600),
            fiveHour: UsageWindow(kind: .fiveHour, usedPercent: 50, resetsAt: fixedNow.addingTimeInterval(-3600)),
            sevenDay: window(.sevenDay, 20, resetsIn: 86_400)
        ), to: environment.paths.snapshotURL(for: nil))
        let block = try #require(CLILimits.blocks(in: environment).first)
        #expect(block.isOutdated)
        #expect(block.age == TimeInterval(3 * 3600))
        #expect(block.windows == [window(.sevenDay, 20, resetsIn: 86_400)])
    }

    @Test @MainActor func limitsCommandPrintsBlocks() async {
        let result = await CLIRunner.run(["limits"], environment: CLIEnvironment.test())
        #expect(result == CLIResult(out: "main\n  no data yet\n", err: "", code: 0))
    }

    @Test @MainActor func anAccountOffHasNoBlock() throws {
        let environment = CLIEnvironment.test()
        let store = ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home)
        _ = try store.add("work")
        try store.setOn("work", false)
        #expect(CLILimits.blocks(in: environment).map(\.name) == ["main"])
        try store.setOn("work", true)
        #expect(CLILimits.blocks(in: environment).map(\.name) == ["main", "work"])
    }
}
