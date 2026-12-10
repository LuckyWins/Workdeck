import Foundation
import Testing
@testable import Workdeck

struct InteractiveModelTests {
    private typealias F = InteractiveFixtures

    @discardableResult
    private func press(_ keys: TerminalKey..., in state: inout InteractiveState) -> [InteractiveEffect] {
        keys.flatMap { InteractiveModel.handle($0, &state, now: fixedNow) }
    }

    private func type(_ text: String, in state: inout InteractiveState) {
        for character in text { press(.character(character), in: &state) }
    }

    private func recentTitles(_ state: InteractiveState) -> [String?] {
        HomeScreen.recentChats(state).map(\.title)
    }

    @Test func startsOnTheNewestChat() {
        let state = F.state()
        #expect(state.stack == [.home])
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-fix")
        #expect(InteractiveModel.initialState(F.data(chats: [])).selection == 0)
    }

    @Test func upAndDownMoveThroughLiveThenRecentAndStopAtTheEnds() {
        var state = F.state()
        press(.up, in: &state)
        #expect(InteractiveModel.selectedKey(state) == "session:codex-landing")
        press(.up, .up, .up, .up, in: &state)
        #expect(InteractiveModel.selectedKey(state) == "session:s-workdeck")
        press(.down, .down, .down, in: &state)
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-fix")
        press(.down, .down, .down, .down, .down, in: &state)
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-landing")
        #expect(state.selection == 6)
    }

    @Test func typingFiltersRecentChatsByTitleOrProject() {
        var state = F.state()
        type("au", in: &state)
        #expect(state.filter == "au")
        #expect(recentTitles(state) == ["Migrate auth tokens"])
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-migrate")
        // The sessions stay; the filter is for chats.
        #expect(HomeScreen.items(state).count == 4)

        state = F.state()
        type("SITE", in: &state)
        #expect(recentTitles(state) == ["Landing hero copy"])
    }

    @Test func backspaceRemovesAndKeepsTheSelectedChat() {
        var state = F.state()
        type("au", in: &state)
        press(.backspace, in: &state)
        #expect(state.filter == "a")
        #expect(recentTitles(state).count == 4)
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-migrate")
        press(.backspace, .backspace, in: &state)
        #expect(state.filter == "")
    }

    @Test func escapeClearsTheFilterThenDoesNothingOnHome() {
        var state = F.state()
        type("site", in: &state)
        press(.escape, in: &state)
        #expect(state.filter == "")
        #expect(recentTitles(state).count == 4)
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-landing")
        let before = state
        #expect(press(.escape, in: &state) == [])
        #expect(state == before)
    }

    @Test func slashOpensTheCommandMenuOnlyWithAnEmptyFilter() {
        var state = F.state()
        press(.character("/"), in: &state)
        #expect(state.commandMenu == "")
        #expect(state.filter == "")
        type("li", in: &state)
        #expect(state.commandMenu == "li")
        press(.escape, in: &state)
        #expect(state.commandMenu == nil)

        state = F.state()
        type("a/", in: &state)
        #expect(state.commandMenu == nil)
        #expect(state.filter == "a/")
    }

    /// Esc closes the menu with a row highlighted; `/` opens it on the first row again, on every screen.
    @Test func slashReopensTheCommandMenuOnItsFirstRow() {
        var state = F.state()
        press(.character("/"), .down, .down, .escape, in: &state)
        #expect(state.commandSelection == 2)
        press(.character("/"), in: &state)
        #expect(state.commandSelection == 0)

        press(.down, .enter, in: &state)
        #expect(state.screen == .limits)
        press(.character("/"), .down, .escape, .character("/"), in: &state)
        #expect(state.commandSelection == 0)
        press(.escape, .escape, in: &state)
        press(.character("/"), .down, .down, .down, .escape, .character("/"), in: &state)
        #expect(state.commandSelection == 0)

        press(.escape, in: &state)
        _ = InteractiveModel.runCommand("chats", &state)
        press(.character("/"), .down, .escape, .character("/"), in: &state)
        #expect(state.screen == .chats)
        #expect(state.commandSelection == 0)
    }

