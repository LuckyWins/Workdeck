import Testing
@testable import Workdeck

struct ControlRoomPaneCloseTests {
    private typealias Screens = ChatScreenFixtures

    @Test func aWorkingOrWaitingChatAsks() {
        #expect(ControlRoomPaneClose.decide(status: .working, screen: .promptEmpty) == .ask(.working))
        #expect(ControlRoomPaneClose.decide(status: .compacting, screen: .promptEmpty) == .ask(.working))
        #expect(ControlRoomPaneClose.decide(status: .waiting, screen: .promptEmpty) == .ask(.waitingForYou))
    }

    @Test func anIdleChatClosesOnlyWithAnEmptyBox() {
        #expect(ControlRoomPaneClose.decide(status: .idle, screen: .promptEmpty) == .now)
        #expect(ControlRoomPaneClose.decide(status: .idle, screen: .promptWithDraft) == .ask(.draft))
        #expect(ControlRoomPaneClose.decide(status: .idle, screen: .unknown) == .ask(.unreadable))
        #expect(ControlRoomPaneClose.decide(status: .idle, screen: nil) == .ask(.unreadable))
        #expect(ControlRoomPaneClose.decide(status: nil, screen: .promptEmpty) == .ask(.unreadable))
        let menu = ChatScreen.recognize(Screens.bash, agent: .claudeCode)
        let question = ChatScreen.recognize(Screens.lunch, agent: .claudeCode)
        #expect(ControlRoomPaneClose.decide(status: .idle, screen: question) == .ask(.unreadable))
        #expect(ControlRoomPaneClose.decide(status: .idle, screen: menu) == .ask(.unreadable))
    }

    @Test func theAlertsWords() {
        #expect(ControlRoomText.paneCloseHelp == "End this chat")
        #expect(ControlRoomText.paneCloseTitle == "End this chat?")
        #expect(ControlRoomText.paneCloseConfirm == "End Chat")
        #expect(ControlRoomText.paneCloseCancel == "Cancel")
        #expect(ControlRoomText.paneCloseMessage(.working) == "The agent is working. Ending it stops the agent and closes its terminal. You can continue the chat later from Chats.")
        #expect(ControlRoomText.paneCloseMessage(.waitingForYou).hasPrefix("The chat is waiting for your answer. "))
        #expect(ControlRoomText.paneCloseMessage(.draft).hasPrefix("Text you typed in it has not been sent. "))
        #expect(ControlRoomText.paneCloseMessage(.unreadable).hasPrefix("Workdeck could not read its screen. "))
    }
}
