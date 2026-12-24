import Foundation
import Testing
@testable import Workdeck

/// The chats of the added Macs, as this one has them (other Macs spec §4, §6).
@MainActor
struct OtherMacsTests {
    private final class Changes {
        var all: [MacID] = []
    }

    private let clock = ManualClock()
    private let others: OtherMacs
    private let changes = Changes()
    private let connected = MacStatus.connected(since: fixedNow)

    init() {
        others = OtherMacs(clock: clock)
        others.onChange = { [changes] in changes.all.append($0) }
    }

    private func seen(_ id: MacID, _ status: MacStatus, name: String = "Mac mini") -> SeenMac {
        SeenMac(id: id, name: name, fullName: name, version: "1.5.0", status: status)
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
        clock.advance(by: .milliseconds(250))
        others.receive(.made([.made()]), from: .mini)
        #expect(changes.all.isEmpty)
        others.update([seen(.mini, connected, name: "Office")])
        #expect(others.sessions.count == 1 && others.name(of: .mini) == "Office")
        #expect(changes.all == [.mini])
    }

    // MARK: How often

    private func titled(_ title: String) -> MacState { .made([.made("chat-1", title: title)]) }
    private var title: String? { others.titles["\(MacID.mini.text)/chat-1"] }

    private func waitFor(_ condition: () -> Bool) async -> Bool {
        var time = OwnTime(.seconds(10))
        while !condition() {
            guard time.isLeft() else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    /// The Mac there decides how many it sends, not how many are taken here.
    @Test func aFloodIsTakenFourTimesASecond() async {
        others.update([seen(.mini, connected), seen(.studio, connected)])
        changes.all = []
        for number in 0..<1000 { others.receive(titled("\(number)"), from: .mini) }
        #expect(title == "0" && changes.all == [.mini])
        // Another Mac's do not wait for it.
        others.receive(titled("Studio's"), from: .studio)
        #expect(changes.all == [.mini, .studio])
        // The newest wins, and the last is not lost.
        #expect(await clock.holds([.milliseconds(250)]))
        clock.advance(by: .milliseconds(250))
        #expect(await waitFor { title == "999" })
        #expect(changes.all == [.mini, .studio, .mini])
        for number in 1000..<2000 { others.receive(titled("\(number)"), from: .mini) }
        #expect(await clock.holds([.milliseconds(250)]))
        #expect(title == "999" && changes.all.count == 3)
        clock.advance(by: .milliseconds(250))
        #expect(await waitFor { title == "1999" })
        // After a pause one is taken at once.
        clock.advance(by: .milliseconds(250))
        others.receive(titled("later"), from: .mini)
        #expect(title == "later")
    }

    @Test func oneThatWaitsGoesWithTheLink() async {
        others.update([seen(.mini, connected)])
        for title in ["one", "two"] { others.receive(titled(title), from: .mini) }
        others.update([seen(.mini, .connected(since: fixedNow + 5))])
        #expect(await clock.holds([]))
        #expect(others.sessions.isEmpty)
        // The new link's first is taken at once.
        others.receive(titled("three"), from: .mini)
        #expect(title == "three")
        others.receive(titled("four"), from: .mini)
        others.update([])
        #expect(await clock.holds([]))
        #expect(others.titles.isEmpty)
    }

    /// Two that were worked out apart would lie in two places.
    @Test func aStateIsWorkedOutOnce() {
        others.update([seen(.mini, connected)])
        others.receive(titled("one"), from: .mini)
        let (one, other) = (others.sessions, others.sessions)
        #expect(one.withUnsafeBufferPointer { one in other.withUnsafeBufferPointer { one.baseAddress == $0.baseAddress } })
    }

    @Test func itsDescriptionNamesNothing() {
        others.update([seen(.mini, connected, name: "Sam's Mac")])
        others.receive(titled("Fix the login"), from: .mini)
        var text = "\(others.macs) \(String(reflecting: others.macs)) \(String(describing: others))"
        dump(others.macs, to: &text)
        dump(others, to: &text)
        for word in ["Sam", "login", "api-server", "chat-1"] { #expect(!text.contains(word), "\(text)") }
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
        #expect(part.macNames(ofChat: id)?.name == "Mac mini" && part.macNames(ofChat: "chat-1") == nil)
    }
}
