import Foundation
import Testing
@testable import Workdeck

/// When this Mac's chats go out, and what they are (other Macs spec §4).
@MainActor
@Suite(.hangGuard)
struct MacStateSourceTests {
    private final class Chats {
        var state = MacState.made([.made()])
        var workedOut = 0
        var sent: [MacState] = []
    }

    private let clock = ManualClock()
    private let chats = Chats()
    private let source: MacStateSource

    init() {
        source = MacStateSource(state: { [chats] in chats.workedOut += 1; return chats.state }, clock: clock)
        source.onState = { [chats] in chats.sent.append($0) }
    }

    private func step(_ action: String) {
        chats.state.chats[0].action = action
        source.changed()
    }

    /// Lets what should not happen happen.
    private func aMoment() async { try? await Task.sleep(for: .milliseconds(30)) }

    private func waitFor(_ condition: () -> Bool) async -> Bool {
        var time = OwnTime(.seconds(10))
        while !condition() {
            guard time.isLeft() else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    @Test func aReadyLinkGetsTheState() {
        source.isWatched = true
        #expect(chats.sent == [chats.state] && source.sent == chats.state)
        source.isWatched = true
        source.changed()
        #expect(chats.sent.count == 1)
        // A new link begins anew, though nothing changed.
        source.isWatched = false
        #expect(source.sent == nil)
        source.isWatched = true
        #expect(chats.sent.count == 2)
    }

    @Test func aStatusGoesAtOnceStepsOnceASecond() async {
        source.isWatched = true
        #expect(await clock.holds([.seconds(1)]))
        step("Read a.swift")
        step("Read b.swift")
        #expect(chats.sent.count == 1)
        let changes: [(inout MacState) -> Void] = [
            { $0.chats[0].status = .waiting }, { $0.chats[0].title = "Fix the flash" }, { $0.chats[0].tmuxSession = "chat-1" },
            { $0.chats.append(.made("chat-2")) }, { $0.chats.removeLast() },
        ]
        for (index, change) in changes.enumerated() {
            change(&chats.state)
            source.changed()
            #expect(chats.sent.count == index + 2 && chats.sent.last == chats.state)
        }
        // The steps went with the status, so nothing waits.
        #expect(await clock.holds([.seconds(1)]))
        clock.advance(by: .seconds(1))
        await aMoment()
        #expect(chats.sent.count == 6)
        // After a second without one a step goes at once too.
        step("Read c.swift")
        #expect(chats.sent.count == 7)
    }

    @Test func theLastChangeIsNotLost() async {
        source.isWatched = true
        for name in ["a", "b", "c"] { step("Read \(name).swift") }
        #expect(await clock.holds([.seconds(1)]))
        clock.advance(by: .seconds(1))
        #expect(await waitFor { chats.sent.count == 2 })
        #expect(chats.sent.last?.chats[0].action == "Read c.swift")
        // One that was taken back is no change.
        step("Read d.swift")
        step("Read c.swift")
        #expect(await clock.holds([.seconds(1)]))
        clock.advance(by: .seconds(1))
        await aMoment()
        #expect(chats.sent.count == 2)
    }

    @Test func nothingIsWorkedOutUnwatched() async {
        source.changed()
        #expect(chats.workedOut == 0)
        source.isWatched = true
        #expect(await clock.holds([.seconds(1)]))
        step("Read a.swift")
        source.isWatched = false
        #expect(await clock.holds([]))
        let count = chats.workedOut
        step("Read b.swift")
        #expect(chats.workedOut == count && chats.sent.count == 1)
    }

    // MARK: What they are

    /// The Macs that see this one would take the chats' panes for gone.
    @Test func nothingIsSaidBeforeTmuxWasListed() async {
        let sessions = [ClaudeSession(id: "chat-1", cwd: "/p/api-server", status: .idle, since: fixedNow, pid: 11, lastEventAt: fixedNow)]
        func reader(_ tmux: FakeWorkdeckTmux) -> MacStateReader {
            MacStateReader(sessions: { sessions }, titles: { [:] }, hooks: { (true, false) }, tmux: tmux, clock: clock)
        }
        let tmux = FakeWorkdeckTmux()
        tmux.names = ["chat-1": "chat-1"]
        let first = reader(tmux)
        var sent: [MacState] = []
        let source = MacStateSource(state: { first.state() }, clock: clock)
        first.onListed = { source.changed() }
        source.onState = { sent.append($0) }
        source.isWatched = true
        #expect(sent.isEmpty && source.sent == nil)
        #expect(await waitFor { !sent.isEmpty })
        #expect(sent.map { $0.chats.map(\.tmuxSession) } == [["chat-1"]] && tmux.refreshes == 1)
        // A listing that fails is waited for once.
        let silent = FakeWorkdeckTmux()
        silent.refreshSucceeds = false
        let second = reader(silent)
        var listings = 0
        second.onListed = { listings += 1 }
        #expect(second.state() == nil)
        #expect(await waitFor { listings == 1 })
        #expect(second.state()?.chats.map(\.session) == ["chat-1"])
        // Without tmux there is nothing to wait for.
        silent.isAvailable = false
        #expect(reader(silent).state() != nil)
    }

    @Test func aNewChatHasTmuxListedAgain() async throws {
        let tmux = FakeWorkdeckTmux()
        var sessions = [ClaudeSession(id: "chat-1", cwd: "/p/api-server", status: .idle, since: fixedNow, pid: 11, lastEventAt: fixedNow)]
        var listings = 0
        let reader = MacStateReader(sessions: { sessions }, titles: { ["chat-1": "Fix the flash"] }, hooks: { (true, false) }, tmux: tmux, clock: clock)
        reader.onListed = { listings += 1 }
        #expect(reader.state() == nil, "which tmux session it runs in is not known")
        #expect(await waitFor { listings == 1 })
        #expect(reader.state() == MacState(chats: [MacChat(sessions[0], title: "Fix the flash", tmuxSession: nil)],
                                           hasTmux: true, hasClaudeHooks: true, hasCodexHooks: false))
        // It runs in no session of tmux's, so tmux is not asked at each change.
        _ = reader.state()
        await aMoment()
        #expect(tmux.refreshes == 1)

        // A listing that failed is not done again at each change, but at one ten seconds later.
        tmux.refreshSucceeds = false
        sessions.append(ClaudeSession(id: "chat-2", cwd: "/p/api-server", status: .idle, since: fixedNow, pid: 12, lastEventAt: fixedNow))
        _ = reader.state()
        #expect(await waitFor { tmux.refreshes == 2 })
        #expect(await clock.holds([.seconds(10)]))
        clock.advance(by: .seconds(9))
        _ = reader.state()
        await aMoment()
        #expect(tmux.refreshes == 2)
        clock.advance(by: .seconds(1))
        #expect(await clock.holds([]))
        await aMoment()
        tmux.refreshSucceeds = true
        _ = reader.state()
        #expect(await waitFor { listings == 2 })
        tmux.names = ["chat-2": "chat-2-2"]
        #expect(reader.state()?.chats.map(\.tmuxSession) == [nil, "chat-2-2"])
        // Continued elsewhere under its ID.
        sessions[0].pid = 13
        _ = reader.state()
        #expect(await waitFor { listings == 3 })

        tmux.isAvailable = false
        let state = try #require(reader.state())
        #expect(!state.hasTmux && state.chats.allSatisfy { $0.tmuxSession == nil })
        await aMoment()
        #expect(tmux.refreshes == 4)
    }
}
