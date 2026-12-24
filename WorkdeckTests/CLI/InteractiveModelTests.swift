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

    /// An account that is off is no choice in any picker; its color keeps its place.
    @Test func theAccountPickerLeavesOutAccountsThatAreOff() {
        var data = F.data()
        data.off = ["work"]
        var state = F.state(data)
        press(.down, in: &state)
        press(.tab, in: &state)
        #expect(state.stack.last == .accountPicker(AccountPicker(purpose: .continueChat(F.chats[1]), choices: ["main"])))
    }

    @Test func aChatsFilterByAnAccountTurnedOffIsDropped() {
        var state = F.state()
        state.chatsAccount = "work"
        var data = F.data()
        data.off = ["work"]
        InteractiveModel.replaceData(data, &state)
        #expect(state.chatsAccount == nil)
        state.chatsAccount = "main"
        InteractiveModel.replaceData(data, &state)
        #expect(state.chatsAccount == "main")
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

    // MARK: Settings

    private func settings(_ report: SettingsReport = F.settingsReport()) -> InteractiveState {
        F.settingsState(.report(report))
    }

    private func select(_ row: SettingsRow, in state: inout InteractiveState) {
        state.selection = SettingsScreen.selectableRows(state.data.settings!.report!).firstIndex(of: row)!
    }

    /// `/settings` opens the screen asking, forgets the last answer and note, and asks the app.
    @Test func slashSettingsOpensItAndLoads() {
        var state = F.state()
        state.data.settings = .report(F.settingsReport())
        state.settingsNote = SettingsNote(row: .launchAtLogin, text: "Old.")
        press(.character("/"), in: &state)
        type("se", in: &state)
        #expect(press(.enter, in: &state) == [.loadSettings])
        #expect(state.stack == [.home, .settings])
        #expect(state.data.settings == nil)
        #expect(state.settingsNote == nil)
        #expect(InteractiveModel.itemKeys(state).isEmpty)
        #expect(press(.enter, in: &state).isEmpty)
        // The answer arrives: the first row is selected; Esc goes back.
        InteractiveModel.replaceData({ var data = state.data; data.settings = .report(F.settingsReport()); return data }(), &state)
        #expect(InteractiveModel.selectedKey(state) == SettingsRow.launchAtLogin.key)
        press(.escape, in: &state)
        #expect(state.stack == [.home])
    }

    @Test func upAndDownSkipTheShowOnlyRows() {
        var state = settings()
        press(.down, in: &state)
        #expect(InteractiveModel.selectedKey(state) == SettingsRow.batteryFloor.key)
        press(.down, in: &state)
        #expect(InteractiveModel.selectedKey(state) == SettingsRow.statusLine.key)
        press(.up, in: &state)
        #expect(InteractiveModel.selectedKey(state) == SettingsRow.batteryFloor.key)
        press(.down, .down, .down, .down, .down, .down, .down, .down, .down, .down, .down, in: &state)
        #expect(InteractiveModel.selectedKey(state) == SettingsRow.codexHooks.key)
        #expect(InteractiveModel.itemKeys(state) == [
            "settings:launch-at-login", "settings:battery-floor", "settings:status-line", "settings:claude-hooks",
            "settings:fetch-usage", "settings:tmux-chats", "settings:account:main", "settings:account:dev",
            "settings:add-account", "settings:codex-hooks",
        ])
        // The marker follows.
        #expect(lines(state).contains(" › Session hooks                       not connected"))
    }

    @Test func enterFlipsLaunchAtLogin() {
        var state = settings()
        state.settingsNote = SettingsNote(row: .launchAtLogin, text: "macOS didn't turn it off.")
        #expect(press(.enter, in: &state) == [.setSetting(.launchAtLogin, .bool(false))])
        #expect(state.settingsNote == nil)
        #expect(state.screen == .settings)
        var off = settings(F.settingsReport(launchAtLogin: false))
        #expect(press(.enter, in: &off) == [.setSetting(.launchAtLogin, .bool(true))])
    }

    @Test func enterFlipsTmuxChats() {
        var state = settings()
        select(.tmuxChats, in: &state)
        #expect(press(.enter, in: &state) == [.setSetting(.tmuxChats, .bool(false))])
    }

    /// As the window's disabled switch: nothing, whichever way it is set.
    @Test func enterOnTmuxWithoutTmuxDoesNothing() {
        for isOn in [true, false] {
            var state = settings(F.settingsReport(tmuxChats: isOn, tmuxInstalled: false))
            select(.tmuxChats, in: &state)
            #expect(press(.enter, in: &state).isEmpty)
            #expect(state.screen == .settings)
        }
    }

    /// Turning Fetch usage on shows the window's text first; Turn on sends it, Cancel and Esc do not.
    @Test func fetchUsageOnAsksFirst() {
        var state = settings()
        select(.fetchUsage, in: &state)
        #expect(press(.enter, in: &state).isEmpty)
        #expect(state.screen == .fetchUsageWarning)
        let box = lines(state).joined(separator: " ")
        #expect(box.contains("Fetch usage from Anthropic (unofficial)"))
        #expect(box.contains("Anthropic's terms do not allow"))
        #expect(lines(state).contains("│ ❯ 1. Turn on                                     │"))
        #expect(lines(state).contains("│   2. Cancel                                      │"))
        var cancelled = state
        #expect(press(.character("2"), in: &cancelled).isEmpty)
        #expect(cancelled.screen == .settings)
        var escaped = state
        #expect(press(.escape, in: &escaped).isEmpty)
        #expect(escaped.screen == .settings)
        #expect(InteractiveModel.selectedKey(escaped) == SettingsRow.fetchUsage.key)
        #expect(press(.character("1"), in: &state) == [.setSetting(.fetchUsage, .bool(true))])
        #expect(state.screen == .settings)
        #expect(InteractiveModel.selectedKey(state) == SettingsRow.fetchUsage.key)
    }

    @Test func fetchUsageOffDoesNot() {
        var state = settings(F.settingsReport(fetchUsage: true))
        select(.fetchUsage, in: &state)
        #expect(press(.enter, in: &state) == [.setSetting(.fetchUsage, .bool(false))])
        #expect(state.screen == .settings)
    }

    /// `10%` to `50%` in steps of 5, the current one marked and selected; a digit picks, Esc keeps it.
    @Test func batteryFloorOffersTheNineValues() {
        var state = settings()
        select(.batteryFloor, in: &state)
        #expect(press(.enter, in: &state).isEmpty)
        #expect(state.screen == .batteryFloor)
        let box = lines(state)
        #expect(box.contains { $0.contains("Closed-Lid Mode: turn off below") })
        #expect(box.contains("│   1. 10%                                         │"))
        #expect(box.contains("│ ❯ 3. 20%   current                               │"))
        #expect(box.contains("│   9. 50%                                         │"))
        #expect(box.filter { $0.contains(". ") && $0.contains("%") }.count == 9)
        #expect(box.contains { $0.contains("1–9 or ↑↓ ⏎ choose · esc cancel") })
        // The current value changes nothing.
        var same = state
        #expect(press(.enter, in: &same).isEmpty)
        #expect(same.screen == .settings)
        var escaped = state
        #expect(press(.escape, in: &escaped).isEmpty)
        #expect(escaped.screen == .settings)
        #expect(press(.down, .enter, in: &state) == [.setSetting(.batteryFloor, .int(25))])
        #expect(state.screen == .settings)
        #expect(InteractiveModel.selectedKey(state) == SettingsRow.batteryFloor.key)
        var picked = settings()
        select(.batteryFloor, in: &picked)
        #expect(press(.enter, .character("9"), in: &picked) == [.setSetting(.batteryFloor, .int(50))])
    }

    /// ⏎ on an extra account opens its actions, on `+ Add account` the name box (empty); nothing while the app cannot
    /// be reached.
    @Test func accountRowsOpenTheirScreens() {
        var state = settings()
        select(.account("dev"), in: &state)
        #expect(press(.enter, in: &state).isEmpty)
        #expect(state.stack == [.home, .settings, .accountActions("dev")])
        #expect(InteractiveModel.itemKeys(state) == ["account-action:turn-off", "account-action:remove"])
        var adding = settings()
        select(.addAccount, in: &adding)
        #expect(press(.enter, in: &adding).isEmpty)
        #expect(adding.stack == [.home, .settings, .addAccount])
        #expect(adding.filter.isEmpty)
        var unreachable = F.settingsState(.unreachable("Workdeck didn't answer in time."))
        #expect(press(.enter, in: &unreachable).isEmpty)
    }

    private var signedOutDev: SettingsReport {
        F.settingsReport(accounts: [
            AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
            AccountReport(name: "dev", email: nil, summary: "Not connected", note: nil),
        ])
    }

    /// Sign In goes back to `/settings`, on the account, and asks to run `claude` for it; a second ⏎ meanwhile
    /// launches nothing.
    @Test func signInGoesBackAndSignsIn() {
        var state = settings(signedOutDev)
        select(.account("dev"), in: &state)
        state.settingsNote = SettingsNote(row: .launchAtLogin, text: "Old.")
        press(.enter, in: &state)
        #expect(InteractiveModel.itemKeys(state) == ["account-action:sign-in", "account-action:turn-off", "account-action:remove"])
        #expect(press(.enter, in: &state) == [.signIn("dev")])
        #expect(state.stack == [.home, .settings])
        #expect(InteractiveModel.selectedKey(state) == SettingsRow.account("dev").key)
        #expect(state.settingsNote == nil)
        #expect(state.isLaunching)
        #expect(press(.enter, in: &state).isEmpty)
    }

    /// Back from a sign-in: the screens above `/settings` and the last note go; the last answer stays shown, with the
    /// selection on the account, until the new one.
    @Test func aSignInComesBackToSettings() {
        var state = settings(signedOutDev)
        select(.account("dev"), in: &state)
        InteractiveModel.push(.accountActions("dev"), &state)
        InteractiveModel.push(.confirmRemove("dev"), &state)
        state.settingsNote = SettingsNote(row: .account("dev"), text: "Old.")
        state.commandMenu = "se"
        InteractiveModel.returnToSettings(&state)
        #expect(state.stack == [.home, .settings])
        #expect(state.settingsNote == nil)
        #expect(state.commandMenu == nil)
        #expect(state.data.settings == .report(signedOutDev))
        #expect(InteractiveModel.selectedKey(state) == SettingsRow.account("dev").key)
    }

    @Test func slashOpensTheMenuOnSettings() {
        var state = settings()
        press(.character("/"), in: &state)
        #expect(state.commandMenu == "")
    }

    // MARK: Connecting and disconnecting

    private func reviewed(_ action: SettingsReviewAction = .connect, kind: LinkReviewKind = .statusLine) -> LinkReview {
        ReviewFixtures.review(kind: kind, action: action)
    }

    /// ⏎ on a connected row asks for Disconnect's diff, on a row that is not connected for Connect's.
    @Test func enterOnAConnectedRowReviewsDisconnect() {
        var state = settings()
        select(.statusLine, in: &state)
        #expect(press(.enter, in: &state) == [.review(.statusLine, .disconnect)])
        select(.claudeHooks, in: &state)
        #expect(press(.enter, in: &state) == [.review(.claudeHooks, .disconnect)])
        select(.codexHooks, in: &state)
        #expect(press(.enter, in: &state) == [.review(.codexHooks, .connect)])
        #expect(state.screen == .settings)
    }

    @Test func theLastNoteGoesWhenAReviewIsAsked() {
        var state = settings()
        state.settingsNote = SettingsNote(row: .statusLine, text: "Old.")
        select(.statusLine, in: &state)
        press(.enter, in: &state)
        #expect(state.settingsNote == nil)
    }

    /// ⏎ on the diff asks the box; its first choice sends what was shown, the second sends nothing.
    @Test func confirmAsksTheBoxThenApplies() {
        let review = reviewed()
        var state = settings()
        InteractiveModel.push(.review(review), &state)
        #expect(press(.enter, in: &state).isEmpty)
        #expect(state.screen == .confirmReview(review))
        #expect(press(.enter, in: &state) == [.applyReview(review)])
        #expect(state.screen == .review(review))

        var digit = settings()
        InteractiveModel.push(.review(review), &digit)
        press(.enter, in: &digit)
        #expect(press(.character("1"), in: &digit) == [.applyReview(review)])

        var cancelled = settings()
        InteractiveModel.push(.review(review), &cancelled)
        press(.enter, in: &cancelled)
        #expect(press(.character("2"), in: &cancelled).isEmpty)
        #expect(cancelled.screen == .review(review))
    }

    @Test func escCancelsWithoutSending() {
        let review = reviewed(.disconnect)
        var state = settings()
        InteractiveModel.push(.review(review), &state)
        #expect(press(.escape, in: &state).isEmpty)
        #expect(state.screen == .settings)

        InteractiveModel.push(.review(review), &state)
        press(.enter, in: &state)
        #expect(press(.escape, in: &state).isEmpty)
        #expect(state.screen == .review(review))
        #expect(press(.escape, in: &state).isEmpty)
        #expect(state.stack == [.home, .settings])
    }

    @Test func theDiffScrollsWithTheArrows() {
        let review = ReviewFixtures.long()
        var state = settings()
        InteractiveModel.push(.review(review), &state)
        state.viewHeight = 12
        press(.down, .down, in: &state)
        #expect(state.selection == 2)
        press(.up, .up, .up, in: &state)
        #expect(state.selection == 0)
        press(.pageDown, in: &state)
        #expect(state.selection > 2)
        for _ in 0..<20 { press(.pageDown, in: &state) }
        let rows = ReviewScreen.rows(review, instances: state.data.instances, width: state.viewWidth).count
        #expect(state.selection == rows - ScreenParts.visibleRows(height: 12, state: state))
    }

    /// A failed plan is no screen: the app's text sits under the row.
    @Test func aFailedPlanIsANoteUnderTheRow() {
        var state = settings(F.settingsReport())
        state.settingsNote = SettingsNote(row: .statusLine, text: "settings.json is not valid JSON.")
        select(.statusLine, in: &state)
        let text = InteractiveModel.lines(state, width: 80, height: 40, now: fixedNow).map(\.plainText)
        let index = text.firstIndex { $0.contains("Status line") }!
        #expect(text[index + 1].contains("settings.json is not valid JSON."))
    }

    // MARK: Updates

    /// The box's lines between its borders, joined: the title and the text wrap inside it.
    private func boxText(_ state: InteractiveState) -> String {
        lines(state).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "│╭╮╰╯─ ")) }.filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// `/update` checks the feed where it is typed; a newer version is the question of settings spec §5.6, and the
    /// notice drawn while it waited goes.
    @Test func slashUpdateChecksThenAsks() {
        var state = F.state()
        press(.character("/"), in: &state)
        type("up", in: &state)
        #expect(press(.enter, in: &state) == [.checkUpdate])
        #expect(state.stack == [.home])
        state.message = EffectRunner.notice(before: .checkUpdate)
        InteractiveModel.showUpdate(.offer(from: "1.8.0", to: "1.9.0"), &state)
        #expect(state.screen == .confirmUpdate(from: "1.8.0", to: "1.9.0"))
        #expect(state.message == nil)
        #expect(boxText(state).hasPrefix("Update Workdeck 1.8.0 → 1.9.0? Workdeck on this Mac restarts. Chats in "
            + "Workdeck's tmux keep running, and Closed-Lid Mode stays as it is. ❯ 1. Update 2. Cancel"))
        #expect(lines(state).contains("│ ❯ 1. Update                                      │"))
        #expect(lines(state).contains("│   2. Cancel                                      │"))
        #expect(InteractiveModel.itemKeys(state) == ["update:0", "update:1"])
    }

    /// Up to date, or a refusal: a line under the command line, and the view stays where `/update` was typed.
    @Test func upToDateStaysWithTheLine() {
        var state = settings()
        press(.character("/"), in: &state)
        type("update", in: &state)
        #expect(press(.enter, in: &state) == [.checkUpdate])
        InteractiveModel.showUpdate(.upToDate("1.8.0"), &state)
        #expect(state.stack == [.home, .settings])
        #expect(state.message == StyledLine("Workdeck 1.8.0 is up to date."))
        #expect(lines(state).last == " Workdeck 1.8.0 is up to date.")
        InteractiveModel.showUpdate(.refused("Couldn't check for updates: bash couldn't be started."), &state)
        #expect(state.stack == [.home, .settings])
        #expect(state.message == StyledLine("Couldn't check for updates: bash couldn't be started.", .error))
        // The next key clears it, as every message.
        press(.down, in: &state)
        #expect(state.message == nil)
    }

    /// `1. Update` (a digit or ⏎) asks to leave the view and install; `2. Cancel` and Esc go back.
    @Test func confirmingLeavesTheView() {
        func asked() -> InteractiveState {
            var state = F.state()
            InteractiveModel.showUpdate(.offer(from: "1.8.0", to: "1.9.0"), &state)
            return state
        }
        var digit = asked()
        #expect(press(.character("1"), in: &digit) == [.installUpdate])
        var entered = asked()
        #expect(press(.enter, in: &entered) == [.installUpdate])
        var cancelled = asked()
        #expect(press(.character("2"), in: &cancelled).isEmpty)
        #expect(cancelled.stack == [.home])
        var escaped = asked()
        #expect(press(.escape, in: &escaped).isEmpty)
        #expect(escaped.stack == [.home])
        #expect(InteractiveModel.selectedKey(escaped) == InteractiveModel.selectedKey(F.state()))
    }

    // MARK: Ending a chat (end chat spec)

    /// The actions of the Migrate chat, whose session runs in the pane of the process 500 when `inTmux`.
    private func migrateActions(inTmux: Bool) -> InteractiveState {
        var sessions = F.sessions
        sessions[1].pid = 501
        var data = F.data(sessions: sessions)
        data.parentPIDs = [501: 500]
        data.tmuxSessions = [TmuxSession(name: "migrate", panePID: inTmux ? 500 : 600)]
        var state = F.state(data)
        state.now = fixedNow
        _ = InteractiveModel.runCommand("chats", &state)
        press(.down, .down, .down, .right, in: &state)
        return state
    }

    @Test func theActionIsThereOnlyInTmux() {
        #expect(InteractiveModel.itemKeys(migrateActions(inTmux: false)) == ["action:continue", "action:unlink"])
        var state = migrateActions(inTmux: true)
        #expect(InteractiveModel.itemKeys(state) == ["action:continue", "action:unlink", "action:end"])
        let lines = InteractiveModel.lines(state, width: 80, height: 20, now: fixedNow).map(\.plainText)
        #expect(lines == [" Migrate auth tokens", " › Continue with an account", "   Unlink from                       work", "   End chat", " esc back"])
        // Its session ends while the actions show.
        press(.down, .down, in: &state)
        var data = state.data
        data.tmuxSessions = []
        InteractiveModel.replaceData(data, &state)
        #expect(InteractiveModel.selectedKey(state) == "action:unlink")
    }

    @Test func cancelIsPickedFirst() throws {
        var state = migrateActions(inTmux: true)
        press(.down, .down, in: &state)
        #expect(press(.enter, in: &state) == [])
        let end = ChatEnd(chat: "chat-migrate", session: "migrate", process: 501, state: .waiting, isShared: false)
        let question = ChatEndQuestion(chat: F.chats[2], end: end)
        #expect(state.screen == .confirmEnd(question))
        let lines = InteractiveModel.lines(state, width: 80, height: 24, now: fixedNow)
        #expect(lines.line(containing: "2. Cancel")?.plainText.contains("❯") == true)
        #expect(lines.line(containing: "1. End Chat")?.role(of: "End Chat") == .error)
        #expect(["End this chat?", "Migrate auth tokens", "It is waiting for your answer."].allSatisfy { lines.line(containing: $0) != nil })
        // New data leaves it picked. Return pressed twice ends nothing.
        InteractiveModel.replaceData(state.data, &state)
        var cancelled = state
        #expect(press(.enter, in: &cancelled) == [])
        #expect(cancelled.screen == .actions(F.chats[2]))
        #expect(press(.up, .enter, in: &state) == [.endChat(question)])
        #expect(state.screen == .chats)
    }
}
