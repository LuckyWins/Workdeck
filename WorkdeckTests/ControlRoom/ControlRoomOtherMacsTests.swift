import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Workdeck

/// Other Macs' chats in Control Room's grid (other Macs spec §6, §7). No `ssh` runs: a script or `/usr/bin/true` stands for it.
@MainActor
@Suite(.serialized)
struct ControlRoomOtherMacsTests {
    private typealias Views = ControlRoomGridViewsTests

    private let fixture = ControlRoomFixture()
    private let defaults = makeTestDefaults()
    /// The link's time, and that of the tries to attach again.
    private let link = ManualClock()
    private let tries = ManualClock()
    private let seen = Seen()

    @MainActor private final class Seen {
        var broughtForward = 0
        var keyboardToList = 0
        /// The window's keyboard was taken from whoever had it.
        var letGo = 0
    }

    private struct Room {
        let room: ControlRoomController
        let grid: ControlRoomGridController
        let others: OtherMacs
    }

    private static func name(_ session: String, on mac: MacID = .mini) -> String { MacChatID.make(mac, session)! }

    private func mac(_ status: MacStatus = .connected(since: fixedNow), _ id: MacID = .mini, _ name: String = "Mac mini") -> SeenMac {
        SeenMac(id: id, name: name, fullName: name, version: "1.6.0", status: status)
    }

    /// Next to `chats` of this Mac, in tmux sessions of their names, `macs` with a link and no state yet.
    private func make(chats: [String] = [], macs: [SeenMac]? = nil, grid setup: ControlRoomGrid? = nil, there: [MacChat]? = nil,
                      open: Bool = true) async -> Room {
        fixture.lists.claude = chats.map { ClaudeSession(id: $0, cwd: "/p/Workdeck", status: .idle, since: fixedNow, lastEventAt: fixedNow) }
        fixture.tmux.names = Dictionary(uniqueKeysWithValues: chats.map { ($0, $0) })
        if let setup { ControlRoomGridStore(defaults: defaults).save(setup) }
        let others = OtherMacs(clock: link)
        let room = fixture.makeController(otherMacs: others)
        let (seen, tries) = (seen, tries)
        let grid = ControlRoomGridController(
            controlRoom: room, store: ControlRoomGridStore(defaults: defaults), bringForward: { seen.broughtForward += 1 },
            clock: { tries.now }, sleep: { try await tries.sleep(for: $0) }
        )
        grid.giveListKeyboard = { seen.keyboardToList += 1 }
        grid.takeKeyboardForCard = {
            seen.letGo += 1
            return nil
        }
        room.onOpenChange = { grid.windowOpenChanged($0) }
        others.onChange = { room.otherMacChanged($0) }
        others.update(macs ?? [mac()])
        let made = Room(room: room, grid: grid, others: others)
        if let there { say(there, in: made) }
        if open {
            room.isOpen = true
            await room.settle()
        }
        return made
    }

    private func say(_ chats: [MacChat], from id: MacID = .mini, in made: Room) {
        link.advance(by: .seconds(1))
        made.others.receive(.made(chats), from: id)
    }

    private func stored() -> ControlRoomGrid { ControlRoomGridStore(defaults: defaults).load() }

    // MARK: Which chats there are

    @Test func theirChatsStandBesideThisMacsInTheGridAndTheListOnly() async {
        let made = await make(chats: ["a"], there: [
            .made("c1", .waiting, title: "Fix login", tmuxSession: "a"), .made("c2", title: "In an editor"),
        ])
        let there = Self.name("a")
        #expect(Set(made.room.tmuxChats.keys) == ["a", there])
        #expect(made.room.tmuxChats[there]?.title == "Fix login")
        #expect(Set(made.room.listedLive.map(\.id)) == ["a", Self.name("c1"), Self.name("c2")])
        // The feed, the field and `@all` go by these.
        #expect(made.room.live.map(\.id) == ["a"])
        #expect(made.room.liveChatPlaces.count == 1)
        made.others.update([])
        #expect(Set(made.room.tmuxChats.keys) == ["a"] && made.room.listedLive.map(\.id) == ["a"])
        made.room.isOpen = false
        #expect(made.room.tmuxChats.isEmpty && made.room.listedLive.isEmpty)
    }

    /// Two chats may name one tmux session there: a stranger's words, and no reason to stop.
    @Test func twoChatsOfOneSessionAreOnePane() async {
        let made = await make(there: [.made("c1", tmuxSession: "x"), .made("c2", tmuxSession: "x")])
        #expect(Array(made.room.tmuxChats.keys) == [Self.name("x")])
        #expect(made.grid.grid.onScreen == [Self.name("x")])
        made.room.isOpen = false
    }

