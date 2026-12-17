import Foundation
import Testing
@testable import Workdeck

struct SettingsScreenTests {
    private typealias F = InteractiveFixtures

    private func styled(_ state: InteractiveState, width: Int = 80, height: Int = 40) -> [StyledLine] {
        InteractiveModel.lines(state, width: width, height: height, now: fixedNow)
    }

    private func text(_ state: InteractiveState, width: Int = 80, height: Int = 40) -> [String] {
        styled(state, width: width, height: height).map(\.plainText)
    }

    private func text(_ report: SettingsReport, width: Int = 80) -> [String] {
        text(F.settingsState(.report(report)), width: width)
    }

    @Test func asking() {
        #expect(text(F.settingsState(nil)) == [" Settings", "   Asking Workdeck…", " esc back"])
        var starting = F.settingsState(nil)
        starting.isStartingApp = true
        #expect(text(starting) == [" Settings", "   Starting Workdeck on this Mac…", " esc back"])
    }

    /// Spec §5.1's mockup, with no update available; every value ends in the same column.
    @Test func everyRowAsInTheSpec() {
        #expect(text(F.settingsReport()) == [
            " Settings",
            "",
            " General",
            " › Launch at login                              ● on",
            "   Closed-Lid Mode: turn off below               20%",
            "   Helper                                 ✓ approved",
            "",
            " Claude Code",
            "   Status line                             connected",
            "   Session hooks                           connected",
            "   Fetch usage from Anthropic (unofficial)     ○ off",
            "   Run Terminal chats in tmux                   ● on",
            "",
            " Accounts",
            "   main   me@example.com                        ● on",
            "   dev    dev@example.com  ● on · Limits ✓ · Sessions ✓",
            "   + Add account…",
            "",
            " Codex",
            "   Session hooks                       not connected",
            "",
            " Workdeck 1.8.0",
            "",
            " ↑↓ move · ⏎ change · esc back",
        ])
    }

    /// The version line names an update the app remembers, newer than this build (settings spec §5.1, §5.6); ↑↓
    /// never stop on it.
    @Test func theVersionLineShowsAnAvailableUpdate() throws {
        var state = F.settingsState()
        state.data.availableUpdate = AvailableUpdate(version: "1.9.0", build: 142, date: nil, notesHTML: "")
        let lines = styled(state)
        let version = try #require(lines.line(containing: "Workdeck 1.8.0"))
        #expect(version.plainText == " Workdeck 1.8.0 · 1.9.0 is available · /update")
        #expect(version.spans.dropFirst().allSatisfy { $0.role == .dim })
        #expect(!SettingsScreen.selectableRows(F.settingsReport()).contains(.version))
        #expect(SettingsScreen.rows(F.settingsReport()).last == .version)
    }

    @Test func rolesFollowThePalette() throws {
        let lines = styled(F.settingsState(.report(F.settingsReport(fetchUsage: false))))
        #expect(try #require(lines.line(containing: "Launch at login")).role(of: "Launch at login") == .bold)
        #expect(try #require(lines.line(containing: "Launch at login")).role(of: "● on") == .working)
        #expect(try #require(lines.line(containing: "Fetch usage")).role(of: "○ off") == .dim)
        #expect(try #require(lines.line(containing: "Status line")).role(of: "Status line") == .plain)
        #expect(try #require(lines.line(containing: "me@example.com")).role(of: "main") == .account(0))
        #expect(try #require(lines.line(containing: "dev@example.com")).role(of: "dev") == .account(1))
        #expect(try #require(lines.line(containing: "dev@example.com")).role(of: "dev@example.com") == .plain)
        #expect(try #require(lines.line(containing: "Limits ✓")).role(of: "Limits ✓ · Sessions ✓") == .secondary)
        #expect(try #require(lines.line(containing: "not connected")).role(of: "not connected") == .dim)
    }

    /// A selected account is bold like every selected row, its name keeping its color; `not signed in` stays dim.
    @Test func aSelectedAccountIsBold() throws {
        var state = F.settingsState()
        state.selection = SettingsScreen.selectableRows(F.settingsReport()).firstIndex(of: .account("dev"))!
        let row = try #require(styled(state).line(containing: "dev@example.com"))
        #expect(row.plainText.hasPrefix(" › dev"))
        #expect(row.role(of: "dev@example.com") == .bold)
        #expect(row.role(of: "dev") == .account(1))
        #expect(styled(state).line(containing: "me@example.com")?.role(of: "me@example.com") == .plain)
        let signedOut = F.settingsReport(accounts: [
            AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
            AccountReport(name: "dev", email: nil, summary: nil, note: nil),
        ])
        var outState = F.settingsState(.report(signedOut))
        outState.selection = SettingsScreen.selectableRows(signedOut).firstIndex(of: .account("dev"))!
        #expect(styled(outState).line(containing: "not signed in")?.role(of: "not signed in") == .dim)
    }

    /// Only the extra accounts carry the app's connection line, as in the window.
    @Test func mainHasNoConnectionLine() {
        let report = F.settingsReport(accounts: [
            AccountReport(name: "main", email: "me@example.com", summary: "Not connected", note: nil),
            AccountReport(name: "dev", email: "dev@example.com", summary: "Not connected", note: nil),
        ])
        let lines = text(report)
        #expect(lines.contains("   main   me@example.com                        ● on"))
        #expect(lines.contains("   dev    dev@example.com       ● on · Not connected"))
        let styledLines = styled(F.settingsState(.report(report)))
        #expect(styledLines.line(containing: "dev@example.com")?.role(of: "Not connected") == .waiting)
    }

    @Test func theFourHelperStates() throws {
        func helperLines(_ helper: HelperReport) -> [String] {
            let lines = text(F.settingsReport(helper: helper), width: 120)
            let index = lines.firstIndex { $0.hasPrefix("   Helper") }!
            return Array(lines[index...index + 1])
        }
        #expect(helperLines(HelperReport(state: .approved, message: nil)) == [
            "   Helper                                 ✓ approved", "",
        ])
        #expect(helperLines(HelperReport(state: .needsApproval, message: nil)) == [
            "   Helper                             needs approval",
            "   Approve Workdeck's helper in System Settings › General › Login Items on this Mac.",
        ])
        #expect(helperLines(HelperReport(state: .notRegistered, message: nil)) == [
            "   Helper                     installed on first use", "",
        ])
        #expect(helperLines(HelperReport(state: .unavailable, message: "The helper is missing.")) == [
            "   Helper                     The helper is missing.", "",
        ])
        let approval = styled(F.settingsState(.report(F.settingsReport(helper: HelperReport(state: .needsApproval, message: nil)))),
                              width: 120)
        #expect(try #require(approval.line(containing: "Approve Workdeck's helper")).spans.last?.role == .waiting)
    }

    /// A value too long to sit beside its label goes under it.
    @Test func aLongHelperTextGoesUnderTheRow() {
        let message = "The helper could not be registered because macOS refused it for a reason it did not give."
        let lines = text(F.settingsReport(helper: HelperReport(state: .unavailable, message: message)))
        let index = lines.firstIndex(of: "   Helper")!
        #expect(lines[index + 1].hasPrefix("   The helper could not be registered"))
        #expect(lines.allSatisfy { CLIText.displayWidth($0) < 80 })
    }

    @Test func codexNotFound() throws {
        let lines = styled(F.settingsState(.report(F.settingsReport(codexFound: false))))
        let row = try #require(lines.line(containing: "not found"))
        #expect(row.plainText == "   Session hooks           not found · not connected")
        #expect(row.role(of: "not found") == .dim)
    }

    @Test func tmuxWithoutTmuxIsDimmedWithItsCaption() throws {
        let lines = styled(F.settingsState(.report(F.settingsReport(tmuxInstalled: false))))
        let plain = lines.map(\.plainText)
        let index = try #require(plain.firstIndex { $0.contains("Run Terminal chats in tmux") })
        #expect(plain[index] == "   Run Terminal chats in tmux                   ● on")
        #expect(plain[index + 1] == "   Needs tmux: brew install tmux")
        #expect(lines[index].role(of: "Run Terminal chats in tmux") == .dim)
        #expect(lines[index].role(of: "● on") == .dim)
        #expect(lines[index + 1].spans.filter { !$0.text.allSatisfy(\.isWhitespace) }.allSatisfy { $0.role == .dim })
        // With tmux there is no caption.
        #expect(!text(F.settingsReport()).contains { $0.contains("Needs tmux") })
    }

    @Test func signedOutIsDimmed() throws {
        let report = F.settingsReport(accounts: [
            AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
            AccountReport(name: "dev", email: nil, summary: "Not connected", note: nil),
        ])
        let lines = styled(F.settingsState(.report(report)))
        let row = try #require(lines.line(containing: "not signed in"))
        #expect(row.plainText == "   dev    not signed in         ● on · Not connected")
        #expect(row.role(of: "not signed in") == .dim)
    }

    @Test func controlCharactersAreRemoved() {
        let report = F.settingsReport(
            helper: HelperReport(state: .unavailable, message: "bad\u{07}bell"),
            accounts: [
                AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
                AccountReport(name: "dev", email: "a\u{1b}[31mb@x", summary: "Limits\u{1b}[0m ✓", note: "alias\u{1b}]0;x\u{07} note"),
            ])
        let lines = text(report)
        #expect(lines.contains("   dev    a[31mb@x                ● on · Limits[0m ✓"))
        #expect(lines.contains { $0.contains("badbell") })
        #expect(lines.contains("   alias]0;x note"))
        #expect(!lines.joined().unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F })
    }

    /// The account's alias note, and connection errors, under their rows.
    @Test func notesAndErrorsAreUnderTheirRows() throws {
        var report = F.settingsReport(accounts: [
            AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
            AccountReport(name: "dev", email: "dev@example.com", summary: "Limits ✓", note: "Uses your existing claude-dev alias."),
        ])
        report.statusLine = ConnectionReport(connected: false, error: "~/.claude/settings.json is not valid JSON.")
        let lines = styled(F.settingsState(.report(report)))
        let plain = lines.map(\.plainText)
        let status = try #require(plain.firstIndex { $0.hasPrefix("   Status line") })
        #expect(plain[status] == "   Status line                         not connected")
        #expect(plain[status + 1] == "   ~/.claude/settings.json is not valid JSON.")
        #expect(lines[status + 1].spans.last?.role == .error)
        let dev = try #require(plain.firstIndex { $0.contains("dev@example.com") })
        #expect(plain[dev + 1] == "   Uses your existing claude-dev alias.")
        #expect(lines[dev + 1].spans.last?.role == .waiting)
    }

    /// A refusal from the app shows under the row it was about.
    @Test func aNoteIsUnderItsRow() throws {
        var state = F.settingsState()
        state.settingsNote = SettingsNote(row: .launchAtLogin, text: "macOS didn't turn it on.")
        let lines = styled(state)
        let index = try #require(lines.firstIndex { $0.plainText.contains("Launch at login") })
        #expect(lines[index + 1].plainText == "   macOS didn't turn it on.")
        #expect(lines[index + 1].spans.last?.role == .error)
    }

    @Test func anUnreachableApp() {
        #expect(text(F.settingsState(.unreachable(AppLinkError.appDidNotStart.message)), width: 120) == [
            " Settings", " Workdeck didn't start on this Mac. Start it there, then try again.", " esc back",
        ])
        let older = text(F.settingsState(.unreachable(AppLinkError.olderApp)), width: 60)
        #expect(older.count > 3)
        #expect(older.allSatisfy { CLIText.displayWidth($0) < 60 })
        #expect(older.last == " esc back")
    }

    /// A short terminal scrolls the rows so the selected one stays in view, with the hint at the bottom.
    @Test func aShortTerminalKeepsTheSelectedRowInView() {
        var state = F.settingsState()
        state.selection = SettingsScreen.selectableRows(F.settingsReport()).firstIndex(of: .codexHooks)!
        let lines = text(state, height: 12)
        #expect(lines.count <= 11)
        #expect(lines.first == " Settings")
        #expect(lines.last == " ↑↓ move · ⏎ change · esc back")
        #expect(lines.contains(" › Session hooks                       not connected"))
        state.selection = 0
        #expect(text(state, height: 12).contains(" › Launch at login                              ● on"))
    }

    @Test func aNarrowTerminalKeepsEveryLineInside() {
        let lines = text(F.settingsState(), width: 40)
        #expect(lines.allSatisfy { CLIText.displayWidth($0) < 40 })
        #expect(lines.contains { $0.contains("● on") })
    }

    /// An account that is off says `off`, dim, and no connection line; one that is on says `on`.
    @Test func eachAccountRowSaysOnOrOff() throws {
        let report = F.settingsReport(accounts: [
            AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
            AccountReport(name: "dev", email: "dev@example.com", summary: "Limits ✓ · Sessions ✓", note: nil, isOn: false),
        ])
        let lines = styled(F.settingsState(.report(report)))
        let main = try #require(lines.line(containing: "me@example.com"))
        let dev = try #require(lines.line(containing: "dev@example.com"))
        #expect(main.plainText == "   main   me@example.com                        ● on")
        #expect(dev.plainText == "   dev    dev@example.com                      ○ off")
        #expect(main.role(of: "● on") == .working)
        #expect(dev.role(of: "○ off") == .dim)
    }
}
