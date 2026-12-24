import Foundation
import Testing
@testable import Workdeck

private func session(_ id: String, _ status: SessionStatus, agents: [RunningAgent] = []) -> ClaudeSession {
    ClaudeSession(id: id, cwd: "/p/\(id)", status: status, since: fixedNow, agents: agents, lastEventAt: fixedNow)
}

private func agent(_ id: String, startedSecondsAgo: TimeInterval, description: String? = nil) -> RunningAgent {
    RunningAgent(id: id, type: "Explore", description: description, startedAt: fixedNow.addingTimeInterval(-startedSecondsAgo))
}

struct SessionsPresentationTests {
    @Test func noSessions() {
        let state = SessionsPresentation.viewState(sessions: [], now: fixedNow)
        #expect(state == SessionsViewState(now: fixedNow))
        #expect(state.level == .none)
    }

    @Test func rowsCarryTheirTitles() {
        let state = SessionsPresentation.viewState(sessions: [session("a", .working), session("b", .idle)], now: fixedNow, titles: ["a": "Fix flash"])
        #expect(state.rows.map(\.title) == ["Fix flash", nil])
    }

    private func inProject(_ id: String, _ project: String, _ status: SessionStatus) -> ClaudeSession {
        ClaudeSession(id: id, cwd: "/work/\(project)", status: status, since: fixedNow, agents: [], lastEventAt: fixedNow)
    }

    @Test func groupsFollowTheirFirstChat() {
        let sessions = [inProject("a", "api-server", .waiting), inProject("b", "orbit-app", .working), inProject("c", "orbit-app", .idle)]
        let state = SessionsPresentation.viewState(sessions: sessions, now: fixedNow)
        #expect(state.groups.map(\.id) == ["api-server", "orbit-app"])
        #expect(state.groups[1].rows.map(\.id) == ["b", "c"])
    }

    @Test func onlyTheShownChatsAreGrouped() {
        let sessions = ["a", "b", "c", "d", "e"].map { inProject($0, "p\($0)", .working) }
        let state = SessionsPresentation.viewState(sessions: sessions, now: fixedNow)
        #expect(state.groups.flatMap(\.rows).count == 3)
        #expect(state.hiddenSessionCount == 2)
    }

    @Test func twoProjectsWithOneNameShareAGroup() {
        let a = ClaudeSession(id: "a", cwd: "/one/orbit-app", status: .working, since: fixedNow, agents: [], lastEventAt: fixedNow)
        let b = ClaudeSession(id: "b", cwd: "/two/orbit-app", status: .working, since: fixedNow, agents: [], lastEventAt: fixedNow)
        let state = SessionsPresentation.viewState(sessions: [a, b], now: fixedNow)
        #expect(state.groups.count == 1)
        #expect(state.groups[0].rows.count == 2)
    }

    @Test func aGroupKeepsTitlesOutOfItsDescriptionAndMirror() {
        let state = SessionsPresentation.viewState(sessions: [inProject("a", "orbit-app", .working)], now: fixedNow, titles: ["a": "Secret plan"])
        let group = state.groups[0]
        #expect(group.rows[0].title == "Secret plan")
        var dumped = ""
        dump(group, to: &dumped)
        for text in [String(describing: group), String(reflecting: group), "\(group)", dumped] {
            #expect(!text.contains("Secret"))
        }
    }

    // MARK: Other Macs (other Macs spec §9)

    private static let mini = MacNames(name: "mini", fullName: "Mac mini — sam.rivers")

    private func there(_ id: String, _ status: SessionStatus, on mac: MacID = .mini, project: String = "api-server", at offset: TimeInterval = 0) -> ClaudeSession {
        ClaudeSession(id: "\(mac.text)/\(id)", cwd: "/\(project)", status: status, since: fixedNow, lastEventAt: fixedNow + offset)
    }

    private func state(_ here: [ClaudeSession], _ there: ClaudeSession...) -> SessionsViewState {
        let others = OtherMacsPart(sessions: there, titles: ["\(MacID.mini.text)/a": "Fix login"], names: [.mini: Self.mini, .studio: MacNames(name: "Studio", fullName: "Studio")])
        return SessionsPresentation.viewState(sessions: here, now: fixedNow, titles: ["a": "Fix flash"], others: others)
    }

