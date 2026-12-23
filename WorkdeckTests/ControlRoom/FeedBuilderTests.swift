import Foundation
import Testing
@testable import Workdeck

struct FeedBuilderTests {
    private let chat = FeedChat(sessionID: "s1", agent: .claudeCode, project: "Workdeck", account: "work")
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    /// fixedNow plus seconds, so every test shares one timeline.
    private func event(_ name: HookEventName, _ seconds: TimeInterval, _ configure: (inout HookEvent) -> Void = { _ in }) -> HookEvent {
        hookEvent(name, at: seconds, configure: configure)
    }
    private func step(_ seconds: TimeInterval, _ action: String) -> HookEvent {
        event(.preToolUse, seconds) { $0.action = action }
    }
    private func build(_ events: [HookEvent], live: Set<String> = ["s1"], limits: [(Date, String)] = [], filter: FeedFilter = FeedFilter(chat: "s1", needsYouOnly: false), now: Date? = nil) -> [FeedItem] {
        FeedBuilder.items(events: ["s1": events], chats: ["s1": chat], live: live, limits: limits, filter: filter, now: now ?? fixedNow.addingTimeInterval(3600), calendar: calendar)
    }
    private let everyone = FeedFilter(chat: nil, needsYouOnly: false)
    private func withoutDays(_ items: [FeedItem]) -> [FeedItem] {
        items.filter { if case .day = $0 { false } else { true } }
    }

    @Test func stepsKeepTheirOwnTimes() {
        let items = withoutDays(build([event(.userPromptSubmit, 0), step(1, "A"), step(2, "B"), step(3, "C"), event(.stop, 4)]))
        #expect(stepLists(items).first?.map(\.at) == [1, 2, 3].map { fixedNow.addingTimeInterval($0) })
    }

    @Test func everyoneLeavesChatOnlyRowsOut() {
        let events = [
            event(.userPromptSubmit, 0), step(1, "A"), event(.preCompact, 2), step(3, "B"), event(.stop, 4),
        ]
        let all = withoutDays(build(events, live: [], filter: everyone))
        #expect(stepLists(all).isEmpty)
        #expect(!all.contains(.system(chat, .compacting, at: fixedNow.addingTimeInterval(2))))
        #expect(!all.contains(.system(chat, .ended, at: fixedNow.addingTimeInterval(4))))
        #expect(all.contains { if case .you = $0 { true } else { false } })
        #expect(all.contains { if case .words = $0 { true } else { false } })
        #expect(all.contains(.system(chat, .finished(duration: 4), at: fixedNow.addingTimeInterval(4))))
        let own = withoutDays(build(events, live: []))
        #expect(stepLists(own).count == 2)
        #expect(own.contains(.system(chat, .compacting, at: fixedNow.addingTimeInterval(2))))
        #expect(own.contains(.system(chat, .ended, at: fixedNow.addingTimeInterval(4))))
    }

    /// A chat at its plan limit says so at the end of its own feed, wherever its last event lies: what it says is about
    /// now. Everyone has the limits' own rows, and "Needs you" lists requests only.
    @Test func aChatsReachedLimitIsItsFeedsLastRow() throws {
        let limit = ChatLimit(account: "main", window: .fiveHour, resetsAt: fixedNow.addingTimeInterval(4800), stoppedMidTask: true)
        let events = [event(.userPromptSubmit, 0), step(1, "A"), event(.stopFailure, 60)]
        func items(_ limit: ChatLimit, at seconds: TimeInterval, filter: FeedFilter = FeedFilter(chat: "s1", needsYouOnly: false), events: [HookEvent]) -> [FeedItem] {
            FeedBuilder.items(
                events: ["s1": events], chats: ["s1": chat], live: ["s1"], limits: [(fixedNow, "5-hour limit at 100% · main")],
                reached: (limit, at: fixedNow.addingTimeInterval(seconds)), filter: filter, now: fixedNow.addingTimeInterval(3600), calendar: calendar
            )
        }
        #expect(items(limit, at: 90, events: events).last == .system(chat, .reached(limit), at: fixedNow.addingTimeInterval(90)))
        #expect(items(limit, at: 30, events: events).last == .system(chat, .reached(limit), at: fixedNow.addingTimeInterval(60)))
        // With no event in the days shown it is under its day all the same.
        #expect(items(limit, at: 30, events: []) == [.day(calendar.startOfDay(for: fixedNow)), .system(chat, .reached(limit), at: fixedNow.addingTimeInterval(30))])
        for filter in [everyone, FeedFilter(chat: "s1", needsYouOnly: true), FeedFilter(chat: "other", needsYouOnly: false)] {
            #expect(!items(limit, at: 90, filter: filter, events: events).contains { if case .system(_, .reached, _) = $0 { true } else { false } })
        }
        // The same row while what it says is refined, so it does not rise in again.
        var later = limit
        later.resetsAt = fixedNow.addingTimeInterval(4860)
        #expect(items(limit, at: 90, events: events).last?.id == items(later, at: 95, events: events).last?.id)
        let row = ControlRoomEventRow.system(.reached(limit), at: fixedNow, place: nil, calendar: calendar)
        #expect(row.lead == "main reached its 5-hour limit" && row.tint == .orange)
    }

