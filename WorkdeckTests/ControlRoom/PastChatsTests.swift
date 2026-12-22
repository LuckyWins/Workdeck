import Foundation
import Testing
@testable import Workdeck

/// What `PastChats` reads, given by a test: no disk, no tmux.
@MainActor
final class PastChatsFixture {
    var chats: [ChatSummary] = []
    var live: Set<String> = []
    var starting: Set<String> = []
    /// The app's guard, whose starts count too.
    var starts: ChatStartGuard?
    var lastAccounts: [String: String] = [:]
    var accounts = ["main"]
    var full: Set<String> = []
    var hasTmux = true
    var hasHooks = true
    var withoutHooks: Set<String> = []
    /// Holds each read until the test lets it end.
    var gate: TestGate?

    /// Keeps this: a grid may hold it alone.
    private(set) lazy var past = PastChats(
        scan: { await self.scan() },
        liveIDs: { self.live },
        startingIDs: { self.starting.union(self.starts?.startingIDs ?? []) },
        lastAccounts: { self.lastAccounts },
        accounts: { Self.choices(self.accounts, full: self.full) },
        isTmuxAvailable: { self.hasTmux },
        hasHooks: { self.hasHooks },
        accountsWithoutHooks: { await self.readHooks() }
    )

    func readHooks() async -> Set<String> { withoutHooks }

    private func scan() async -> [ChatSummary] {
        let found = chats
        await gate?.wait()
        return found
    }

    static func choices(_ names: [String], full: Set<String> = []) -> [AccountChoice] {
        names.map { AccountChoice(name: $0, usedPercent: full.contains($0) ? 100 : 10, isMostLeft: false) }
    }

    /// A chat last changed `minutesAgo`.
    static func chat(
        _ id: String, in cwd: String = "/p/website", title: String? = "A title", owner: String = "main", linkedInto: [String] = [],
        minutesAgo: TimeInterval = 40, projectExists: Bool = true
    ) -> ChatSummary {
        ChatSummary(id: id, owner: owner, projectDirectoryName: "-p", cwd: cwd, title: title, modifiedAt: fixedNow.addingTimeInterval(-minutesAgo * 60),
                    size: 1, linkedInto: linkedInto, projectExists: projectExists)
    }
}

/// The chats that ended, for the pane picker (past chats spec §3).
@MainActor
struct PastChatsTests {
    private let fixture = PastChatsFixture()

    private func rows(
        _ chats: [ChatSummary], busy: Set<String> = [], last: [String: String] = [:], accounts: [String] = ["main"], query: String = ""
    ) -> (rows: [PastChatRow], more: Int) {
        PastChatList.rows(chats, busy: busy, lastAccounts: last, accounts: PastChatsFixture.choices(accounts), withoutHooks: [], query: query)
    }

    private func many(_ count: Int, title: String = "A title") -> [ChatSummary] {
        (0..<count).map { PastChatsFixture.chat("c\($0)", title: title, minutesAgo: Double($0)) }
    }

    @Test func theLatestFiveAndHowManyMore() {
        let (latest, more) = rows(many(39))
        #expect(latest.map(\.sessionID) == ["c0", "c1", "c2", "c3", "c4"] && more == 34)
        #expect(ControlRoomText.pastChatsMore(34, isSearching: false) == "34 older ones: type to find one")
        #expect(ControlRoomText.pastChatsMore(1, isSearching: false) == "1 older one: type to find it")
        #expect(rows(many(5)).more == 0 && ControlRoomText.pastChatsMore(0, isSearching: false) == nil)
        // What cannot go on is no older one.
        #expect(rows(many(6), busy: ["c5"]).more == 0)
    }

    @Test func searchFindsOlderOnesByProjectAndTitle() {
        let chats = many(20) + [
            PastChatsFixture.chat("tax", in: "/p/api-server", title: "Fix the Tax rounding"),
            PastChatsFixture.chat("bare", in: "/p/api-server", title: nil),
        ]
        #expect(rows(chats, query: " tax ").rows.map(\.sessionID) == ["tax"])
        #expect(rows(chats, query: "API-S").rows.map(\.sessionID) == ["tax", "bare"])
        #expect(rows(chats, query: "untitled").rows.map(\.title) == ["Untitled chat"])
        #expect(rows(chats, query: "zzz").rows.isEmpty)
    }

