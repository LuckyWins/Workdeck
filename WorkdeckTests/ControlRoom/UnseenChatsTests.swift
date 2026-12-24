import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// Chats that started before the session hooks (other Macs clarity spec §3): when they are looked for, on a clock the test turns, and
/// the line in the list.
@MainActor
@Suite(.serialized)
struct UnseenChatsTests {
    @MainActor private final class Store {
        var known: Set<Int32>? = []
        var connectedAt: Date? = Date(timeIntervalSince1970: 500)
        var accounts: Set<String> = []
        var date = Date(timeIntervalSince1970: 1000)
    }

    private let clock = ManualClock()
    private let processes = FakeClaudeProcesses()
    private let store = Store()
    private let unseen: UnseenChats

    init() {
        unseen = UnseenChats(
            processes: processes, clock: clock, date: { [store] in store.date }, connectedAt: { [store] in store.connectedAt },
            accountsWithoutHooks: { [store] in store.accounts }, known: { [store] in store.known })
    }

    private func process(_ pid: Int32, start: TimeInterval = 1) -> ClaudeProcess {
        ClaudeProcess(pid: pid, start: Date(timeIntervalSince1970: start))
    }

    /// Waits for the look that is due, and lets the time to the next pass.
    private func pass(_ seconds: Int) async {
        #expect(await clock.holds([.seconds(seconds)]))
        clock.advance(by: .seconds(seconds))
    }

    private func looked(next seconds: Int) async {
        #expect(await clock.holds([.seconds(seconds)]))
    }

    @Test func itLooksAsTheWindowOpensThenLater() async {
        await Task.yield()
        #expect(processes.looks.isEmpty)
        unseen.isShown = true
        await pass(30)
        #expect(processes.looks.count == 1)
        await pass(60)
        #expect(processes.looks.count == 2)
        await pass(60)
        await looked(next: 60)
        #expect(processes.looks.count == 4)
        unseen.isShown = false
        #expect(await clock.holds([]))
        clock.advance(by: .seconds(600))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(processes.looks.count == 4)
        unseen.isShown = true
        await looked(next: 30)
        #expect(processes.looks.count == 5)
        unseen.isShown = false
    }

    @Test func oneCountsOnceItWasSeenTwice() async {
        processes.unseen = [process(10)]
        unseen.isShown = true
        await pass(30)
        #expect(unseen.count == 0, "it may be about to report")
        await looked(next: 60)
        #expect(unseen.count == 1)
        // Another, and one that took the first one's PID.
        processes.unseen = [process(10, start: 2), process(11)]
        await pass(60)
        await looked(next: 60)
        #expect(unseen.count == 0)
        await pass(60)
        await looked(next: 60)
        #expect(unseen.count == 2)
        // It told of itself after all.
        store.known = [10]
        await pass(60)
        await looked(next: 60)
        #expect(unseen.count == 1 && processes.looks.last == [10])
        processes.unseen = []
        await pass(60)
        await looked(next: 60)
        #expect(unseen.count == 0)
        unseen.isShown = false
    }

    /// Two looks close together, as the window goes and comes, are not enough; two far apart are.
    @Test func theLooksAreHalfAMinuteApart() async {
        processes.unseen = [process(10)]
        unseen.isShown = true
        await looked(next: 30)
        unseen.isShown = false
        #expect(await clock.holds([]))
        clock.advance(by: .seconds(5))
        unseen.isShown = true
        await looked(next: 30)
        #expect(processes.looks.count == 2 && unseen.count == 0)
        unseen.isShown = false
        #expect(await clock.holds([]))
        clock.advance(by: .seconds(25))
        unseen.isShown = true
        await looked(next: 30)
        #expect(unseen.count == 1, "no blink as the window comes back")
        unseen.isShown = false
    }

    @Test func withoutHooksNothingIsLookedFor() async {
        store.connectedAt = nil
        processes.unseen = [process(10)]
        unseen.isShown = true
        await pass(60)
        await looked(next: 60)
        #expect(processes.looks.isEmpty)
        // Connected: as if the window opened now.
        store.connectedAt = Date(timeIntervalSince1970: 500)
        clock.advance(by: .seconds(60))
        await pass(30)
        await looked(next: 60)
        #expect(unseen.count == 1)
        store.connectedAt = nil
        #expect(unseen.count == 0, "at once")
        await pass(60)
        await looked(next: 60)
        #expect(processes.looks.count == 2)
        unseen.isShown = false
    }

    /// One that waits at the trust question, the sign-in or the list of chats to resume has not told of itself either.
    @Test func onlyOneFromBeforeTheHooksCounts() async {
        processes.unseen = [process(10, start: 499), process(11, start: 500), process(12, start: 900)]
        unseen.isShown = true
        await pass(30)
        await pass(60)
        await looked(next: 60)
        #expect(unseen.count == 1)
        unseen.isShown = false
    }

    /// The clock was set back since: nothing can be told.
    @Test func hooksFromTheFutureTellNothing() async {
        store.connectedAt = Date(timeIntervalSince1970: 1001)
        processes.unseen = [process(10)]
        unseen.isShown = true
        await pass(60)
        await looked(next: 60)
        #expect(processes.looks.isEmpty && unseen.count == 0)
        unseen.isShown = false
    }

    /// What runs on an account without hooks reports nothing, whenever it started, and to quit it would not help.
    @Test func anAccountWithoutHooksIsADoubt() async {
        processes.unseen = [process(10)]
        unseen.isShown = true
        await pass(30)
        await looked(next: 60)
        #expect(unseen.count == 1)
        store.accounts = ["work"]
        await pass(60)
        await looked(next: 60)
        #expect(unseen.count == 0 && processes.looks.count == 2)
        store.accounts = []
        await pass(60)
        await pass(30)
        await looked(next: 60)
        #expect(unseen.count == 1)
        unseen.isShown = false
    }