    @Test func commandMenuRunsCommandsAndClosesOnAnEmptyBackspace() {
        var state = F.state()
        press(.character("/"), in: &state)
        type("chats", in: &state)
        press(.enter, in: &state)
        #expect(state.stack == [.home, .chats])
        #expect(state.commandMenu == nil)

        press(.character("/"), in: &state)
        type("quit", in: &state)
        #expect(press(.enter, in: &state) == [.quit])

        state = F.state()
        press(.character("/"), in: &state)
        type("xyz", in: &state)
        press(.enter, in: &state)
        #expect(state.message == StyledLine("No command \"/xyz\".", .error))
        #expect(state.stack == [.home])
        // The next key clears the message.
        press(.down, in: &state)
        #expect(state.message == nil)

        press(.character("/"), .backspace, in: &state)
        #expect(state.commandMenu == nil)
    }

    @Test func controlCQuitsFromAnyScreen() {
        let chat = F.chats[0]
        let screens: [Screen] = [
            .home, .chats, .limits, .help, .newChat, .note("x"), .actions(chat),
            .accountPicker(AccountPicker(purpose: .continueChat(chat), choices: ["main", "work"])),
            .confirm(Confirmation(chat: chat, target: "work", host: "Terminal")),
        ]
        for screen in screens {
            var state = F.state()
            state.stack.append(screen)
            #expect(press(.controlC, in: &state) == [.quit])
        }
        var state = F.state()
        state.commandMenu = "li"
        #expect(press(.controlC, in: &state) == [.quit])
        state.isLaunching = true
        #expect(press(.controlC, in: &state) == [.quit])
    }

