import Foundation
import Testing
@testable import Workdeck

/// The chats of the added Macs, as this one has them (other Macs spec §4, §6).
@MainActor
struct OtherMacsTests {
    private final class Changes {
        var all: [MacID] = []
    }

    private let others = OtherMacs()
    private let changes = Changes()
    private let connected = MacStatus.connected(since: fixedNow)

    init() { others.onChange = { [changes] in changes.all.append($0) } }

    private func seen(_ id: MacID, _ status: MacStatus, name: String = "Mac mini") -> SeenMac {
        SeenMac(id: id, name: name, version: "1.5.0", status: status)
    }

    @Test func oneIDOnTwoMacsIsTwoChats() {
        others.update([seen(.mini, connected), seen(.studio, connected, name: "Studio")])
        others.receive(.made([.made("chat-1", title: "Fix the flash", tmuxSession: "chat-1")]), from: .mini)
        others.receive(.made([.made("chat-1", title: "Release notes")]), from: .studio)
        let (mini, studio) = ("\(MacID.mini.text)/chat-1", "\(MacID.studio.text)/chat-1")
        #expect(others.sessions.map(\.id) == [mini, studio])
        #expect(others.titles == [mini: "Fix the flash", studio: "Release notes"])
        #expect(others.paneNames == [mini: mini])
        #expect(others.name(of: .studio) == "Studio")
    }

    /// Every way a link ends, one that is back before anyone looked too.
    @Test(arguments: [MacStatus.connecting, .offline(.noAnswer, since: fixedNow), .connected(since: fixedNow + 5)])
    func itsChatsGoWithTheLink(status: MacStatus) {
        others.update([seen(.mini, connected), seen(.studio, connected)])
        others.receive(.made([.made()]), from: .mini)
        others.receive(.made([.made()]), from: .studio)
        changes.all = []
        others.update([seen(.mini, status), seen(.studio, connected)])
        #expect(others.macs.map { $0.state == nil } == [true, false])
        #expect(changes.all == [.mini])
        others.update([seen(.mini, status)])
        #expect(others.sessions.isEmpty && changes.all == [.mini, .studio])
    }

    @Test func aLateStateOfAnOldLinkIsNothing() {
        others.receive(.made([.made()]), from: .mini)
        others.update([seen(.mini, connected)])
        others.update([seen(.mini, .offline(.noAnswer, since: fixedNow))])
        changes.all = []
        others.receive(.made([.made()]), from: .mini)
        #expect(others.sessions.isEmpty && others.macs.first?.state == nil && changes.all.isEmpty)
    }

    @Test func aRenamedMacKeepsItsChats() {
        others.update([seen(.mini, connected)])
        others.receive(.made([.made()]), from: .mini)
        changes.all = []
        others.receive(.made([.made()]), from: .mini)
        others.update([seen(.mini, connected)])
        #expect(changes.all.isEmpty)
        others.update([seen(.mini, connected, name: "Office")])
        #expect(others.sessions.count == 1 && others.name(of: .mini) == "Office")
        #expect(changes.all == [.mini])
    }

    /// Blank chats stay out, as this Mac's do.
    @Test func theNotchGetsTheChatsWithAPrompt() {
        #expect(others.notchPart == .none)
        var blank = ClaudeSession(id: "chat-2", cwd: "/w/landing", status: .idle, since: fixedNow, lastEventAt: fixedNow)
        blank.isBlank = true
        others.update([seen(.mini, connected), seen(.studio, connected, name: "Studio")])
        others.receive(.made([.made("chat-1", title: "Fix the flash"), MacChat(blank, title: nil, tmuxSession: nil)]), from: .mini)
        let (part, id) = (others.notchPart, "\(MacID.mini.text)/chat-1")
        #expect(part.sessions.map(\.id) == [id] && part.titles[id] == "Fix the flash")
        #expect(part.macName(ofChat: id) == "Mac mini" && part.macName(ofChat: "chat-1") == nil)
    }
}
