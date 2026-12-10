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
        data.sessions[1].pid = 4242
        data.tmuxSessions = [TmuxSession(name: "chat-migrate", panePID: 4242)]
        var state = F.state(data)
        state.selection = 1
        #expect(press(.enter, in: &state) == [.attach("chat-migrate")])
        #expect(state.stack == [.home])
    }

    /// After `/clear` the live session's ID is new while its tmux session keeps the old name: ⏎ attaches to that
    /// name, found by the pane's process (here `claude`'s parent, the pane's shell).
    @Test func enterOnALiveRowAttachesAfterClear() {
        var data = F.data()
        data.sessions[1].pid = 4243
        data.parentPIDs = [4243: 4242]
        data.tmuxSessions = [TmuxSession(name: "chat-before-clear", panePID: 4242)]
        var state = F.state(data)
        state.selection = 1
        #expect(press(.enter, in: &state) == [.attach("chat-before-clear")])
    }

    /// A tmux session named by the live session's ID whose pane runs another process is not where it runs.
    @Test func enterOnAnyOtherLiveRowShowsTheNote() {
        var data = F.data()
        data.sessions[0].pid = 100
        data.tmuxSessions = [TmuxSession(name: "chat-migrate", panePID: 4242), TmuxSession(name: "s-workdeck", panePID: 200)]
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
        #expect(press(.enter, in: &state) == [.continueChat(F.chats[0], "main", here: false)])
        #expect(state.isLaunching)

        var data = F.data()
        data.defaultAccounts = ["-Users-test-Projects-Workdeck": "work"]
        state = F.state(data)
        #expect(press(.enter, in: &state) == [.continueChat(F.chats[0], "work", here: false)])

        // A Default Account naming a removed instance falls back to the owner.
        data.defaultAccounts = ["-Users-test-Projects-Workdeck": "gone"]
        state = F.state(data)
        #expect(press(.enter, in: &state) == [.continueChat(F.chats[0], "main", here: false)])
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
        #expect(press(.enter, in: &state) == [.continueChat(chat, "work", here: false)])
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
            (.newChat(folder, "site"), .newChat(folder, "work", here: false)),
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

    // MARK: Without tmux

    private func withoutTmux(isSSH: Bool = false) -> InteractiveState {
        var data = F.data()
        data.tmux = nil
        data.isSSH = isSSH
        return F.state(data)
    }

    private func lines(_ state: InteractiveState) -> [String] {
        InteractiveModel.lines(state, width: 80, height: 40, now: fixedNow, calendar: F.utc).map(\.plainText)
    }

    @Test func iOpensTheInstallQuestionOnlyWithAnEmptyFilter() {
        var state = withoutTmux()
        press(.character("i"), in: &state)
        #expect(state.screen == .installTmux)
        #expect(state.filter.isEmpty)
        #expect(lines(state).contains("│ Install tmux with Homebrew?                      │"))
        #expect(lines(state).contains("│ Runs: brew install tmux                          │"))
        #expect(lines(state).contains("│ ❯ 1. Install                                     │"))
        #expect(lines(state).contains("│   2. Cancel                                      │"))
        press(.escape, in: &state)
        #expect(state.screen == .home)

        // With a filter, `i` filters as always.
        type("ai", in: &state)
        #expect(state.screen == .home)
        #expect(state.filter == "ai")

        // With tmux nothing opens.
        var withTmux = F.state()
        press(.character("i"), in: &withTmux)
        #expect(withTmux.screen == .home)
        #expect(withTmux.filter == "i")
    }

    @Test func theInstallQuestionRunsBrewOrCancels() {
        var state = withoutTmux()
        press(.character("i"), .character("2"), in: &state)
        #expect(state.screen == .home)
        #expect(!state.isLaunching)
        press(.character("i"), in: &state)
        #expect(press(.enter, in: &state) == [.installTmux])
        #expect(state.isLaunching)
        #expect(state.screen == .home)
    }

    @Test func continuingWithoutTmuxAsks() {
        var state = withoutTmux()
        let chat = F.chats[0]
        #expect(press(.enter, in: &state) == [])
        #expect(!state.isLaunching)
        let question = RunHereQuestion(title: "Run \"Fix due date colors\" in this terminal?",
                                       then: .continueChat(chat, "main", here: true))
        #expect(state.screen == .runHere(question))
        #expect(lines(state) == [
            "╭──────────────────────────────────────────────────╮",
            "│ Run \"Fix due date colors\" in this terminal?      │",
            "│ It ends when this connection closes.             │",
            "│                                                  │",
            "│ ❯ 1. Run here                                    │",
            "│   2. Install tmux first                          │",
            "│   3. Cancel                                      │",
            "│                                                  │",
            "│ 1–3 or ↑↓ ⏎ choose · esc cancel                  │",
            "╰──────────────────────────────────────────────────╯",
        ])

        var run = state
        #expect(press(.character("1"), in: &run) == [question.then])
        #expect(run.isLaunching)
        #expect(run.screen == .home)

        var install = state
        #expect(press(.character("2"), in: &install) == [])
        #expect(install.screen == .installTmux)
        // Esc from the install box goes back to Home, not to the question.
        press(.escape, in: &install)
        #expect(install.screen == .home)
        press(.enter, .character("2"), .enter, in: &install)
        #expect(install.screen == .home)

        var cancel = state
        #expect(press(.character("3"), in: &cancel) == [])
        #expect(cancel.screen == .home)
        #expect(!cancel.isLaunching)
        #expect(press(.escape, in: &state) == [])
        #expect(state.screen == .home)

        // A new chat asks too, naming the project.
        var new = withoutTmux()
        press(.character("/"), .character("n"), .enter, in: &new)
        #expect(new.screen == .newChat)
        // No Default Account: the account picker, then the question.
        press(.enter, .enter, in: &new)
        guard case .runHere(let newQuestion) = new.screen else {
            Issue.record("Expected the Run here question, got \(new.screen)")
            return
        }
        #expect(newQuestion.title.hasPrefix("Start a chat in "))
        #expect(newQuestion.title.hasSuffix(" in this terminal?"))
        guard case .newChat(_, _, here: true) = newQuestion.then else {
            Issue.record("Expected a new chat run here, got \(newQuestion.then)")
            return
        }
    }

    @Test func overSSHTheQuestionAddsTheLoginLinesAndSelectsInstall() {
        var state = withoutTmux(isSSH: true)
        press(.enter, in: &state)
        #expect(state.selection == 1)
        let drawn = lines(state)
        #expect(drawn.contains("│ Over SSH, Claude Code can't reach its login      │"))
        #expect(drawn.contains("│ unless you run security unlock-keychain first.   │"))
        #expect(drawn.contains("│   1. Run here                                    │"))
        #expect(drawn.contains("│ ❯ 2. Install tmux first                          │"))
        // ⏎ takes the selected choice.
        press(.enter, in: &state)
        #expect(state.screen == .installTmux)
    }
}