    @Test func enterOnALiveRowShowsWhereItRuns() {
        var state = F.state()
        state.selection = 1
        #expect(press(.enter, in: &state) == [])
        #expect(state.stack.last == .note(
            "api-server runs in Terminal on this Mac and can't be attached from here.\n"
                + "Its chat can be continued, but not while it is open there."
        ))
        let lines = InteractiveModel.lines(state, width: 80, height: 20, now: fixedNow).map(\.plainText)
        #expect(lines == [
            " api-server runs in Terminal on this Mac and can't be attached from here.",
            " Its chat can be continued, but not while it is open there.",
            " esc back",
        ])
        press(.escape, in: &state)
        #expect(state.stack == [.home])
        #expect(InteractiveModel.selectedKey(state) == "session:chat-migrate")

        // Codex: the note says where it runs, nothing about continuing.
        state.selection = 2
        press(.enter, in: &state)
        #expect(state.stack.last == .note("landing runs in another window on this Mac and can't be attached from here."))
    }

    @Test func enterOnALiveRowInWorkdecksTmuxAttaches() {
        var data = F.data()
        data.tmuxSessions = ["chat-migrate"]
        var state = F.state(data)
        state.selection = 1
        #expect(press(.enter, in: &state) == [.attach("chat-migrate")])
        #expect(state.stack == [.home])
    }

    @Test func enterOnAnyOtherLiveRowShowsTheNote() {
        var data = F.data()
        data.tmuxSessions = ["chat-migrate"]
        var state = F.state(data)
        state.selection = 0
        #expect(press(.enter, in: &state) == [])
        #expect(state.stack.last == .note(InteractiveModel.note(for: F.sessions[0])))
        press(.escape, in: &state)
        state.selection = 2
        #expect(press(.enter, in: &state) == [])
        #expect(state.stack.last == .note(InteractiveModel.note(for: F.sessions[2])))
    }

    @Test func enterOnAChatContinuesWithTheDefaultAccountOrTheOwner() {
        var state = F.state()
        #expect(press(.enter, in: &state) == [.continueChat(F.chats[0], "main", here: true)])
        #expect(state.isLaunching)

        var data = F.data()
        data.defaultAccounts = ["-Users-test-Projects-Workdeck": "work"]
        state = F.state(data)
        #expect(press(.enter, in: &state) == [.continueChat(F.chats[0], "work", here: true)])

        // A Default Account naming a removed instance falls back to the owner.
        data.defaultAccounts = ["-Users-test-Projects-Workdeck": "gone"]
        state = F.state(data)
        #expect(press(.enter, in: &state) == [.continueChat(F.chats[0], "main", here: true)])
    }

    @Test func enterWhileLaunchingIsIgnored() {
        var state = F.state()
        #expect(press(.enter, in: &state).count == 1)
        #expect(press(.enter, in: &state) == [])
        press(.down, in: &state)
        #expect(state.selection == 3)

        state = F.state()
        state.isLaunching = true
        #expect(press(.enter, in: &state) == [])
    }

    @Test func tabOpensTheAccountPickerAndADigitChooses() {
        var state = F.state()
        press(.down, in: &state)
        press(.tab, in: &state)
        let chat = F.chats[1]
        #expect(state.stack.last == .accountPicker(AccountPicker(purpose: .continueChat(chat), choices: ["main", "work"])))
        // A digit without a choice does nothing; Esc goes back where Home was left.
        #expect(press(.character("3"), in: &state) == [])
        press(.escape, in: &state)
        #expect(state.stack == [.home])
        #expect(InteractiveModel.selectedKey(state) == "chat:work/chat-release")

        press(.tab, .character("1"), in: &state)
        #expect(state.isLaunching)
        state.isLaunching = false
        press(.tab, .down, in: &state)
        #expect(press(.enter, in: &state) == [.continueChat(chat, "work", here: true)])
        #expect(state.stack == [.home])

        // Tab on a Live row does nothing.
        state = F.state()
        state.selection = 0
        press(.tab, in: &state)
        #expect(state.stack == [.home])
    }

    @Test func pickerPurposesGiveTheirEffects() {
        let chat = F.chats[2]
        let folder = URL(filePath: "/Users/test/Projects/site")
        let cases: [(AccountPicker.Purpose, InteractiveEffect)] = [
            (.link(chat), .link(chat, "work")),
            (.unlink(chat), .unlink(chat, "work")),
            (.newChat(folder, "site"), .newChat(folder, "work", here: true)),
        ]
        for (purpose, effect) in cases {
            var state = F.state()
            InteractiveModel.push(.accountPicker(AccountPicker(purpose: purpose, choices: ["main", "work"])), &state)
            #expect(press(.character("2"), in: &state) == [effect])
            #expect(state.stack == [.home])
        }
    }

    @Test func escapeGoesBackFromOtherScreens() {
        var state = F.state()
        InteractiveModel.push(.chats, &state)
        type("au", in: &state)
        #expect(state.filter == "au")
        press(.escape, in: &state)
        #expect(state.filter == "")
        #expect(state.stack == [.home, .chats])
        press(.escape, in: &state)
        #expect(state.stack == [.home])
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-fix")

        InteractiveModel.push(.limits, &state)
        type("q", in: &state)
        #expect(state.filter == "")
        press(.escape, .escape, in: &state)
        #expect(state.stack == [.home])
    }

    @Test func replaceDataKeepsTheSelectedChatWhenItMoved() {
        var state = F.state()
        press(.down, in: &state)
        #expect(InteractiveModel.selectedKey(state) == "chat:work/chat-release")
        let newer = F.chat("chat-new", "A newer chat", project: "site", age: 10)
        InteractiveModel.replaceData(F.data(sessions: Array(F.sessions.prefix(2)), chats: [newer] + F.chats), &state)
        #expect(InteractiveModel.selectedKey(state) == "chat:work/chat-release")
        #expect(state.selection == 4)

        // A session keeps the selection too, by its ID.
        state.selection = 1
        InteractiveModel.replaceData(F.data(sessions: Array(F.sessions.dropFirst())), &state)
        #expect(InteractiveModel.selectedKey(state) == "session:chat-migrate")

        // A chat that is gone leaves the selection where it was.
        state.selection = 5
        InteractiveModel.replaceData(F.data(sessions: Array(F.sessions.dropFirst()), chats: Array(F.chats.prefix(3))), &state)
        #expect(state.selection == 4)
    }

    @Test func savedPositionFollowsTheItemAfterNewData() {
        var state = F.state()
        press(.down, .tab, in: &state)
        let newer = F.chat("chat-new", "A newer chat", project: "site", age: 10)
        InteractiveModel.replaceData(F.data(chats: [newer] + F.chats), &state)
        press(.escape, in: &state)
        #expect(InteractiveModel.selectedKey(state) == "chat:work/chat-release")
    }
}