    /// A chat there whose ID, session name and project are also some of this Mac's: nothing here is looked up or done.
    @Test func nothingOfItsMacIsLookedUpHere() async {
        let chat = ClaudeSession(id: "a", cwd: "/tmp", status: .waiting, since: fixedNow, lastEventAt: fixedNow)
        let made = await make(chats: ["a"], there: [MacChat(chat, title: "T", tmuxSession: "a")])
        let (room, grid, there) = (made.room, made.grid, Self.name("a"))
        #expect(room.tmuxChats[there]?.chat.project == "tmp")
        #expect(room.projectFolder(named: "tmp") == nil)
        #expect(room.projectFolder(ofChat: there) == nil)
        #expect(room.writableChat(there) == nil)
        #expect(room.unknownTmuxSession(ofChat: there) == nil)
        #expect(room.process(ofChat: there, inTmuxSession: there) == nil && room.process(ofChat: "a", inTmuxSession: there) == nil)
        #expect(room.lastProcess(ofChat: there) == nil)
        #expect(!room.isRunning(chat: there) && !room.tmuxLists(there) && room.tmuxSessionIsShared(there) == nil)
        #expect(await !room.tmuxSessionIsGone(there))
        #expect(await !room.endTmuxSession(there))
        #expect(room.loadChats.values.allSatisfy { !$0.contains(there) })
        room.open(there)
        await room.settle()
        #expect(fixture.tmux.attached.isEmpty && fixture.tmux.openedInTerminal.isEmpty && fixture.tmux.endRequests.isEmpty)
        // The limit card, a move to another account, and going on with a chat that ended.
        grid.accountsOn = { ["main", "work"] }
        #expect(grid.canContinueElsewhere("a") && !grid.canContinueElsewhere(there))
        #expect(grid.chatToMove(there) == nil && grid.limitSwitch(forChat: there) == nil)
        #expect(grid.beginMove(of: there, in: nil, as: "n") == .paneChanged)
        #expect(room.listedLive.filter { $0.id == there }.allSatisfy { !grid.canContinueEnded($0) })
        room.isOpen = false
    }

    // MARK: Panes

    @Test func theFillTreatsAllMacsAlike() async {
        func chat(_ id: String, _ status: SessionStatus, _ ago: TimeInterval) -> ClaudeSession {
            let time = fixture.now.addingTimeInterval(-ago)
            return ClaudeSession(id: id, cwd: "/p/api-server", status: status, since: time, lastEventAt: time)
        }
        // As this Mac's own go: the one that waits first, then the newest; two panes, so the order shows.
        let here = [chat("old", .idle, 300), chat("asks", .waiting, 200), chat("new", .idle, 100)]
        let layout = ControlRoomGrid(layout: .twoByOne, slots: [])
        let local = await make(grid: layout, open: false)
        fixture.lists.claude = here
        fixture.tmux.names = ["old": "old", "asks": "asks", "new": "new"]
        local.room.isOpen = true
        await local.room.settle()
        #expect(local.grid.grid.onScreen == ["asks", "new"])
        local.room.isOpen = false
        // Three of one session name, on three Macs.
        ControlRoomGridStore(defaults: defaults).save(layout)
        let made = await make(macs: [mac(), mac(.connected(since: fixedNow), .studio, "Studio")], open: false)
        fixture.lists.claude = [chat("x", .idle, 300)]
        fixture.tmux.names = ["x": "x"]
        say([MacChat(chat("c1", .waiting, 200), title: nil, tmuxSession: "x")], in: made)
        say([MacChat(chat("c1", .idle, 100), title: nil, tmuxSession: "x")], from: .studio, in: made)
        made.room.isOpen = true
        await made.room.settle()
        #expect(made.grid.grid.onScreen == [Self.name("x"), Self.name("x", on: .studio)] && made.grid.grid.pinned.isEmpty)
        made.room.isOpen = false
    }

    @Test func openTakesTheSamePaneAsALocalOne() async {
        let setup = ControlRoomGrid(layout: .twoByOne, slots: ["a", nil], pinned: [0, 1])
        let made = await make(chats: ["a"], grid: setup, there: [.made("c1", tmuxSession: "x")])
        #expect(made.grid.show(session: Self.name("x"), isNew: false))
        #expect(made.grid.grid.session(in: 1) == Self.name("x") && made.grid.isPinned(1))
        #expect(made.grid.focusRequest == 1 && seen.broughtForward == 1)
        made.room.isOpen = false
    }

    /// The notch's way in: the pane takes the keyboard; with the window closed, once it is open. A chat outside tmux, or one with
    /// no pane, only brings Control Room forward.
    @Test func theNotchOpensAChatInItsPane() async {
        let setup = ControlRoomGrid(layout: .twoByOne, slots: ["a", nil], pinned: [0, 1])
        let made = await make(chats: ["a"], grid: setup, there: [.made("c1", tmuxSession: "x"), .made("c2")], open: false)
        made.grid.showOtherMacsChat(Self.name("c1"))
        #expect(seen.broughtForward == 1 && made.grid.grid.slot(of: Self.name("x")) == nil)
        made.room.isOpen = true
        await made.room.settle()
        #expect(made.grid.grid.session(in: 1) == Self.name("x") && made.grid.focusRequest == 1)
        #expect(seen.broughtForward == 1)
        made.grid.focusHandled()
        made.grid.showOtherMacsChat(Self.name("c2"))
        #expect(seen.broughtForward == 2 && made.grid.focusRequest == nil)
        made.grid.showOtherMacsChat(Self.name("c1"))
        #expect(seen.broughtForward == 3 && made.grid.focusRequest == 1)
        #expect(fixture.tmux.openedInTerminal.isEmpty)
        made.room.isOpen = false
    }

