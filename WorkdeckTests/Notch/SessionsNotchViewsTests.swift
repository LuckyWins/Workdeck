import Foundation
import SwiftUI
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

    @Test func aChatWithoutATitleSaysNewChatDimAndRegular() {
        let none = SessionsList.name(row(title: nil))
        #expect(none.text == "new chat")
        #expect(none.isDim)
        #expect(none.weight == .regular)
        let titled = SessionsList.name(row(title: "Fix flash"))
        #expect(titled.text == "Fix flash")
        #expect(!titled.isDim)
        #expect(titled.weight == .semibold)
    }

    @Test func theStateAndTimeAreNeverCutBeforeTheTitle() {
        // The row's body gives the title priority 1, the state word and the time a fixed size, and a working
        // row's action at least this many characters of the font.
        #expect(SessionsList.actionMinimumChars == 10)
        #expect(SessionsList.actionMinimumWidth > 10 * 5)
        #expect(SessionsList.actionMinimumWidth < 10 * 9)
    }

    @Test func aRowsHelpNamesItsTitle() {
        #expect(SessionsList.helpText(row(title: "Fix flash")) == "Open Fix flash")
        #expect(SessionsList.helpText(row(title: nil)) == "Open orbit-app")
    }

    @Test func aGroupHasItsProjectLineAndItsChats() {
        var second = row(title: "Other")
        second.id = "b"
        let state = SessionsViewState(rows: [row(title: "Fix flash"), second], totalCount: 2)
        let header = SessionsList.groupHeader(state.groups[0])
        #expect(header.title == "orbit-app")
        #expect(header.count == "2")
    }

    @Test func theListDrawsProjectLinesAndNoSessionsHeader() {
        let state = SessionsViewState(rows: [row(title: "Fix flash")], totalCount: 1)
        #expect(SessionsList.headerTitles(state) == ["orbit-app"])
    }
}
