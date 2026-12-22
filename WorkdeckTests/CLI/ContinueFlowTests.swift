import Foundation
import Testing
@testable import Workdeck

struct ContinueFlowTests {
    private typealias F = InteractiveFixtures

    private let workdeck = "-Users-test-Projects-Workdeck"

    @discardableResult
    private func press(_ keys: TerminalKey..., in state: inout InteractiveState) -> [InteractiveEffect] {
        keys.flatMap { InteractiveModel.handle($0, &state, now: fixedNow) }
    }

    private func screen(_ state: InteractiveState, width: Int = 80, height: Int = 40) -> [StyledLine] {
        InteractiveModel.lines(state, width: width, height: height, now: fixedNow)
    }

    private func text(_ state: InteractiveState, width: Int = 80) -> [String] {
        screen(state, width: width).map(\.plainText)
    }

    private func type(_ text: String, in state: inout InteractiveState) {
        for character in text { press(.character(character), in: &state) }
    }

    // MARK: Default account

    /// A Default Account that is off counts as unset; a chat whose owner is off opens in the first account it is linked
    /// into that is on.
    @Test func accountsOffAreNotTargets() {
        var data = F.data()
        data.defaultAccounts = [workdeck: "work"]
        data.off = ["work"]
        #expect(data.defaultAccount(forProject: workdeck) == nil)
        #expect(ContinueFlow.defaultTarget(for: F.chats[0], data: data) == "main")
        // Owned by main, linked into work: with main off, work is where it opens.
        data.off = ["main"]
        data.defaultAccounts = [:]
        #expect(ContinueFlow.defaultTarget(for: F.chats[2], data: data) == "work")
    }

    @Test func defaultTargetIsTheDefaultAccountOrTheOwner() {
        var data = F.data()
        #expect(ContinueFlow.defaultTarget(for: F.chats[0], data: data) == "main")
        #expect(data.defaultAccount(forProject: workdeck) == nil)
        data.defaultAccounts = [workdeck: "work"]
        #expect(ContinueFlow.defaultTarget(for: F.chats[0], data: data) == "work")
        #expect(data.defaultAccount(forProject: workdeck) == "work")
        // An account removed in the app since is no Default Account.
        data.defaultAccounts = [workdeck: "gone"]
        #expect(ContinueFlow.defaultTarget(for: F.chats[0], data: data) == "main")
        #expect(data.defaultAccount(forProject: workdeck) == nil)
    }

    @Test func enterContinuesWithTheDefaultAccount() {
        var data = F.data()
        data.defaultAccounts = [workdeck: "work"]
        var state = F.state(data)
        #expect(press(.enter, in: &state) == [.continueChat(F.chats[0], "work", here: false)])
        #expect(state.isLaunching)
    }

