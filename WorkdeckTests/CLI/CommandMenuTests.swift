import Foundation
import Testing
@testable import Workdeck

struct CommandMenuTests {
    private typealias F = InteractiveFixtures

    private func press(_ keys: [TerminalKey], _ state: inout InteractiveState) -> [InteractiveEffect] {
        keys.flatMap { InteractiveModel.handle($0, &state, now: fixedNow) }
    }

    private func typed(_ text: String) -> [TerminalKey] {
        text.map(TerminalKey.character)
    }

    private func screen(_ state: InteractiveState, height: Int = 40) -> [String] {
        InteractiveModel.lines(state, width: 80, height: height, now: fixedNow).map(\.plainText)
    }

    @Test func matchesStartWithTheTypedText() {
        #expect(CommandMenu.matches("li").map(\.name) == ["/limits", "/lid"])
        #expect(CommandMenu.matches("lid").map(\.name) == ["/lid"])
        #expect(CommandMenu.matches("").count == 9)
        #expect(CommandMenu.matches("u").map(\.name) == ["/update"])
        #expect(CommandMenu.matches("se").map(\.name) == ["/settings"])
        #expect(CommandMenu.matches("xyz").isEmpty)
        #expect(CommandMenu.matches("C").map(\.name) == ["/chats"])
    }

    /// Spec §5.2 and Claude Code: the typed command, then the matches under it, summaries in one column.
    @Test func menuIsDrawnUnderTheTypedCommandAsInTheSpec() throws {
        var state = F.state()
        _ = press([.character("/")] + typed("li"), &state)
        let lines = screen(state)
        #expect(lines.suffix(3) == [" /li▏", " › /limits      Plan limits of every account", "   /lid         Closed-Lid Mode"])
        _ = press([.backspace, .backspace], &state)
        let all = screen(state)
        #expect(all.suffix(10) == [
            " /▏",
            " › /chats       Browse chats by project",
            "   /limits      Plan limits of every account",
            "   /lid         Closed-Lid Mode",
            "   /settings    Workdeck settings and accounts",
            "   /macs        Other Macs",
            "   /new         Start a chat in a project",
            "   /update      Install the newest Workdeck",
            "   /help        Keys and commands",
            "   /exit        Leave Workdeck",
        ])
        let styled = InteractiveModel.lines(state, width: 80, height: 40, now: fixedNow)
        #expect(try #require(styled.line(containing: "/chats")).role(of: "/chats   ") == .selected)
        // Typing narrows it without moving the summaries.
        _ = press(typed("c"), &state)
        #expect(screen(state).suffix(2) == [" /c▏", " › /chats       Browse chats by project"])
    }

    /// The message line, when there is one, comes last.
    @Test func messageComesAfterTheMenu() {
        var state = F.state()
        _ = press([.character("/")] + typed("li"), &state)
        state.message = StyledLine("Something.", .error)
        #expect(screen(state).suffix(4) == [" /li▏", " › /limits      Plan limits of every account", "   /lid         Closed-Lid Mode", " Something."])
    }

    @Test func menuFitsAShortTerminal() {
        var state = F.state()
        _ = press([.character("/")], &state)
        let lines = screen(state, height: 12)
        #expect(lines.count <= 11)
        #expect(lines.suffix(10).first == " /▏")
        #expect(lines.last == "   /exit        Leave Workdeck")
    }

    /// `/quit` is `/exit` under another name: typing it shows `/exit`'s row, and ⏎ quits.
    @Test func quitIsAnAliasOfExit() {
        var state = F.state()
        _ = press([.character("/")] + typed("q"), &state)
        #expect(screen(state).suffix(2) == [" /q▏", " › /exit        Leave Workdeck"])
        #expect(press(typed("uit") + [.enter], &state) == [.quit])
        #expect(!screen(F.state()).joined().contains("/quit"))
    }

    @Test func enterRunsTheSelectedCommand() {
        var state = F.state()
        #expect(press([.character("/")] + typed("exit") + [.enter], &state) == [.quit])
        state = F.state()
        _ = press([.character("/")] + typed("ch") + [.enter], &state)
        #expect(state.screen == .chats)
        #expect(state.commandMenu == nil)
        state = F.state()
        _ = press([.character("/")] + typed("li") + [.enter], &state)
        #expect(state.screen == .limits)
    }

    @Test func alternatingCommandsNeverGrowTheStack() {
        var state = F.state()
        for _ in 0..<3 {
            _ = press([.character("/")] + typed("chats") + [.enter], &state)
            _ = press([.character("/")] + typed("limits") + [.enter], &state)
        }
        #expect(state.stack == [.home, .limits])
        _ = press([.escape], &state)
        #expect(state.screen == .home)
    }

    @Test func escapeAndBackspaceOnAnEmptyMenuClose() {
        var state = F.state()
        _ = press([.character("/"), .escape], &state)
        #expect(state.commandMenu == nil)
        _ = press([.character("/"), .backspace], &state)
        #expect(state.commandMenu == nil)
        _ = press([.character("/")] + typed("li") + [.backspace], &state)
        #expect(state.commandMenu == "l")
    }

    @Test func unknownCommandShowsAMessage() {
        var state = F.state()
        _ = press([.character("/")] + typed("xyz") + [.enter], &state)
        #expect(state.screen == .home)
        #expect(state.message?.plainText == "No command \"/xyz\".")
        #expect(screen(state).last == " No command \"/xyz\".")
    }

    @Test func helpListsKeysAndCommands() {
        var state = F.state()
        _ = press([.character("/")] + typed("help") + [.enter], &state)
        let text = screen(state).joined(separator: "\n")
        for word in ["Keys", "ctrl-c", "tab", "esc", "pgup pgdn", "Commands", "/limits", "/exit", "Leave Workdeck"] {
            #expect(text.contains(word))
        }
        // → opens a project's actions too (Default account…), and PgUp and PgDn move a page in a diff.
        #expect(text.contains("a chat's or a project's actions (Chats)"))
        #expect(text.contains("move a page (Chats, New chat, Limits, Help, a diff)"))
    }

    @Test func arrowsMoveTheSelectionAndEnterRunsIt() {
        var state = F.state()
        _ = press([.character("/"), .down], &state)
        let lines = screen(state)
        #expect(lines.contains(" › /limits      Plan limits of every account"))
        #expect(lines.contains("   /chats       Browse chats by project"))
        _ = press([.enter], &state)
        #expect(state.screen == .limits)
    }

    @Test func typingResetsTheSelectionAndItStaysInBounds() {
        var state = F.state()
        _ = press([.character("/"), .up, .up], &state)
        #expect(state.commandSelection == 0)
        _ = press([.down, .down, .down, .down, .down, .down, .down, .down, .down, .down], &state)
        #expect(state.commandSelection == 8)
        _ = press([.character("l")], &state)
        #expect(state.commandSelection == 0)
        _ = press([.down, .down, .down], &state)
        #expect(state.commandSelection == 1)
        _ = press([.character("i"), .character("m"), .enter], &state)
        #expect(state.screen == .limits)
        _ = press([.character("/"), .down, .down, .backspace], &state)
        #expect(state.commandSelection == 0)
    }
}