    @Test func everyoneKeepsInterruptedAndFailed() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0), step(1, "A"), event(.interrupt, 2),
            event(.userPromptSubmit, 3), event(.stopFailure, 4),
        ], filter: everyone))
        #expect(items.contains(.system(chat, .interrupted, at: fixedNow.addingTimeInterval(2))))
        #expect(items.contains(.system(chat, .failed, at: fixedNow.addingTimeInterval(4))))
        #expect(stepLists(items).isEmpty)
    }

    @Test func aTurnBecomesYouStepsAndWords() {
        let items = build([
            event(.userPromptSubmit, 0),
            step(1, "Read a.swift"),
            event(.preToolUse, 2) { $0.action = "Edit RateLimiter.swift"; $0.tool = "Edit"; $0.toolUseID = "t2" },
            event(.postToolUse, 2.5) { $0.toolUseID = "t2"; $0.editedFile = "RateLimiter.swift"; $0.linesAdded = 12; $0.linesRemoved = 3 },
            step(3, "Run the tests"),
            event(.stop, 4),
        ])
        #expect(items.count == 5)
        guard items.count == 5, case .day = items[0], case let .you(_, at: youAt) = items[1],
              case let .steps(_, steps, _, _) = items[2], case let .words(_, key) = items[3],
              case let .system(_, .finished(duration), at: finishedAt) = items[4] else {
            Issue.record("unexpected shape \(items)")
            return
        }
        #expect(youAt == fixedNow)
        #expect(steps.count == 3)
        #expect(steps[1].files == ["RateLimiter.swift"] && steps[1].added == 12 && steps[1].removed == 3)
        #expect(duration == 4 && finishedAt == fixedNow.addingTimeInterval(4))
        #expect(key == TurnKey(sessionID: "s1", end: fixedNow.addingTimeInterval(4)))
    }

    @Test func aRunningTurnsStepsKeepTheirID() {
        let running = [event(.userPromptSubmit, 0), step(1, "Read a.swift"), step(2, "Edit a.swift")]
        let before = build(running).filter { if case .steps = $0 { true } else { false } }
        let after = build(running + [step(3, "Run the tests")]).filter { if case .steps = $0 { true } else { false } }
        guard case let .steps(_, _, since, at) = before.first, case let .steps(_, steps, sinceLater, atLater) = after.first else {
            Issue.record("no steps \(before) \(after)")
            return
        }
        // A new step moves where the line sorts, not what names it: an expanded line stays open.
        #expect(before.first?.id == after.first?.id)
        #expect(since == fixedNow.addingTimeInterval(1) && sinceLater == since)
        #expect(at == fixedNow.addingTimeInterval(2) && atLater == fixedNow.addingTimeInterval(3))
        #expect(steps.count == 3)
        // A request splits the turn's steps: the line after it is another one.
        let split = build(running + [event(.notification, 3) { $0.notificationType = "permission_prompt" }, step(4, "Run the tests")])
        let ids = split.compactMap { if case .steps = $0 { $0.id } else { nil } }
        #expect(ids.count == 2 && Set(ids).count == 2)
    }

    private func pre(_ seconds: TimeInterval, _ tool: String, _ id: String, agent: String? = nil) -> HookEvent {
        event(.preToolUse, seconds) { $0.tool = tool; $0.action = tool; $0.toolUseID = id; $0.agentID = agent }
    }
    private func stepLists(_ items: [FeedItem]) -> [[FeedStep]] {
        items.compactMap { if case let .steps(_, steps, _, _) = $0 { steps } else { nil } }
    }
    private func calls(_ items: [FeedItem]) -> [String?] {
        items.compactMap { if case let .needsYou(_, _, _, call, _) = $0 { .some(call) } else { nil } }
    }

    @Test(arguments: [
        ("Bash", FeedStepKind.command), ("BashOutput", .command), ("KillShell", .command), ("shell", .command), ("exec_command", .command),
        ("local_shell", .command), ("shell_command", .command), ("Edit", .edit), ("MultiEdit", .edit), ("Write", .edit), ("NotebookEdit", .edit),
        ("apply_patch", .edit), ("Read", .read), ("Grep", .read), ("Glob", .read), ("LS", .read), ("WebFetch", .web), ("WebSearch", .web),
        ("web_search", .web), ("Task", .subagent), ("Agent", .subagent), ("TodoWrite", .other), ("mcp__x__y", .other),
    ])
    func theKindTable(tool: String, kind: FeedStepKind) {
        #expect(FeedStepKind(tool: tool) == kind)
    }

    @Test func aSubagentsStartHasNoTool() {
        #expect(FeedStepKind(tool: nil) == .subagent)
    }

    @Test func aMainCallWithoutAToolIsOther() {
        let items = withoutDays(build([event(.userPromptSubmit, 0), step(1, "Do a thing"), event(.stop, 2)]))
        #expect(stepLists(items).first?.map(\.kind) == [.other])
    }

    @Test func aDeniedCallOfAnEarlierTurnIsNotALaterCardsCall() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0), pre(1, "Bash", "old"), event(.permissionRequest, 2), event(.stop, 3),
            event(.userPromptSubmit, 4), event(.permissionRequest, 5),
        ]))
        #expect(calls(items) == ["old", nil])
    }

    @Test func aMainSpawnCallIsNeverTheWaitingCall() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0), pre(1, "Task", "t"), event(.permissionRequest, 2),
        ]))
        #expect(calls(items) == [nil])
        #expect(stepLists(items).map { $0.map(\.summary) } == [["Task"]])
    }

    @Test func aPromptWhileASubagentRunsHasNoCall() {
        // A background subagent: its spawn call returns at once, and the main agent works on meanwhile.
        let running = [
            event(.userPromptSubmit, 0), pre(1, "Task", "t"), event(.subagentStart, 1.5) { $0.agentID = "x"; $0.agentType = "Explore" },
            event(.postToolUse, 2) { $0.toolUseID = "t" }, pre(3, "Bash", "b"), pre(3.5, "Bash", "s", agent: "x"),
        ]
        // Claude Code's prompt names no agent: it may be the subagent's, so no call is shown and no step moves.
        let prompt = event(.notification, 4) { $0.notificationType = "permission_prompt" }
        let items = withoutDays(build(running + [prompt]))
        #expect(calls(items) == [nil])
        #expect(stepLists(items).map { $0.map(\.summary) } == [["Task", "Explore", "Bash"]])
        // Once it stopped, the main agent's open call is the card's again.
        let stopped = withoutDays(build(running + [event(.subagentStop, 3.8) { $0.agentID = "x" }, prompt]))
        #expect(calls(stopped) == ["b"])
        #expect(stepLists(stopped).map { $0.map(\.summary) } == [["Task", "Explore"]])
        // A subagent of an earlier turn does not count in the next one.
        let later = event(.notification, 8) { $0.notificationType = "permission_prompt" }
        let nextTurn = withoutDays(build(running + [prompt, event(.stop, 5), event(.userPromptSubmit, 6), pre(7, "Bash", "c"), later]))
        #expect(calls(nextTurn) == [nil, "c"])
    }

    /// Its `SubagentStop` never came: the turn's end names the background agents that still run.
    @Test func aSubagentTheTurnsEndDoesNotNameRunsNoMore() {
        func calls(alive: [String]?) -> [String?] {
            self.calls(withoutDays(build([
                event(.userPromptSubmit, 0), event(.subagentStart, 1) { $0.agentID = "x"; $0.agentType = "Explore" },
                event(.stop, 2) { $0.backgroundAgentIDs = alive },
                // A background agent that finished sets the main one to work again, without a prompt.
                pre(3, "Bash", "b"), event(.notification, 4) { $0.notificationType = "permission_prompt" },
            ])))
        }
        #expect(calls(alive: []) == ["b"])
        #expect(calls(alive: ["x"]) == [nil])
        // Not said.
        #expect(calls(alive: nil) == [nil])
    }

    @Test func stepsCarryTheirKind() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0), pre(1, "Bash", "a"), pre(2, "Edit", "b"), pre(3, "Grep", "c"), pre(4, "WebFetch", "d"), pre(5, "TodoWrite", "e"),
            event(.subagentStart, 6) { $0.agentID = "x"; $0.agentType = "Explore" }, event(.stop, 7),
        ]))
        #expect(stepLists(items).first?.map(\.kind) == [.command, .edit, .read, .web, .other, .subagent])
    }

    @Test func theWaitingCallIsNotRepeatedAsAStep() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0), pre(1, "Read", "a"), event(.postToolUse, 1.5) { $0.toolUseID = "a" },
            pre(2, "Bash", "b"), event(.permissionRequest, 3),
        ]))
        #expect(items.count == 3)
        #expect(stepLists(items).map { $0.map(\.summary) } == [["Read"]])
        #expect(calls(items) == ["b"])
        guard case .you = items[0], case .steps = items[1], case .needsYou = items[2] else { Issue.record("shape \(items)"); return }
    }

    @Test func aStepsLineWithOnlyTheWaitingCallIsNotShown() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0), pre(1, "Bash", "b"), event(.notification, 2) { $0.notificationType = "permission_prompt" },
        ]))
        #expect(stepLists(items).isEmpty)
        #expect(calls(items) == ["b"])
    }

    @Test func aCallThatRunsAfterTheAnswerIsAStepAfterTheCard() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0), pre(1, "Edit", "b"), event(.notification, 2) { $0.notificationType = "permission_prompt" },
            event(.postToolUse, 3) { $0.toolUseID = "b"; $0.editedFile = "b.swift"; $0.linesAdded = 3; $0.linesRemoved = 0 }, event(.stop, 4),
        ]))
        guard case .you = items[0], case .needsYou = items[1], case let .steps(_, steps, _, _) = items[2] else { Issue.record("shape \(items)"); return }
        #expect(steps.count == 1 && steps[0].added == 3 && steps[0].kind == .edit && steps[0].files == ["b.swift"])
    }

    @Test func aDeferredStepKeepsItsPreToolUseTime() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0), pre(1, "Edit", "b"), event(.notification, 2) { $0.notificationType = "permission_prompt" },
            event(.postToolUse, 5) { $0.toolUseID = "b" }, event(.stop, 6),
        ]))
        #expect(stepLists(items).first?.first?.at == fixedNow.addingTimeInterval(1))
    }

    private func twoChats(_ filter: FeedFilter) -> [FeedItem] {
        let other = FeedChat(sessionID: "s2", agent: .codex, project: "Other", account: nil)
        func turn(_ session: String, _ shift: TimeInterval) -> [HookEvent] {
            [
                hookEvent(.userPromptSubmit, at: shift, session: session),
                hookEvent(.preToolUse, at: shift + 1, session: session) { $0.action = "Run" },
                hookEvent(.preCompact, at: shift + 2, session: session),
                hookEvent(.notification, at: shift + 3, session: session) { $0.notificationType = "permission_prompt"; $0.action = "Edit a" },
                hookEvent(.stop, at: shift + 4, session: session),
            ]
        }
        return withoutDays(FeedBuilder.items(
            events: ["s1": turn("s1", 0), "s2": turn("s2", 0.5)], chats: ["s1": chat, "s2": other], live: [],
            limits: [(fixedNow.addingTimeInterval(2.5), "80 %")], filter: filter, now: fixedNow.addingTimeInterval(60), calendar: calendar
        ))
    }

    @Test func everyoneKeepsMessagesOfBothChatsAndTheLimit() {
        let items = twoChats(everyone)
        func owners(_ match: (FeedItem) -> FeedChat?) -> [String] { items.compactMap(match).map(\.sessionID).sorted() }
        #expect(owners { if case let .you(c, _) = $0 { c } else { nil } } == ["s1", "s2"])
        #expect(owners { if case let .words(c, _) = $0 { c } else { nil } } == ["s1", "s2"])
        #expect(owners { if case let .needsYou(c, _, _, _, _) = $0 { c } else { nil } } == ["s1", "s2"])
        #expect(items.contains(.system(nil, .limit("80 %"), at: fixedNow.addingTimeInterval(2.5))))
    }

    @Test func everyoneLeavesStepsCompactionAndEndedOutForBothChats() {
        let items = twoChats(everyone)
        #expect(!items.contains { switch $0 { case .steps, .system(_, .compacting, _), .system(_, .ended, _): true; default: false } })
        #expect(items.contains { if case .system(_, .finished, _) = $0 { true } else { false } })
    }

    @Test func aPickedChatKeepsItsStepsCompactionAndEnded() {
        let items = twoChats(FeedFilter(chat: "s2", needsYouOnly: false))
        #expect(stepLists(items).count == 1)
        #expect(items.contains { if case .system(_, .compacting, _) = $0 { true } else { false } })
        #expect(items.contains { if case .system(_, .ended, _) = $0 { true } else { false } })
        #expect(!items.contains { if case .system(nil, _, _) = $0 { true } else { false } })
    }

    @Test func aDeniedCallNeverBecomesAStep() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0), pre(1, "Bash", "b"), event(.permissionRequest, 2), event(.stop, 3),
        ]))
        #expect(stepLists(items).isEmpty)
        guard case let .needsYou(_, _, _, call, answered)? = items.first(where: { if case .needsYou = $0 { true } else { false } }) else { Issue.record("no needsYou"); return }
        #expect(call == "b" && answered)
    }

    @Test func askUserQuestionIsNeverAStep() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0), pre(1, "AskUserQuestion", "q"), event(.permissionRequest, 2),
            event(.postToolUse, 3) { $0.toolUseID = "q" }, event(.stop, 4),
        ]))
        #expect(stepLists(items).isEmpty)
        #expect(calls(items) == ["q"])
    }

    @Test func aSubagentsRequestCarriesItsOwnCall() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0), pre(1, "Read", "m"), pre(2, "Bash", "s", agent: "x"),
            event(.permissionRequest, 3) { $0.agentID = "x" },
        ]))
        #expect(calls(items) == ["s"])
        #expect(stepLists(items).map { $0.map(\.summary) } == [["Read"]])
    }

    @Test func aPermissionPromptIsNeedsYouUntilAnswered() {
        let prompt = event(.notification, 2) { $0.notificationType = "permission_prompt" }
        let open = withoutDays(build([event(.userPromptSubmit, 0), event(.preToolUse, 1) { $0.action = "Bash · Run the tests" }, prompt]))
        guard case let .needsYou(_, request, _, _, answered) = open.last else { Issue.record("no needsYou"); return }
        #expect(request == "Bash · Run the tests")
        #expect(!answered)
        // Approved: the tool ran and the main agent's PostToolUse came.
        let done = withoutDays(build([event(.userPromptSubmit, 0), prompt, event(.postToolUse, 3)]))
        guard case let .needsYou(_, _, _, _, answeredLater) = done.first(where: { if case .needsYou = $0 { true } else { false } }) else { Issue.record("no needsYou"); return }
        #expect(answeredLater)
    }

    /// Whether the first request in `events` is answered.
    private func isAnswered(_ events: [HookEvent]) -> Bool? {
        for item in build(events) {
            if case let .needsYou(_, _, _, _, answered) = item { return answered }
        }
        return nil
    }

    @Test func otherAgentsCallsDoNotAnswerARequest() {
        let asked = [
            event(.userPromptSubmit, 0),
            event(.subagentStart, 1) { $0.agentID = "A"; $0.agentType = "Explore" },
            event(.subagentStart, 1.5) { $0.agentID = "B"; $0.agentType = "Plan" },
            event(.notification, 2) { $0.notificationType = "permission_prompt"; $0.agentID = "A" },
        ]
        // B and the main agent work on while A waits, as the notch sees it.
        let others = asked + [
            event(.preToolUse, 3) { $0.agentID = "B"; $0.action = "Read b.swift"; $0.toolUseID = "b1" },
            event(.postToolUse, 4) { $0.agentID = "B"; $0.toolUseID = "b1" },
            event(.preToolUse, 5) { $0.action = "Read c.swift"; $0.toolUseID = "m1" },
            event(.postToolUse, 6) { $0.toolUseID = "m1" },
        ]
        #expect(isAnswered(others) == false)
        // A's call ran: approved.
        #expect(isAnswered(others + [event(.postToolUse, 7) { $0.agentID = "A"; $0.toolUseID = "a1" }]) == true)
        // A turn's end or a new prompt ends every wait.
        #expect(isAnswered(others + [event(.stop, 8)]) == true)
        #expect(isAnswered(others + [event(.interrupt, 8)]) == true)
        #expect(isAnswered(others + [event(.userPromptSubmit, 8)]) == true)
        // The main agent's wait is not answered by a subagent's call either.
        let mainAsked = [event(.userPromptSubmit, 0), event(.notification, 2) { $0.notificationType = "permission_prompt" }]
        #expect(isAnswered(mainAsked + [event(.postToolUse, 3) { $0.agentID = "B" }]) == false)
        #expect(isAnswered(mainAsked + [event(.postToolUse, 3)]) == true)
        // A Claude Code wait outlasts the next PreToolUse (parallel calls); only the call's end answers it.
        #expect(isAnswered(mainAsked + [step(3, "Read d.swift")]) == false)
    }

    @Test func aCodexRequestEndsOnThatAgentsNextCall() {
        let asked = [event(.userPromptSubmit, 0), event(.permissionRequest, 2) { $0.action = "Bash · Run the tests" }]
        #expect(isAnswered(asked + [event(.preToolUse, 3) { $0.agentID = "worker"; $0.action = "Read a.swift" }]) == false)
        #expect(isAnswered(asked + [event(.preToolUse, 3) { $0.action = "Bash · Run the tests" }]) == true)
    }

    /// Whatever comes next, the feed and the notch agree whether a Codex chat still waits.
    @Test(arguments: [nil, "worker"]) func aCodexRequestEndsAsTheNotchSaysSo(asking: String?) {
        let asked = [event(.userPromptSubmit, 0), event(.permissionRequest, 2) { $0.agentID = asking }]
        // Another request takes the place of this one, and a chat that ended is on no list.
        for name in HookEventName.allCases where ![.permissionRequest, .sessionEnd].contains(name) {
            for agent in [nil, "worker"] {
                let events = asked + [event(name, 3) { $0.agentID = agent }]
                #expect(isAnswered(events) == (SessionReducer.reduce(events)?.status != .waiting), "\(name) of \(agent ?? "main")")
            }
        }
    }

    @Test func aSubagentsRequestNamesItsOwnAction() {
        let items = build([
            event(.userPromptSubmit, 0),
            event(.preToolUse, 1) { $0.action = "Read main.swift" },
            event(.preToolUse, 2) { $0.agentID = "A"; $0.action = "Bash · Run the migration" },
            event(.notification, 3) { $0.notificationType = "permission_prompt"; $0.agentID = "A" },
            event(.notification, 4) { $0.notificationType = "permission_prompt"; $0.agentID = "B" },
        ])
        let requests = items.compactMap { item -> String? in if case let .needsYou(_, request, _, _, _) = item { request } else { nil } }
        #expect(requests == ["Bash · Run the migration", ""])
    }

    @Test func aPostToolUseNeverAddsASecondStep() {
        // Production shape: PreToolUse carries the tool; PostToolUse carries no tool or action.
        let items = withoutDays(build([
            event(.userPromptSubmit, 0),
            event(.preToolUse, 1) { $0.action = "Edit a.swift"; $0.tool = "Edit"; $0.toolUseID = "t1" },
            event(.preToolUse, 2) { $0.action = "Edit b.swift"; $0.tool = "Edit" },
            event(.postToolUse, 3) { $0.toolUseID = "t1"; $0.editedFile = "a.swift"; $0.linesAdded = 2; $0.linesRemoved = 1 },
            event(.postToolUse, 4) { $0.editedFile = "b.swift"; $0.linesAdded = 5; $0.linesRemoved = 0 },
            event(.stop, 5),
        ]))
        guard case let .steps(_, steps, _, _) = items[1] else { Issue.record("shape \(items)"); return }
        #expect(steps.count == 2)
        #expect(steps[0].files == ["a.swift"] && steps[0].added == 2 && steps[0].removed == 1)
        #expect(steps[1].files == ["b.swift"] && steps[1].added == 5)
    }

    @Test func aPostWithoutIDSkipsASubagentStart() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0),
            event(.preToolUse, 1) { $0.action = "Edit a.swift"; $0.tool = "Edit" },
            event(.subagentStart, 2) { $0.agentID = "a1"; $0.agentType = "Explore" },
            event(.postToolUse, 3) { $0.editedFile = "a.swift"; $0.linesAdded = 4; $0.linesRemoved = 0 },
            event(.stop, 4),
        ]))
        guard case let .steps(_, steps, _, _) = items[1] else { Issue.record("shape \(items)"); return }
        #expect(steps.count == 2)
        #expect(steps[0].added == 4 && steps[0].files == ["a.swift"])
        #expect(steps[1].added == nil && steps[1].files.isEmpty)
    }

    @Test func aPostWithoutIDSkipsANonEditingStep() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0),
            event(.preToolUse, 1) { $0.action = "Edit a.swift"; $0.tool = "Edit" },
            event(.preToolUse, 2) { $0.action = "Run the tests"; $0.tool = "Bash" },
            event(.postToolUse, 3) { $0.editedFile = "a.swift"; $0.linesAdded = 4; $0.linesRemoved = 0 },
            event(.stop, 4),
        ]))
        guard case let .steps(_, steps, _, _) = items[1] else { Issue.record("shape \(items)"); return }
        #expect(steps[0].added == 4)
        #expect(steps[1].added == nil && steps[1].files.isEmpty)
    }

    @Test func twoChatsInterleaveByTime() {
        let other = FeedChat(sessionID: "s2", agent: .codex, project: "Other", account: nil)
        let items = FeedBuilder.items(
            events: ["s1": [event(.userPromptSubmit, 0), event(.userPromptSubmit, 20)], "s2": [hookEvent(.userPromptSubmit, at: 10, session: "s2")]],
            chats: ["s1": chat, "s2": other], live: ["s1", "s2"], limits: [], filter: FeedFilter(chat: nil, needsYouOnly: false), now: fixedNow.addingTimeInterval(60), calendar: calendar
        )
        let owners = withoutDays(items).compactMap { item -> String? in if case let .you(c, _) = item { c.sessionID } else { nil } }
        #expect(owners == ["s1", "s2", "s1"])
    }

    @Test func aPickedChatShowsOnlyItsOwn() {
        let other = FeedChat(sessionID: "s2", agent: .codex, project: "Other", account: nil)
        let items = FeedBuilder.items(
            events: ["s1": [event(.userPromptSubmit, 0)], "s2": [hookEvent(.userPromptSubmit, at: 10, session: "s2")]],
            chats: ["s1": chat, "s2": other], live: ["s1", "s2"], limits: [], filter: FeedFilter(chat: "s2", needsYouOnly: false), now: fixedNow.addingTimeInterval(60), calendar: calendar
        )
        #expect(withoutDays(items) == [.you(other, at: fixedNow.addingTimeInterval(10))])
    }

    @Test func theCalendarPassedInIsUsed() {
        var auckland = Calendar(identifier: .gregorian)
        auckland.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        let events = ["s1": [event(.userPromptSubmit, 0)]]
        func day(_ calendar: Calendar) -> Date? {
            let items = FeedBuilder.items(events: events, chats: ["s1": chat], live: ["s1"], limits: [], filter: FeedFilter(chat: nil, needsYouOnly: false), now: fixedNow.addingTimeInterval(60), calendar: calendar)
            if case let .day(date) = items.first { return date }
            return nil
        }
        #expect(day(calendar) != nil)
        #expect(day(calendar) != day(auckland))
    }

    @Test func anEndedSessionsRequestIsAnswered() {
        let items = build([event(.userPromptSubmit, 0), event(.notification, 1) { $0.notificationType = "permission_prompt"; $0.action = "Bash" }], live: [], filter: FeedFilter(chat: nil, needsYouOnly: true))
        #expect(items.isEmpty)
    }

    @Test func anIdlePromptIsNotNeedsYou() {
        let items = build([event(.userPromptSubmit, 0), event(.stop, 1), event(.notification, 61) { $0.notificationType = "idle_prompt" }])
        #expect(!items.contains { if case .needsYou = $0 { true } else { false } })
    }

    @Test func aSubagentIsOneNamedStepAndItsCallsAreNotCounted() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0),
            event(.subagentStart, 1) { $0.agentID = "a1"; $0.agentType = "Explore" },
            event(.preToolUse, 2) { $0.agentID = "a1"; $0.action = "Read b.swift" },
            event(.postToolUse, 2.5) { $0.agentID = "a1"; $0.editedFile = "b.swift"; $0.linesAdded = 1; $0.linesRemoved = 1 },
            event(.stop, 3),
        ]))
        let steps = items.compactMap { item -> [FeedStep]? in if case let .steps(_, steps, _, _) = item { steps } else { nil } }
        #expect(steps.count == 1)
        #expect(steps.first?.map(\.summary) == ["Explore"])
    }

    @Test func aTurnWithoutPromptStartsAfterThePreviousEnd() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0), step(1, "A"), event(.stop, 2),
            step(3, "B"), event(.stop, 4),
        ]))
        let youCount = items.filter { if case .you = $0 { true } else { false } }.count
        let wordsCount = items.filter { if case .words = $0 { true } else { false } }.count
        let stepsCount = items.filter { if case .steps = $0 { true } else { false } }.count
        #expect(youCount == 1 && wordsCount == 2 && stepsCount == 2)
    }

    @Test func interruptAndFailureEndTurns() {
        let items = withoutDays(build([
            event(.userPromptSubmit, 0), step(1, "A"), event(.interrupt, 2),
            event(.userPromptSubmit, 3), event(.stopFailure, 4),
        ]))
        #expect(items.contains(.system(chat, .interrupted, at: fixedNow.addingTimeInterval(2))))
        #expect(items.contains(.system(chat, .failed, at: fixedNow.addingTimeInterval(4))))
        #expect(!items.contains { if case .words = $0 { true } else { false } })
    }

    @Test func aTrimmedFileStartsMidTurn() {
        let items = withoutDays(build([step(1, "A"), step(2, "B"), event(.stop, 3)]))
        #expect(items.count == 3)
        #expect(!items.contains { if case .you = $0 { true } else { false } })
    }

    @Test func everyoneShowsLimitsAChatDoesNot() {
        let limits = [(fixedNow.addingTimeInterval(5), "80 %")]
        let events = [event(.userPromptSubmit, 0), event(.stop, 1)]
        #expect(build(events, limits: limits, filter: everyone).contains(.system(nil, .limit("80 %"), at: fixedNow.addingTimeInterval(5))))
        #expect(!build(events, limits: limits, filter: FeedFilter(chat: "s1", needsYouOnly: false)).contains(.system(nil, .limit("80 %"), at: fixedNow.addingTimeInterval(5))))
    }

    @Test func needsYouOnlyKeepsUnansweredRequests() {
        let items = build([
            event(.userPromptSubmit, 0),
            event(.notification, 1) { $0.notificationType = "permission_prompt"; $0.action = "Bash" },
            step(2, "A"),
            event(.permissionRequest, 3) { $0.action = "Edit x" },
        ], filter: FeedFilter(chat: nil, needsYouOnly: true))
        #expect(items.count == 2)
        guard case .day = items[0], case let .needsYou(_, request, _, _, answered) = items[1] else { Issue.record("shape \(items)"); return }
        #expect(request == "Edit x" && !answered)
    }

    @Test func dayHeadersFollowTheCalendar() {
        let midnight = calendar.startOfDay(for: fixedNow).addingTimeInterval(86_400)
        let first = midnight.addingTimeInterval(-600)
        let second = midnight.addingTimeInterval(600)
        let items = FeedBuilder.items(
            events: ["s1": [
                HookEvent(time: first, name: .userPromptSubmit, sessionID: "s1"),
                HookEvent(time: second, name: .userPromptSubmit, sessionID: "s1"),
            ]],
            chats: ["s1": chat], live: ["s1"], limits: [], filter: FeedFilter(chat: nil, needsYouOnly: false), now: midnight.addingTimeInterval(3600), calendar: calendar
        )
        #expect(items.count == 4)
        #expect(items[0] == .day(calendar.startOfDay(for: first)))
        #expect(items[2] == .day(midnight))
    }

    @Test func olderThanSevenDaysIsDropped() {
        let items = build([event(.userPromptSubmit, 0), event(.stop, 1)], now: fixedNow.addingTimeInterval(8 * 86_400))
        #expect(items.isEmpty)
    }

    @Test func anEndedSessionGetsAnEndedLine() {
        let events = [event(.userPromptSubmit, 0), event(.stop, 1)]
        #expect(build(events, live: []).last == .system(chat, .ended, at: fixedNow.addingTimeInterval(1)))
        #expect(!build(events, live: ["s1"]).contains(.system(chat, .ended, at: fixedNow.addingTimeInterval(1))))
    }

    @Test func itemsCarryNoAgentText() {
        let allowed: Set<String> = ["Read a.swift", "Edit RateLimiter.swift", "RateLimiter.swift", "Bash · Run the tests", "Workdeck", "work", "80 %", "s1"]
        let items = build([
            event(.userPromptSubmit, 0) { $0.reason = "SECRET PROMPT" },
            step(1, "Read a.swift"),
            event(.preToolUse, 2) { $0.action = "Edit RateLimiter.swift"; $0.tool = "Edit" },
            event(.postToolUse, 2.5) { $0.editedFile = "RateLimiter.swift"; $0.linesAdded = 1; $0.linesRemoved = 0 },
            event(.notification, 3) { $0.notificationType = "permission_prompt"; $0.action = "Bash · Run the tests" },
            event(.stop, 4),
        ], limits: [(fixedNow.addingTimeInterval(5), "80 %")])
        var strings: [String] = []
        func collect(_ value: Any) {
            if let text = value as? String { strings.append(text) }
            for child in Mirror(reflecting: value).children { collect(child.value) }
        }
        for item in items { collect(item) }
        let unknown = strings.filter { !allowed.contains($0) }
        // Identifiers and enum labels are not strings in the mirror; only the allowed texts appear.
        #expect(unknown.isEmpty, "\(unknown)")
        #expect(!strings.contains("SECRET PROMPT"))
    }

    // MARK: Sent messages (part 3 spec §4, C31)

    private let other = FeedChat(sessionID: "s2", agent: .codex, project: "api-server", account: nil)

    /// A message sent `seconds` after `fixedNow` to `chats`; those in `notSent` did not get it, the others did.
    private func sent(
        _ id: Int, _ text: String, to address: SentAddress, feed: ComposerFeed = .everyone, chats: [String], at seconds: TimeInterval,
        notSent: [(String, NotSentReason)] = []
    ) -> SentMessage {
        var message = SentMessage(id: id, text: text, to: address, feed: feed, sessionIDs: chats, at: fixedNow.addingTimeInterval(seconds))
        message.result.sent = chats.filter { id in !notSent.contains { $0.0 == id } }
        message.result.notSent = notSent
        message.isDone = true
        return message
    }

    private func youKey(_ session: String, _ seconds: TimeInterval) -> PromptKey {
        PromptKey(sessionID: session, at: fixedNow.addingTimeInterval(seconds))
    }

    /// The rows the feed draws for `items` with `hidden` folded away; every turn's words read.
    private func rows(_ items: [FeedItem], _ hidden: SentFold.Hidden, everyone: Bool = true) -> [ControlRoomFeedRow] {
        ControlRoomFeedRow.rows(items, everyone: everyone, hasWords: { _ in true }, isNotYours: { _ in false }, hidden: hidden)
    }

    @Test func anAllMessageIsOneBubble() {
        let message = sent(1, "Commit what you have", to: .all(count: 2), chats: ["s1", "s2"], at: 10)
        let events = ["s1": [event(.userPromptSubmit, 0), event(.stop, 5)], "s2": [hookEvent(.userPromptSubmit, at: 20, session: "s2")]]
        func build(_ filter: FeedFilter, _ sent: [SentMessage]) -> [FeedItem] {
            withoutDays(FeedBuilder.items(
                events: events, chats: ["s1": chat, "s2": other], live: ["s1", "s2"], limits: [], sent: sent, filter: filter,
                now: fixedNow.addingTimeInterval(3600), calendar: calendar
            ))
        }
        let all = build(everyone, [message])
        // One bubble, not one per chat, in its place by time: after the first chat's turn, before the second's prompt.
        #expect(all.filter { if case .sent = $0 { true } else { false } } == [.sent(message)])
        #expect(all.map(\.time) == all.map(\.time).sorted())
        let bubble = all.firstIndex(of: .sent(message))
        #expect(bubble != nil && bubble == all.firstIndex(of: .you(other, at: fixedNow.addingTimeInterval(20))).map { $0 - 1 })
        #expect(FeedItem.sent(message).id == "sent-1")
        #expect(FeedItem.sent(message).time == fixedNow.addingTimeInterval(10))
        // Each chat's own feed shows its "You" as today, without the bubble.
        #expect(!build(FeedFilter(chat: "s1", needsYouOnly: false), [message]).contains(.sent(message)))
        // A message sent from a chat's own feed shows there only, not in Everyone.
        let own = sent(2, "Ship it", to: .chat, feed: .chat("s1"), chats: ["s1"], at: 30)
        #expect(build(FeedFilter(chat: "s1", needsYouOnly: false), [own]).contains(.sent(own)))
        #expect(!build(everyone, [own]).contains(.sent(own)))
        #expect(!build(FeedFilter(chat: "s2", needsYouOnly: false), [own]).contains(.sent(own)))
        // "Needs you" lists what waits, and what the field sent from that view: it writes from there too.
        #expect(build(FeedFilter(chat: nil, needsYouOnly: true), [message]) == [.sent(message)])
        #expect(build(FeedFilter(chat: "s1", needsYouOnly: true), [own]) == [.sent(own)])
        #expect(build(FeedFilter(chat: nil, needsYouOnly: true), [own]).isEmpty)
        // The item carries no text in its description or its mirror.
        #expect(!String(describing: all).contains("Commit"))
        var dumped = ""
        dump(all, to: &dumped)
        #expect(!dumped.contains("Commit"))
    }

    @Test func promptsThatMatchFoldIntoIt() {
        let message = sent(1, "Commit what you have", to: .all(count: 2), chats: ["s1", "s2"], at: 0)
        let items: [FeedItem] = [.sent(message), .you(chat, at: fixedNow.addingTimeInterval(3)), .you(other, at: fixedNow.addingTimeInterval(120))]
        // The same text, give or take the line break a transcript keeps, within two minutes, in the chats it went to.
        let prompts = [youKey("s1", 3): "Commit what you have\n", youKey("s2", 120): "  Commit what you have"]
        let hidden = SentFold.hidden(items, now: fixedNow) { prompts[$0] }
        #expect(hidden.prompts == [youKey("s1", 3), youKey("s2", 120)])
        #expect(hidden.sent.isEmpty && hidden.replacing.isEmpty)
        #expect(rows(items, hidden) == [.item(.sent(message))])
        // A prompt not read yet is the message's until read: it does not show and then go again.
        #expect(SentFold.hidden(items, now: fixedNow) { _ in nil }.prompts == [youKey("s1", 3), youKey("s2", 120)])
        // A chat not reported yet counts as reached: its prompt may come before its report.
        var pending = message
        pending.result = SendResult(sent: ["s1"])
        pending.isDone = false
        #expect(SentFold.hidden([.sent(pending)] + items.dropFirst(), now: fixedNow) { prompts[$0] }.prompts == [youKey("s1", 3), youKey("s2", 120)])
        // The same text sent twice: each message folds one prompt per chat, so a third one still shows.
        let again = sent(2, "Commit what you have", to: .all(count: 1), chats: ["s1"], at: 60)
        let twice: [FeedItem] = [.sent(message), .you(chat, at: fixedNow.addingTimeInterval(3)), .sent(again),
                                 .you(chat, at: fixedNow.addingTimeInterval(61)), .you(chat, at: fixedNow.addingTimeInterval(62))]
        let folded = SentFold.hidden(twice, now: fixedNow) { _ in "Commit what you have" }
        #expect(folded.prompts == [youKey("s1", 3), youKey("s1", 61)])
        #expect(rows(twice, folded) == [.item(.sent(message)), .item(.sent(again)), .item(.you(chat, at: fixedNow.addingTimeInterval(62)))])
    }

    @Test func aDifferentPromptStillShows() {
        let message = sent(1, "Commit what you have", to: .chats(["s1", "s2"]), chats: ["s1", "s2"], at: 0, notSent: [("s2", .busy)])
        let items: [FeedItem] = [
            .you(chat, at: fixedNow.addingTimeInterval(-1)), .sent(message), .you(chat, at: fixedNow.addingTimeInterval(5)),
            .you(other, at: fixedNow.addingTimeInterval(6)), .you(chat, at: fixedNow.addingTimeInterval(121)),
        ]
        let prompts = [
            // Before it was sent.
            youKey("s1", -1): "Commit what you have",
            // Something else typed in its terminal.
            youKey("s1", 5): "Commit what you have, then push",
            // A chat that did not get it.
            youKey("s2", 6): "Commit what you have",
            // Past two minutes.
            youKey("s1", 121): "Commit what you have",
        ]
        let hidden = SentFold.hidden(items, now: fixedNow) { prompts[$0] }
        #expect(hidden == SentFold.Hidden())
        #expect(rows(items, hidden) == items.map { .item($0) })
        // A turn that is not the user's never stands for the message.
        let theirs: [FeedItem] = [.sent(message), .you(chat, at: fixedNow.addingTimeInterval(2))]
        #expect(SentFold.hidden(theirs, now: fixedNow, prompt: { _ in nil }, isNotYours: { $0 == youKey("s1", 2) }) == SentFold.Hidden())
    }

    @Test func aChatsOwnFeedShowsItsYou() {
        let message = sent(1, "Ship it", to: .chat, feed: .chat("s1"), chats: ["s1"], at: 0)
        let you = FeedItem.you(chat, at: fixedNow.addingTimeInterval(4))
        // Just sent: the bubble.
        #expect(rows([.sent(message)], SentFold.hidden([.sent(message)], now: fixedNow) { _ in nil }, everyone: false) == [.item(.sent(message))])
        // Its "You" came and is not read yet: the bubble stands for it, so it does not show twice.
        let items: [FeedItem] = [.sent(message), you]
        #expect(rows(items, SentFold.hidden(items, now: fixedNow) { _ in nil }, everyone: false) == [.item(.sent(message))])
        // Read with the same text: the "You" takes the bubble's place, without rising in as a new row.
        let read = SentFold.hidden(items, now: fixedNow) { $0 == self.youKey("s1", 4) ? "Ship it" : nil }
        #expect(read.sent == [1] && read.replacing == [youKey("s1", 4)] && read.prompts.isEmpty)
        #expect(rows(items, read, everyone: false) == [.item(you)])
        // Another text: both show.
        #expect(rows(items, SentFold.hidden(items, now: fixedNow) { _ in "Something else" }, everyone: false) == items.map { .item($0) })
        // A bubble whose chat is on its Not sent: line stays.
        let skipped = sent(2, "Ship it", to: .chat, feed: .chat("s1"), chats: ["s1"], at: 0, notSent: [("s1", .somethingTyped)])
        let kept: [FeedItem] = [.sent(skipped), you]
        #expect(rows(kept, SentFold.hidden(kept, now: fixedNow) { _ in "Ship it" }, everyone: false) == kept.map { .item($0) })
        // Sent from the chat's own feed, it is no bubble in Everyone, where its "You" shows as today.
        let everyoneItems = withoutDays(FeedBuilder.items(
            events: ["s1": [event(.userPromptSubmit, 4)]], chats: ["s1": chat], live: ["s1"], limits: [], sent: [message], filter: everyone,
            now: fixedNow.addingTimeInterval(3600), calendar: calendar
        ))
        #expect(everyoneItems == [you])
        #expect(SentFold.hidden(everyoneItems, now: fixedNow) { _ in "Ship it" } == SentFold.Hidden())
    }

    @Test func anUnreadPromptStandsForItsMessageOnlyWhileAwaitedForAMinute() {
        let message = sent(1, "Commit what you have", to: .all(count: 1), chats: ["s1"], at: 0)
        let items: [FeedItem] = [.sent(message), .you(chat, at: fixedNow.addingTimeInterval(3))]
        func fold(at seconds: TimeInterval, awaited: Bool = true) -> SentFold.Hidden {
            SentFold.hidden(items, now: fixedNow.addingTimeInterval(seconds), prompt: { _ in nil }, isAwaited: { _ in awaited })
        }
        // Not read yet, and awaited: the bubble stands for it until a minute after its own time, when the feed looks again.
        #expect(fold(at: 10) == SentFold.Hidden(prompts: [youKey("s1", 3)], relooksAt: fixedNow.addingTimeInterval(63)))
        #expect(fold(at: 62.9).prompts == [youKey("s1", 3)])
        // Then it shows, bare, as a prompt never found does.
        #expect(fold(at: 63) == SentFold.Hidden())
        // As soon as the reader gives up on it too.
        #expect(fold(at: 10, awaited: false) == SentFold.Hidden())
        #expect(rows(items, fold(at: 10, awaited: false)) == items.map { .item($0) })
    }

    @Test func aReadPromptIsTakenBeforeAnUnreadOne() {
        // A turn the user did not start comes just after sending (a task's notification, not read yet), then the
        // message's own prompt, read: the read one is the message's, and the other shows until read as not the user's.
        let message = sent(1, "Commit what you have", to: .all(count: 1), chats: ["s1"], at: 0)
        let notice = FeedItem.you(chat, at: fixedNow.addingTimeInterval(1))
        let own = FeedItem.you(chat, at: fixedNow.addingTimeInterval(2))
        let items: [FeedItem] = [.sent(message), notice, own]
        let hidden = SentFold.hidden(items, now: fixedNow.addingTimeInterval(5)) { $0 == self.youKey("s1", 2) ? "Commit what you have" : nil }
        #expect(hidden.prompts == [youKey("s1", 2)])
        #expect(rows(items, hidden) == [.item(.sent(message)), .item(notice)])

        // The same text sent twice from a chat's feed, the first one's prompt lost: the second's own prompt replaces the
        // second bubble, never the first.
        let lost = sent(1, "Ship it", to: .chat, feed: .chat("s1"), chats: ["s1"], at: 0)
        let again = sent(2, "Ship it", to: .chat, feed: .chat("s1"), chats: ["s1"], at: 30)
        let you = FeedItem.you(chat, at: fixedNow.addingTimeInterval(31))
        let twice: [FeedItem] = [.sent(lost), .sent(again), you]
        let read = SentFold.hidden(twice, now: fixedNow.addingTimeInterval(40)) { _ in "Ship it" }
        #expect(read == SentFold.Hidden(sent: [2], replacing: [youKey("s1", 31)]))
        #expect(rows(twice, read, everyone: false) == [.item(.sent(lost)), .item(you)])
        // Not read yet, it stands for the second too.
        #expect(SentFold.hidden(twice, now: fixedNow.addingTimeInterval(40)) { _ in nil }.prompts == [youKey("s1", 31)])
    }
}