    /// With tmux installed a chat runs in Workdeck's tmux; without it the view asks first.
    @Test func chatsRunInTmuxWhileItIsInstalled() {
        var data = F.data()
        data.tmux = URL(filePath: "/opt/homebrew/bin/tmux")
        var state = F.state(data)
        #expect(press(.enter, in: &state) == [.continueChat(F.chats[0], "main", here: false)])

        data.defaultAccounts = ["-Users-test-Projects-api-server": "work"]
        state = newState(data)
        type("api", in: &state)
        #expect(press(.enter, in: &state) == [.newChat(URL(filePath: "/Users/test/Projects/api-server"), "work", here: false)])

        data.tmux = nil
        state = F.state(data)
        // Without tmux the question comes first (`continuingWithoutTmuxAsks`).
        #expect(press(.enter, in: &state) == [])
        #expect(state.screen == .runHere(RunHereQuestion(
            title: "Run \"Fix due date colors\" in this terminal?", then: .continueChat(F.chats[0], "main", here: true))))
    }

    // MARK: The account box

    @Test func tabDrawsTheSpecBox() throws {
        var state = F.state()
        press(.tab, in: &state)
        let lines = screen(state)
        #expect(lines.map(\.plainText) == [
            "╭──────────────────────────────────────────────────╮",
            "│ Continue \"Fix due date colors\" with which        │",
            "│ account?                                         │",
            "│                                                  │",
            "│ ❯ 1. main   5h 62% · wk 41%   owner              │",
            "│   2. work   5h 12% · wk  8%   links it in        │",
            "│                                                  │",
            "│ 1–2 or ↑↓ ⏎ choose · esc cancel                  │",
            "╰──────────────────────────────────────────────────╯",
        ])
        #expect(Set(lines.map { CLIText.displayWidth($0.plainText) }) == [52])
        #expect(lines[0].spans.first?.role == .accent)
        let main = try #require(lines.line(containing: "main"))
        #expect(main.role(of: "main") == .account(0))
        #expect(main.role(of: "62%") == .level(.normal))
        let work = try #require(lines.line(containing: "work"))
        #expect(work.role(of: "work") == .account(1))
        #expect(work.role(of: "8%") == .level(.normal))
        let hint = try #require(lines.line(containing: "choose"))
        #expect(hint.role(of: "1–2") == .key)
        #expect(hint.role(of: "↑↓") == .key)
        #expect(hint.role(of: "⏎") == .key)
        #expect(hint.role(of: "esc") == .key)
    }

    @Test func limitLevelsColorThePercents() throws {
        var state = F.state(F.data(limits: F.limits(mainFiveHour: 92)))
        press(.tab, in: &state)
        let main = try #require(screen(state).line(containing: "main"))
        #expect(main.role(of: "92%") == .level(.warning))
        #expect(main.plainText.contains("5h 92% · wk 41%"))
        state = F.state(F.data(limits: F.limits(mainFiveHour: 97)))
        press(.tab, in: &state)
        #expect(try #require(screen(state).line(containing: "main")).role(of: "97%") == .level(.critical))
    }

    @Test func linkedAccountSaysLinked() {
        var state = F.state()
        press(.down, .down, .tab, in: &state)
        let rows = text(state)
        #expect(rows.contains { $0.contains("1. main") && $0.contains("owner") })
        #expect(rows.contains { $0.contains("2. work") && $0.contains("linked") })
    }

    @Test func enterAndDigitsChoose() {
        var state = F.state()
        press(.tab, in: &state)
        #expect(press(.character("3"), in: &state).isEmpty)
        #expect(press(.character("0"), in: &state).isEmpty)
        #expect(state.screen == .accountPicker(AccountPicker(purpose: .continueChat(F.chats[0]), choices: ["main", "work"])))
        #expect(press(.character("2"), in: &state) == [.continueChat(F.chats[0], "work", here: false)])
        #expect(state.stack == [.home])

        state = F.state()
        press(.tab, .down, in: &state)
        #expect(text(state).contains { $0.contains("❯ 2. work") })
        #expect(press(.enter, in: &state) == [.continueChat(F.chats[0], "work", here: false)])
    }

    @Test func escapeCancelsWithoutAnEffect() {
        var state = F.state()
        press(.tab, in: &state)
        #expect(press(.escape, in: &state).isEmpty)
        #expect(state.stack == [.home])
        #expect(!state.isLaunching)
    }

    @Test func narrowTerminalShrinksTheBox() {
        var state = F.state()
        press(.tab, in: &state)
        let lines = screen(state, width: 40)
        #expect(Set(lines.map { CLIText.displayWidth($0.plainText) }) == [39])
        #expect(lines.allSatisfy { CLIText.displayWidth($0.plainText) <= 39 })
        #expect(lines.last?.plainText.hasPrefix("╰") == true)
    }

    @Test func pickingThroughActionsPopsBackToTheChats() {
        var state = F.state()
        for key in [.character("/")] + "chats".map(TerminalKey.character) + [.enter] {
            press(key, in: &state)
        }
        #expect(state.screen == .chats)
        press(.right, .down, .enter, in: &state)
        guard case .accountPicker = state.screen else {
            Issue.record("expected the picker")
            return
        }
        #expect(press(.enter, in: &state) == [.link(F.chats[0], "work")])
        #expect(state.stack == [.home, .chats])
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-fix")

        press(.right, .enter, .character("1"), in: &state)
        #expect(state.stack == [.home, .chats])
        #expect(state.isLaunching)
    }

    @Test func sanitizesTitles() {
        let chat = F.chat("x", "Bad\u{1B}[31m title", project: "site", age: 60)
        var state = F.state(F.data(chats: [chat]))
        press(.tab, in: &state)
        for line in screen(state) { #expect(!line.plainText.contains("\u{1B}")) }
    }

    // MARK: Wrapping

    @Test func boxWrapsTheTitleByDisplayWidth() {
        let title = [StyledSpan("Continue \"日本語のタイトル日本語のタイトル\" with which account please")]
        let lines = QuestionBox.lines(title: title, choices: [[StyledSpan("a")], [StyledSpan("b")]], selected: 1,
                                      hint: QuestionBox.hint(choiceCount: 2), border: .waiting, width: 30)
        #expect(Set(lines.map { CLIText.displayWidth($0.plainText) }) == [30])
        #expect(lines[1].plainText.hasPrefix("│ Continue"))
        #expect(lines.contains { $0.plainText.contains("  1. a") })
        #expect(lines.contains { $0.plainText.contains("❯ 2. b") })
        #expect(lines[0].spans.first?.role == .waiting)
        // A word wider than a line is split, not cut.
        let long = QuestionBox.wrap([StyledSpan(String(repeating: "x", count: 25))], to: 10)
        #expect(long.map { $0.map(\.text).joined() } == ["xxxxxxxxxx", "xxxxxxxxxx", "xxxxx"])
    }

    // MARK: Short terminals

    /// Three accounts at 10 rows: the blank lines go, the whole question and every choice stay.
    @Test func pickerFitsTenRows() throws {
        var data = F.data()
        data.instances.append(.extra(named: "personal", home: F.home))
        var state = F.state(data)
        press(.tab, .down, .down, in: &state)
        let lines = screen(state, height: 10).map(\.plainText)
        #expect(lines == [
            "╭──────────────────────────────────────────────────╮",
            "│ Continue \"Fix due date colors\" with which        │",
            "│ account?                                         │",
            "│   1. main       5h 62% · wk 41%   owner          │",
            "│   2. work       5h 12% · wk  8%   links it in    │",
            "│ ❯ 3. personal   no data yet   links it in        │",
            "│ 1–3 or ↑↓ ⏎ choose · esc cancel                  │",
            "╰──────────────────────────────────────────────────╯",
        ])
        // Shorter still: the title gives way, then the choices scroll; the selected one and the hint stay.
        let five = screen(state, height: 6).map(\.plainText)
        #expect(five.count == 5)
        #expect(five[1] == "│ Continue \"Fix due date colors\" with which…       │")
        #expect(five[2].contains("❯ 3. personal"))
        #expect(five.last?.hasPrefix("╰") == true)
        #expect(five[3].contains("1–3 or ↑↓"))
    }

    /// A long title in the warning loses lines from its end at 10 rows, ending in `…`.
    @Test func longWarningTitleIsShortenedToFit() throws {
        let long = F.chat("chat-long", String(repeating: "Migrate every auth token ", count: 6), project: "api-server", age: 60)
        var data = F.data(chats: [long])
        data.sessions = [F.session("chat-long", project: "api-server", status: .waiting, termProgram: "Apple_Terminal")]
        var state = F.state(data)
        press(.enter, in: &state)
        guard case .confirm = state.screen else {
            Issue.record("No warning: \(state.screen)")
            return
        }
        let full = screen(state, height: 40).map(\.plainText)
        #expect(full.count > 9)
        let lines = screen(state, height: 10).map(\.plainText)
        #expect(lines.count == 9)
        #expect(lines.first?.hasPrefix("╭") == true)
        #expect(lines[4].contains("…"))
        #expect(lines[5] == "│ ❯ 1. Continue anyway                             │")
        #expect(lines[6] == "│   2. Cancel                                      │")
        #expect(lines[7] == "│ 1–2 or ↑↓ ⏎ choose · esc cancel                  │")
        #expect(lines[8].hasPrefix("╰"))
        #expect(!lines.contains("│                                                  │"))
        #expect(Set(lines.map { CLIText.displayWidth($0) }) == [52])
    }

    // MARK: The open-chat warning

    @Test func openChatAsksFirst() throws {
        var state = F.state()
        press(.down, .down, in: &state)
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-migrate")
        #expect(press(.enter, in: &state).isEmpty)
        #expect(!state.isLaunching)
        let lines = screen(state)
        #expect(lines.map(\.plainText) == [
            "╭──────────────────────────────────────────────────╮",
            "│ ! \"Migrate auth tokens\" is open in Terminal on   │",
            "│ this Mac. Writing to it from two places corrupts │",
            "│ it.                                              │",
            "│                                                  │",
            "│ ❯ 1. Continue anyway                             │",
            "│   2. Cancel                                      │",
            "│                                                  │",
            "│ 1–2 or ↑↓ ⏎ choose · esc cancel                  │",
            "╰──────────────────────────────────────────────────╯",
        ])
        #expect(lines[0].spans.first?.role == .waiting)
        #expect(try #require(lines.line(containing: "corrupts")).role(of: "corrupts") == .waiting)
        #expect(try #require(lines.line(containing: "it.")).role(of: "it.") == .waiting)
        #expect(lines[1].spans.contains { $0.text == "!" && $0.role == .waiting })
    }

    /// Resumed, with no prompt yet: no list shows it as live, and continuing it still asks.
    @Test func aResumedChatWithoutAPromptIsOpen() {
        var data = F.data()
        var resumed = data.sessions.remove(at: 1)
        #expect(resumed.id == F.chats[2].id)
        resumed.isBlank = true
        resumed.pid = 4242
        data.blankSessions = [resumed]
        data.tmuxSessions = [TmuxSession(name: "chat-migrate", panePID: 4242)]
        var state = F.state(data)
        while InteractiveModel.selectedKey(state) != "chat:main/chat-migrate" {
            let before = InteractiveModel.selectedKey(state)
            press(.down, in: &state)
            guard InteractiveModel.selectedKey(state) != before else { break }
        }
        #expect(!text(state).contains { $0.contains("Migrate auth tokens") && $0.contains("live") })
        #expect(press(.enter, in: &state).isEmpty)
        #expect(state.screen == .confirm(Confirmation(chat: F.chats[2], target: "main", host: "Terminal", tmuxName: "chat-migrate")))
        #expect(!state.isLaunching)
    }

    @Test func warningChoices() {
        func warned() -> InteractiveState {
            var state = F.state()
            press(.down, .down, .enter, in: &state)
            return state
        }
        var state = warned()
        #expect(press(.enter, in: &state) == [.continueChat(F.chats[2], "main", here: false)])
        #expect(state.isLaunching)
        #expect(state.stack == [.home])

        state = warned()
        #expect(press(.character("1"), in: &state) == [.continueChat(F.chats[2], "main", here: false)])

        for keys: [TerminalKey] in [[.character("2")], [.escape], [.down, .enter]] {
            state = warned()
            for key in keys { #expect(press(key, in: &state).isEmpty) }
            #expect(state.stack == [.home])
            #expect(!state.isLaunching)
        }
        state = warned()
        #expect(press(.character("3"), in: &state).isEmpty)
        #expect(state.screen == .confirm(Confirmation(chat: F.chats[2], target: "main", host: "Terminal")))
    }

    @Test func openChatElsewhereKeepsTwoChoices() {
        var data = F.data()
        data.sessions[1].pid = 4242
        // A session named by the chat's ID whose pane runs something else: not where the chat runs.
        data.tmuxSessions = [TmuxSession(name: "chat-migrate", panePID: 999), TmuxSession(name: "some-other-chat", panePID: 777)]
        var state = F.state(data)
        press(.down, .down, .enter, in: &state)
        #expect(state.screen == .confirm(Confirmation(chat: F.chats[2], target: "main", host: "Terminal", tmuxName: nil)))
        let lines = text(state)
        #expect(lines.contains { $0.contains("1. Continue anyway") })
        #expect(lines.contains { $0.contains("2. Cancel") })
        #expect(!lines.contains { $0.contains("Attach to it") || $0.contains("3.") })
    }

    @Test func openChatInTmuxOffersAttachFirst() throws {
        var data = F.data()
        data.sessions[1].pid = 4242
        data.tmuxSessions = [TmuxSession(name: "chat-migrate", panePID: 4242)]
        data.tmux = URL(filePath: "/opt/homebrew/bin/tmux")
        func warned() -> InteractiveState {
            var state = F.state(data)
            press(.down, .down, .enter, in: &state)
            return state
        }
        var state = warned()
        #expect(state.screen == .confirm(Confirmation(chat: F.chats[2], target: "main", host: "Terminal", tmuxName: "chat-migrate")))
        let lines = text(state)
        #expect(lines == [
            "╭──────────────────────────────────────────────────╮",
            "│ ! \"Migrate auth tokens\" is open in Workdeck's    │",
            "│ tmux on this Mac. Writing to it from two places  │",
            "│ corrupts it.                                     │",
            "│                                                  │",
            "│ ❯ 1. Attach to it                                │",
            "│   2. Continue anyway                             │",
            "│   3. Cancel                                      │",
            "│                                                  │",
            "│ 1–3 or ↑↓ ⏎ choose · esc cancel                  │",
            "╰──────────────────────────────────────────────────╯",
        ])
        #expect(press(.character("1"), in: &state) == [.attach("chat-migrate")])
        #expect(state.stack == [.home])

        state = warned()
        #expect(press(.enter, in: &state) == [.attach("chat-migrate")])

        state = warned()
        #expect(press(.character("2"), in: &state) == [.continueChat(F.chats[2], "main", here: false)])
        #expect(state.isLaunching)

        for key in [TerminalKey.character("3"), .escape] {
            state = warned()
            #expect(press(key, in: &state).isEmpty)
            #expect(state.stack == [.home])
            #expect(!state.isLaunching)
        }
    }

    /// After `/clear` the chat runs in a tmux session named by the conversation before it; `claude` there is a child
    /// of the pane's shell. The box attaches to that session.
    @Test func afterClearTheBoxAttachesToTheSessionItRunsIn() {
        var data = F.data()
        data.sessions[1].pid = 4243
        data.parentPIDs = [4243: 4242]
        data.tmuxSessions = [TmuxSession(name: "chat-before-clear", panePID: 4242)]
        var state = F.state(data)
        press(.down, .down, .enter, in: &state)
        #expect(state.screen == .confirm(Confirmation(chat: F.chats[2], target: "main", host: "Terminal", tmuxName: "chat-before-clear")))
        #expect(press(.character("1"), in: &state) == [.attach("chat-before-clear")])
    }

    @Test func pickedAccountIsWarnedAboutToo() {
        var state = F.state()
        press(.down, .down, .tab, in: &state)
        #expect(press(.character("2"), in: &state).isEmpty)
        #expect(state.screen == .confirm(Confirmation(chat: F.chats[2], target: "work", host: "Terminal")))
        #expect(state.stack == [.home, .confirm(Confirmation(chat: F.chats[2], target: "work", host: "Terminal"))])
    }

    // MARK: Missing folder

    @Test func missingFolderShowsAMessageAndLaunchesNothing() {
        let gone = F.chat("chat-gone", "Gone", project: "gone", age: 60, projectExists: false)
        var state = F.state(F.data(chats: [gone]))
        #expect(press(.enter, in: &state).isEmpty)
        #expect(state.message?.plainText == "This chat's project folder no longer exists.")
        #expect(!state.isLaunching)
        #expect(state.stack == [.home])

        var noCwd = F.chat("chat-nocwd", "No cwd", project: "x", age: 60)
        noCwd.cwd = nil
        state = F.state(F.data(chats: [noCwd]))
        #expect(press(.enter, in: &state).isEmpty)
        #expect(state.message?.plainText == "This chat's project folder no longer exists.")
    }

    // MARK: /new

    private func newState(_ data: InteractiveData = F.data()) -> InteractiveState {
        var state = F.state(data)
        for key in [.character("/")] + "new".map(TerminalKey.character) + [.enter] {
            press(key, in: &state)
        }
        return state
    }

    @Test func newListsExistingProjectsNewestFirst() throws {
        var data = F.data(chats: F.chats + [F.chat("g", "Gone", project: "gone", age: 10, projectExists: false)])
        data.defaultAccounts = ["-Users-test-Projects-api-server": "work"]
        let state = newState(data)
        #expect(state.screen == .newChat)
        let lines = screen(state)
        #expect(lines.map(\.plainText) == [
            " New chat · pick a project",
            " › Workdeck",
            "   api-server                                              default: work",
            "   site",
            " ↑↓ select · ⏎ new chat · esc back",
        ])
        #expect(try #require(lines.line(containing: "api-server")).role(of: "work") == .account(1))
    }

    @Test func pageKeysMoveThroughTheProjectsByAPage() {
        let chats = (0..<20).map { F.chat("c\($0)", "Chat", project: "P\($0)", age: TimeInterval(60 * ($0 + 1))) }
        var state = newState(F.data(chats: chats))
        state.viewHeight = 10
        let page = NewChatScreen.visibleRows(height: 10, state: state)
        #expect(page == 7)
        press(.pageDown, in: &state)
        #expect(state.selection == page)
        #expect(screen(state, height: 10).contains { $0.plainText.hasPrefix(" › P\(page)") })
        press(.pageDown, .pageDown, .pageDown, in: &state)
        #expect(state.selection == 19)
        press(.pageUp, in: &state)
        #expect(state.selection == 19 - page)
    }

    @Test func newFiltersAndStartsWithTheDefaultAccountOrAsks() throws {
        var data = F.data()
        data.defaultAccounts = ["-Users-test-Projects-api-server": "work"]
        var state = newState(data)
        type("api", in: &state)
        #expect(state.filter == "api")
        #expect(text(state).first?.hasSuffix("filter: api▏") == true)
        #expect(InteractiveModel.selectedKey(state) == "project:-Users-test-Projects-api-server")
        #expect(press(.enter, in: &state) == [.newChat(URL(filePath: "/Users/test/Projects/api-server"), "work", here: false)])
        #expect(state.isLaunching)

        state = newState(data)
        #expect(press(.enter, in: &state).isEmpty)
        let picker = try #require({ if case .accountPicker(let p) = state.screen { p } else { nil } }())
        #expect(picker.purpose == .newChat(URL(filePath: "/Users/test/Projects/Workdeck"), "Workdeck"))
        #expect(text(state)[1] == "│ Start a new chat in Workdeck with which account? │")
        #expect(press(.character("2"), in: &state) == [.newChat(URL(filePath: "/Users/test/Projects/Workdeck"), "work", here: false)])
        #expect(state.stack == [.home, .newChat])

        state = newState(data)
        type("zzz", in: &state)
        #expect(text(state).contains(" No projects match \"zzz\".".replacingOccurrences(of: " No", with: "   No")))
        #expect(press(.enter, in: &state).isEmpty)
        press(.escape, .escape, in: &state)
        #expect(state.stack == [.home])
    }
}
