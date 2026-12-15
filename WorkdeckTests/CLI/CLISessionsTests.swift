import Foundation
import Testing
@testable import Workdeck

struct CLISessionsTests {
    private func session(_ id: String, cwd: String, status: SessionStatus, since: Date = fixedNow, instance: String? = nil,
                         action: String? = nil, agents: Int = 0, agent: AgentKind = .claudeCode) -> ClaudeSession {
        var session = ClaudeSession(id: id, cwd: cwd, status: status, since: since, lastEventAt: since)
        session.instance = instance
        session.action = action
        session.agent = agent
        session.agents = (0..<agents).map { RunningAgent(id: "a\($0)", type: "Explore", startedAt: since) }
        return session
    }

    @Test func linesShowStatusProjectAccountAndAgents() {
        let lines = CLISessions.lines([
            session("a", cwd: "/p/Workdeck", status: .working, action: "Edit NotesPanel.swift", agents: 2),
            session("b", cwd: "/p/api-server", status: .waiting, instance: "work"),
            session("c", cwd: "/p/landing", status: .idle, since: fixedNow.addingTimeInterval(-12 * 60), agent: .codex),
        ], now: fixedNow)
        #expect(lines == [
            "✻ Workdeck      main   working · Edit NotesPanel.swift  ✦2",
            "◐ api-server    work   waiting for you",
            "· landing       codex  idle · 12m",
        ])
    }

    @Test func longProjectNamesKeepTheAccountColumnAligned() {
        let lines = CLISessions.lines([
            session("a", cwd: "/p/a-very-long-project-name", status: .waiting, instance: "work"),
            session("b", cwd: "/p/short", status: .waiting, instance: "work"),
        ], now: fixedNow)
        let columns = lines.map { $0.range(of: "work")!.lowerBound.utf16Offset(in: $0) }
        #expect(columns[0] == columns[1])
    }

    @Test func noSessionsPrintsEmptyLine() {
        #expect(CLISessions.lines([], now: fixedNow) == ["No live sessions."])
    }

    @Test @MainActor func missingSessionsFolderIsNotCreated() async {
        let environment = CLIEnvironment.test()
        let result = await CLIRunner.run(["sessions"], environment: environment)
        #expect(result.out == "No live sessions.\n")
        #expect(!FileManager.default.fileExists(atPath: environment.sessionsDirectory.path))
        #expect(!FileManager.default.fileExists(atPath: environment.codexSessionsDirectory.path))
    }

    @Test @MainActor func liveListsAWaitingCodexSessionBeforeAWorkingClaudeOne() {
        let environment = CLIEnvironment.test()
        let liveness = environment.liveness as! FakeLiveness
        liveness.startTimes[21] = fixedNow.addingTimeInterval(-3600)
        liveness.startTimes[22] = fixedNow.addingTimeInterval(-3600)
        // Claude's file is read first, but a session waiting for you comes before a working one.
        for event in [hookEvent(.sessionStart, at: -60, session: "claude-work") { $0.pid = 21; $0.cwd = "/p/a" },
                      hookEvent(.userPromptSubmit, at: -30, session: "claude-work") { $0.pid = 21; $0.cwd = "/p/a" }] {
            writeSessionEvent(event, to: environment.sessionsDirectory)
        }
        for event in [hookEvent(.sessionStart, at: -60, session: "codex-wait") { $0.pid = 22; $0.cwd = "/p/b" },
                      hookEvent(.permissionRequest, at: -20, session: "codex-wait") { $0.pid = 22; $0.cwd = "/p/b" }] {
            writeSessionEvent(event, to: environment.codexSessionsDirectory)
        }
        #expect(CLISessions.live(in: environment).map(\.id) == ["codex-wait", "claude-work"])
    }

    @Test @MainActor func liveReadsBothAgentsWithoutDeletingFiles() {
        let environment = CLIEnvironment.test()
        let liveness = environment.liveness as! FakeLiveness
        func start(_ id: String, pid: Int32, in directory: URL, alive: Bool) {
            writeSessionEvent(hookEvent(.sessionStart, at: -60, session: id) { $0.pid = pid; $0.cwd = "/p/\(id)" }, to: directory)
            if alive { liveness.startTimes[pid] = fixedNow.addingTimeInterval(-3600) }
        }
        start("claude-live", pid: 11, in: environment.sessionsDirectory, alive: true)
        start("claude-dead", pid: 12, in: environment.sessionsDirectory, alive: false)
        start("codex-live", pid: 13, in: environment.codexSessionsDirectory, alive: true)

        let sessions = CLISessions.live(in: environment)
        #expect(Set(sessions.map(\.id)) == ["claude-live", "codex-live"])
        #expect(sessions.first { $0.id == "codex-live" }?.agent == .codex)
        #expect(FileManager.default.fileExists(atPath: HookEventFile.url(for: "claude-dead", in: environment.sessionsDirectory).path))
    }
}