    @Test func searchShowsThirtyAtMost() {
        let (found, more) = rows(many(31, title: "Deploy"), query: "deploy")
        #expect(found.count == 30 && more == 1)
        #expect(ControlRoomText.pastChatsMore(more, isSearching: true) == "More match: keep typing")
        #expect(rows(many(30, title: "Deploy"), query: "deploy").more == 0)
    }

    @Test func whatCannotGoOnIsLeftOut() async {
        fixture.chats = ["live", "starting", "ended"].map { PastChatsFixture.chat($0) } + [
            PastChatsFixture.chat("moved", projectExists: false),
            PastChatsFixture.chat("elsewhere", owner: "work"),
            PastChatsFixture.chat("linked", owner: "work", linkedInto: ["main"]),
        ]
        (fixture.live, fixture.starting) = (["live"], ["starting"])
        await fixture.past.refresh()?.value
        #expect(fixture.past.rows(query: "").rows.map(\.sessionID) == ["ended", "linked"])
        #expect(fixture.past.rows(query: "title").rows.map(\.sessionID) == ["ended", "linked"])
    }

    /// What runs on an account without hooks reports nothing, so a chat that account has may run now, whether the account is
    /// on or off.
    @Test func whatMayRunUnseenIsLeftOut() async {
        fixture.accounts = ["main", "work"]
        fixture.chats = [
            PastChatsFixture.chat("mains"), PastChatsFixture.chat("works", owner: "work"),
            PastChatsFixture.chat("linked", linkedInto: ["work"]), PastChatsFixture.chat("off", linkedInto: ["home"]),
        ]
        fixture.withoutHooks = ["work", "home"]
        await fixture.past.refresh()?.value
        #expect(fixture.past.rows(query: "").rows.map(\.sessionID) == ["mains"])
        #expect(fixture.past.rows(query: "").more == 0)
        // Read again with the chats.
        fixture.withoutHooks = []
        await fixture.past.refresh()?.value
        #expect(fixture.past.rows(query: "").rows.map(\.sessionID) == ["mains", "works", "linked", "off"])
        // Without main's there is no section, not even for what only `work` has.
        fixture.withoutHooks = ["main"]
        await fixture.past.refresh()?.value
        #expect(fixture.past.rows(query: "").rows.isEmpty)
    }

    /// Resumed in a terminal, it is blank until its first prompt, and runs all the same.
    @Test func aChatWithoutAPromptYetRuns() async {
        let window = ControlRoomFixture()
        var resumed = ClaudeSession(id: "resumed", cwd: "/p/website", status: .idle, since: fixedNow, lastEventAt: fixedNow)
        resumed.isBlank = true
        window.lists.claude = [resumed]
        fixture.chats = ["resumed", "ended"].map { PastChatsFixture.chat($0) }
        fixture.live = window.makeController().liveClaudeIDs
        await fixture.past.refresh()?.value
        #expect(fixture.past.rows(query: "").rows.map(\.sessionID) == ["ended"])
    }

    @Test func theAccountItLastRanOnComesFirst() async {
        let chat = PastChatsFixture.chat("c", owner: "main", linkedInto: ["work", "home"])
        func account(last: String?, on: [String]) -> String? {
            rows([chat], last: last.map { ["c": $0] } ?? [:], accounts: on).rows.first?.account
        }
        #expect(account(last: "home", on: ["main", "work", "home"]) == "home")
        // One that is off, or has no copy of it, does not count: the owner, then the first it is linked into.
        #expect(account(last: "home", on: ["main", "work"]) == "main")
        #expect(account(last: "other", on: ["main", "work", "other"]) == "main")
        #expect(account(last: nil, on: ["main", "work"]) == "main")
        #expect(account(last: nil, on: ["work", "home"]) == "work")

        // The Ended list's row says where it ran itself, and nothing is known before the chats were read.
        fixture.accounts = ["main", "work"]
        fixture.chats = [chat]
        let ended = ControlRoomChat(chat: FeedChat(sessionID: "c", agent: .claudeCode, project: "website", account: "work"), lastActivity: fixedNow)
        #expect(fixture.past.account(ofEnded: ended) == nil)
        await fixture.past.refresh()?.value
        #expect(fixture.past.account(ofEnded: ended) == .success("work"))
        fixture.accounts = ["other"]
        #expect(fixture.past.account(ofEnded: ended) == .failure(.chatMissing))
    }

