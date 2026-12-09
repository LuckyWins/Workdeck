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
        #expect(CommandMenu.matches("li").map(\.name) == ["/limits"])
        #expect(CommandMenu.matches("").count == 5)
        #expect(CommandMenu.matches("xyz").isEmpty)
        #expect(CommandMenu.matches("C").map(\.name) == ["/chats"])
    }

    @Test func menuIsDrawnAboveTheFooterAsInTheSpec() throws {
        var state = F.state()
        _ = press([.character("/")] + typed("li"), &state)
        let lines = screen(state)
        #expect(lines.suffix(2) == [" › /limits   Plan limits of every account", " /li▏"])
        _ = press([.backspace, .backspace], &state)
        let all = screen(state)
        #expect(all.suffix(6) == [
            " › /chats    Browse chats by project",
            "   /limits   Plan limits of every account",
            "   /new      Start a chat in a project",
            "   /help     Keys and commands",
            "   /quit     Leave Workdeck",
            " /▏",
        ])
        let styled = InteractiveModel.lines(state, width: 80, height: 40, now: fixedNow)
        #expect(try #require(styled.line(containing: "/chats")).role(of: "/chats ") == .selected)
    }

    @Test func menuFitsAShortTerminal() {
        var state = F.state()
        _ = press([.character("/")], &state)
        let lines = screen(state, height: 10)
        #expect(lines.count <= 9)
        #expect(lines.last == " /▏")
    }

    @Test func enterRunsTheSelectedCommand() {
        var state = F.state()
        #expect(press([.character("/")] + typed("quit") + [.enter], &state) == [.quit])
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
        for word in ["Keys", "ctrl-c", "tab", "esc", "Commands", "/limits", "/quit", "Leave Workdeck"] {
            #expect(text.contains(word))
        }
    }

    @Test func arrowsMoveTheSelectionAndEnterRunsIt() {
        var state = F.state()
        _ = press([.character("/"), .down], &state)
        let lines = screen(state)
        #expect(lines.contains(" › /limits   Plan limits of every account"))
        #expect(lines.contains("   /chats    Browse chats by project"))
        _ = press([.enter], &state)
        #expect(state.screen == .limits)
    }

    @Test func typingResetsTheSelectionAndItStaysInBounds() {
        var state = F.state()
        _ = press([.character("/"), .up, .up], &state)
        #expect(state.commandSelection == 0)
        _ = press([.down, .down, .down, .down, .down, .down, .down], &state)
        #expect(state.commandSelection == 4)
        _ = press([.character("l")], &state)
        #expect(state.commandSelection == 0)
        _ = press([.down], &state)
        #expect(state.commandSelection == 0)
        _ = press([.character("i"), .character("m"), .enter], &state)
        #expect(state.screen == .limits)
        _ = press([.character("/"), .down, .down, .backspace], &state)
        #expect(state.commandSelection == 0)
    }
}
