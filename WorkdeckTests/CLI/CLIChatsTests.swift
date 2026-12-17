import Foundation
import Testing
@testable import Workdeck

struct CLIChatsTests {
    private func chat(
        _ id: String, title: String? = nil, project: String = "Workdeck", owner: String = "main",
        linkedInto: [String] = [], age: TimeInterval = 0, isSplit: Bool = false, projectExists: Bool = true
    ) -> ChatSummary {
        ChatSummary(
            id: id, owner: owner, projectDirectoryName: "-p-\(project)", cwd: "/p/\(project)", title: title,
            modifiedAt: fixedNow.addingTimeInterval(-age), size: 1, linkedInto: linkedInto,
            projectExists: projectExists, isSplit: isSplit
        )
    }

    @Test func terminalLinesShowTitleProjectAccountAgeAndTags() {
        let lines = CLIChats.lines([
            chat("c1", title: "Fix due date colors", project: "Workdeck", owner: "main", age: 120),
            chat("c2", title: "Migrate auth tokens", project: "api-server", owner: "main", linkedInto: ["work"], age: 86400),
            chat("c3", title: "Auth for usage API", project: "Workdeck", owner: "main", age: 12 * 86400, isSplit: true, projectExists: false),
        ], live: ["c2"], now: fixedNow, showTitles: true)
        #expect(lines == [
            "Fix due date colors                       Workdeck          main        2m",
            "Migrate auth tokens                       api-server        main+work   1d    open",
            "Auth for usage API                        Workdeck          main        12d   split · no folder",
        ])
    }

    @Test func pipedChatsHaveNoTitles() {
        let lines = CLIChats.lines([chat("c1", title: "Secret plan", age: 120)], live: [], now: fixedNow, showTitles: false)
        #expect(lines == ["c1\tWorkdeck\tmain\t2m\t"])
    }

    @Test func chatsDropControlCharactersFromTitles() {
        let lines = CLIChats.lines([chat("c1", title: "Hi\u{1B}[2J", project: "W", age: 1)], live: [], now: fixedNow, showTitles: true)
        #expect(!lines[0].contains("\u{1B}"))
    }

    @Test func pipedRowsCarryTheirTags() {
        let lines = CLIChats.lines([
            chat("c1", age: 120, isSplit: true, projectExists: false),
            chat("c2", age: 120),
        ], live: ["c1"], now: fixedNow, showTitles: false)
        #expect(lines == ["c1\tWorkdeck\tmain\t2m\topen · split · no folder", "c2\tWorkdeck\tmain\t2m\t"])
    }

    @Test func longTitlesAreCutWithAnEllipsis() {
        let title = String(repeating: "t", count: 60)
        let lines = CLIChats.lines([chat("c1", title: title, age: 120)], live: [], now: fixedNow, showTitles: true)
        #expect(lines[0].hasPrefix(String(repeating: "t", count: 39) + "…  Workdeck"))
    }

    @Test func projectNamesLoseControlCharacters() {
        let piped = CLIChats.lines([chat("c1", project: "W\u{1B}[2Jx", age: 120)], live: [], now: fixedNow, showTitles: false)
        #expect(!piped[0].contains("\u{1B}"))
        let shown = CLIChats.lines([chat("c1", title: "t", project: "W\u{1B}[2Jx", age: 120)], live: [], now: fixedNow, showTitles: true)
        #expect(!shown[0].contains("\u{1B}"))
    }

    @Test func hundredDayAgesKeepTagsAligned() {
        let lines = CLIChats.lines([chat("c1", title: "t", age: 123 * 86400), chat("c2", title: "t", age: 120)], live: ["c1", "c2"], now: fixedNow, showTitles: true)
        #expect(lines[0].hasSuffix("123d  open"))
        #expect(lines[1].hasSuffix("2m    open"))
    }

    @Test func untitledChatsSayUntitled() {
        let lines = CLIChats.lines([chat("c1", title: nil, age: 120), chat("c2", title: "  ", age: 120)], live: [], now: fixedNow, showTitles: true)
        #expect(lines.allSatisfy { $0.hasPrefix("Untitled chat   ") })
    }

    @Test func lastThirtyDaysUnlessAll() {
        let chats = [chat("new", age: 29 * 86400), chat("old", age: 31 * 86400)]
        #expect(CLIChats.filtered(chats, all: false, account: nil, now: fixedNow).map(\.id) == ["new"])
        #expect(CLIChats.filtered(chats, all: true, account: nil, now: fixedNow).map(\.id) == ["new", "old"])
    }

    @Test func accountFilterKeepsOwnAndLinkedChats() {
        let chats = [
            chat("own", owner: "work"),
            chat("linked", owner: "main", linkedInto: ["work"]),
            chat("other", owner: "main"),
        ]
        #expect(CLIChats.filtered(chats, all: false, account: "work", now: fixedNow).map(\.id) == ["own", "linked"])
    }

    @MainActor
    @Test func unknownAccountFails() async {
        let result = await CLIChats.run(all: false, account: "nope", environment: .test())
        #expect(result.code == 1)
        #expect(result.err == "No account named \"nope\". Accounts: main.\n")
        #expect(await CLIChats.run(all: false, account: "Nope", environment: .test()).err.contains("\"Nope\""))
    }

    @MainActor
    @Test func accountIgnoresCase() async {
        let result = await CLIChats.run(all: false, account: "MAIN", environment: .test())
        #expect(result == CLIResult(out: "No chats in the last 30 days.\n", err: "", code: 0))
    }

    @MainActor
    @Test func noChatsPrintsEmptyLine() async {
        let result = await CLIChats.run(all: false, account: nil, environment: .test())
        #expect(result == CLIResult(out: "No chats in the last 30 days.\n", err: "", code: 0))
        let all = await CLIChats.run(all: true, account: nil, environment: .test())
        #expect(all.out == "No chats.\n")
    }

    @MainActor
    @Test func instancesComeFromTheAppsSettings() async throws {
        let environment = CLIEnvironment.test()
        environment.appDefaults.set(["work"], forKey: ClaudeInstanceStore.key)
        let folder = environment.home.appending(path: ".claude-work/projects/-p-A")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "c1.jsonl")
        try (#"{"type":"user","cwd":"/p/A"}"# + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: fixedNow], ofItemAtPath: url.path)
        let result = await CLIChats.run(all: false, account: nil, environment: environment)
        #expect(result.code == 0)
        #expect(result.out == "Untitled chat                             A                 work        now   no folder\n")
        let filtered = await CLIChats.run(all: false, account: "work", environment: environment)
        #expect(filtered.out == result.out)
    }

    @MainActor
    private func environmentWithAChatInEachAccount() throws -> CLIEnvironment {
        let environment = CLIEnvironment.test()
        environment.appDefaults.set(["work"], forKey: ClaudeInstanceStore.key)
        for (folderName, id) in [(".claude", "main-chat"), (".claude-work", "work-chat")] {
            let folder = environment.home.appending(path: "\(folderName)/projects/-p-A")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: "\(id).jsonl")
            try (#"{"type":"user","cwd":"/p/A"}"# + "\n").write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: fixedNow], ofItemAtPath: url.path)
        }
        return environment
    }

    @MainActor
    @Test func chatsLeaveOutAccountsOff() async throws {
        var environment = try environmentWithAChatInEachAccount()
        environment.isTerminal = false
        try ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home).setOn("work", false)
        let result = await CLIChats.run(all: false, account: nil, environment: environment)
        #expect(result.code == 0)
        #expect(result.out.contains("main-chat"))
        #expect(!result.out.contains("work-chat"))
    }

    @MainActor
    @Test func chatsKeepAChatOwnedByAnAccountOffAndLinkedIntoOneOn() async throws {
        var environment = CLIEnvironment.test()
        environment.isTerminal = false
        environment.appDefaults.set(["work"], forKey: ClaudeInstanceStore.key)
        let owner = environment.home.appending(path: ".claude/projects/-p-A")
        let linked = environment.home.appending(path: ".claude-work/projects/-p-A")
        for folder in [owner, linked] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let url = owner.appending(path: "shared.jsonl")
        try (#"{"type":"user","cwd":"/p/A"}"# + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: fixedNow], ofItemAtPath: url.path)
        try FileManager.default.linkItem(at: url, to: linked.appending(path: "shared.jsonl"))
        try ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home).setOn("main", false)
        let result = await CLIChats.run(all: false, account: nil, environment: environment)
        #expect(result.out.components(separatedBy: "shared").count == 2)
        #expect(result.out.contains("main+work"))
    }

    @MainActor
    @Test func chatsOfAnAccountOffFailWithItsName() async throws {
        let environment = try environmentWithAChatInEachAccount()
        try ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home).setOn("work", false)
        let result = await CLIChats.run(all: false, account: "Work", environment: environment)
        #expect(result == CLIResult(
            out: "", err: "work is turned off. Turn it on in Workdeck's Settings or workdeck /settings.\n", code: 1))
    }
}
