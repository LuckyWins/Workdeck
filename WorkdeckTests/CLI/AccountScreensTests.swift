import Foundation
import Testing
@testable import Workdeck

/// `/settings`'s accounts (settings spec §5.4): the actions the window's row offers, the name box with the window's
/// messages, and the window's Remove question.
struct AccountScreensTests {
    private typealias F = InteractiveFixtures

    @discardableResult
    private func press(_ keys: TerminalKey..., in state: inout InteractiveState) -> [InteractiveEffect] {
        keys.flatMap { InteractiveModel.handle($0, &state, now: fixedNow) }
    }

    private func styled(_ state: InteractiveState, width: Int = 80, height: Int = 40) -> [StyledLine] {
        InteractiveModel.lines(state, width: width, height: height, now: fixedNow)
    }

    private func text(_ state: InteractiveState, width: Int = 80, height: Int = 40) -> [String] {
        styled(state, width: width, height: height).map(\.plainText)
    }

    /// A line of a question box 52 columns wide.
    private func row(_ inside: String) -> String {
        "│ " + inside.padding(toLength: 48, withPad: " ", startingAt: 0) + " │"
    }

    private func report(devEmail: String?) -> SettingsReport {
        F.settingsReport(accounts: [
            AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
            AccountReport(name: "dev", email: devEmail, summary: "Not connected", note: nil),
        ])
    }

    /// `/settings` with ⏎ pressed on the account `name`.
    private func actions(_ name: String, report: SettingsReport) -> InteractiveState {
        var state = F.settingsState(.report(report))
        InteractiveModel.selectSettingsRow(.account(name), &state)
        press(.enter, in: &state)
        return state
    }

    /// The name box with `name` typed.
    private func nameBox(_ name: String) -> InteractiveState {
        var state = F.settingsState()
        InteractiveModel.selectSettingsRow(.addAccount, &state)
        press(.enter, in: &state)
        for character in name { press(.character(character), in: &state) }
        return state
    }

    @Test func actionsForASignedOutExtra() throws {
        let state = actions("dev", report: report(devEmail: nil))
        #expect(state.screen == .accountActions("dev"))
        #expect(AccountScreens.actions(for: "dev", report: report(devEmail: nil)) == [.signIn, .turnOff, .remove])
        #expect(text(state) == [" dev · not signed in", " › Sign In", "   Turn off", "   Remove…", " esc back"])
        let lines = styled(state)
        #expect(lines[0].role(of: "dev") == .account(1))
        #expect(lines[0].role(of: "not signed in") == .dim)
        #expect(lines[1].role(of: "Sign In") == .bold)
        // An empty email is none, as the row shows it.
        #expect(AccountScreens.actions(for: "dev", report: report(devEmail: "")) == [.signIn, .turnOff, .remove])
    }

    @Test func actionsForASignedInExtraAreTurnOffAndRemove() {
        let state = actions("dev", report: report(devEmail: "dev@example.com"))
        #expect(text(state) == [" dev · dev@example.com", " › Turn off", "   Remove…", " esc back"])
        // Esc and ← go back to the account's row.
        var escaped = state
        press(.escape, in: &escaped)
        #expect(escaped.screen == .settings)
        #expect(InteractiveModel.selectedKey(escaped) == SettingsRow.account("dev").key)
        var left = state
        press(.left, in: &left)
        #expect(left.screen == .settings)
    }

    /// As in the window: main has no Sign In or Remove, only the switch; an account the app no longer reports has none.
    @Test func mainHasOnlyTheSwitch() {
        #expect(AccountScreens.actions(for: "main", report: report(devEmail: nil)) == [.turnOff])
        #expect(AccountScreens.actions(for: "gone", report: report(devEmail: nil)).isEmpty)
        // ⏎ on main opens the switch's actions only.
        let state = actions("main", report: report(devEmail: nil))
        #expect(state.stack == [.home, .settings, .accountActions("main")])
        #expect(text(state) == [" main · me@example.com", " › Turn off", " esc back"])
    }

