import Foundation
import Testing
@testable import Workdeck

@MainActor
struct SessionsNotchViewsTests {
    @Test func anAgentIconShowsTheStatusByItsStrength() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        #expect(SessionsList.leadingOpacity(.idle, at: start, isAgentMark: true) == 0.4)
        #expect(SessionsList.leadingOpacity(.waiting, at: start, isAgentMark: true) == 1)
        #expect(SessionsList.leadingOpacity(.working, at: start, isAgentMark: true) == SessionsList.leadingOpacity(.working, at: start, isAgentMark: false))
        // The dot keeps today's behavior: idle full, waiting pulsing.
        #expect(SessionsList.leadingOpacity(.idle, at: start, isAgentMark: false) == 1)
        #expect(SessionsList.leadingOpacity(.waiting, at: start, isAgentMark: false) == TerminalPulse.opacity(at: start, period: 2, minimum: 0.25))
    }

    @Test func aFlashingIconGlowsAtFullStrength() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        // A finished session is idle; its green glow is drawn from the icon, so the icon stays full while it flashes.
        #expect(SessionsList.leadingOpacity(.idle, at: start, isAgentMark: true, isFlashing: true) == 1)
        #expect(SessionsList.leadingOpacity(.idle, at: start, isAgentMark: true, isFlashing: false) == 0.4)
    }

    private func row(title: String?) -> SessionRow {
        SessionRow(id: "a", projectName: "orbit-app", status: .working, since: Date(timeIntervalSinceReferenceDate: 0), agents: [], hiddenAgentCount: 0, title: title)
    }

    @Test func aChatWithoutATitleSaysNewChat() {
        #expect(SessionsList.chatName(row(title: nil)) == "new chat")
        #expect(SessionsList.chatName(row(title: "Fix flash")) == "Fix flash")
        #expect(SessionsList.showsTitle(row(title: nil)) == false)
        #expect(SessionsList.showsTitle(row(title: "Fix flash")))
    }

    @Test func aRowsHelpNamesItsTitle() {
        #expect(SessionsList.helpText(row(title: "Fix flash")) == "Open Fix flash")
        #expect(SessionsList.helpText(row(title: nil)) == "Open orbit-app")
    }

    @Test func aGroupHasItsProjectLineAndItsChats() {
        let state = SessionsViewState(rows: [row(title: "Fix flash")], totalCount: 1)
        #expect(state.groups.map(\.id) == ["orbit-app"])
        let header = SessionsList.groupHeader(state.groups[0])
        #expect(header.title == "orbit-app")
        #expect(header.count == "1")
    }
}
