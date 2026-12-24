import Foundation
import Testing
@testable import Workdeck

struct ChatsScreenTests {
    private typealias F = InteractiveFixtures

    private let apiServer = "-Users-test-Projects-api-server"

    private func data(defaultAccounts: [String: String] = [:], chats: [ChatSummary] = F.chats) -> InteractiveData {
        var data = F.data(chats: chats)
        data.defaultAccounts = defaultAccounts
        return data
    }

    /// Chats opened through `/chats` on the first chat, as a user gets there.
    private func chatsState(_ data: InteractiveData? = nil) -> InteractiveState {
        var state = F.state(data ?? self.data(defaultAccounts: [apiServer: "work"]))
        for key in [.character("/")] + "chats".map(TerminalKey.character) + [.enter] {
            _ = InteractiveModel.handle(key, &state, now: fixedNow)
        }
        return state
    }

    @discardableResult
    private func press(_ keys: TerminalKey..., in state: inout InteractiveState) -> [InteractiveEffect] {
        keys.flatMap { InteractiveModel.handle($0, &state, now: fixedNow) }
    }

    private func type(_ text: String, in state: inout InteractiveState) {
        for character in text { press(.character(character), in: &state) }
    }

    private func screen(_ state: InteractiveState, width: Int = 80, height: Int = 40) -> [StyledLine] {
        InteractiveModel.lines(state, width: width, height: height, now: fixedNow)
    }

    private func titles(_ state: InteractiveState) -> [String?] {
        ChatsScreen.rows(state, now: fixedNow).compactMap { if case .chat(let chat) = $0 { chat.title } else { nil } }
    }