    @Test func offlineKeepsItsPlaceAndGivesUpTheKeyboard() async {
        let made = await make(chats: ["a", "b"], grid: ControlRoomGrid(layout: .twoByOne, slots: ["a"], pinned: [0]),
                              there: [.made("c1", .waiting, tmuxSession: "x")])
        let there = Self.name("x")
        #expect(made.grid.grid.session(in: 1) == there && made.grid.mayAttach(there))
        made.grid.keyboardSlot = 1
        let since = fixture.now
        made.others.update([mac(.offline(.noAnswer, since: since))])
        #expect(made.grid.place(of: there) == .offline(mac: "Mac mini", since: since))
        #expect(made.grid.keyboardSlot == nil && seen.letGo == 1 && seen.keyboardToList == 0, "nobody gets it")
        made.grid.clientEnded(there)
        // Neither ended nor empty: b, which waits for a pane, does not get it from the fill, and its terminal stays.
        #expect(!made.grid.isEnded(there) && !made.grid.isDetached(there) && made.grid.mayAttach(there))
        fixture.lists.claude[1].status = .waiting
        made.room.receive([], from: .claudeCode)
        await made.room.settle()
        #expect(made.grid.grid.session(in: 1) == there)
        // ⌥2 does not type into the last screen.
        made.grid.focus(1)
        #expect(made.grid.focusRequest == nil && seen.keyboardToList == 1)
        // Open may take it.
        #expect(made.grid.show(session: "b", isNew: false))
        #expect(made.grid.grid.session(in: 1) == "b")
        made.room.isOpen = false
    }

    @Test func backOnlineItAttachesAgainQuietly() async {
        let made = await make(there: [.made("c1", tmuxSession: "x")])
        let there = Self.name("x")
        made.others.update([mac(.offline(.noAnswer, since: fixedNow))])
        made.grid.clientEnded(there)
        made.others.update([mac(.connected(since: fixedNow.addingTimeInterval(60)))])
        // Linked, and not told yet which chats run.
        #expect(made.grid.place(of: there) == .connecting(mac: "Mac mini"))
        #expect(made.grid.attaches[there, default: 0] == 0)
        say([.made("c1", tmuxSession: "x")], in: made)
        #expect(made.grid.place(of: there) == .attached && made.grid.attaches[there] == 1)
        #expect(!made.grid.endedClients.contains(there))
        #expect(made.grid.focusRequest == nil && made.grid.keyboardSlot == nil && seen.broughtForward == 0)
        // Another state of the same link changes no terminal.
        say([.made("c1", .waiting, tmuxSession: "x")], in: made)
        #expect(made.grid.attaches[there] == 1)
        made.room.isOpen = false
    }

    @Test func removedThereIsNotTriedAgain() async {
        let made = await make(there: [.made("c1", tmuxSession: "x")])
        let there = Self.name("x")
        made.grid.clientEnded(there)
        #expect(await tries.holds([.seconds(1)]))
        made.others.update([mac(.offline(.removedThere, since: fixedNow))])
        #expect(await tries.holds([]))
        tries.advance(by: .seconds(60))
        #expect(made.grid.attaches[there, default: 0] == 0)
        made.room.isOpen = false
    }

    @Test func aClientThatEndsIsStartedAgainAFewTimes() async {
        let made = await make(there: [.made("c1", tmuxSession: "x")])
        let there = Self.name("x")
        for (index, pause) in [1, 2, 5, 10].enumerated() {
            made.grid.clientEnded(there)
            #expect(!made.grid.isDetached(there))
            #expect(await tries.holds([.seconds(pause)]))
            tries.advance(by: .seconds(pause))
            await ControlRoomHosting.poll { made.grid.attaches[there] == index + 1 }
            #expect(made.grid.attaches[there] == index + 1)
        }
        made.grid.clientEnded(there)
        #expect(made.grid.isDetached(there) && tries.left.isEmpty)
        // A click is the user's own try, and one only, unless it holds: an `ssh` that waits for an answer does not.
        made.grid.attachAgain(there)
        #expect(made.grid.attaches[there] == 5 && !made.grid.isDetached(there))
        tries.advance(by: .seconds(60))
        made.grid.clientDrew(there, attempt: 5)
        tries.advance(by: .seconds(9))
        made.grid.clientEnded(there)
        #expect(made.grid.isDetached(there))
        made.grid.attachAgain(there)
        made.grid.clientDrew(there, attempt: 6)
        tries.advance(by: .seconds(10))
        made.grid.clientEnded(there)
        #expect(await tries.holds([.seconds(1)]))
        made.room.isOpen = false
        #expect(await tries.holds([]))
    }

    /// Whatever that Mac says between them, the tries go on where they were.
    @Test func aMacCannotHaveItTriedMoreOften() async {
        let made = await make(there: [.made("c1", tmuxSession: "x")])
        let there = Self.name("x")
        for _ in 0..<5 {
            made.grid.clientEnded(there)
            say([], in: made)
            say([.made("c1", tmuxSession: "x")], in: made)
        }
        #expect(made.grid.attaches[there, default: 0] == 0 && !made.grid.isDetached(there))
        for (index, pause) in [1, 2, 5, 10].enumerated() {
            #expect(await tries.holds([.seconds(pause)]))
            tries.advance(by: .seconds(pause))
            await ControlRoomHosting.poll { made.grid.attaches[there] == index + 1 }
            made.grid.clientEnded(there)
            say([], in: made)
            say([.made("c1", tmuxSession: "x")], in: made)
        }
        #expect(made.grid.isDetached(there) && made.grid.attaches[there] == 4)
        // A new link is attached to at once, and once.
        made.others.update([mac(.offline(.noAnswer, since: fixedNow))])
        made.others.update([mac(.connected(since: fixedNow.addingTimeInterval(60)))])
        say([.made("c1", tmuxSession: "x")], in: made)
        #expect(made.grid.attaches[there] == 5)
        made.grid.clientEnded(there)
        #expect(made.grid.isDetached(there))
        made.room.isOpen = false
    }