    private func names(_ state: SessionsViewState) -> [String] {
        state.rows.map { MacChatID.split($0.id)?.name ?? $0.id }
    }

    @Test func threeHereAndThreeThere() {
        let here = ["a", "b", "c", "d"].map { session($0, .working) }
        let shown = state(here, there("a", .idle), there("t2", .working), there("t3", .idle), there("t4", .idle), there("t5", .idle))
        #expect(names(shown).prefix(3) == ["a", "b", "c"] && shown.rows.count == 6)
        #expect(shown.rows.map { $0.mac != nil } == [false, false, false, true, true, true])
        #expect(shown.hiddenSessionCount == 3 && shown.totalCount == 9 && shown.activeCount == 5)
        #expect(shown.rows.filter(\.isFocused).map(\.id) == ["a"])
        // Three there show with one here too: neither takes the other's places.
        #expect(state([session("a", .idle)], there("a", .idle), there("t2", .idle), there("t3", .idle)).hiddenSessionCount == 0)
        #expect(state([], there("a", .waiting)).rows.first?.title == "Fix login")
    }

    /// Then the latest, whatever they do.
    @Test func whoNeedsYouComesFirst() {
        let shown = state([session("a", .idle)], there("old", .working, at: 1), there("late", .idle, at: 9), there("wait", .waiting, on: .studio), there("mid", .working, at: 5))
        #expect(names(shown) == ["a", "wait", "late", "mid"] && shown.level == .waiting && shown.hiddenSessionCount == 1)
    }