    /// Quit and continued, its chat is in the list: the line does not stand beside it for another minute.
    @Test func theLineGoesAsTheChatComes() async {
        let time = Date()
        let fixture = ControlRoomFixture()
        let room = fixture.makeController()
        room.unseenChats = unseen
        room.isOpen = true
        await room.settle()
        processes.unseen = [process(10)]
        unseen.isShown = true
        await pass(30)
        await looked(next: 60)
        #expect(unseen.count == 1)
        processes.unseen = []
        fixture.lists.claude = [ClaudeSession(id: "a", cwd: "/p/landing", status: .idle, since: time, lastEventAt: time)]
        #expect(await ControlRoomHosting.poll { unseen.count == 0 })
        #expect(processes.looks.count == 3)
        // With no line there is nothing to take away.
        await looked(next: 30)
        fixture.lists.claude = []
        await room.settle()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(processes.looks.count == 3 && room.listedLive.isEmpty)
        unseen.isShown = false
        room.isOpen = false
    }

    /// The process of a chat the store has may be any of them.
    @Test func aChatOfAnUnknownProcessIsADoubt() async {
        processes.unseen = [process(10)]
        unseen.isShown = true
        await pass(30)
        await looked(next: 60)
        #expect(unseen.count == 1)
        store.known = nil
        await pass(60)
        await looked(next: 60)
        #expect(unseen.count == 0 && processes.looks.count == 2)
        unseen.isShown = false
    }

    /// Blank chats and other accounts' are known; so is a chat Workdeck started, by its pane.
    @Test func whatControlRoomKnows() async throws {
        let fixture = ControlRoomFixture()
        let (time, own) = (Date(), getpid())
        var chat = ClaudeSession(id: "blank", cwd: "/p/landing", status: .idle, since: time, lastEventAt: time)
        chat.pid = own
        chat.isBlank = true
        chat.instance = "work"
        fixture.lists.claude = [chat]
        let room = fixture.makeController(liveness: SystemProcessLiveness())
        #expect(room.knownClaudeProcesses == [own])
        fixture.lists.claude[0].pid = nil
        #expect(room.knownClaudeProcesses == nil)
        fixture.lists.claude = []
        #expect(room.knownClaudeProcesses == [])
        _ = await fixture.tmux.run("claude", baseName: "new", in: fixture.root)
        #expect(room.knownClaudeProcesses == Set(fixture.tmux.unreportedPanes.compactMap(\.panePID)))
        #expect(room.knownClaudeProcesses?.count == 1)
    }

    // MARK: The line

    @Test func itsWords() {
        #expect(ControlRoomText.unseenChats(0) == nil)
        #expect(ControlRoomText.unseenChats(1) == "1 chat started before the session hooks. Quit it and continue it to see it here.")
        #expect(ControlRoomText.unseenChats(2) == "2 chats started before the session hooks. Quit them and continue them to see them here.")
    }

    /// Under Everyone without other Macs, under This Mac with one, and not on the rail.
    @Test(arguments: [false, true]) func theLineIsWithThisMacsChats(hasOtherMac: Bool) async throws {
        typealias Views = ControlRoomGridViewsTests
        typealias Rows = ControlRoomMacRowsTests
        let others = OtherMacs(clock: ContinuousClock())
        if hasOtherMac {
            others.update([SeenMac(id: .mini, name: "mini", fullName: "Mac mini", version: "1.5.1", status: .connected(since: fixedNow))])
        }
        let fixture = ControlRoomFixture()
        let room = fixture.makeController(otherMacs: others)
        room.unseenChats = unseen
        processes.unseen = [process(10)]
        unseen.isShown = true
        room.isOpen = true
        await room.settle()
        for isRail in [false, true] {
            let list = ControlRoomSidebar(controller: room, state: .constant(ControlRoomWindowState(isRail: isRail)))
            try await Views.show(list, size: CGSize(width: isRail ? 72 : 276, height: 500)) { window in
                @MainActor func lines() -> [ControlRoomNewChatCardTests.Line] { (try? Rows.list(in: window)) ?? [] }
                @MainActor func line(_ words: String) -> ControlRoomNewChatCardTests.Line? { lines().first { $0.shows(words) } }
                await Views.expectSoon("no list") { window.contentView.map { Views.views(NSTableView.self, in: $0).first?.numberOfRows ?? 0 > 0 } == true }
                if isRail {
                    ControlRoomHosting.spin(0.2)
                    #expect(line("session hooks") == nil)
                    return
                }
                if !hasOtherMac { await Views.expectSoon("not empty") { line("No agents are running") != nil } }
                #expect(line("started before") == nil)
                await pass(30)
                await Views.expectSoon("no line: \(lines().map(\.text))") { line("1 chat started before") != nil && line("to see it here") != nil }
                #expect(line("No agents are running") == nil, "one does")
                // Downwards in the window: what the line stands under, and what follows it.
                let line = try #require(line("1 chat started before")).frame
                let read = lines()
                // Nowhere is neither over it nor under it.
                func place(_ words: String) -> CGFloat { read.first { $0.shows(words) }?.frame.midY ?? .nan }
                #expect(place("Everyone") < line.midY, "\(read.map(\.text))")
                if hasOtherMac { #expect(place("This") < line.midY && line.midY < place("connected"), "\(read.map(\.text))") }
            }
        }
        unseen.isShown = false
        room.isOpen = false
    }
}