    /// The grid as Workdeck starts: a pane kept for a Mac that is not linked yet waits for it.
    @Test func aKeptPaneConnectsAfterALaunch() async {
        let there = Self.name("x")
        let made = await make(chats: ["a"], macs: [mac(.connecting)], grid: ControlRoomGrid(layout: .twoByOne, slots: [there]))
        #expect(made.grid.grid.session(in: 0) == there && made.grid.place(of: there) == .connecting(mac: "Mac mini"))
        #expect(!made.grid.mayAttach(there))
        made.others.update([mac()])
        #expect(!made.grid.mayAttach(there))
        say([.made("c1", tmuxSession: "x")], in: made)
        #expect(made.grid.mayAttach(there) && made.grid.grid.session(in: 0) == there)
        made.room.isOpen = false
    }

    /// That Mac could not list its tmux: the chat is there, its session is not known.
    @Test func aChatWithoutItsSessionYetKeepsItsPane() async {
        let there = Self.name("x")
        let made = await make(macs: [mac(.connecting)], grid: ControlRoomGrid(layout: .twoByOne, slots: [there], pinned: [0]))
        made.others.update([mac()])
        say([.made("x")], in: made)
        #expect(made.grid.grid.session(in: 0) == there && stored().isPinned(0))
        #expect(made.grid.place(of: there) == .connecting(mac: "Mac mini") && !made.grid.mayAttach(there))
        say([.made("x", tmuxSession: "x")], in: made)
        #expect(made.grid.mayAttach(there))
        // One that was on screen when the link broke has not ended, and attaches once its session is known.
        made.others.update([mac(.offline(.noAnswer, since: fixedNow))])
        made.grid.clientEnded(there)
        made.others.update([mac(.connected(since: fixedNow.addingTimeInterval(60)))])
        say([.made("x")], in: made)
        #expect(!made.grid.isEnded(there) && made.grid.attaches[there, default: 0] == 0)
        say([.made("x", tmuxSession: "x")], in: made)
        #expect(made.grid.attaches[there] == 1 && !made.grid.endedClients.contains(there))
        // It goes on outside tmux: its session is gone.
        made.grid.clientEnded(there)
        say([.made("x")], in: made)
        #expect(made.grid.isEnded(there))
        made.room.isOpen = false
    }

    /// Between the two chats of a `/clear` there is none. A new link that has none is no such gap.
    @Test func aHiddenPaneKeepsItsChatOverAClear() async {
        let there = Self.name("x")
        let setup = ControlRoomGrid(layout: .twoByTwo, slots: ["a", nil, nil, there], pinned: [0, 3])
        let made = await make(chats: ["a"], grid: setup, there: [.made("c1", tmuxSession: "x")])
        made.grid.setLayout(.twoByOne)
        say([], in: made)
        #expect(stored().session(in: 3) == there)
        say([.made("c2", tmuxSession: "x")], in: made)
        made.grid.setLayout(.twoByTwo)
        #expect(made.grid.grid.session(in: 3) == there && made.grid.mayAttach(there))
        // Gone for good, it leaves the pane as that comes on screen.
        made.grid.setLayout(.twoByOne)
        say([], in: made)
        made.grid.setLayout(.twoByTwo)
        #expect(made.grid.grid.session(in: 3) == nil)
        made.grid.place(there, in: 3)
        made.grid.setLayout(.twoByOne)
        made.others.update([mac(.offline(.noAnswer, since: fixedNow))])
        made.others.update([mac(.connected(since: fixedNow.addingTimeInterval(60)))])
        say([], in: made)
        #expect(made.grid.grid.session(in: 3) == nil && stored().session(in: 3) == nil)
        made.room.isOpen = false
    }

    /// After a `/clear` there, before the next prompt, the link breaks and comes back.
    @Test func aBlankChatKeepsItsPaneOverABreak() async {
        let made = await make(there: [.made("c1", title: "Old", tmuxSession: "x")])
        let there = Self.name("x")
        say([.blank("c2", tmuxSession: "x")], in: made)
        #expect(made.grid.place(of: there) == .attached && made.room.tmuxChats[there]?.title == nil)
        made.others.update([mac(.offline(.noAnswer, since: fixedNow))])
        made.grid.clientEnded(there)
        made.others.update([mac(.connected(since: fixedNow.addingTimeInterval(60)))])
        say([.blank("c2", tmuxSession: "x")], in: made)
        #expect(made.grid.grid.slot(of: there) == 0 && made.grid.place(of: there) == .attached && !made.grid.isEnded(there))
        #expect(made.grid.attaches[there] == 1 && !made.grid.endedClients.contains(there))
        made.room.isOpen = false
    }

    @Test func aBlankChatKeepsItsPaneOverAReopening() async {
        let setup = ControlRoomGrid(layout: .twoByTwo, slots: ["a", nil, Self.name("x"), Self.name("y")], pinned: [0, 2])
        let made = await make(chats: ["a"], grid: setup, there: [.blank("c1", tmuxSession: "x"), .blank("c2", tmuxSession: "y")])
        for _ in 0..<2 {
            #expect(made.grid.grid.session(in: 2) == Self.name("x") && made.grid.grid.session(in: 3) == Self.name("y"))
            #expect(made.grid.grid.isPinned(2) && !made.grid.grid.isPinned(3) && made.grid.mayAttach(Self.name("x")))
            made.room.isOpen = false
            made.room.isOpen = true
            await made.room.settle()
        }
        made.room.isOpen = false
    }