    /// Spec §5.3's mock: projects newest first with `default: work` on api-server, the hint line with `⇧⇥`; the
    /// chat columns are title, account 10, age 4, then the tags.
    @Test func chatsMatchTheSpecMock() throws {
        let state = chatsState()
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-fix")
        let lines = screen(state)
        #expect(lines.map(\.plainText) == [
            " Chats · all accounts · last 30 days",
            "",
            " ▍ Workdeck",
            " › Fix due date colors                            main        2m",
            "   Release 1.4 checklist                          work        1h",
            "",
            " ▍ api-server                                              default: work",
            "   Migrate auth tokens                            main+work   1d    open",
            "",
            " ▍ site",
            "   Landing hero copy                              main        3d",
            "",
            " ↑↓ select · ⏎ open · tab account · → actions · ⇧⇥ accounts · esc back",
        ])
        let header = try #require(lines.line(containing: "▍ api-server"))
        #expect(header.spans[1] == StyledSpan("▍", .accent))
        #expect(header.role(of: "default: ") == .dim)
        #expect(header.role(of: "work") == .account(1))
        let migrate = try #require(lines.line(containing: "Migrate auth"))
        #expect(migrate.role(of: "open") == .waiting)
        #expect(migrate.role(of: "1d") == .dim)
        #expect(migrate.role(of: "main") == .account(0))
        #expect(try #require(lines.line(containing: "Fix due")).spans[1] == StyledSpan("›", .selected))
        #expect(lines.last?.role(of: "⇧⇥") == .key)
    }

    @Test func filterShowsAtTheRightInTheAccent() throws {
        var state = chatsState()
        type("auth", in: &state)
        #expect(titles(state) == ["Migrate auth tokens"])
        let lines = screen(state)
        let head = try #require(lines.first)
        #expect(head.plainText == " Chats · all accounts · last 30 days" + String(repeating: " ", count: 23) + "filter: auth▏")
        #expect(head.role(of: "auth") == .accent)
        #expect(head.role(of: "▏") == .accent)
        // The only chat is selected, so ⏎ opens it.
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-migrate")
        #expect(lines.line(containing: "▍ api-server") != nil)
        #expect(lines.line(containing: "▍ Workdeck") == nil)
    }

    @Test func nothingFoundSaysSo() {
        var state = chatsState()
        type("zzz", in: &state)
        #expect(screen(state).map(\.plainText).contains("   No chats match \"zzz\"."))
        state.filter = ""
        state.data.chats = []
        #expect(screen(state).map(\.plainText).contains("   No chats in the last 30 days."))
        state.chatsAll = true
        #expect(screen(state).map(\.plainText).contains("   No chats."))
        // Before the first scan of the transcripts, the lists say so instead.
        state.data.chatsScanned = false
        #expect(screen(state).map(\.plainText).contains("   Reading chats…"))
        _ = InteractiveModel.runCommand("new", &state)
        #expect(screen(state).map(\.plainText).contains("   Reading chats…"))
    }

    @Test func shiftTabCyclesTheAccountFilter() {
        var state = chatsState()
        #expect(state.chatsAccount == nil)
        press(.shiftTab, in: &state)
        #expect(state.chatsAccount == "main")
        #expect(screen(state).first?.plainText == " Chats · main · last 30 days")
        #expect(screen(state).first?.role(of: "main") == .account(0))
        #expect(titles(state) == ["Fix due date colors", "Migrate auth tokens", "Landing hero copy"])
        press(.shiftTab, in: &state)
        #expect(state.chatsAccount == "work")
        // Its own chats and those linked into it.
        #expect(titles(state) == ["Release 1.4 checklist", "Migrate auth tokens"])
        press(.shiftTab, in: &state)
        #expect(state.chatsAccount == nil)
        #expect(screen(state).first?.plainText == " Chats · all accounts · last 30 days")
    }

    @Test func controlATogglesThePeriod() {
        let old = F.chat("chat-old", "Old idea", project: "Workdeck", age: 60 * 86_400)
        var state = chatsState(data(chats: F.chats + [old]))
        #expect(titles(state).contains("Old idea") == false)
        press(.controlA, in: &state)
        #expect(state.chatsAll)
        #expect(screen(state).first?.plainText == " Chats · all accounts · all time")
        #expect(titles(state).contains("Old idea"))
        press(.controlA, in: &state)
        #expect(screen(state).first?.plainText == " Chats · all accounts · last 30 days")
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-fix")
    }

    @Test func filterMatchesTheProjectAndEscClearsThenGoesBack() {
        var state = chatsState()
        type("site", in: &state)
        #expect(titles(state) == ["Landing hero copy"])
        press(.backspace, in: &state)
        #expect(state.filter == "sit")
        press(.escape, in: &state)
        #expect(state.filter == "")
        #expect(state.screen == .chats)
        #expect(titles(state).count == 4)
        press(.escape, in: &state)
        #expect(state.screen == .home)
    }

    @Test func returnOnAHeaderStartsANewChatInItsFolder() {
        var state = chatsState()
        // Workdeck has no Default Account: ask.
        press(.up, .up, in: &state)
        #expect(InteractiveModel.selectedKey(state) == "project:-Users-test-Projects-Workdeck")
        let effects = press(.enter, in: &state)
        #expect(effects.isEmpty)
        guard case .accountPicker(let picker) = state.screen else {
            Issue.record("expected the picker")
            return
        }
        #expect(picker.purpose == .newChat(URL(filePath: "/Users/test/Projects/Workdeck"), "Workdeck"))
        #expect(picker.choices == ["main", "work"])
        // api-server has one: work.
        var other = chatsState()
        press(.down, .down, in: &other)
        #expect(InteractiveModel.selectedKey(other) == "project:" + apiServer)
        #expect(press(.enter, in: &other) == [.newChat(URL(filePath: "/Users/test/Projects/api-server"), "work", here: false)])
        #expect(other.isLaunching)
    }

    @Test func returnOnAHeaderWhoseFolderIsGoneSaysSo() {
        let gone = F.chat("chat-gone", "Gone", project: "gone", age: 60, projectExists: false)
        var state = chatsState(data(chats: [gone]))
        press(.up, in: &state)
        #expect(InteractiveModel.selectedKey(state) == "project:-Users-test-Projects-gone")
        #expect(press(.enter, in: &state).isEmpty)
        #expect(state.message?.plainText == "This project's folder no longer exists.")
        #expect(screen(state).last?.plainText == " This project's folder no longer exists.")
        #expect(state.screen == .chats)
        #expect(!state.isLaunching)
    }

    @Test func returnAndTabOnAChatAsOnHome() {
        var state = chatsState()
        #expect(press(.enter, in: &state) == [.continueChat(F.chats[0], "main", here: false)])
        var other = chatsState()
        press(.down, .down, .down, in: &other)
        #expect(InteractiveModel.selectedKey(other) == "chat:main/chat-migrate")
        // The project's Default Account wins over the owner; the chat is open in Terminal, so the warning comes first.
        #expect(press(.enter, in: &other).isEmpty)
        #expect(other.screen == .confirm(Confirmation(chat: F.chats[2], target: "work", host: "Terminal")))
        var third = chatsState()
        press(.tab, in: &third)
        #expect(third.screen == .accountPicker(AccountPicker(purpose: .continueChat(F.chats[0]), choices: ["main", "work"])))
        press(.escape, in: &third)
        #expect(third.screen == .chats)
        #expect(InteractiveModel.selectedKey(third) == "chat:main/chat-fix")
    }

    @Test func rightOpensTheActionsAndEachOpensThePicker() throws {
        var state = chatsState()
        press(.down, .down, .down, in: &state)
        press(.right, in: &state)
        #expect(state.screen == .actions(F.chats[2]))
        // Owner main, linked into work: continue and unlink, no link.
        let items = ActionsScreen.items(for: F.chats[2], instances: F.instances)
        #expect(items.map(\.label) == ["Continue with an account", "Unlink from"])
        let lines = screen(state)
        #expect(lines.map(\.plainText) == [
            " Migrate auth tokens",
            " › Continue with an account",
            "   Unlink from                       work",
            " esc back",
        ])
        #expect(try #require(lines.line(containing: "Unlink")).role(of: "work") == .account(1))
        press(.down, .enter, in: &state)
        #expect(state.screen == .accountPicker(AccountPicker(purpose: .unlink(F.chats[2]), choices: ["work"])))
        press(.escape, in: &state)
        #expect(state.screen == .actions(F.chats[2]))
        #expect(InteractiveModel.selectedKey(state) == "action:unlink")
        press(.up, .enter, in: &state)
        #expect(state.screen == .accountPicker(AccountPicker(purpose: .continueChat(F.chats[2]), choices: ["main", "work"])))
        press(.escape, .escape, in: &state)
        #expect(state.screen == .chats)
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-migrate")
    }

    @Test func linkIntoOffersEveryAccountThatCanTakeOne() {
        let fix = F.chats[0]
        #expect(ActionsScreen.items(for: fix, instances: F.instances).map(\.label) == ["Continue with an account", "Link into"])
        var state = chatsState()
        press(.right, .down, .enter, in: &state)
        #expect(state.screen == .accountPicker(AccountPicker(purpose: .link(fix), choices: ["work"])))
        #expect(press(.enter, in: &state) == [.link(fix, "work")])
        // Nothing to link into or unlink from: only Continue (a single instance, the owner's).
        let single = ActionsScreen.items(for: fix, instances: [F.instances[0]])
        #expect(single.map(\.label) == ["Continue with an account"])
        // A chat owned by work, linked nowhere, offers main.
        #expect(ActionsScreen.items(for: F.chats[1], instances: F.instances).first { $0.kind == .linkInto }?.choices == ["main"])
    }

    @Test func chatsRowsWithWideTitlesAlign() {
        let chats = [
            F.chat("a", "ASCII title", project: "Workdeck", age: 60),
            F.chat("b", "日本語のタイトルがとても長いです日本語のタイトルがとても長いです日本語のタイトルがとても長いです", project: "Workdeck", age: 120),
            F.chat("c", "Emoji 🎉🎉🎉 party 👩‍👩‍👧 time", project: "Workdeck", age: 180),
            F.chat("d", "e\u{301}e\u{301}e\u{301} combining", project: "Workdeck", age: 240),
        ]
        let state = chatsState(data(chats: chats))
        let rows = screen(state, width: 64).map(\.plainText).filter { $0.hasPrefix("   ") || $0.hasPrefix(" › ") }
        #expect(rows.count == 4)
        let accountColumns = rows.map { row in
            CLIText.displayWidth(String(row[..<row.range(of: "main")!.lowerBound]))
        }
        #expect(Set(accountColumns).count == 1)
        for row in rows { #expect(CLIText.displayWidth(row) <= 63) }
    }

    @Test func narrowTerminalsDropTheAge() {
        let lines = screen(chatsState(), width: 50)
        let row = lines.line(containing: "Release 1.4")?.plainText ?? ""
        #expect(!row.contains("1h"))
        #expect(row.hasSuffix("work"))
        for line in lines { #expect(CLIText.displayWidth(line.plainText) <= 49) }
    }

    @Test func shortTerminalsScrollAndKeepTheSelectionInView() {
        let chats = (0..<12).map { F.chat("c\($0)", "Chat \($0)", project: "P\($0)", age: TimeInterval(60 * ($0 + 1))) }
        var state = chatsState(data(chats: chats))
        for _ in 0..<20 { press(.down, in: &state) }
        let lines = screen(state, height: 10)
        #expect(lines.count <= 9)
        #expect(lines.contains { $0.plainText.contains("›") })
        #expect(lines.last?.plainText.contains("esc back") == true)
        // Three rows: the header, one row and the hint survive.
        #expect(screen(state, height: 4).count <= 3)
    }

    @Test func pageKeysMoveByAVisiblePage() {
        let chats = (0..<30).map { F.chat("c\($0)", "Chat \($0)", project: "P", age: TimeInterval(60 * ($0 + 1))) }
        var state = chatsState(data(chats: chats))
        state.viewHeight = 12
        let page = ChatsScreen.visibleRows(height: 12, state: state)
        #expect(page == 7)
        #expect(state.selection == 1)
        press(.pageDown, in: &state)
        #expect(state.selection == 1 + page)
        #expect(screen(state, height: 12).contains { $0.plainText.hasPrefix(" › Chat \(page)") })
        press(.pageUp, .pageUp, in: &state)
        #expect(state.selection == 0)
        for _ in 0..<10 { press(.pageDown, in: &state) }
        #expect(state.selection == 30)
    }

    @Test func titlesAreSanitized() throws {
        let chat = F.chat("x", "Bad\u{1B}[31m title", project: "Work\u{1B}deck", age: 60)
        var state = chatsState(data(chats: [chat]))
        type("\u{1B}x", in: &state)
        for line in screen(state) {
            #expect(!line.plainText.contains("\u{1B}"))
        }
    }

    @Test func dataReplacementKeepsTheSelectedChat() {
        var state = chatsState()
        press(.down, .down, .down, in: &state)
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-migrate")
        var data = state.data
        data.chats.insert(F.chat("new", "Brand new", project: "Workdeck", age: 10), at: 0)
        InteractiveModel.replaceData(data, &state)
        #expect(InteractiveModel.selectedKey(state) == "chat:main/chat-migrate")
    }

    // MARK: Default account (settings spec §5.5)

    /// The api-server header, selected.
    private func apiHeaderState(_ data: InteractiveData? = nil) -> InteractiveState {
        var state = chatsState(data)
        press(.down, .down, .down, .up, in: &state)
        #expect(InteractiveModel.selectedKey(state) == "project:" + apiServer)
        return state
    }

    @Test func rightOnAHeaderOpensProjectActions() {
        var state = apiHeaderState()
        press(.right, in: &state)
        #expect(state.screen == .projectActions(apiServer))
        #expect(screen(state).map(\.plainText) == [
            " api-server",
            " › Default account          work",
            " esc back",
        ])
        let lines = screen(state)
        #expect(lines[1].role(of: "work") == .dim)
        press(.enter, in: &state)
        #expect(state.screen == .accountPicker(AccountPicker(purpose: .defaultAccount(apiServer), choices: ["None", "main", "work"])))
        // Esc goes back one screen at a time.
        press(.escape, in: &state)
        #expect(state.screen == .projectActions(apiServer))
        press(.escape, in: &state)
        #expect(state.screen == .chats)
        #expect(InteractiveModel.selectedKey(state) == "project:" + apiServer)
    }

    @Test func withOneAccountRightOnAHeaderDoesNothing() {
        var data = self.data(defaultAccounts: [apiServer: "main"])
        data.instances = [F.instances[0]]
        var state = chatsState(data)
        press(.down, .down, .down, .up, in: &state)
        press(.right, in: &state)
        #expect(state.screen == .chats)
    }

    @Test func pickingAnAccountAsksToSetIt() {
        var state = apiHeaderState()
        press(.right, .enter, .down, in: &state)
        #expect(press(.enter, in: &state) == [.setDefaultAccount(project: apiServer, account: "main")])
        // The picker and the project's actions close, back on the list.
        #expect(state.screen == .chats)
    }

    @Test func pickingNoneClearsIt() {
        var state = apiHeaderState()
        press(.right, in: &state)
        #expect(press(.enter, .enter, in: &state) == [.setDefaultAccount(project: apiServer, account: nil)])
        #expect(state.screen == .chats)
        var byNumber = apiHeaderState()
        #expect(press(.right, .enter, .character("3"), in: &byNumber) == [.setDefaultAccount(project: apiServer, account: "work")])
    }
}
