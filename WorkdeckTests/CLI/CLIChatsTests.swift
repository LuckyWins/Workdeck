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
            "Migrate auth tokens                       api-server        main+work   1d   open",
            "Auth for usage API                        Workdeck          main        12d  split · no folder",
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
        #expect(result.out.contains("work"))
        #expect(result.out.split(separator: "\n").contains { $0.contains("Untitled chat") && $0.contains(" A ") && $0.contains("work") })
        let filtered = await CLIChats.run(all: false, account: "work", environment: environment)
        #expect(filtered.out == result.out)
    }
}