    /// Of a blank chat in no pane only the list has a row: the fill, the picker, the counts and the notch have it once it has a
    /// prompt.
    @Test func aBlankChatInNoPaneIsInTheListOnly() async throws {
        let made = await make(chats: ["a"], there: [.blank("c1", tmuxSession: "x")])
        let there = Self.name("x")
        #expect(made.grid.grid.onScreen == ["a"] && made.grid.counts.total == 1 && made.room.listedLive.map(\.id) == ["a", Self.name("c1")])
        #expect(made.room.live.map(\.id) == ["a"] && made.room.composerChats.map(\.sessionID) == ["a"] && made.room.loadChats.isEmpty)
        func picker() -> [String] {
            ControlRoomPanePickerView.sections(grid: made.grid, controlRoom: made.room, slot: 1, query: "", now: fixture.now).flatMap(\.1).map(\.id)
        }
        #expect(picker() == ["a"])
        let part = try #require(made.room.listParts.last)
        #expect(part.mac == .mini && part.chats.map(\.isBlank) == [true] && made.others.notchPart == .none)
        let heading = ControlRoomMacHeading(part: part, mac: made.others.macs.first, macs: nil, grid: nil)
        #expect(heading.label(now: fixture.now).note == "1 chat")
        let blank = try #require(part.chats.first)
        let text = ControlRoomSidebar.text(of: blank, in: made.room)
        #expect((text.title, text.line, text.isQuiet) == ("new chat", "No message yet", true))
        #expect(made.grid.accepts([try #require(ControlRoomSidebar.dragPayload(for: blank))], in: 1))
        made.room.pick(.chat(Self.name("c1")))
        #expect(made.room.picked == .chat(Self.name("c1")))
        say([.made("c1", tmuxSession: "x")], in: made)
        #expect(made.grid.grid.slot(of: there) != nil && made.grid.counts.total == 2 && made.others.notchPart != .none)
        #expect(made.room.listParts.last?.chats.map(\.id) == part.chats.map(\.id) && made.room.listParts.last?.chats.first?.isBlank == false)
        #expect(made.room.picked == .chat(Self.name("c1")))
        // In a pane, the picker says so.
        say([.blank("c2", tmuxSession: "x")], in: made)
        #expect(made.grid.counts.total == 2 && Set(picker()) == ["a"], "its own pane's is left out")
        made.grid.setLayout(.twoByTwo)
        #expect(made.grid.grid.slot(of: there) == 1)
        made.room.isOpen = false
    }

    /// It opens as any other chat there.
    @Test func aBlankChatOpensInAPane() async {
        let made = await make(there: [.blank("c1", tmuxSession: "x")])
        #expect(made.grid.grid.onScreen.isEmpty)
        made.grid.openOtherMacsChat(Self.name("c1"))
        #expect(made.grid.grid.onScreen == [Self.name("x")] && made.grid.mayAttach(Self.name("x")))
        made.room.isOpen = false
    }

    /// A second agent at its prompt beside the first, in a split of the same session.
    @Test func aBlankChatHidesNoOtherOfItsSession() async {
        let made = await make(there: [])
        var blank = ClaudeSession(id: "c2", cwd: "/w/api-server", status: .idle, since: fixedNow, lastEventAt: fixedNow + 60)
        blank.isBlank = true
        let chats = [MacChat.made("c1", .waiting, tmuxSession: "x"), MacChat(blank, title: nil, tmuxSession: "x")]
        for order in [chats, chats.reversed()] {
            say(order, in: made)
            #expect(made.room.tmuxChats[Self.name("x")]?.chat.sessionID == Self.name("c1"))
            #expect(made.grid.counts.total == 1 && made.grid.grid.slot(of: Self.name("x")) != nil)
        }
        made.room.isOpen = false
    }

    @Test func aChatThatIsGoneEmptiesItsPane() async {
        let there = Self.name("x")
        let made = await make(macs: [mac(.connecting)], grid: ControlRoomGrid(layout: .twoByOne, slots: [there], pinned: [0]))
        made.others.update([mac()])
        say([], in: made)
        #expect(made.grid.grid.session(in: 0) == nil && stored().session(in: 0) == nil)
        // The state is there before the window opens.
        made.room.isOpen = false
        ControlRoomGridStore(defaults: defaults).save(ControlRoomGrid(layout: .twoByOne, slots: [there], pinned: [0]))
        made.room.isOpen = true
        await made.room.settle()
        #expect(made.grid.grid.session(in: 0) == nil)
        made.room.isOpen = false
    }

    /// One that was on screen stays with its last screen, "ended", as this Mac's does.
    @Test func aChatThatEndsOnScreenSaysSo() async {
        let made = await make(there: [.made("c1", tmuxSession: "x")])
        let there = Self.name("x")
        made.grid.clientEnded(there)
        say([], in: made)
        #expect(made.grid.isEnded(there) && made.grid.grid.slot(of: there) == 0)
        #expect(await tries.holds([]))
        // The Mac is removed here: its panes go.
        made.others.update([])
        #expect(made.grid.grid.slot(of: there) == nil)
        made.room.isOpen = false
    }

    @Test func aMacsClearMovesThePane() async {
        let made = await make(there: [.made("c1", title: "Old", tmuxSession: "x")])
        let there = Self.name("x")
        // Between the two there is no chat, and the pane stays as it is.
        say([], in: made)
        #expect(made.grid.grid.slot(of: there) == 0 && made.grid.mayAttach(there) && !made.grid.isEnded(there))
        say([.made("c2", title: "New", tmuxSession: "x")], in: made)
        #expect(made.grid.grid.slot(of: there) == 0 && made.room.tmuxChats[there]?.title == "New")
        #expect(made.grid.attaches[there, default: 0] == 0)
        made.room.isOpen = false
    }

