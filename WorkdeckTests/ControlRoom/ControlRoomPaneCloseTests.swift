import Testing
@testable import Workdeck

struct ControlRoomPaneCloseTests {
    private typealias Screens = ChatScreenFixtures

    @Test func aWorkingOrWaitingChatAsks() {
        #expect(ControlRoomPaneClose.decide(state: .live(.working), shared: false, screen: .promptEmpty) == .ask(.working))
        #expect(ControlRoomPaneClose.decide(state: .live(.compacting), shared: false, screen: .promptEmpty) == .ask(.working))
        #expect(ControlRoomPaneClose.decide(state: .live(.waiting), shared: false, screen: .promptEmpty) == .ask(.waitingForYou))
    }

    @Test func anIdleChatClosesOnlyWithAnEmptyBox() {
        #expect(ControlRoomPaneClose.decide(state: .live(.idle), shared: false, screen: .promptEmpty) == .now)
        #expect(ControlRoomPaneClose.decide(state: .live(.idle), shared: false, screen: .promptWithDraft) == .ask(.draft))
        #expect(ControlRoomPaneClose.decide(state: .live(.idle), shared: false, screen: .unknown) == .ask(.unreadable))
        #expect(ControlRoomPaneClose.decide(state: .live(.idle), shared: false, screen: nil) == .ask(.unreadable))
        #expect(ControlRoomPaneClose.decide(state: nil, shared: false, screen: .promptEmpty) == .ask(.unreadable))
        let menu = ChatScreen.recognize(Screens.bash, agent: .claudeCode)
        let question = ChatScreen.recognize(Screens.lunch, agent: .claudeCode)
        #expect(ControlRoomPaneClose.decide(state: .live(.idle), shared: false, screen: question) == .ask(.unreadable))
        #expect(ControlRoomPaneClose.decide(state: .live(.idle), shared: false, screen: menu) == .ask(.unreadable))
    }

    /// Ending the session ends every pane and chat in it: another one there always asks, whatever the chat does.
    @Test func aSharedTerminalAlwaysAsks() {
        for state: ControlRoomChatState? in [.live(.idle), .live(.working), .live(.compacting), .live(.waiting), .stopped(.atLimit), .stopped(.afterLimit), nil] {
            #expect(ControlRoomPaneClose.decide(state: state, shared: true, screen: .promptEmpty) == .ask(.sharedTerminal))
        }
    }

    /// When tmux's listing cannot tell whether the session holds more than the chat, an idle chat asks too.
    @Test func aTerminalNotKnownToBeTheChatsAloneAsks() {
        #expect(ControlRoomPaneClose.decide(state: .live(.idle), shared: nil, screen: .promptEmpty) == .ask(.unreadable))
        #expect(ControlRoomPaneClose.decide(state: .live(.working), shared: nil, screen: .promptEmpty) == .ask(.working))
        #expect(ControlRoomPaneClose.decide(state: .live(.waiting), shared: nil, screen: .promptEmpty) == .ask(.waitingForYou))
    }

    @Test func theAlertsWords() {
        #expect(ControlRoomText.paneCloseHelp == "End this chat")
        #expect(ControlRoomText.paneCloseTitle == "End this chat?")
        #expect(ControlRoomText.paneCloseConfirm == "End Chat")
        #expect(ControlRoomText.paneCloseCancel == "Cancel")
        #expect(ControlRoomText.paneCloseFailed == "Workdeck could not end this chat.")
        #expect(ControlRoomText.paneCloseFailedOK == "OK")
        #expect(ControlRoomText.paneCloseMessage(.working) == "The agent is working. Ending it stops the agent and closes its terminal. You can continue it later, here or from Chats.")
        #expect(ControlRoomText.paneCloseMessage(.waitingForYou).hasPrefix("The chat is waiting for your answer. "))
        #expect(ControlRoomText.paneCloseMessage(.draft).hasPrefix("Text you typed in it has not been sent. "))
        #expect(ControlRoomText.paneCloseMessage(.unreadable).hasPrefix("Workdeck could not read its screen. "))
        #expect(ControlRoomText.paneCloseMessage(.sharedTerminal) == "Another program runs in its terminal too. Ending it stops the agent and closes its terminal. You can continue it later, here or from Chats.")
    }

    /// The card (artboard 0H) says the reason and what ending does, and the rest in a footnote of its own; the whole
    /// message stays what VoiceOver reads.
    @Test func theCardsWords() {
        #expect(ControlRoomText.paneCloseCardMessage(.working) == "The agent is working. Ending it stops the agent and closes its terminal.")
        #expect(ControlRoomText.paneCloseFootnote == "You can continue it later, here or from Chats.")
        for reason: ControlRoomPaneClose.Reason in [.working, .waitingForYou, .draft, .unreadable, .sharedTerminal, .stoppedAtLimit] {
            #expect(ControlRoomText.paneCloseMessage(reason) == ControlRoomText.paneCloseCardMessage(reason) + " " + ControlRoomText.paneCloseFootnote)
        }
    }
}
