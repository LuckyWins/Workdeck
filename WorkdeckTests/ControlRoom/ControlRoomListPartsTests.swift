import Foundation
import Testing
@testable import Workdeck

/// The list's live chats, a part for each Mac (other Macs clarity spec §2).
struct ControlRoomListPartsTests {
    private func chat(_ id: String, _ project: String = "api-server", on mac: MacID? = nil, ago: TimeInterval = 60) -> ControlRoomChat {
        ControlRoomChat(
            chat: FeedChat(sessionID: mac.flatMap { MacChatID.make($0, id) } ?? id, agent: .claudeCode, project: project, account: nil),
            title: nil, status: .working, tmuxSession: nil, lastActivity: fixedNow.addingTimeInterval(-ago), preview: nil
        )
    }

    @Test func withoutMacsItIsOnePart() {
        let live = [chat("1", "Workdeck", ago: 1), chat("2", "Workdeck", ago: 9), chat("3", ago: 5)]
        let parts = ControlRoomListPart.parts(live: live, macs: [])
        #expect(parts == [ControlRoomListPart(mac: nil, groups: ControlRoomGroup.groups(live))])
        #expect(parts[0].groups.map(\.id) == ["Workdeck", "api-server"] && parts[0].chats == live)
        #expect(ControlRoomListPart.parts(live: [], macs: []).map(\.groups) == [[]])
    }

    @Test func aRepositoryOnTwoMacsStandsInBoth() {
        let parts = ControlRoomListPart.parts(live: [chat("a", on: .mini, ago: 1), chat("b", ago: 2), chat("c", on: .mini, ago: 3)], macs: [.mini])
        #expect(parts.map(\.mac) == [nil, .mini])
        #expect(parts.map { $0.groups.map(\.project) } == [["api-server"], ["api-server"]])
        #expect(parts.map { $0.chats.map(\.id) } == [["b"], [MacChatID.make(.mini, "a")!, MacChatID.make(.mini, "c")!]])
        #expect(Set(parts.flatMap(\.groups).map(\.id)).count == 2, "one ID for each")
    }

    /// Within a part the latest comes first, whatever the other Macs' chats of the same repository do.
    @Test func thePartsStayInTheOrderAdded() {
        let live = [
            chat("s", "landing", on: .studio, ago: 1), chat("m1", "landing", on: .mini, ago: 90), chat("m2", on: .mini, ago: 40), chat("h", ago: 500),
        ]
        let parts = ControlRoomListPart.parts(live: live, macs: [.mini, .studio])
        #expect(parts.map(\.mac) == [nil, .mini, .studio])
        #expect(parts.first { $0.mac == .mini }?.groups.map(\.project) == ["api-server", "landing"])
        #expect(ControlRoomListPart.parts(live: live, macs: [.studio, .mini]).map(\.mac) == [nil, .studio, .mini])
    }

    @Test func aBlankChatIsLastInItsRepository() {
        var blank = chat("new", on: .mini, ago: 0)
        blank.isBlank = true
        let live = [blank, chat("a", on: .mini, ago: 9), chat("b", on: .mini, ago: 90), chat("l", "landing", on: .mini, ago: 1)]
        let part = ControlRoomListPart.parts(live: live, macs: [.mini])[1]
        #expect(part.groups.map { $0.chats.map { MacChatID.split($0.id)?.name } } == [["a", "b", "new"], ["l"]])
    }

    @Test func aMacWithoutChatsKeepsItsPart() {
        let parts = ControlRoomListPart.parts(live: [chat("s", on: .studio)], macs: [.mini, .studio])
        #expect(parts.map(\.mac) == [nil, .mini, .studio] && parts.map(\.chats.count) == [0, 0, 1])
        #expect(Set(parts.map(\.id)).count == 3)
    }

    @Test func aRowOfAMacThatIsGoneIsLeftOut() {
        let live = [chat("s", on: .studio), chat("h")]
        #expect(ControlRoomListPart.parts(live: live, macs: [.mini]).flatMap(\.chats).map(\.id) == ["h"])
        #expect(ControlRoomListPart.parts(live: live, macs: []).flatMap(\.chats).map(\.id) == ["h"])
    }

    @Test @MainActor func theArrowsWalkTheParts() {
        let parts = ControlRoomListPart.parts(
            live: [chat("s", on: .studio, ago: 1), chat("m", on: .mini, ago: 2), chat("h", ago: 3)], macs: [.mini, .studio]
        )
        let ended = [chat("e")]
        let (mini, studio) = (MacChatID.make(.mini, "m")!, MacChatID.make(.studio, "s")!)
        #expect(ControlRoomSidebar.picks(parts: parts, ended: ended, showsEnded: true) == [.everyone, .chat("h"), .chat(mini), .chat(studio), .chat("e")])
        #expect(ControlRoomSidebar.picks(parts: parts, ended: ended, showsEnded: false).last == .chat(studio))
        // Folded ones are passed over; with no other Mac there is no heading to unfold by.
        #expect(ControlRoomSidebar.picks(parts: parts, ended: ended, showsEnded: true, folded: ["", MacID.mini.text]) == [.everyone, .chat(studio), .chat("e")])
        let alone = ControlRoomListPart.parts(live: [chat("h")], macs: [])
        #expect(ControlRoomSidebar.picks(parts: alone, ended: [], showsEnded: false, folded: [""]) == [.everyone, .chat("h")])
    }

    /// From a chat that was picked before its Mac was folded, ↑↓ go to what stands around its heading.
    @Test func arrowsLeaveAFoldedPickByItsPlace() {
        let all: [ControlRoomPick] = [.everyone, .chat("a"), .chat("b"), .chat("c"), .chat("d")]
        let shown: [ControlRoomPick] = [.everyone, .chat("a"), .chat("d")]
        #expect(ControlRoomSidebar.step(from: .chat("b"), by: 1, in: shown, of: all) == .chat("d"))
        #expect(ControlRoomSidebar.step(from: .chat("c"), by: -1, in: shown, of: all) == .chat("a"))
        // With nothing after it, it stays.
        #expect(ControlRoomSidebar.step(from: .chat("c"), by: 1, in: [.everyone, .chat("a")], of: Array(all.dropLast())) == .chat("c"))
        #expect(ControlRoomSidebar.step(from: .chat("gone"), by: 1, in: shown, of: all) == .chat("a"))
    }
}
