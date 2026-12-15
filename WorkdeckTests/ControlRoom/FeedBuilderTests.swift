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
    private func build(_ events: [HookEvent], live: Set<String> = ["s1"], limits: [(Date, String)] = [], filter: FeedFilter = FeedFilter(chat: nil, needsYouOnly: false), now: Date? = nil) -> [FeedItem] {
        FeedBuilder.items(events: ["s1": events], chats: ["s1": chat], live: live, limits: limits, filter: filter, now: now ?? fixedNow.addingTimeInterval(3600), calendar: calendar)
    }
    private func withoutDays(_ items: [FeedItem]) -> [FeedItem] {
        items.filter { if case .day = $0 { false } else { true } }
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

    @Test func aPermissionPromptIsNeedsYouUntilAnswered() {
        let prompt = event(.notification, 2) { $0.notificationType = "permission_prompt" }
        let open = withoutDays(build([event(.userPromptSubmit, 0), event(.preToolUse, 1) { $0.action = "Bash · Run the tests" }, prompt]))
        guard case let .needsYou(_, request, _, answered) = open.last else { Issue.record("no needsYou"); return }
        #expect(request == "Bash · Run the tests")
        #expect(!answered)
        let done = withoutDays(build([event(.userPromptSubmit, 0), prompt, step(3, "Bash")]))
        guard case let .needsYou(_, _, _, answeredLater) = done.first(where: { if case .needsYou = $0 { true } else { false } }) else { Issue.record("no needsYou"); return }
        #expect(answeredLater)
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
        #expect(build(events, limits: limits).contains(.system(nil, .limit("80 %"), at: fixedNow.addingTimeInterval(5))))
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
        guard case .day = items[0], case let .needsYou(_, request, _, answered) = items[1] else { Issue.record("shape \(items)"); return }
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
}