    @MainActor @Test func oneProjectOnTwoMacsIsTwoGroups() throws {
        let shown = state([inProject("a", "api-server", .working)], there("a", .working, at: 3), there("a", .working, on: .studio, at: 2), there("t2", .idle, at: 1))
        #expect(shown.groups.map(\.project) == ["api-server", "api-server", "api-server"])
        #expect(shown.parts.map(\.mac) == [nil, "mini", "Studio"] && shown.parts.flatMap(\.groups) == shown.groups)
        #expect(shown.groups.map(\.rows.count) == [1, 2, 1] && Set(shown.groups.map(\.id)).count == 3)
        let header = SessionsList.groupHeader(try #require(shown.groups.dropFirst().first))
        #expect(header.title == "api-server" && header.count == "2")
    }

    /// This Mac's first, whatever another waits for; a Mac's chats are counted whether they show or not.
    @Test func aPartForEachMac() throws {
        let shown = state(
            [session("a", .working), session("b", .idle), session("c", .idle), session("d", .idle)],
            there("s", .waiting, on: .studio, at: 9), there("a", .working, at: 8), there("t2", .idle, project: "landing", at: 7),
            there("t3", .idle, at: 6), there("t4", .idle, at: 5))
        #expect(shown.parts.map(\.mac) == [nil, "Studio", "mini"] && shown.parts.map(\.id) == [nil, .studio, .mini])
        #expect(shown.parts.map(\.count) == [4, 1, 4])
        let mini = try #require(shown.parts.last)
        #expect(mini.macFullName == "Mac mini — sam.rivers" && mini.groups.map(\.project) == ["api-server", "landing"])
        #expect(shown.parts[0].groups.flatMap(\.rows).map(\.id) == ["a", "b", "c"])

        // None here: no line for this Mac.
        #expect(state([], there("a", .idle)).parts.map(\.mac) == ["mini"])
    }

    @Test func withoutOtherMacsThereIsOnePart() {
        let shown = state([session("a", .working), session("b", .idle)])
        #expect(shown.parts == [SessionMacPart(count: 2, groups: shown.groups)] && shown.macCounts.isEmpty)
        #expect(state([]).parts.isEmpty)
    }

    @Test func noMacsNameInADescription() {
        let shown = state([], there("a", .working))
        var dumped = ""
        dump(shown, to: &dumped)
        dump(shown.groups, to: &dumped)
        dump(shown.parts, to: &dumped)
        dump(OtherMacsPart(sessions: [], titles: ["x": "Fix login"], names: [.mini: Self.mini]), to: &dumped)
        for text in ["\(shown)", "\(shown.groups)", "\(shown.parts)", dumped] { #expect(!text.contains("Mac mini") && !text.contains("sam.rivers") && !text.contains("Fix login")) }
    }

    @Test func levelFollowsTheMostUrgentSession() {
        #expect(SessionsPresentation.viewState(sessions: [session("a", .idle)], now: fixedNow).level == .idle)
        #expect(SessionsPresentation.viewState(sessions: [session("a", .working), session("b", .idle)], now: fixedNow).level == .working)
        #expect(SessionsPresentation.viewState(sessions: [session("a", .waiting), session("b", .working)], now: fixedNow).level == .waiting)
    }

    @Test func showsAtMostThreeSessions() {
        let sessions = ["a", "b", "c", "d", "e"].map { session($0, .working) } + [session("w", .waiting)]
        let state = SessionsPresentation.viewState(sessions: sessions, now: fixedNow)
        #expect(state.rows.map(\.id) == ["a", "b", "c"])
        #expect(state.hiddenSessionCount == 3)
        #expect(state.totalCount == 6)
        #expect(state.waitingCount == 1)
    }

    @Test func showsAtMostTwoAgentsLongestRunningFirst() throws {
        let agents = [
            agent("new", startedSecondsAgo: 10),
            agent("old", startedSecondsAgo: 300, description: "Find NotchPresenter usages"),
            agent("mid", startedSecondsAgo: 60),
        ]
        let row = try #require(SessionsPresentation.viewState(sessions: [session("a", .working, agents: agents)], now: fixedNow).rows.first)
        #expect(row.agents.map(\.id) == ["old", "mid"])
        #expect(row.agents.map(\.title) == ["Explore · Find NotchPresenter usages", "Explore"])
        #expect(row.hiddenAgentCount == 1)
        #expect(row.projectName == "a")
    }

    @Test func countsEveryRunningAgent() {
        let busy = session("a", .working, agents: [agent("1", startedSecondsAgo: 1), agent("2", startedSecondsAgo: 2), agent("3", startedSecondsAgo: 3)])
        let sessions = [busy, session("b", .working, agents: [agent("4", startedSecondsAgo: 1)]), session("c", .idle), session("d", .idle, agents: [agent("5", startedSecondsAgo: 1)])]
        let state = SessionsPresentation.viewState(sessions: sessions, now: fixedNow)
        #expect(state.agentCount == 5)
        #expect(SessionsPresentation.viewState(sessions: [], now: fixedNow).agentCount == 0)
    }

    @Test func compactingCountsAsWorking() {
        #expect(SessionsPresentation.viewState(sessions: [session("a", .compacting), session("b", .idle)], now: fixedNow).level == .working)
    }

    @Test func rowsCarryActions() throws {
        var main = session("a", .working, agents: [RunningAgent(id: "x", type: "Explore", description: "Find", startedAt: fixedNow, action: "Read y.swift")])
        main.action = "Bash ls"
        let row = try #require(SessionsPresentation.viewState(sessions: [main], now: fixedNow).rows.first)
        #expect(row.action == "Bash ls")
        #expect(row.agents.first?.action == "Read y.swift")
        #expect(row.agents.first?.description == "Find")
    }

    @Test func countsOnlyActiveSessions() {
        let state = SessionsPresentation.viewState(
            sessions: [session("a", .working), session("b", .idle), session("c", .waiting), session("d", .compacting), session("e", .idle)],
            now: fixedNow
        )
        #expect(state.activeCount == 3)
        #expect(state.totalCount == 5)
        #expect(SessionsPresentation.viewState(sessions: [session("a", .idle)], now: fixedNow).activeCount == 0)
    }

    @Test func agentRowsCarryModelBackgroundAndSteps() throws {
        var resolved = RunningAgent(id: "x", type: "general-purpose", startedAt: fixedNow)
        resolved.model = "opus"
        resolved.modelID = "claude-opus-5-5"
        resolved.isBackground = true
        resolved.steps = 87
        var alias = RunningAgent(id: "y", type: "Explore", startedAt: fixedNow.addingTimeInterval(1))
        alias.model = "haiku"
        let row = try #require(SessionsPresentation.viewState(sessions: [session("a", .working, agents: [resolved, alias])], now: fixedNow).rows.first)
        #expect(row.agents.map(\.model) == ["Opus 5.5", "Haiku"])
        #expect(row.agents.map(\.isBackground) == [true, false])
        #expect(row.agents.map(\.steps) == [87, 0])
    }

    @Test func agentLinesNameTheTaskAndHideBuiltInTypes() throws {
        let research = RunningAgent(id: "a", type: "general-purpose", description: "Authorize.Net refund research", startedAt: fixedNow, action: "Bash cd /x")
        let review = RunningAgent(id: "b", type: "code-reviewer", description: "Review auth module", startedAt: fixedNow.addingTimeInterval(1))
        let unnamed = RunningAgent(id: "c", type: "code-reviewer", startedAt: fixedNow.addingTimeInterval(2))
        let rows = SessionsPresentation.viewState(sessions: [session("s", .working, agents: [research, review, unnamed])], now: fixedNow).rows
        let agents = try #require(rows.first?.agents)
        #expect(agents[0].name == "Authorize.Net refund research")
        #expect(agents[0].customType == nil)
        #expect(agents[0].detail == "Bash cd /x")
        #expect(agents[1].name == "Review auth module")
        #expect(agents[1].customType == "code-reviewer")
        #expect(agents[1].detail == "starting…")
        #expect(SessionsPresentation.builtInAgentTypes == ["general-purpose", "Explore", "Plan", "Agent"])
    }

    @Test func anAgentWithoutADescriptionIsNamedByItsType() throws {
        let unnamed = RunningAgent(id: "c", type: "code-reviewer", startedAt: fixedNow)
        let agent = try #require(SessionsPresentation.viewState(sessions: [session("s", .working, agents: [unnamed])], now: fixedNow).rows.first?.agents.first)
        #expect(agent.name == "code-reviewer")
        #expect(agent.customType == nil)
    }

    @Test func focusIsTheFirstWorkingSessionWhateverActedLast() {
        // Display order: waiting first, then working sessions with the most recent start first.
        var first = session("a", .working)
        first.steps = [SessionStep(toolUseID: "t1", action: "Read x.swift", at: fixedNow)]
        var second = session("b", .working)
        second.steps = [SessionStep(toolUseID: "t2", action: "Bash ls", at: fixedNow.addingTimeInterval(5))]
        let state = SessionsPresentation.viewState(sessions: [session("w", .waiting), first, second], now: fixedNow)
        #expect(state.rows.map(\.isFocused) == [false, true, false])
        #expect(state.rows.map { $0.steps.map(\.action) } == [[], ["Read x.swift"], []])
    }

    @Test func compactingCanBeFocusedIdleAndWaitingCannot() {
        #expect(SessionsPresentation.viewState(sessions: [session("a", .compacting)], now: fixedNow).rows.map(\.isFocused) == [true])
        #expect(SessionsPresentation.viewState(sessions: [session("w", .waiting), session("i", .idle)], now: fixedNow).rows.map(\.isFocused) == [false, false])
    }

    @Test func tickerStepsAgeFromTheCurrentOne() throws {
        var main = session("a", .working)
        main.steps = [
            SessionStep(toolUseID: "t1", action: "Read x.swift", at: fixedNow),
            SessionStep(toolUseID: "t2", action: "Edit x.swift", lines: LineCounts(added: 6, removed: 2), at: fixedNow.addingTimeInterval(1)),
            SessionStep(toolUseID: nil, action: "Bash ls", at: fixedNow.addingTimeInterval(2)),
        ]
        let steps = try #require(SessionsPresentation.viewState(sessions: [main], now: fixedNow).rows.first?.steps)
        #expect(steps.map(\.age) == [2, 1, 0])
        // Earlier steps share the faintest shade, so they never match an agent's current action.
        #expect(steps.map(SessionsText.stepMark) == ["✓", "✓", "▸"])
        #expect(steps.map(\.lines) == [nil, LineCounts(added: 6, removed: 2), nil])
        #expect(steps.map(\.id) == ["t1", "t2", "\(fixedNow.addingTimeInterval(2).timeIntervalSince1970) Bash ls"])
    }

    @Test func agentLaunchesStayOutOfTheTickerAndMarkNoStepCurrent() throws {
        // The agent card shows the launched agent; a "▸ Agent" line would only repeat it.
        var main = session("a", .working)
        main.steps = [
            SessionStep(toolUseID: "t1", action: "Read x.swift", at: fixedNow),
            SessionStep(toolUseID: "t2", action: "Bash ls", at: fixedNow.addingTimeInterval(1)),
            SessionStep(toolUseID: "t3", action: "Agent Explore", at: fixedNow.addingTimeInterval(2)),
        ]
        let waiting = try #require(SessionsPresentation.viewState(sessions: [main], now: fixedNow).rows.first?.steps)
        #expect(waiting.map(\.action) == ["Read x.swift", "Bash ls"])
        #expect(waiting.allSatisfy { $0.age > 0 && SessionsText.stepMark($0) == "✓" })
        // The main agent goes on (e.g. after a background agent): its new step is current again.
        main.steps = [
            SessionStep(toolUseID: "t2", action: "Bash ls", at: fixedNow.addingTimeInterval(1)),
            SessionStep(toolUseID: "t3", action: "Task", at: fixedNow.addingTimeInterval(2)),
            SessionStep(toolUseID: "t4", action: "TaskOutput", at: fixedNow.addingTimeInterval(3)),
        ]
        let goingOn = try #require(SessionsPresentation.viewState(sessions: [main], now: fixedNow).rows.first?.steps)
        #expect(goingOn.map(\.action) == ["Bash ls", "TaskOutput"])
        #expect(goingOn.map(\.age) == [1, 0])
    }

    @Test func aCommandDescribedLikeAnAgentLaunchStaysInTheTicker() throws {
        // A Bash step's action is Claude's description, which may begin with "Agent" or "Task".
        var main = session("a", .working)
        main.steps = [
            SessionStep(toolUseID: "t1", action: "Task list cleanup", at: fixedNow, tool: "Bash"),
            SessionStep(toolUseID: "t2", action: "Agent Explore", at: fixedNow.addingTimeInterval(1), tool: "Agent"),
        ]
        let steps = try #require(SessionsPresentation.viewState(sessions: [main], now: fixedNow).rows.first?.steps)
        #expect(steps.map(\.action) == ["Task list cleanup"])
    }

    @Test func rowsAndAgentsCarryTheirActionCounts() throws {
        var agentWithEdit = RunningAgent(id: "x", type: "Explore", startedAt: fixedNow, action: "Edit y.swift")
        agentWithEdit.actionLines = LineCounts(added: 12, removed: 3)
        var main = session("a", .working, agents: [agentWithEdit])
        main.action = "Edit a.swift"
        main.steps = [SessionStep(toolUseID: "t1", action: "Edit a.swift", lines: LineCounts(added: 3, removed: 1), at: fixedNow)]
        let row = try #require(SessionsPresentation.viewState(sessions: [main], now: fixedNow).rows.first)
        #expect(row.actionLines == LineCounts(added: 3, removed: 1))
        #expect(row.agents.first?.actionLines == LineCounts(added: 12, removed: 3))
        // After a Stop the action is gone, and its counts with it.
        main.action = nil
        #expect(SessionsPresentation.viewState(sessions: [main], now: fixedNow).rows.first?.actionLines == nil)
    }

    @Test func theTurnLineFollowsTheStatusAndHidesWithoutEdits() {
        func turnRow(_ status: SessionStatus, edits: Int) -> TurnRow? {
            var main = session("a", status)
            main.turn = TurnEdits(startedAt: fixedNow, edits: edits, added: 84, removed: 21, files: ["a.swift", "b.swift"])
            return SessionsPresentation.viewState(sessions: [main], now: fixedNow).rows.first?.turn
        }
        let lines = LineCounts(added: 84, removed: 21)
        #expect(turnRow(.working, edits: 3) == TurnRow(isFinished: false, fileCount: 2, lines: lines))
        #expect(turnRow(.waiting, edits: 3) == TurnRow(isFinished: false, fileCount: 2, lines: lines))
        #expect(turnRow(.compacting, edits: 3) == TurnRow(isFinished: false, fileCount: 2, lines: lines))
        #expect(turnRow(.idle, edits: 3) == TurnRow(isFinished: true, fileCount: 2, lines: lines))
        #expect(turnRow(.working, edits: 0) == nil)
    }
}

struct SessionsTextTests {
    @Test func statusTexts() {
        #expect(SessionsText.statusText(.working) == "working")
        #expect(SessionsText.statusText(.waiting) == "waiting for you")
        #expect(SessionsText.statusText(.idle) == "idle")
        #expect(SessionsText.statusText(.compacting) == "compacting")
    }

    @Test(arguments: [(-5.0, "<1m"), (30.0, "<1m"), (720.0, "12m"), (3900.0, "1h 5m"), (10800.0, "3h")])
    func durations(seconds: TimeInterval, expected: String) {
        #expect(SessionsText.duration(from: fixedNow, to: fixedNow.addingTimeInterval(seconds)) == expected)
    }

    @Test func summaries() {
        #expect(SessionsText.summary(SessionsViewState()) == "no sessions")
        #expect(SessionsText.summary(SessionsViewState(totalCount: 1)) == "1 session")
        #expect(SessionsText.summary(SessionsViewState(totalCount: 3, waitingCount: 1)) == "3 sessions, 1 waiting")
    }

    @Test func moreTexts() {
        #expect(SessionsText.moreSessions(2) == "+2 more")
        #expect(SessionsText.moreAgents(1) == "+1 agent")
        #expect(SessionsText.moreAgents(3) == "+3 agents")
        #expect(SessionsText.steps(1) == "1 step")
        #expect(SessionsText.steps(87) == "87 steps")
    }

    @Test func lineCountsLeaveOutZeroParts() {
        #expect(SessionsText.added(LineCounts(added: 12, removed: 3)) == "+12")
        #expect(SessionsText.removed(LineCounts(added: 12, removed: 3)) == "\u{2212}3")
        #expect(SessionsText.added(LineCounts(added: 0, removed: 3)) == nil)
        #expect(SessionsText.removed(LineCounts(added: 4, removed: 0)) == nil)
    }

    @Test func turnTexts() {
        let lines = LineCounts(added: 1, removed: 0)
        #expect(SessionsText.turn(TurnRow(isFinished: false, fileCount: 5, lines: lines)) == "this turn · 5 files")
        #expect(SessionsText.turn(TurnRow(isFinished: true, fileCount: 1, lines: lines)) == "last turn · 1 file")
        #expect(SessionsText.turn(TurnRow(isFinished: false, fileCount: 0, lines: lines)) == "this turn")
    }

    @Test func codexAgentsReadLikeClaudes() throws {
        var codex = session("c", .working, agents: [
            RunningAgent(id: "a1", type: "default", description: "swift_file_inventory", startedAt: fixedNow),
            RunningAgent(id: "a2", type: "default", startedAt: fixedNow.addingTimeInterval(1)),
        ])
        codex.agent = .codex
        let agents = try #require(SessionsPresentation.viewState(sessions: [codex], now: fixedNow).rows.first?.agents)
        #expect(agents.map(\.name) == ["Swift file inventory", "Agent"])
        #expect(agents.map(\.customType) == [nil, nil])
    }

    @Test func claudeAgentNamesStayAsTheyAre() throws {
        let claude = session("a", .working, agents: [RunningAgent(id: "a1", type: "default", description: "keep_this_name", startedAt: fixedNow)])
        let agents = try #require(SessionsPresentation.viewState(sessions: [claude], now: fixedNow).rows.first?.agents)
        #expect(agents.first?.name == "keep_this_name")
        #expect(agents.first?.customType == "default")
    }

    @Test(arguments: [("swift_file_inventory", "Swift file inventory"), ("money_c1_review", "Money c1 review"), ("Already fine", "Already fine"), ("_", "_")])
    func readableTaskNames(raw: String, expected: String) {
        #expect(SessionsPresentation.readableTaskName(raw) == expected)
    }
}