    /// × takes the terminal away, not the chat: no question, nothing asked of tmux, and the fill does not bring it back.
    @Test func closingItEndsOnlyTheTerminal() async {
        let made = await make(chats: ["x"], there: [.made("c1", .waiting, tmuxSession: "x")])
        let there = Self.name("x")
        let slot = made.grid.grid.slot(of: there)!
        await made.grid.close(slot, session: there)
        #expect(made.grid.closeConfirmation == nil && fixture.tmux.endRequests.isEmpty)
        #expect(made.grid.grid.slot(of: there) == nil)
        say([.made("c1", .idle, tmuxSession: "x")], in: made)
        #expect(made.grid.grid.slot(of: there) == nil && made.room.tmuxChats[there] != nil)
        // Another chat in that session, after a `/clear` there, was not closed.
        say([.made("c2", .idle, tmuxSession: "x")], in: made)
        #expect(made.grid.grid.slot(of: there) != nil)
        if let slot = made.grid.grid.slot(of: there) { await made.grid.close(slot, session: there) }
        #expect(made.grid.grid.slot(of: there) == nil)
        // Opened again it is a chat as any.
        #expect(made.grid.show(session: there, isNew: false))
        #expect(made.grid.grid.slot(of: there) != nil)
        made.room.isOpen = false
    }

    /// Its chat is not known then: the one its session comes back with is the one that was closed.
    @Test(arguments: [MacStatus.offline(.noAnswer, since: fixedNow), .connected(since: fixedNow.addingTimeInterval(30))])
    func closingAPaneWhoseMacIsAwayLasts(status: MacStatus) async {
        let made = await make(there: [.made("c1", .waiting, tmuxSession: "x")])
        let there = Self.name("x")
        made.others.update([mac(status)])
        #expect(made.grid.isAway(there))
        await made.grid.close(made.grid.grid.slot(of: there)!, session: there)
        #expect(made.grid.grid.slot(of: there) == nil)
        made.others.update([mac(.connected(since: fixedNow.addingTimeInterval(60)))])
        for status in [SessionStatus.waiting, .idle] {
            say([.made("c1", status, tmuxSession: "x")], in: made)
            #expect(made.grid.grid.slot(of: there) == nil && made.room.tmuxChats[there] != nil)
        }
        // Another chat in it was not closed.
        say([.made("c2", tmuxSession: "x")], in: made)
        #expect(made.grid.grid.slot(of: there) != nil)
        made.room.isOpen = false
    }

