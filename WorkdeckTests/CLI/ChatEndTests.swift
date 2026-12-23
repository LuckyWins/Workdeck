import Foundation
import Testing
@testable import Workdeck

/// Which terminal ends with a chat, and what the question says (end chat spec).
struct ChatEndTests {
    /// Each `claude` is a child of its pane's shell: 501 of 500, 601 of 600.
    private let parents: [Int32: Int32] = [500: 1, 501: 500, 502: 501, 600: 1, 601: 600, 701: 700]
    private let panes = [TmuxSession(name: "c1", panePID: 500), TmuxSession(name: "c2", panePID: 600)]

    private func session(_ id: String, pid: Int32, _ status: SessionStatus = .idle, agent: AgentKind = .claudeCode) -> ClaudeSession {
        var session = ClaudeSession(id: id, status: status, since: fixedNow, lastEventAt: fixedNow)
        session.pid = pid
        session.agent = agent
        return session
    }

    private func end(_ live: [ClaudeSession], panes: [TmuxSession]? = nil) -> ChatEnd? {
        ChatEnd.of("c1", live: live, panes: panes ?? self.panes, parentPID: { parents[$0] })
    }

    private func recheck(_ end: ChatEnd, _ live: [ClaudeSession], panes: [TmuxSession]?) -> ChatEnd.Recheck {
        end.recheck(live: live, panes: panes, parentPID: { parents[$0] })
    }

    @Test(arguments: [
        (SessionStatus.working, "It is working. What it is doing stops. "), (.compacting, "It is working. What it is doing stops. "),
        (.waiting, "It is waiting for your answer. "), (.idle, ""),
    ])
    func theTextSaysWhatItIsDoing(state: SessionStatus, sentence: String) throws {
        let always = "Text typed in it and not sent is lost. The chat stays in Chats, and you can continue it."
        let alone = try #require(end([session("c1", pid: 501, state)]))
        #expect(alone == ChatEnd(chat: "c1", session: "c1", process: 501, state: state, isShared: false))
        #expect(alone.text == sentence + always)
        let shared = try #require(end([session("c1", pid: 501, state)], panes: panes + [TmuxSession(name: "c1", panePID: 510)]))
        #expect(shared.text == sentence + "Another pane or chat runs in the same terminal and ends too. " + always)
        #expect(ChatEnd.title == "End this chat?")
    }

    /// A split pane, a chat started inside the chat, a Codex beside it; not a chat in another session.
    @Test func aSharedTerminalIsSaid() {
        let chat = session("c1", pid: 501)
        #expect(end([chat, session("c2", pid: 601)])?.isShared == false)
        #expect(end([chat], panes: panes + [TmuxSession(name: "c1", panePID: nil)])?.isShared == true)
        #expect(end([chat, session("nested", pid: 502)])?.isShared == true)
        #expect(end([chat, session("codex", pid: 502, agent: .codex)])?.isShared == true)
    }

    @Test func aChatElsewhereHasNoEnd() {
        #expect(end([session("c1", pid: 701)]) == nil)
        #expect(end([session("c1", pid: 501)], panes: []) == nil)
        // Its session's name is no answer: another chat runs there.
        #expect(end([session("c2", pid: 501)]) == nil)
        #expect(end([]) == nil)
        #expect(end([session("c1", pid: 501, agent: .codex)]) == nil)
    }

    /// `/clear` gave the process another chat, or the chat goes on somewhere else.
    @Test func anotherChatThereIsLeftAlone() throws {
        let asked = try #require(end([session("c1", pid: 501)]))
        #expect(recheck(asked, [session("cleared", pid: 501)], panes: panes) == .movedOn)
        #expect(recheck(asked, [session("cleared", pid: 501), session("c1", pid: 701)], panes: panes) == .movedOn)
        // Continued in a session of its own meanwhile: not the one asked about.
        #expect(recheck(asked, [session("c1", pid: 601)], panes: panes) == .movedOn)
        #expect(recheck(asked, [session("c1", pid: 501)], panes: [panes[1]]) == .movedOn)
    }

    @Test func aRenamedSessionIsFoundByItsProcess() throws {
        let live = [session("c1", pid: 501), session("c2", pid: 601)]
        let asked = try #require(end(live))
        #expect(recheck(asked, live, panes: panes) == .go(session: "c1"))
        // Another session has its name now.
        let renamed = [TmuxSession(name: "mine", panePID: 500), TmuxSession(name: "c1", panePID: 600)]
        #expect(recheck(asked, live, panes: renamed) == .go(session: "mine"))
    }

    @Test func aPaneSplitSinceAsksAgain() throws {
        let live = [session("c1", pid: 501)]
        let asked = try #require(end(live))
        let split = panes + [TmuxSession(name: "c1", panePID: 510)]
        let now = try #require(end(live, panes: split))
        #expect(now.isShared && recheck(asked, live, panes: split) == .askAgain(now))
        // Said already, and no longer so: less is lost than was agreed to.
        #expect(recheck(now, live, panes: split) == .go(session: "c1"))
        #expect(recheck(now, live, panes: panes) == .go(session: "c1"))
    }

    /// The question said nothing of its work.
    @Test func aChatAtWorkSinceAsksAgain() throws {
        let working = [session("c1", pid: 501, .working)]
        let asked = try #require(end([session("c1", pid: 501)]))
        let now = try #require(end(working))
        #expect(recheck(asked, working, panes: panes) == .askAgain(now))
        #expect(recheck(now, [session("c1", pid: 501)], panes: panes) == .go(session: "c1"))
        #expect(recheck(now, [session("c1", pid: 501, .waiting)], panes: panes) == .go(session: "c1"))
    }

    /// The permission was given in a Terminal tab while the question was open.
    @Test(arguments: [SessionStatus.working, .compacting]) func anAnsweredChatThatWorksAsksAgain(state: SessionStatus) throws {
        let waiting = [session("c1", pid: 501, .waiting)], working = [session("c1", pid: 501, state)]
        let idle = try #require(end([session("c1", pid: 501)])), asked = try #require(end(waiting)), now = try #require(end(working))
        #expect(recheck(idle, waiting, panes: panes) == .askAgain(asked))
        #expect(recheck(asked, working, panes: panes) == .askAgain(now))
        #expect(recheck(asked, waiting, panes: panes) == .go(session: "c1"))
        #expect(recheck(asked, [session("c1", pid: 501)], panes: panes) == .go(session: "c1"))
        #expect(recheck(now, [session("c1", pid: 501, .compacting)], panes: panes) == .go(session: "c1"))
    }

    @Test func anEndedChatIsNothing() throws {
        let asked = try #require(end([session("c1", pid: 501)]))
        // An idle server answers the listing with an error.
        for listing in [panes, [], nil] {
            #expect(recheck(asked, [session("c2", pid: 601)], panes: listing) == .hasEnded)
        }
        // Gone, and still listed as live for a moment.
        let gone = ChatEnd(chat: "c1", session: "c1", process: 999, state: .idle, isShared: false)
        #expect(recheck(gone, [session("c1", pid: 999)], panes: panes) == .hasEnded)
    }

    @Test func aListingThatFailedTellsNothing() throws {
        let asked = try #require(end([session("c1", pid: 501)]))
        #expect(recheck(asked, [session("c1", pid: 501)], panes: nil) == .unknown)
    }
}
