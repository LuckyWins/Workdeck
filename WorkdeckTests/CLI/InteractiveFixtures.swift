import Foundation
@testable import Workdeck

/// Spec §5.1's Home: instances main and work, Codex, three live sessions (one Codex), four chats.
/// `fixedNow` is Monday 12:00 UTC.
enum InteractiveFixtures {
    static let home = URL(filePath: "/Users/test")
    static let instances = [ClaudeInstance.main(home: home), ClaudeInstance.extra(named: "work", home: home)]

    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Thursday 09:00 and the next Monday 08:00.
    static let thursdayNine = fixedNow.addingTimeInterval(2 * 86_400 + 21 * 3600)
    static let mondayEight = fixedNow.addingTimeInterval(6 * 86_400 + 20 * 3600)

    static func session(_ id: String, project: String, status: SessionStatus, since: Date = fixedNow, instance: String? = nil,
                        action: String? = nil, agents: Int = 0, agent: AgentKind = .claudeCode,
                        termProgram: String? = nil) -> ClaudeSession {
        var session = ClaudeSession(id: id, cwd: "/Users/test/Projects/" + project, status: status, since: since, lastEventAt: since)
        session.instance = instance
        session.action = action
        session.agent = agent
        session.termProgram = termProgram
        session.agents = (0..<agents).map { RunningAgent(id: "a\($0)", type: "Explore", startedAt: since) }
        return session
    }

    static func chat(_ id: String, _ title: String?, project: String, owner: String = "main", linkedInto: [String] = [],
                     age: TimeInterval, projectExists: Bool = true, isSplit: Bool = false) -> ChatSummary {
        ChatSummary(
            id: id,
            owner: owner,
            projectDirectoryName: "-Users-test-Projects-" + project,
            cwd: "/Users/test/Projects/" + project,
            title: title,
            modifiedAt: fixedNow.addingTimeInterval(-age),
            size: 1,
            linkedInto: linkedInto,
            projectExists: projectExists,
            isSplit: isSplit
        )
    }

    static let sessions = [
        session("s-workdeck", project: "Workdeck", status: .working, action: "Edit NotesPanel.swift", agents: 2),
        // The Migrate chat's ID: it is open in Terminal.
        session("chat-migrate", project: "api-server", status: .waiting, instance: "work", termProgram: "Apple_Terminal"),
        session("codex-landing", project: "landing", status: .idle, since: fixedNow.addingTimeInterval(-12 * 60), agent: .codex),
    ]

    static let chats = [
        chat("chat-fix", "Fix due date colors", project: "Workdeck", age: 120),
        chat("chat-release", "Release 1.4 checklist", project: "Workdeck", owner: "work", age: 3600),
        chat("chat-migrate", "Migrate auth tokens", project: "api-server", linkedInto: ["work"], age: 86_400),
        chat("chat-landing", "Landing hero copy", project: "site", age: 3 * 86_400),
    ]

    static func limits(mainFiveHour: Double = 62, workFiveHour: Double = 12) -> [CLILimitsBlock] {
        [
            CLILimitsBlock(name: "main", age: 120, windows: [
                window(.fiveHour, mainFiveHour, resetsIn: 80 * 60),
                UsageWindow(kind: .sevenDay, usedPercent: 41, resetsAt: thursdayNine),
            ]),
            CLILimitsBlock(name: "work", age: 60, windows: [
                window(.fiveHour, workFiveHour, resetsIn: 185 * 60),
                window(.sevenDay, 8, resetsIn: 3 * 86_400),
            ]),
            CLILimitsBlock(name: CLILimits.codexName, age: 300, windows: [
                UsageWindow(kind: .sevenDay, usedPercent: 15, resetsAt: mondayEight),
            ], kinds: [.sevenDay]),
        ]
    }

    static func data(sessions: [ClaudeSession] = InteractiveFixtures.sessions, chats: [ChatSummary] = InteractiveFixtures.chats,
                     limits: [CLILimitsBlock] = InteractiveFixtures.limits()) -> InteractiveData {
        InteractiveData(macName: "mac-mini", home: home, instances: instances, chats: chats, sessions: sessions, limits: limits,
                        tmux: URL(filePath: "/opt/homebrew/bin/tmux"))
    }

    /// Spec §5.1's `/settings`: launch at login on, 20 %, the helper approved, both Claude Code connections, fetch
    /// usage off, tmux chats on, main and dev signed in, Codex found and its hooks not connected.
    static func settingsReport(launchAtLogin: Bool = true, helper: HelperReport = HelperReport(state: .approved, message: nil),
                               fetchUsage: Bool = false, tmuxChats: Bool = true, tmuxInstalled: Bool = true,
                               accounts: [AccountReport]? = nil, codexFound: Bool = true) -> SettingsReport {
        SettingsReport(
            launchAtLogin: launchAtLogin,
            batteryFloor: 20,
            helper: helper,
            statusLine: ConnectionReport(connected: true, error: nil),
            claudeHooks: ConnectionReport(connected: true, error: nil),
            fetchUsage: fetchUsage,
            tmuxChats: tmuxChats,
            tmuxInstalled: tmuxInstalled,
            accounts: accounts ?? [
                AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
                AccountReport(name: "dev", email: "dev@example.com", summary: "Limits ✓ · Sessions ✓", note: nil),
            ],
            codexFound: codexFound,
            codexHooks: ConnectionReport(connected: false, error: nil),
            version: "1.8.0",
            build: 141
        )
    }

    /// `/settings` over Home with `settings` answered.
    static func settingsState(_ settings: SettingsLoad? = .report(settingsReport())) -> InteractiveState {
        var state = InteractiveFixtures.state()
        _ = InteractiveModel.runCommand("settings", &state)
        state.data.settings = settings
        return state
    }

    /// Home on the newest chat, the working spinner on `✻`.
    static func state(_ data: InteractiveData = InteractiveFixtures.data()) -> InteractiveState {
        var state = InteractiveModel.initialState(data)
        state.spinnerFrame = 4
        return state
    }

    static func home(_ state: InteractiveState = InteractiveFixtures.state(), width: Int = 80, height: Int = 40) -> [StyledLine] {
        HomeScreen.lines(state, width: width, height: height, now: fixedNow, calendar: utc)
    }
}

extension Array where Element == StyledLine {
    /// The first line whose text contains `text`.
    func line(containing text: String) -> StyledLine? {
        first { $0.plainText.contains(text) }
    }
}

extension StyledLine {
    /// The role of the first span whose text is exactly `text`.
    func role(of text: String) -> StyleRole? {
        spans.first { $0.text == text }?.role
    }
}
