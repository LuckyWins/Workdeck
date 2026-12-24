import Foundation
import Testing
@testable import Workdeck

@MainActor
struct ControlRoomPickerTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func chat(
        _ name: String, project: String = "Workdeck", title: String? = "A title", status: SessionStatus = .idle,
        since: TimeInterval = -60, active: TimeInterval = -60, blank: Bool? = nil
    ) -> ControlRoomTmuxChat {
        ControlRoomTmuxChat(
            sessionName: name,
            chat: FeedChat(sessionID: "id-\(name)", agent: .claudeCode, project: project, account: nil),
            title: title, status: status, since: now.addingTimeInterval(since),
            lastActivity: now.addingTimeInterval(active), isBlank: blank ?? (title == nil)
        )
    }

    private func sections(
        _ chats: [ControlRoomTmuxChat], grid: ControlRoomGrid = ControlRoomGrid(), query: String = "",
        call: @escaping (String) -> PendingCall? = { _ in nil }
    ) -> [(ControlRoomPickerSection, [ControlRoomPickerRow])] {
        ControlRoomPicker.sections(
            chats: Dictionary(uniqueKeysWithValues: chats.map { ($0.sessionName, $0) }),
            grid: grid, query: query, call: call, now: now
        )
    }

    private func text(_ chat: ControlRoomTmuxChat, call: @escaping (String) -> PendingCall? = { _ in nil }) -> String {
        let row = sections([chat], call: call).first!.1.first!
        return row.state.text(now: now, calendar: calendar)
    }

    @Test func sectionsSplitWaitingOffScreenOnScreen() {
        var grid = ControlRoomGrid()
        grid.place("on", in: 0)
        let result = sections([
            chat("on"), chat("wait", status: .waiting), chat("off"),
        ], grid: grid)
        #expect(result.map(\.0) == [.waitingOffScreen, .offScreen, .onScreen])
        #expect(result.map { $0.1.map(\.id) } == [["wait"], ["off"], ["on"]])
        #expect(ControlRoomPickerSection.waitingOffScreen.title == "WAITING FOR YOU, NOT ON SCREEN")
        #expect(ControlRoomPickerSection.offScreen.title == "NOT ON SCREEN")
        #expect(ControlRoomPickerSection.onScreen.title == "ON SCREEN · SWAPS PLACES")
        #expect(sections([chat("off")]).map(\.0) == [.offScreen])
        #expect(sections([]).isEmpty)
    }

    /// A row says which other Mac its chat is on, and a search for that Mac finds it.
    @Test func thePickerNamesItsMac() throws {
        let there = try #require(MacChatID.make(.mini, "there"))
        let names = MacNames(name: "mini", fullName: "Mac mini — sam.rivers")
        func rows(_ query: String) -> [ControlRoomPickerRow] {
            ControlRoomPicker.sections(
                chats: ["here": chat("here"), there: chat(there)], grid: ControlRoomGrid(), query: query, call: { _ in nil },
                mac: { $0 == there ? names : nil }, now: now
            ).flatMap(\.1)
        }
        #expect(Dictionary(uniqueKeysWithValues: rows("").map { ($0.id, $0.mac) }) == ["here": nil, there: names])
        #expect(rows("mini").map(\.id) == [there] && rows("sam.rivers").map(\.id) == [there])
        #expect(ControlRoomPickerRowView.spoken(rows("mini")[0], now: now).hasPrefix("mini, Mac mini — sam.rivers, "))
        let here = try #require(rows("").first { $0.id == "here" })
        #expect(ControlRoomPickerRowView.spoken(here, now: now).hasPrefix("\(here.project), "))
    }

    private func pastRow(_ id: String) -> PastChatRow {
        PastChatRow(id: id, sessionID: id, project: "website", title: "A title", account: "main", isAtLimit: false, lastChange: now)
    }

    /// Continuing a chat is never what Return does by itself: it is picked with ↑↓ or by typing.
    @Test func returnAloneNeverContinues() {
        #expect(ControlRoomPickerSection.past.title == "PAST CHATS · CONTINUE HERE")
        var grid = ControlRoomGrid()
        grid.place("on", in: 0)
        let onScreen = ControlRoomPickerList(sections: sections([chat("on")], grid: grid), past: [pastRow("p1"), pastRow("p2")])
        #expect(onScreen.items == [.past("p1"), .past("p2"), .chat("on"), .newChat, .leaveEmpty])
        #expect(onScreen.initial == .chat("on"))
        let alone = ControlRoomPickerList(sections: [], past: [pastRow("p1")])
        #expect(alone.initial == nil && alone.step(from: nil, by: 1) == .past("p1"))
    }

    @Test func typingPicksTheFirstMatch() {
        var grid = ControlRoomGrid()
        grid.place("on", in: 0)
        let below = ControlRoomPickerList(sections: sections([chat("on")], grid: grid), past: [pastRow("p1")], isSearching: true)
        #expect(below.initial == .past("p1"))
        let above = ControlRoomPickerList(sections: sections([chat("on"), chat("off")], grid: grid), past: [pastRow("p1")], isSearching: true)
        #expect(above.items == [.chat("off"), .past("p1"), .chat("on"), .newChat, .leaveEmpty])
        #expect(above.initial == .chat("off"))
        #expect(ControlRoomPickerList(sections: [], isSearching: true).initial == nil)
    }

    @Test func aWaitingChatOnScreenStaysOnScreen() {
        var grid = ControlRoomGrid()
        grid.place("w", in: 1)
        let result = sections([chat("w", status: .waiting)], grid: grid)
        #expect(result.map(\.0) == [.onScreen])
    }

    @Test func onScreenRowsCarryTheirSlot() {
        var grid = ControlRoomGrid()
        grid.place("b", in: 2)
        let result = sections([chat("a"), chat("b")], grid: grid)
        #expect(result.first { $0.0 == .onScreen }?.1.first?.slot == 2)
        #expect(result.first { $0.0 == .offScreen }?.1.first?.slot == nil)
    }

    @Test func searchMatchesProjectAndTitleIgnoringCase() {
        let chats = [chat("a", project: "Billing", title: "Fix tax"), chat("b", project: "Site", title: "BILLING page"),
                     chat("c", project: "Other", title: "nothing")]
        #expect(sections(chats, query: "billing").flatMap(\.1).map(\.id).sorted() == ["a", "b"])
        #expect(sections(chats, query: "  TAX ").flatMap(\.1).map(\.id) == ["a"])
        #expect(sections(chats, query: "zzz").isEmpty)
    }

    @Test func statesReadAsDrawn() {
        let question = PendingCall.questions([AskedQuestion(header: nil, question: "Q?", options: [], allowsSeveral: false)])
        let waiting = chat("w", status: .waiting, since: -180)
        #expect(text(waiting, call: { _ in question }) == "asks a question · 3m")
        #expect(text(waiting, call: { _ in .command("ls") }) == "needs you · 3m")
        #expect(text(waiting) == "needs you · 3m")
        #expect(text(chat("x", status: .working)) == "working")
        #expect(text(chat("x", status: .compacting)) == "working")
        #expect(text(chat("x", active: -240)) == "✓ finished")
        #expect(text(chat("x", active: -11 * 60)) == "idle 11 min")
        #expect(text(chat("x", active: -2 * 3600)) == "idle 2 h")
        #expect(text(chat("x", active: -3 * 86400)) == "idle 3 d")
        #expect(text(chat("x", active: -3600)) == "idle 1 h")
    }

    @Test func theCallIsLookedUpBySessionID() {
        var asked: [String] = []
        _ = sections([chat("w", status: .waiting)], call: { asked.append($0); return nil })
        #expect(asked == ["id-w"])
    }

    @Test func orangeIsForWaitingStates() {
        #expect(ControlRoomPickerState.needsYou(since: now).isOrange)
        #expect(ControlRoomPickerState.asksQuestion(since: now).isOrange)
        #expect(!ControlRoomPickerState.working.isOrange)
        #expect(!ControlRoomPickerState.finished.isOrange)
        #expect(!ControlRoomPickerState.idle(since: now).isOrange)
    }

    @Test func aBlankChatIsANewChat() {
        #expect(sections([chat("a", title: nil)]).first?.1.first?.title == "new chat")
    }

    @Test func aBlankChatWithATitleIsStillANewChat() {
        #expect(sections([chat("a", title: "Leftover", blank: true)]).first?.1.first?.title == "new chat")
    }

    @Test func theBoundariesOfFinishedAndIdle() {
        #expect(text(chat("x", active: 0)) == "✓ finished")
        #expect(text(chat("x", active: -600)) == "✓ finished")
        #expect(text(chat("x", active: -601)) == "idle 10 min")
        #expect(text(chat("x", active: -59 * 60)) == "idle 59 min")
        #expect(text(chat("x", active: -60 * 60)) == "idle 1 h")
        #expect(text(chat("x", active: -24 * 3600)) == "idle 1 d")
    }

    @Test func rowsSortByLastActivityNewestFirst() {
        let result = sections([chat("old", active: -500), chat("new", active: -10), chat("mid", active: -100)])
        #expect(result.first?.1.map(\.id) == ["new", "mid", "old"])
    }

    @Test func descriptionsLeaveTheTitleOut() {
        let row = sections([chat("a", title: "Secret title")]).first!.1.first!
        #expect(!"\(row)".contains("Secret"))
        #expect(!String(reflecting: row).contains("Secret"))
        #expect(!String(describing: Mirror(reflecting: row).children.map { "\($0.value)" }).contains("Secret"))
    }
}