    /// The Ended list's chat has no account to go on on while one without hooks has it, on or off: it may run there. Read
    /// again as it goes on, also when the window closes meanwhile.
    @Test(arguments: [("main", ChatContinueError.noHooks), ("work", .hooksMissing("work")), ("home", .hooksMissing("home"))])
    func anEndedChatThatMayRunUnseenHasNoAccount(name: String, error: ChatContinueError) async {
        fixture.accounts = ["main", "work"]
        fixture.chats = [PastChatsFixture.chat("c", owner: "work", linkedInto: ["home"])]
        let ended = ControlRoomChat(chat: FeedChat(sessionID: "c", agent: .claudeCode, project: "website", account: "work"), lastActivity: fixedNow)
        await fixture.past.refresh()?.value
        fixture.withoutHooks = [name]
        #expect(fixture.past.account(ofEnded: ended) == .success("work"), "nothing was read since")
        await fixture.past.refresh()?.value
        #expect(fixture.past.account(ofEnded: ended) == .failure(error))
        #expect(await fixture.past.readAccount(ofEnded: ended) == .failure(error))
        // Connected meanwhile.
        fixture.withoutHooks = []
        #expect(await fixture.past.readAccount(ofEnded: ended) == .success("work"))

        fixture.past.forget()
        fixture.withoutHooks = [name]
        let gate = TestGate()
        fixture.gate = gate
        let read = Task { await fixture.past.readAccount(ofEnded: ended) }
        #expect(await yields { fixture.past.isReading })
        fixture.past.forget()
        gate.open()
        #expect(await read.value == .failure(error))
    }

    @Test func aWorktreesChatIsItsRepositorys() {
        let chats = [PastChatsFixture.chat("c", in: "/p/website/.claude/worktrees/new-hero")]
        #expect(rows(chats).rows.map(\.project) == ["website"])
        #expect(rows(chats, query: "website").rows.count == 1 && rows(chats, query: "new-hero").rows.isEmpty)
    }

    @Test func oneAccountIsNotNamed() async throws {
        fixture.chats = [PastChatsFixture.chat("c", owner: "work", minutesAgo: 40)]
        fixture.accounts = ["work"]
        await fixture.past.refresh()?.value
        func note() throws -> String {
            let row = try #require(fixture.past.rows(query: "").rows.first)
            return ControlRoomText.pastChatNote(row, namesAccount: fixture.past.namesAccounts, now: fixedNow)
        }
        #expect(try note() == "40 min")
        fixture.accounts = ["main", "work"]
        #expect(try note() == "work · 40 min")
        fixture.full = ["work"]
        #expect(try note() == "work · limit")
    }

    /// A title is one line on the screen, and in no description.
    @Test func aRowKeepsItsTitleOutOfItsDescription() throws {
        let row = try #require(rows([PastChatsFixture.chat("c", title: "Secret\nplan")]).rows.first)
        #expect(row.title == "Secret plan")
        #expect(!"\(row)\(String(reflecting: row))".contains("Secret"))
        #expect(!Mirror(reflecting: row).children.contains { "\($0.value)".contains("Secret") })
    }

    /// Without tmux nothing can go on in a pane; without session hooks Workdeck cannot tell what still runs.
    @Test(arguments: [(false, true), (true, false)]) func withoutTmuxOrHooksThereIsNoSection(hasTmux: Bool, hasHooks: Bool) async {
        fixture.chats = [PastChatsFixture.chat("c")]
        await fixture.past.refresh()?.value
        #expect(fixture.past.rows(query: "").rows.count == 1)
        (fixture.hasTmux, fixture.hasHooks) = (hasTmux, hasHooks)
        #expect(fixture.past.rows(query: "").rows.isEmpty && fixture.past.chat(ofRow: "main/c") == nil)
        fixture.past.forget()
        #expect(fixture.past.refresh() == nil && !fixture.past.isReading)
    }

    /// What was read shows until the next read is done, and one read is under way at a time.
    @Test func readingAgainKeepsTheRows() async {
        let gate = TestGate()
        fixture.gate = gate
        fixture.chats = [PastChatsFixture.chat("c")]
        let first = fixture.past.refresh()
        #expect(fixture.past.isReading && fixture.past.refresh() == first)
        gate.open()
        await first?.value
        #expect(!fixture.past.isReading && fixture.past.rows(query: "").rows.map(\.id) == ["main/c"])

        let again = TestGate()
        fixture.gate = again
        fixture.chats = [PastChatsFixture.chat("d")]
        let second = fixture.past.refresh()
        #expect(!fixture.past.isReading && fixture.past.rows(query: "").rows.map(\.id) == ["main/c"])
        again.open()
        await second?.value
        #expect(fixture.past.rows(query: "").rows.map(\.id) == ["main/d"])
    }
}