    @Test func onlyIDsAreStored() async throws {
        let made = await make(there: [.made("c1", title: "Secret title", tmuxSession: "x")])
        made.grid.togglePin(0)
        made.room.isOpen = false
        // Whatever its name; what every app reads (the user's language, say) is no key of ours.
        let common = makeTestDefaults().dictionaryRepresentation()
        let all = "\(defaults.dictionaryRepresentation().filter { common[$0.key] == nil })"
        #expect(all.contains(MacID.mini.text + "/x"))
        for word in ["Secret", "Mac mini", "api-server", "sam"] { #expect(!all.contains(word), "\(word)") }
    }

    @Test func whereAPaneIsTellsNoName() {
        for place in [ControlRoomPanePlace.connecting(mac: "Mac mini"), .offline(mac: "Mac mini", since: nil)] {
            #expect(!"\(place)\(String(reflecting: place))\(Array(Mirror(reflecting: place).children))".contains("Mac mini"))
        }
    }

    // MARK: On screen

    private func shown(_ made: Room, tmux: ControlRoomPaneTmux, _ body: (NSWindow) async throws -> Void) async throws {
        let macs = try ControlRoomMacsFixture()
        made.grid.macs = macs.macs
        try await Views.show(ControlRoomGridView(grid: made.grid, controlRoom: made.room).environment(\.controlRoomPaneTmux, tmux),
                             size: CGSize(width: 900, height: 620), body)
    }

    /// A client that prints the session it was given and stays.
    private static func client() -> ControlRoomPaneTmux {
        ControlRoomPaneTmux(binary: { URL(filePath: "/usr/bin/true") }, socketName: "workdeck-test-none", remote: { _, mac, session in
            ("/bin/sh", ["-c", "printf '\\033[?1049hscreen of %s' \"$1\"; exec /bin/sleep 60", "sh", mac.text.prefix(4) + " " + session])
        })
    }

    @Test(.hangGuard) func twoPanesOfOneNameAreTwoTerminals() async throws {
        let made = await make(macs: [mac(), mac(.connected(since: fixedNow), .studio, "Studio")])
        say([.made("c1", tmuxSession: "x")], in: made)
        say([.made("c1", tmuxSession: "x")], from: .studio, in: made)
        try await shown(made, tmux: Self.client()) { window in
            @MainActor func screens() -> Set<String> {
                Set(Views.terminals(in: window).map { Views.screen(of: $0).trimmingCharacters(in: .whitespacesAndNewlines) })
            }
            let both = Set([MacID.mini, .studio].map { "screen of \($0.text.prefix(4)) x" })
            await Views.expectSoon("not both screens") { screens().isSuperset(of: both) }
            #expect(Views.terminals(in: window).allSatisfy { $0.showsAnotherMac })
        }
        made.room.isOpen = false
    }

    /// A local session and one there of the same name: each key goes to the pane it is typed in.
    @Test(.hangGuard) func typingStaysWithItsMac() async throws {
        let made = await make(chats: ["x"], there: [.made("c1", tmuxSession: "x")])
        let there = Self.name("x")
        let echo = Views.echoingClient
        let script = echo.binary()!.path
        let tmux = ControlRoomPaneTmux(binary: echo.binary, socketName: echo.socketName, remote: { _, _, _ in ("/bin/sh", [script]) })
        try await shown(made, tmux: tmux) { window in
            await Views.expectSoon("not both ready") { Views.terminals(in: window).filter { Views.screen(of: $0).contains("ready") }.count == 2 }
            let mine = try #require(Views.terminals(in: window).first { !$0.showsAnotherMac })
            let theirs = try #require(Views.terminals(in: window).first { $0.showsAnotherMac })
            for (name, letter, terminal, other) in [("x", "a", mine, theirs), (there, "b", theirs, mine)] {
                made.grid.focus(try #require(made.grid.grid.slot(of: name)))
                await Views.expectSoon("no keyboard") { window.firstResponder === terminal }
                Views.press(letter, characters: letter, modifiers: [], keyCode: 0, in: window)
                let code = String(format: "<%02x>", letter.utf8.first!)
                await Views.expectSoon("not typed") { Views.screen(of: terminal).contains(code) }
                #expect(!Views.screen(of: other).contains(code))
            }
        }
        made.room.isOpen = false
    }

    enum Loss: CaseIterable { case offline, removedHere, gone }

    /// The user types on as the pane goes: a chat of this Mac is the list's pick, and the Return must not open it.
    /// With a card open meanwhile, it is the card's answer that would hand it on.
    @Test(.hangGuard, arguments: Loss.allCases, [false, true]) func aPaneThatGoesLeavesTheKeyboardToNobody(how: Loss, underACard: Bool) async throws {
        let made = await make(chats: ["a"], there: [.made("c1", tmuxSession: "x")], open: false)
        let there = Self.name("x")
        let macs = try ControlRoomMacsFixture()
        made.grid.macs = macs.macs
        defer { withExtendedLifetime(macs) {} }
        let view = ControlRoomWindow(controller: made.room, grid: made.grid).environment(\.controlRoomPaneTmux, Self.client())
        try await Views.show(view, size: CGSize(width: 1400, height: 800)) { window in
            await Views.expectSoon("no pane") { made.grid.grid.slot(of: there) != nil && Views.terminals(in: window).contains { $0.showsAnotherMac } }
            made.room.pick(.chat("a"))
            made.grid.focus(made.grid.grid.slot(of: there)!)
            await Views.expectSoon("no keyboard") { (window.firstResponder as? ControlRoomTerminal)?.showsAnotherMac == true && made.grid.keyboardSlot != nil }
            if underACard {
                #expect(made.grid.openAddMac())
                ControlRoomHosting.spin(0.3)
                #expect(made.grid.showsCard)
            }
            switch how {
            case .offline: made.others.update([mac(.offline(.noAnswer, since: fixture.now))])
            case .removedHere: made.others.update([])
            case .gone:
                made.grid.clientEnded(there)
                say([], in: made)
            }
            if underACard {
                ControlRoomHosting.spin(0.2)
                made.grid.dialogs.close()
            }
            ControlRoomHosting.spin(0.3)
            #expect(made.grid.keyboardSlot == nil && !(window.firstResponder is NSTableView) && !(window.firstResponder is NSText))
            for (key, code) in [("k", 40), ("\r", 36)] as [(String, UInt16)] {
                Views.press(key, characters: key, modifiers: [], keyCode: code, in: window)
            }
            ControlRoomHosting.spin(0.2)
            #expect(made.grid.focusRequest == nil && made.grid.keyboardSlot == nil && fixture.tmux.attached.isEmpty)
            #expect(made.room.composer.text(in: .chat("a")).isEmpty)
            // Back, it does not take it.
            if how == .offline {
                made.others.update([mac(.connected(since: fixedNow.addingTimeInterval(60)))])
                say([.made("c1", tmuxSession: "x")], in: made)
                ControlRoomHosting.spin(0.3)
                #expect(made.grid.keyboardSlot == nil && !(window.firstResponder is ControlRoomTerminal))
            }
        }
        made.room.isOpen = false
    }

    /// A chat started from the card whose pane before went away: the user waits for it.
    @Test func aPaneThatAsksUnderTheCardGetsTheKeyboard() async throws {
        let made = await make(chats: ["a"], there: [.made("c1", tmuxSession: "x")])
        let macs = try ControlRoomMacsFixture()
        made.grid.macs = macs.macs
        defer { withExtendedLifetime(macs) {} }
        let there = try #require(made.grid.grid.slot(of: Self.name("x"))), here = try #require(made.grid.grid.slot(of: "a"))
        made.grid.focus(there)
        #expect(made.grid.focusRequest == there && made.grid.openAddMac())
        made.others.update([mac(.offline(.noAnswer, since: fixture.now))])
        made.grid.focus(here)
        made.grid.dialogs.close()
        #expect(made.grid.focusRequest == here)
        made.room.isOpen = false
    }

    /// A client that ends is started again behind its last screen, which stays, dimmed, until the new one draws: not for the
    /// line `ssh` ends with.
    @Test(.hangGuard) func aTryKeepsTheLastScreen() async throws {
        let made = await make(there: [.made("c1", tmuxSession: "x")])
        let folder = makeTemporaryDirectory()
        let script = """
        [ -e "$1/first" ] || { : > "$1/first"; printf '\\033[?1049hthe first screen'; until [ -e "$1/end" ]; do sleep 0.05; done; exit 0; }
        printf 'Connection closed'
        until [ -e "$1/go" ]; do sleep 0.05; done
        printf '\\033[?1049hthe second screen'; exec /bin/sleep 60
        """
        let tmux = ControlRoomPaneTmux(binary: { URL(filePath: "/usr/bin/true") }, socketName: "workdeck-test-none", remote: { _, _, _ in
            ("/bin/sh", ["-c", script, "sh", folder.path])
        })
        @MainActor func touch(_ name: String) { FileManager.default.createFile(atPath: folder.appending(path: name).path, contents: nil) }
        try await shown(made, tmux: tmux) { window in
            let content = try #require(window.contentView)
            @MainActor func shows(_ text: String) -> ControlRoomTerminal? {
                Views.terminals(in: window).first { Views.screen(of: $0).contains(text) }
            }
            @MainActor func saysConnecting() -> Bool {
                ControlRoomMarkdownViewTests.elements(in: content) { ($0.value(forKey: "accessibilityLabel") as? String) }
                    .contains { $0.contains("Connecting to Mac mini…") }
            }
            await Views.expectSoon("no screen") { shows("the first screen") != nil }
            let first = try #require(shows("the first screen"))
            await Views.expectSoon("not shown") { Views.dimming(of: first, in: window) == 1 && !saysConnecting() }
            touch("end")
            await Views.expectSoon("not dimmed") { Views.dimming(of: first, in: window) < 0.5 && saysConnecting() }
            #expect(await tries.holds([.seconds(1)]))
            tries.advance(by: .seconds(1))
            await Views.expectSoon("not tried") { shows("Connection closed") != nil }
            let second = try #require(shows("Connection closed"))
            #expect(shows("the first screen") === first && Views.dimming(of: first, in: window) > 0.1 && saysConnecting())
            #expect(Views.dimming(of: second, in: window) < 0.05, "only once it draws")
            touch("go")
            await Views.expectSoon("not shown") { Views.dimming(of: second, in: window) == 1 && shows("the first screen") == nil && !saysConnecting() }
        }
        made.room.isOpen = false
    }

    @Test(.hangGuard) func offlineKeepsItsPlaceAndScreen() async throws {
        let made = await make(there: [.made("c1", tmuxSession: "x")])
        try await shown(made, tmux: Self.client()) { window in
            await Views.expectSoon("no screen") { Views.terminals(in: window).contains { Views.screen(of: $0).contains("screen of") } }
            let terminal = try #require(Views.terminals(in: window).first)
            await Views.expectSoon("not shown") { Views.dimming(of: terminal, in: window) == 1 && Views.reaches(terminal, in: window) }
            made.others.update([mac(.offline(.noAnswer, since: fixture.now))])
            await Views.expectSoon("not dimmed") { Views.dimming(of: terminal, in: window) < 0.5 }
            #expect(Views.screen(of: terminal).contains("screen of") && !Views.reaches(terminal, in: window))
            // Back, it is another terminal.
            made.others.update([mac(.connected(since: fixedNow.addingTimeInterval(60)))])
            say([.made("c1", tmuxSession: "x")], in: made)
            await Views.expectSoon("no new terminal") {
                Views.terminals(in: window).contains { $0 !== terminal && Views.dimming(of: $0, in: window) == 1 }
            }
        }
        made.room.isOpen = false
    }

    /// Without the Macs' connections a pane shows no terminal at all, never this Mac's session of that name.
    @Test(.hangGuard) func itNeverRunsThisMacsTmux() async throws {
        let made = await make(there: [.made("c1", tmuxSession: "x")])
        let folder = makeTemporaryDirectory()
        let view = ControlRoomGridView(grid: made.grid, controlRoom: made.room).environment(\.controlRoomPaneTmux, Views.recordingClient(in: folder))
        try await Views.show(view, size: CGSize(width: 900, height: 620)) { window in
            await ControlRoomHosting.poll(timeout: .milliseconds(500)) { !Views.starts(in: folder).isEmpty }
            #expect(Views.terminals(in: window).isEmpty && Views.starts(in: folder).isEmpty)
        }
        made.room.isOpen = false
    }

    @Test func theWordsOfAPaneWhoseMacIsAway() {
        let calendar = fixture.calendar
        let now = calendar.date(bySettingHour: 20, minute: 10, second: 0, of: fixedNow)!
        let since = calendar.date(bySettingHour: 19, minute: 52, second: 0, of: fixedNow)!
        #expect(ControlRoomText.paneOffline("Mac mini", screenOf: since, now: now) == "Mac mini is offline. This is its screen at 19:52.")
        #expect(ControlRoomText.paneOffline("Mac mini", screenOf: nil, now: now) == "Mac mini is offline.")
        #expect(ControlRoomText.paneOffline("Mac mini", screenOf: since, now: now.addingTimeInterval(86_400))
            .hasPrefix("Mac mini is offline. This is its screen from "))
        #expect(ControlRoomText.paneConnecting(to: "Mac mini") == "Connecting to Mac mini…")
        #expect(ControlRoomText.paneCloseHelp(on: "Mac mini") == "Close here. The chat goes on on Mac mini.")
        let look = ControlRoomPaneLook.make(slot: 0, chat: nil, hasKeyboard: false, isRunning: true, now: now, isCurrent: false, isOffline: true)
        #expect(look.state == "offline" && look.border == .plain)
    }
}