    private func power(dev: Bool, main: Bool = true) -> SettingsReport {
        F.settingsReport(accounts: [
            AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil, isOn: main),
            AccountReport(name: "dev", email: "dev@example.com", summary: "Not connected", note: nil, isOn: dev),
        ])
    }

    @Test func settingsOffersTurnOffAndTurnOn() {
        #expect(AccountScreens.actions(for: "dev", report: power(dev: true)) == [.turnOff, .remove])
        #expect(AccountScreens.actions(for: "dev", report: power(dev: false)) == [.turnOn, .remove])
        #expect(AccountScreens.actions(for: "dev", report: power(dev: true)).map(\.label) == ["Turn off", "Remove…"])
        #expect(AccountScreens.actions(for: "dev", report: power(dev: false)).map(\.label) == ["Turn on", "Remove…"])
        var off = actions("dev", report: power(dev: true))
        #expect(press(.enter, in: &off) == [.setAccountPower("dev", false)])
        // Back on `/settings`, where the answer, a refusal or an unreachable app shows.
        #expect(off.screen == .settings)
        var on = actions("dev", report: power(dev: false))
        #expect(press(.enter, in: &on) == [.setAccountPower("dev", true)])
    }

    @Test func theLastAccountOnShowsItsNoteAndSendsNothing() {
        let last = power(dev: false)
        var state = actions("main", report: last)
        #expect(text(state) == [" main · me@example.com", " › Turn off", "   At least one account stays on.", " esc back"])
        #expect(styled(state)[2].role(of: "At least one account stays on.") == .dim)
        #expect(press(.enter, in: &state).isEmpty)
        // Turning the other on, or a second account being on, lifts the note.
        #expect(!text(actions("main", report: power(dev: true))).contains("   At least one account stays on."))
        // The switch back on of an account that is off is never refused.
        var back = actions("dev", report: last)
        #expect(press(.enter, in: &back) == [.setAccountPower("dev", true)])
    }

    /// Review focus 3: a name with capitals, a space, `/` or `..`, `main`, a name taken or too long shows the
    /// window's message under the line, and ⏎ sends nothing; nothing typed shows the window's prompt dimmed.
    @Test func theNameBoxShowsTheWindowsMessages() throws {
        let empty = nameBox("")
        #expect(empty.screen == .addAccount)
        let emptyLines = styled(empty)
        #expect(emptyLines.map(\.plainText) == [
            "╭" + String(repeating: "─", count: 50) + "╮",
            row("Add account"),
            row(""),
            row("Name  ▏work"),
            row(""),
            row("⏎ add · esc cancel"),
            "╰" + String(repeating: "─", count: 50) + "╯",
        ])
        #expect(emptyLines[3].role(of: "work") == .dim)
        #expect(emptyLines[3].role(of: "Name") == .bold)

        let cases: [(String, InstanceNameError)] = [
            ("Work", .invalidCharacters), ("a b", .invalidCharacters), ("../x", .invalidCharacters),
            ("main", .reserved), ("dev", .taken), (String(repeating: "a", count: 21), .tooLong),
        ]
        for (name, error) in cases {
            var state = nameBox(name)
            #expect(AccountScreens.nameProblem(name, report: F.settingsReport()) == error)
            let lines = styled(state)
            let field = try #require(lines.firstIndex { $0.plainText.hasPrefix("│ Name  ") })
            #expect(lines[field].plainText.contains(name.prefix(20)))
            let message = lines[(field + 1)...].prefix { !$0.plainText.contains("⏎ add") }
                .map { $0.plainText.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            #expect(message == error.message)
            #expect(lines[field + 1].role(of: error.message.components(separatedBy: " ")[0]) == .error)
            #expect(press(.enter, in: &state).isEmpty)
            #expect(state.screen == .addAccount)
        }
        // Nothing typed, ⏎ adds nothing either.
        var nothing = empty
        #expect(press(.enter, in: &nothing).isEmpty)
    }

    /// A good name has no message; ⏎ asks the app to add it and keeps the box until it answers. ⌫ and Esc as usual.
    @Test func aGoodNameIsAdded() {
        var state = nameBox("team-2")
        #expect(!text(state).contains { $0.contains("Use ") || $0.contains("exists") })
        #expect(text(state).contains(row("Name  team-2▏")))
        press(.backspace, in: &state)
        #expect(state.filter == "team-")
        press(.character("3"), in: &state)
        #expect(press(.enter, in: &state) == [.addAccount("team-3")])
        #expect(state.screen == .addAccount)
        #expect(state.isLaunching)

        var escaped = nameBox("team")
        press(.escape, in: &escaped)
        #expect(escaped.stack == [.home, .settings])
        #expect(escaped.filter.isEmpty)
        #expect(InteractiveModel.selectedKey(escaped) == SettingsRow.addAccount.key)
    }

    /// The window's alert as a box: its title, its text with the account's alias and folder, Remove and Cancel.
    @Test func theRemoveBoxIsTheWindowsText() throws {
        var state = actions("dev", report: report(devEmail: nil))
        press(.down, .down, .enter, in: &state)
        #expect(state.screen == .confirmRemove("dev"))
        let lines = text(state)
        let inside = lines.dropFirst().prefix { !$0.hasPrefix("╰") }
            .map { String($0.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces) }
        #expect(inside.first == InstanceText.removeTitle("dev"))
        #expect(InstanceText.removeTitle("dev") == "Remove dev?")
        let message = inside.dropFirst().prefix { !$0.isEmpty }.joined(separator: " ")
        let dev = ClaudeInstance.extra(named: "dev", home: F.home)
        #expect(message == InstanceText.removeMessage(dev, home: F.home))
        #expect(message == "Workdeck removes the claude-dev alias and forgets this instance. The folder ~/.claude-dev and "
            + "its login stay; to remove them, run claude-dev /logout and delete the folder.")
        #expect(lines.contains(row("❯ 1. Remove")))
        #expect(lines.contains(row("  2. Cancel")))

        // Cancel goes back to the actions; Remove back to `/settings`, asking the app.
        var cancelled = state
        #expect(press(.character("2"), in: &cancelled).isEmpty)
        #expect(cancelled.screen == .accountActions("dev"))
        var escaped = state
        #expect(press(.escape, in: &escaped).isEmpty)
        #expect(escaped.screen == .accountActions("dev"))
        state.settingsNote = SettingsNote(row: .launchAtLogin, text: "Old.")
        #expect(press(.enter, in: &state) == [.removeAccount("dev")])
        #expect(state.stack == [.home, .settings])
        #expect(state.settingsNote == nil)
    }

    /// An alias the app could not remove: the window's text, then the line as it is, under `+ Add account…`.
    @Test func aLeftBehindAliasShowsTheWindowsTextAndTheLine() throws {
        var state = F.settingsState()
        let line = "alias claude-dev='CLAUDE_CONFIG_DIR=\"$HOME/.claude-dev\" claude'  # Workdeck"
        state.settingsNote = SettingsNote(row: .addAccount, text: InstanceText.aliasLeftBehind, detail: line + "\u{1B}[2J")
        let lines = text(state, width: 100)
        let add = try #require(lines.firstIndex(of: "   + Add account…"))
        #expect(lines[add + 1] == "   Workdeck could not edit ~/.zshrc. Delete this line from it:")
        #expect(lines[add + 2] == "   " + line + "[2J")
        // Narrower than the line: broken where the terminal ends, its spaces kept.
        let narrow = text(state, width: 60)
        let start = try #require(narrow.firstIndex { $0.hasPrefix("   alias claude-dev") })
        #expect(narrow[start...].prefix(2).map { String($0.dropFirst(3)) }.joined() == line + "[2J")
        #expect(narrow.allSatisfy { CLIText.displayWidth($0) < 60 })
    }

    /// Over SSH without tmux, the two lines of spec §5.4, each a line of its own under the hints.
    @Test func theSSHRefusalIsTwoLines() {
        var state = F.settingsState()
        state.message = AccountScreens.sshRefusalMessage
        let lines = text(state)
        #expect(Array(lines.suffix(2)) == [
            " Signing in over SSH needs tmux on this Mac: brew install tmux",
            " A login made in an SSH session can't be saved to the Keychain.",
        ])
        #expect(styled(state).last?.role(of: "A login made in an SSH session can't be saved to the Keychain.") == .error)
    }
}
