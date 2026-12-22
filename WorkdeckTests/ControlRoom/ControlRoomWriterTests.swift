import Foundation
import Testing
@testable import Workdeck

private typealias Screens = ChatScreenFixtures

/// The live chats the writer is told about, by session ID; a chat not listed has ended.
@MainActor
private final class WriterChats {
    var byID: [String: WritableChat] = [:]
}

/// The writer's uptime clock: each sleep moves it by what was asked times `rate` (`0` stands still, below `0` goes back,
/// as a wall clock set back would).
@MainActor
private final class WriterClock {
    var uptime: TimeInterval = 1000
    var rate: Double = 1
    private(set) var slept: [Duration] = []

    func sleep(_ duration: Duration) {
        slept.append(duration)
        let parts = duration.components
        uptime += rate * (Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
    }
}

@MainActor
private final class WriterLog {
    var lines: [String] = []
}

/// What `send` reported as each chat was done, with how many terminal calls were made by then.
@MainActor
private final class WriterReports {
    var list: [(id: String, reason: NotSentReason?, callsSoFar: Int)] = []
}

@MainActor
struct ControlRoomWriterTests {
    private let chats = WriterChats()
    private let clock = WriterClock()
    private let log = WriterLog()
    private let terminal = FakeChatTerminal()

    private func makeWriter(terminal: FakeChatTerminal?) -> ControlRoomWriter {
        let chats = chats
        let clock = clock
        let log = log
        return ControlRoomWriter(
            chat: { chats.byID[$0] },
            terminal: { terminal },
            sleep: { await clock.sleep($0) },
            uptime: { clock.uptime },
            log: { log.lines.append($0) }
        )
    }

    private var writer: ControlRoomWriter { makeWriter(terminal: terminal) }

    /// A chat in Workdeck's tmux whose process `pid` runs in pane `%<pid>`, showing `screens`.
    private func place(_ id: String, pid: Int32, agent: AgentKind = .claudeCode, waiting: Bool = false,
                       screens: [[String]]) {
        chats.byID[id] = WritableChat(agent: agent, pid: pid, isWaiting: waiting, isInTmux: true)
        terminal.add(pid: pid, pane: "%\(pid)", screens: screens)
    }

    // MARK: Sending

    @Test func skipsWaitingEndedAndNotInTmux() async {
        place("waiting", pid: 11, waiting: true, screens: [Screens.empty])
        chats.byID["outside"] = WritableChat(agent: .claudeCode, pid: 12, isWaiting: false, isInTmux: false)
        terminal.add(pid: 12, pane: "%12", screens: [Screens.empty])
        chats.byID["no-process"] = WritableChat(agent: .claudeCode, pid: nil, isWaiting: false, isInTmux: true)
        place("open", pid: 13, screens: [Screens.empty, Screens.pasted])

        let result = await writer.send("Ship it", to: ["waiting", "gone", "outside", "no-process", "open"])

        #expect(result == SendResult(sent: ["open"], notSent: [
            ("waiting", .waitingForYou), ("gone", .ended), ("outside", .notInTmux), ("no-process", .notInTmux),
        ]))
        // A skipped chat's pane is never looked for, read or written.
        #expect(terminal.calls(for: "%11").isEmpty)
        #expect(terminal.calls(for: "%12").isEmpty)
        #expect(!terminal.calls.contains(.pane(11)))
        #expect(terminal.pastes == ["Ship it"])

        // Without tmux every chat is not in Workdeck's tmux.
        let noTmux = makeWriter(terminal: nil)
        #expect(await noTmux.send("Ship it", to: ["open", "gone"]) == SendResult(sent: [], notSent: [("open", .notInTmux), ("gone", .ended)]))
    }

    @Test func sendsOnlyToAnEmptyPrompt() async {
        place("draft", pid: 21, screens: [Screens.draft])
        place("permission", pid: 22, screens: [Screens.bash])
        place("question", pid: 23, screens: [Screens.lunch])
        place("unknown", pid: 24, screens: [Screens.unknown])
        place("empty", pid: 25, screens: [Screens.empty, Screens.pasted])
        place("codex", pid: 26, agent: .codex, screens: [Screens.codexEmpty, Screens.codexPasted])
        // A Codex screen read as Claude Code's, and the other way round, is no empty box.
        place("codex-as-claude", pid: 27, screens: [Screens.codexEmpty])
        place("claude-as-codex", pid: 28, agent: .codex, screens: [Screens.empty])

        let ids = ["draft", "permission", "question", "unknown", "empty", "codex", "codex-as-claude", "claude-as-codex"]
        let result = await writer.send("Ship it", to: ids)

        #expect(result == SendResult(sent: ["empty", "codex"], notSent: [
            ("draft", .somethingTyped), ("permission", .busy), ("question", .busy), ("unknown", .busy),
            ("codex-as-claude", .busy), ("claude-as-codex", .busy),
        ]))
        #expect(terminal.calls.filter { if case .paste = $0 { true } else { false } }
                == [.paste("Ship it", pane: "%25"), .paste("Ship it", pane: "%26")])
        // Each screen was read twice, a moment apart, before anything was written, and twice again before Enter.
        #expect(terminal.calls(for: "%25").prefix { if case .paste = $0 { false } else { true } }
                    .filter { $0 == .capture("%25") }.count == 2)
        #expect(terminal.calls(for: "%25").filter { $0 == .capture("%25") }.count == 4)
        #expect(terminal.enters == ["%25", "%26"])
        #expect(clock.slept.allSatisfy { $0 == ControlRoomWriter.captureGap })
        #expect(clock.slept.count == ids.count + 2)
    }

    @Test func aScreenCaughtChangingIsBusy() async {
        // The first capture caught a redraw: the two do not agree.
        place("redraw", pid: 31, screens: [Screens.empty])
        terminal.queue([Screens.halfDrawn], pane: "%31")
        // A draft typed between the two captures.
        place("typing", pid: 32, screens: [Screens.draft])
        terminal.queue([Screens.empty], pane: "%32")
        // Copy mode: nothing is read or written, and the mode is not left.
        place("scrolled", pid: 33, screens: [Screens.empty])
        terminal.setMode(true, pane: "%33")

        let result = await writer.send("Ship it", to: ["redraw", "typing", "scrolled"])

        #expect(result == SendResult(sent: [], notSent: [("redraw", .busy), ("typing", .busy), ("scrolled", .busy)]))
        #expect(terminal.pastes.isEmpty)
        #expect(terminal.calls(for: "%33") == [.mode("%33")])
    }

    @Test func aWorkingChatWhoseSpinnerMovesGetsTheMessage() async {
        // The two captures differ in the spinner above the box; both read as the empty box.
        place("working", pid: 41, screens: [Screens.working("· Pondering…"), Screens.workingPasted("· Pondering…")])
        terminal.queue([Screens.working("✢ Pondering…")], pane: "%41")
        terminal.queue([Screens.workingPasted("✻ Pondering…")], pane: "%41", afterWrites: 1)

        #expect(await writer.send("Ship it", to: ["working"]) == SendResult(sent: ["working"], notSent: []))
        #expect(terminal.enters == ["%41"])
    }

    @Test func aFailedPasteIsCouldNotBeReached() async {
        place("failed", pid: 51, screens: [Screens.empty])
        terminal.setPasteOutcome(.failed, pane: "%51")
        // Enter fails once the check before it passed.
        place("half", pid: 52, screens: [Screens.empty, Screens.pasted])
        terminal.setPasteOutcome(.pastedNotSubmitted, pane: "%52")
        place("nothing", pid: 53, screens: [Screens.empty])
        terminal.setPasteOutcome(.empty, pane: "%53")
        // No pane runs the process, the mode cannot be told, the screen cannot be read.
        chats.byID["lost"] = WritableChat(agent: .claudeCode, pid: 54, isWaiting: false, isInTmux: true)
        place("modeless", pid: 55, screens: [Screens.empty])
        terminal.setMode(nil, pane: "%55")
        place("unreadable", pid: 56, screens: [])
        place("fine", pid: 57, screens: [Screens.empty, Screens.pasted])

        let ids = ["failed", "half", "nothing", "lost", "modeless", "unreadable", "fine"]
        let result = await writer.send("Ship it", to: ids)

        #expect(result == SendResult(sent: ["fine"], notSent: [
            ("failed", .couldNotBeReached), ("half", .couldNotBeReached), ("nothing", .couldNotBeReached),
            ("lost", .couldNotBeReached), ("modeless", .couldNotBeReached), ("unreadable", .couldNotBeReached),
        ]))
        // Pasted but not submitted is never pasted again: the text is in the box.
        #expect(terminal.calls(for: "%52").filter { if case .paste = $0 { true } else { false } }.count == 1)
        #expect(terminal.calls(for: "%55") == [.mode("%55")])
    }

    @Test func eachChatGetsTheMessageOnceInOrder() async {
        place("b", pid: 61, screens: [Screens.empty, Screens.pasted])
        place("a", pid: 62, screens: [Screens.empty, Screens.pasted])

        let result = await writer.send("Ship it", to: ["b", "a", "b"])

        #expect(result == SendResult(sent: ["b", "a"], notSent: []))
        #expect(terminal.calls.filter { if case .paste = $0 { true } else { false } }
                == [.paste("Ship it", pane: "%61"), .paste("Ship it", pane: "%62")])
    }

    @Test func aBlankMessageIsNotSent() async {
        place("a", pid: 63, screens: [Screens.empty])
        place("waiting", pid: 67, waiting: true, screens: [Screens.empty])

        // Each chat with the reason it is skipped for, else could not be reached; no screen is read.
        #expect(await writer.send(" \n\u{1B}\t", to: ["a", "waiting", "gone"])
                == SendResult(sent: [], notSent: [("a", .couldNotBeReached), ("waiting", .waitingForYou), ("gone", .ended)]))
        #expect(terminal.calls.isEmpty)
    }

    @Test func eachChatIsReportedAsItIsDone() async throws {
        place("a", pid: 68, screens: [Screens.empty, Screens.pasted])
        place("b", pid: 69, screens: [Screens.draft])
        place("c", pid: 70, screens: [Screens.empty, Screens.pasted])
        let reports = WriterReports()
        let terminal = terminal

        let result = await writer.send("Ship it", to: ["a", "gone", "b", "c", "a"]) { id, reason in
            reports.list.append((id, reason, terminal.calls.count))
        }
        let reported = reports.list

        try #require(reported.map(\.id) == ["a", "gone", "b", "c"])
        #expect(reported.map(\.reason) == [nil, .ended, .somethingTyped, nil])
        // Each report comes before the next chat is looked at.
        let calls = terminal.calls
        #expect(reported[0].callsSoFar == calls.lastIndex(of: .enter(pane: "%68")).map { $0 + 1 })
        #expect(reported[2].callsSoFar == calls.firstIndex(of: .pane(70)))
        #expect(reported[3].callsSoFar == calls.count)
        #expect(result == SendResult(sent: ["a", "c"], notSent: [("gone", .ended), ("b", .somethingTyped)]))
    }

    @Test func copyModeOrAnEndBetweenTheCheckAndThePasteSendsNothing() async {
        // The pane goes into copy mode while its screen is read.
        place("scrolled", pid: 120, screens: [Screens.empty])
        terminal.queueModes([false, true], pane: "%120")
        // The second capture fails.
        place("unreadable", pid: 121, screens: [Screens.empty])
        terminal.queue([Screens.empty, nil], pane: "%121")
        #expect(await writer.send("Ship it", to: ["scrolled", "unreadable"])
                == SendResult(sent: [], notSent: [("scrolled", .busy), ("unreadable", .couldNotBeReached)]))

        // The chat ends while its screen is read.
        place("ending", pid: 122, screens: [Screens.empty])
        let chats = chats
        let clock = clock
        let ending = ControlRoomWriter(
            chat: { chats.byID[$0] },
            terminal: { [terminal] in terminal },
            sleep: { duration in
                await clock.sleep(duration)
                await MainActor.run { chats.byID["ending"] = nil }
            },
            uptime: { clock.uptime },
            log: { _ in }
        )
        #expect(await ending.send("Ship it", to: ["ending"]) == SendResult(sent: [], notSent: [("ending", .ended)]))
        #expect(terminal.pastes.isEmpty)
    }

    @Test func aChatThatComesToWaitDuringTheCheckIsSkipped() async {
        place("a", pid: 64, screens: [Screens.empty])
        let chats = chats
        let clock = clock
        let writer = ControlRoomWriter(
            chat: { chats.byID[$0] },
            terminal: { [terminal] in terminal },
            sleep: { duration in
                await clock.sleep(duration)
                await MainActor.run { chats.byID["a"]?.isWaiting = true }
            },
            uptime: { clock.uptime },
            log: { _ in }
        )

        #expect(await writer.send("Ship it", to: ["a"]) == SendResult(sent: [], notSent: [("a", .waitingForYou)]))
        #expect(terminal.pastes.isEmpty)
    }

    /// Without the one-at-a-time chain the answer would start at once: the main actor runs its jobs in the order they
    /// were queued, so the second task's start (queued when it is made) runs before the first send resumes (queued by
    /// `release()`), and its calls would land between the first send's capture and its paste. With the chain the
    /// order below holds whatever the scheduling.
    @Test(.timeLimit(.minutes(1))) func writesGoOutOneAtATime() async {
        place("a", pid: 65, screens: [Screens.empty, Screens.pasted])
        place("b", pid: 66, screens: [Screens.empty, Screens.pasted])
        let held = HeldSleep()
        let chats = chats
        let clock = clock
        let writer = ControlRoomWriter(
            chat: { chats.byID[$0] },
            terminal: { [terminal] in terminal },
            sleep: { await held.sleep($0) },
            uptime: { clock.uptime },
            log: { _ in }
        )

        let first = Task { await writer.send("one", to: ["a"]) }
        await held.untilAsked(1)
        let second = Task { await writer.answer([.expect(.promptEmpty), .paste("two", into: .promptBox)], sessionID: "b") }
        held.release()
        #expect(await first.value == SendResult(sent: ["a"], notSent: []))
        #expect(await second.value)

        // Every call for the first chat came before any for the second.
        let calls = terminal.calls
        let lastOfA = calls.lastIndex { $0.pane == "%65" || $0 == .pane(65) }
        let firstOfB = calls.firstIndex { $0.pane == "%66" || $0 == .pane(66) }
        #expect(lastOfA != nil && firstOfB != nil && lastOfA! < firstOfB!)
    }

    // MARK: Answering

    @Test func anAnswerRunsEveryStepWhenEachScreenIsExpected() async throws {
        var marks = AnswerMarks()
        marks.toggle(question: 0, option: 1, allowsSeveral: false)
        marks.toggle(question: 1, option: 1, allowsSeveral: true)
        marks.toggle(question: 1, option: 2, allowsSeveral: true)
        let steps = AnswerPlan.question([Screens.lunchAsked, Screens.toppingsAsked], marks: marks)
        try #require(!steps.isEmpty)
        // After each write the next screen shows; the second question is caught half drawn once.
        place("q", pid: 71, waiting: true, screens: [Screens.twoFirst, Screens.twoSecond, Screens.twoSecond, Screens.twoSecond,
                                                     Screens.twoReview, Screens.empty])
        terminal.queue([Screens.halfDrawn], pane: "%71", afterWrites: 1)

        #expect(await writer.answer(steps, sessionID: "q"))
        #expect(terminal.keyPresses == [["1"], ["1"], ["2"], ["Right"], ["1"]])
    }

    @Test func writesInARowArePausedBetween() async throws {
        // Claude Code 2.1.352 takes keys that reach it together as typed text: two writes with no check between them (a
        // several-choice answer's digits) wait `keyGap` between them, on the writer's sleep; a write after a check does not.
        #expect(ControlRoomWriter.keyGap >= .milliseconds(80) && ControlRoomWriter.keyGap <= .milliseconds(100))
        #expect(ControlRoomWriter.keyGap != ControlRoomWriter.captureGap)
        var marks = AnswerMarks()
        marks.toggle(question: 0, option: 1, allowsSeveral: true)
        marks.toggle(question: 0, option: 3, allowsSeveral: true)
        let steps = AnswerPlan.question([Screens.toppingsAsked], marks: marks)
        try #require(steps.count == 4)
        place("several", pid: 151, waiting: true, screens: [Screens.toppingsAlone])
        let chats = chats
        let clock = clock
        let terminal = terminal
        let pauses = WriterLog()
        let writer = ControlRoomWriter(
            chat: { chats.byID[$0] },
            terminal: { terminal },
            sleep: { duration in
                await clock.sleep(duration)
                let pressed = terminal.keyPresses.count
                await MainActor.run {
                    if duration == ControlRoomWriter.keyGap { pauses.lines.append("after \(pressed) key calls") }
                }
            },
            uptime: { clock.uptime },
            log: { _ in }
        )
        #expect(await writer.answer(steps, sessionID: "several"))
        #expect(terminal.keyPresses == [["1"], ["3"], ["Down", "Down", "Down", "Down", "Enter"]])
        #expect(pauses.lines == ["after 1 key calls", "after 2 key calls"])
    }

    @Test func anAnswerStopsAtTheFirstUnexpectedScreen() async throws {
        var marks = AnswerMarks()
        marks.toggle(question: 0, option: 1, allowsSeveral: false)
        marks.toggle(question: 1, option: 1, allowsSeveral: true)
        let steps = AnswerPlan.question([Screens.lunchAsked, Screens.toppingsAsked], marks: marks)
        try #require(!steps.isEmpty)

        // The first question stays after its key: the second never shows.
        place("stuck", pid: 72, waiting: true, screens: [Screens.twoFirst])
        let started = clock.uptime
        #expect(await !writer.answer(steps, sessionID: "stuck"))
        #expect(terminal.keyPresses == [["1"]])
        // It waited about three seconds for the second question, no more.
        let waited = clock.uptime - started
        #expect(waited >= 3 && waited < 3.5)

        // Another menu than the one expected: nothing is pressed at all.
        place("other", pid: 73, waiting: true, screens: [Screens.lunch])
        #expect(await !writer.answer(steps, sessionID: "other"))
        #expect(terminal.calls(for: "%73").allSatisfy { if case .capture = $0 { true } else { false } })
        #expect(terminal.calls(for: "%73").count == 2)
    }

    @Test func anAnswerStopsWhenAWriteFails() async {
        // Keys that fail: nothing after them.
        place("keys", pid: 74, waiting: true, screens: [Screens.lunch, Screens.empty])
        terminal.failKeys(pane: "%74")
        let steps: [ChatStep] = [.expect(.question(index: 0, count: 1, asked: Screens.lunchAsked)), .keys(["3"]),
                                 .expect(.promptEmpty), .paste("Pasta instead", into: .promptBox)]
        #expect(await !writer.answer(steps, sessionID: "keys"))
        #expect(terminal.pastes.isEmpty)

        // Copy mode: no key goes out.
        place("scrolled", pid: 75, waiting: true, screens: [Screens.lunch])
        terminal.setMode(true, pane: "%75")
        #expect(await !writer.answer(steps, sessionID: "scrolled"))
        #expect(!terminal.calls(for: "%75").contains { if case .keys = $0 { true } else { false } })

        // A paste whose Enter failed ends the answer.
        place("paste", pid: 76, waiting: true, screens: [Screens.lunch, Screens.lunchOtherTyped])
        terminal.setPasteOutcome(.pastedNotSubmitted, pane: "%76")
        let other: [ChatStep] = [.expect(.question(index: 0, count: 1, asked: Screens.lunchAsked)), .keys(["3"]),
                                 .paste("Pasta instead", into: .otherField(index: 0, count: 1, asked: Screens.lunchAsked)),
                                 .keys(["Enter"])]
        #expect(await !writer.answer(other, sessionID: "paste"))
        #expect(terminal.calls(for: "%76").filter { if case .keys = $0 { true } else { false } }.count == 1)

        // Steps that do not start with a check are refused.
        place("unchecked", pid: 77, waiting: true, screens: [Screens.lunch])
        #expect(await !writer.answer([.keys(["1"])], sessionID: "unchecked"))
        #expect(terminal.calls(for: "%77").isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aCheckMakesABoundedNumberOfCaptures() async {
        var marks = AnswerMarks()
        marks.toggle(question: 0, option: 1, allowsSeveral: false)
        marks.toggle(question: 1, option: 1, allowsSeveral: true)
        let steps = AnswerPlan.question([Screens.lunchAsked, Screens.toppingsAsked], marks: marks)
        #expect(ControlRoomWriter.captures(within: .zero) == 2)
        #expect(ControlRoomWriter.captures(within: ControlRoomWriter.stepWait) == 31)

        // A clock that stands still, then one set back at each sleep: the second question never shows, and the check
        // after the key stops after its 31 captures (2 for the first question before it).
        for (index, rate) in [0.0, -1.0].enumerated() {
            clock.rate = rate
            let pane = 110 + Int32(index)
            place("stuck-\(index)", pid: pane, waiting: true, screens: [Screens.twoFirst])
            #expect(await !writer.answer(steps, sessionID: "stuck-\(index)"))
            #expect(terminal.calls(for: "%\(pane)").filter { $0 == .capture("%\(pane)") }.count == 2 + 31)
        }
    }

    @Test func anAnswerChecksCopyModeBeforeEachWrite() async {
        // Copy mode starts after the first key: the paste never goes out.
        place("scrolled", pid: 115, waiting: true, screens: [Screens.lunch])
        terminal.queueModes([false, true], pane: "%115")
        let steps: [ChatStep] = [.expect(.question(index: 0, count: 1, asked: Screens.lunchAsked)), .keys(["3"]),
                                 .paste("Pasta instead", into: .otherField(index: 0, count: 1, asked: Screens.lunchAsked))]
        #expect(await !writer.answer(steps, sessionID: "scrolled"))
        #expect(terminal.keyPresses == [["3"]])
        #expect(terminal.pastes.isEmpty)
    }

    @Test func anAnswerWithABlankPasteOrNoStepsIsRefused() async {
        place("asking", pid: 116, waiting: true, screens: [Screens.lunch])
        let blank: [ChatStep] = [.expect(.question(index: 0, count: 1, asked: Screens.lunchAsked)), .keys(["3"]),
                                 .paste(" \u{1B}\u{7F}\n ", into: .otherField(index: 0, count: 1, asked: Screens.lunchAsked))]
        #expect(await !writer.answer(blank, sessionID: "asking"))
        #expect(await !writer.answer([], sessionID: "asking"))
        #expect(terminal.calls.isEmpty)
        #expect(log.lines == ["answer: stopped at step 3 of 3: blank text"])
    }

    @Test func anAnswerMustStartWithTheScreenItExpects() async {
        // "Anything but this menu" holds on most screens: it can never be the check keys go out after.
        place("anywhere", pid: 117, waiting: true, screens: [Screens.empty])
        let menu = PermissionMenu(yes: 1, alwaysRule: nil, always: nil, no: 2)
        #expect(await !writer.answer([.expect(.notPermission(menu)), .keys(["1"])], sessionID: "anywhere"))
        #expect(terminal.calls.isEmpty)
        #expect(log.lines == ["answer: stopped at step 1 of 2: no check first"])
    }

    @Test func quickAnswersAreForClaudeCodeChatsInTmux() async {
        let steps: [ChatStep] = [.expect(.promptEmpty), .paste("Go on", into: .promptBox)]
        place("codex", pid: 81, agent: .codex, screens: [Screens.codexEmpty])
        chats.byID["outside"] = WritableChat(agent: .claudeCode, pid: 82, isWaiting: true, isInTmux: false)
        terminal.add(pid: 82, pane: "%82", screens: [Screens.empty])

        #expect(await !writer.answer(steps, sessionID: "codex"))
        #expect(await !writer.answer(steps, sessionID: "outside"))
        #expect(await !writer.answer(steps, sessionID: "gone"))
        #expect(terminal.calls.isEmpty)
        #expect(await !makeWriter(terminal: nil).answer(steps, sessionID: "outside"))

        // The words after No… go to a chat the hook still says waits, once its box is empty.
        place("after-no", pid: 83, waiting: true, screens: [Screens.empty, Screens.pasted])
        #expect(await writer.answer(steps, sessionID: "after-no"))
        #expect(terminal.pastes == ["Go on"])
    }

    @Test func aStaleHookSendsNothing() async {
        // The hook says the chat needs you; its permission was already answered in the terminal.
        guard case .permission(let menu) = ChatScreen.recognize(Screens.bash, agent: .claudeCode) else {
            Issue.record("the fixture is no permission menu")
            return
        }
        place("stale", pid: 91, waiting: true, screens: [Screens.empty])

        #expect(await !writer.answer(AnswerPlan.permission(menu, choice: .yes), sessionID: "stale"))
        #expect(await writer.readPermission(sessionID: "stale", tool: "Bash", command: "npm run build", fileName: nil) == nil)
        // A message is skipped all the same: the chat still counts as waiting.
        #expect(await writer.send("Ship it", to: ["stale"]) == SendResult(sent: [], notSent: [("stale", .waitingForYou)]))
        #expect(terminal.keyPresses.isEmpty)
        #expect(terminal.pastes.isEmpty)

        // While the menu shows, the same plan answers it.
        place("asking", pid: 92, waiting: true, screens: [Screens.bash, Screens.empty])
        #expect(await writer.answer(AnswerPlan.permission(menu, choice: .yes), sessionID: "asking"))
        #expect(terminal.keyPresses == [["1"]])
    }

    @Test func readComposerReadsTheBoxAndNeverWrites() async {
        place("empty", pid: 21, screens: [Screens.empty])
        place("draft", pid: 22, screens: [Screens.draft])
        #expect(await writer.readComposer(sessionID: "empty") == .promptEmpty)
        #expect(await writer.readComposer(sessionID: "draft") == .promptWithDraft)
        #expect(await writer.readComposer(sessionID: "gone") == nil)
        #expect(terminal.pastes.isEmpty)
        #expect(terminal.keyPresses.isEmpty)
    }

    @Test func readComposerGivesNothingInCopyModeOrOutsideTmux() async {
        place("copying", pid: 23, screens: [Screens.empty])
        terminal.setMode(true, pane: "%23")
        #expect(await writer.readComposer(sessionID: "copying") == nil)
        place("unsure", pid: 24, screens: [Screens.empty])
        terminal.setMode(nil, pane: "%24")
        #expect(await writer.readComposer(sessionID: "unsure") == nil)
        chats.byID["outside"] = WritableChat(agent: .claudeCode, pid: 25, isWaiting: false, isInTmux: false)
        terminal.add(pid: 25, pane: "%25", screens: [Screens.empty])
        #expect(await writer.readComposer(sessionID: "outside") == nil)
        #expect(await makeWriter(terminal: nil).readComposer(sessionID: "outside") == nil)
        #expect(terminal.calls(for: "%25").isEmpty)
        #expect(terminal.pastes.isEmpty)
        #expect(terminal.keyPresses.isEmpty)
    }

    @Test func readComposerNeedsTwoAgreeingCaptures() async {
        place("changing", pid: 26, screens: [Screens.empty])
        terminal.queue([Screens.empty, Screens.draft], pane: "%26")
        #expect(await writer.readComposer(sessionID: "changing") == .unknown)
        place("failing", pid: 27, screens: [Screens.empty])
        terminal.queue([nil], pane: "%27")
        #expect(await writer.readComposer(sessionID: "failing") == nil)
    }

    @Test func readPermissionReadsTheWaitingCallsMenu() async {
        place("asking", pid: 93, waiting: true, screens: [Screens.bash])

        let menu = await writer.readPermission(sessionID: "asking", tool: "Bash", command: "npm run build", fileName: nil)
        #expect(menu?.yes == 1)
        #expect(menu?.always == 2)
        #expect(menu?.alwaysRule == "npm run build *")
        #expect(menu?.no == 4)
        // Another call's menu, a tool it does not show, or a screen caught changing.
        #expect(await writer.readPermission(sessionID: "asking", tool: "Bash", command: "npm test", fileName: nil) == nil)
        #expect(await writer.readPermission(sessionID: "asking", tool: "Edit", command: nil, fileName: "notes.md") == nil)
        terminal.queue([Screens.halfDrawn], pane: "%93")
        #expect(await writer.readPermission(sessionID: "asking", tool: "Bash", command: "npm run build", fileName: nil) == nil)
        // Not for Codex, chats outside tmux or ended ones; nothing is ever written.
        place("codex", pid: 94, agent: .codex, waiting: true, screens: [Screens.bash])
        #expect(await writer.readPermission(sessionID: "codex", tool: "Bash", command: "npm run build", fileName: nil) == nil)
        #expect(await writer.readPermission(sessionID: "gone", tool: "Bash", command: "npm run build", fileName: nil) == nil)
        #expect(terminal.pastes.isEmpty)
        #expect(terminal.keyPresses.isEmpty)
    }

    // MARK: The Enter after a paste (C47)

    @Test func aMenuThatOpensAfterThePasteGetsNoEnter() async {
        // A permission opens right after the paste: the text sits in it, and no Enter confirms its `1. Yes`.
        place("permission", pid: 131, screens: [Screens.empty, Screens.bash])
        let started = clock.uptime
        #expect(await writer.send("Ship it", to: ["permission"])
                == SendResult(sent: [], notSent: [("permission", .couldNotBeReached)]))
        // It waited about the check's budget after the first check, no more.
        let waited = clock.uptime - started
        #expect(waited >= 2 && waited < 2.5)

        // A question, a Codex menu, a box that never showed the paste.
        place("question", pid: 132, screens: [Screens.empty, Screens.lunch])
        place("codex", pid: 133, agent: .codex, screens: [Screens.codexEmpty, Screens.codexMenu])
        place("unseen", pid: 134, screens: [Screens.empty])
        #expect(await writer.send("Ship it", to: ["question", "codex", "unseen"]) == SendResult(sent: [], notSent: [
            ("question", .couldNotBeReached), ("codex", .couldNotBeReached), ("unseen", .couldNotBeReached),
        ]))
        // Pasted once each, never again, and never submitted.
        #expect(terminal.pastes == Array(repeating: "Ship it", count: 4))
        #expect(terminal.enters.isEmpty)
    }

    @Test func aSteadyDraftGetsEnter() async {
        place("a", pid: 135, screens: [Screens.empty, Screens.pasted])
        place("codex", pid: 136, agent: .codex, screens: [Screens.codexEmpty, Screens.codexPasted])
        // `!` turns Claude Code's box to bash mode, which reads as unknown: no menu, so Enter goes.
        place("bash", pid: 137, screens: [Screens.empty, Screens.bashMode])

        #expect(await writer.send("Ship it", to: ["a", "codex", "bash"])
                == SendResult(sent: ["a", "codex", "bash"], notSent: []))
        #expect(terminal.enters == ["%135", "%136", "%137"])
        // After the paste: the mode, two captures that agree, then Enter.
        #expect(Array(terminal.calls(for: "%135").suffix(5)) == [
            .paste("Ship it", pane: "%135"), .mode("%135"), .capture("%135"), .capture("%135"), .enter(pane: "%135"),
        ])
    }

    @Test func enterWaitsForTwoCapturesThatAgree() async {
        // A permission flashes between two drafts: Enter waits for two drafts in a row.
        place("flash", pid: 138, screens: [Screens.empty, Screens.pasted])
        terminal.queue([Screens.pasted, Screens.bash], pane: "%138", afterWrites: 1)
        #expect(await writer.send("Ship it", to: ["flash"]) == SendResult(sent: ["flash"], notSent: []))
        #expect(terminal.calls(for: "%138").filter { $0 == .capture("%138") }.count == 2 + 4)
        #expect(terminal.enters == ["%138"])
    }

    @Test func copyModeOrAWaitBeforeTheEnterLeavesTheTextInTheBox() async {
        // Copy mode starts after the paste.
        place("scrolled", pid: 139, screens: [Screens.empty, Screens.pasted])
        terminal.queueModes([false, false, true], pane: "%139")
        #expect(await writer.send("Ship it", to: ["scrolled"])
                == SendResult(sent: [], notSent: [("scrolled", .couldNotBeReached)]))

        // The hook says the chat needs you once the text is pasted.
        place("asking", pid: 140, screens: [Screens.empty, Screens.pasted])
        let chats = chats
        let clock = clock
        let sleeps = WriterLog()
        let writer = ControlRoomWriter(
            chat: { chats.byID[$0] },
            terminal: { [terminal] in terminal },
            sleep: { duration in
                await clock.sleep(duration)
                await MainActor.run {
                    sleeps.lines.append("slept")
                    // The first sleep is the check before the paste; the second comes after it.
                    if sleeps.lines.count == 2 { chats.byID["asking"]?.isWaiting = true }
                }
            },
            uptime: { clock.uptime },
            log: { _ in }
        )
        #expect(await writer.send("Ship it", to: ["asking"]) == SendResult(sent: [], notSent: [("asking", .couldNotBeReached)]))
        #expect(terminal.pastes == ["Ship it", "Ship it"])
        #expect(terminal.enters.isEmpty)
    }

    @Test func theWordsAfterNoGetEnterOnlyInTheBox() async {
        let steps: [ChatStep] = [.expect(.promptEmpty), .paste("Pasta instead", into: .promptBox)]
        place("box", pid: 141, waiting: true, screens: [Screens.empty, Screens.pasted])
        #expect(await writer.answer(steps, sessionID: "box"))
        #expect(terminal.enters == ["%141"])

        // A menu opened after the paste: no Enter, and the answer failed.
        place("menu", pid: 142, waiting: true, screens: [Screens.empty, Screens.bash])
        #expect(await !writer.answer(steps, sessionID: "menu"))
        #expect(terminal.enters == ["%141"])
        #expect(log.lines.last == "answer: stopped at step 2 of 2: not submitted")
    }

    @Test func otherGetsEnterOnlyInItsQuestion() async throws {
        var marks = AnswerMarks()
        marks.toggle(question: 0, option: 3, allowsSeveral: false)
        marks.other[0] = "Somewhere sunny"
        let steps = AnswerPlan.question([Screens.lunchAsked], marks: marks)
        try #require(!steps.isEmpty)

        // The digit focuses the field and the paste fills it: Enter sends.
        place("typed", pid: 143, waiting: true,
              screens: [Screens.lunch, Screens.lunchOtherTyped, Screens.lunchOtherTyped, Screens.empty])
        #expect(await writer.answer(steps, sessionID: "typed"))
        #expect(terminal.enters == ["%143"])

        // The menu still shows as it first did (the digit did not take): Enter would pick Noodles.
        place("untouched", pid: 144, waiting: true, screens: [Screens.lunch])
        #expect(await !writer.answer(steps, sessionID: "untouched"))
        // A permission took the screen after the paste.
        place("permission", pid: 145, waiting: true, screens: [Screens.lunch, Screens.lunchOtherTyped, Screens.bash])
        #expect(await !writer.answer(steps, sessionID: "permission"))
        // The field took the digit but not the paste: it stays empty.
        place("empty", pid: 147, waiting: true, screens: [Screens.lunch, Screens.lunchOtherFocused])
        #expect(await !writer.answer(steps, sessionID: "empty"))
        #expect(terminal.enters == ["%143"])
        #expect(terminal.pastes == Array(repeating: "Somewhere sunny", count: 4))
    }

    @Test func otherInTheSecondOfTwoQuestions() async throws {
        var marks = AnswerMarks()
        marks.toggle(question: 0, option: 1, allowsSeveral: false)
        marks.toggle(question: 1, option: 4, allowsSeveral: true)
        marks.other[1] = "Extra cheese"
        let steps = AnswerPlan.question([Screens.lunchAsked, Screens.toppingsAsked], marks: marks)
        try #require(!steps.isEmpty)
        // `1`, then Down to the field, the paste and its Enter (to Next), Enter (to the review), and `1`.
        place("two", pid: 146, waiting: true, screens: [
            Screens.twoFirst, Screens.twoSecond, Screens.twoSecondOther(nil), Screens.twoSecondOtherTyped,
            Screens.twoSecondOtherTyped, Screens.twoReview, Screens.empty,
        ])

        #expect(await writer.answer(steps, sessionID: "two"))
        #expect(terminal.keyPresses == [["1"], ["Down", "Down", "Down"], ["Enter"], ["1"]])
        #expect(terminal.enters == ["%146"])
    }

    // MARK: A pane shared with another chat

    @Test func aChatWhosePaneRunsAnotherChatIsNotWrittenTo() async {
        // A `claude -p` started from its parent's Bash tool: its process walks up to the parent's pane, whose empty
        // working box would pass the screen check.
        place("nested", pid: 150, screens: [Screens.empty, Screens.pasted])
        chats.byID["nested"]?.otherProcesses = [151, 152]
        terminal.addProcess(151, pane: "%150")
        terminal.addProcess(152, pane: "%152")
        #expect(await writer.send("Ship it", to: ["nested"]) == SendResult(sent: [], notSent: [("nested", .couldNotBeReached)]))
        #expect(await !writer.answer([.expect(.promptEmpty), .paste("Go on", into: .promptBox)], sessionID: "nested"))
        place("asking", pid: 153, waiting: true, screens: [Screens.bash])
        chats.byID["asking"]?.otherProcesses = [154]
        terminal.addProcess(154, pane: "%153")
        #expect(await writer.readPermission(sessionID: "asking", tool: "Bash", command: "npm run build", fileName: nil) == nil)
        #expect(await !writer.answer([.expect(.permission(PermissionMenu(yes: 1, alwaysRule: nil, always: nil, no: 2))),
                                      .keys(["1"])], sessionID: "asking"))
        // Refused before its screen is read.
        #expect(!terminal.calls.contains { if case .capture = $0 { true } else { false } })
        #expect(terminal.pastes.isEmpty && terminal.keyPresses.isEmpty)
        #expect(log.lines.last == "answer: stopped at step 1 of 2: pane shared with another chat")

        // Other chats in other panes, or in none: written to. Panes that cannot be listed: refused.
        place("alone", pid: 155, screens: [Screens.empty, Screens.pasted])
        chats.byID["alone"]?.otherProcesses = [152, 156]
        #expect(await writer.send("Ship it", to: ["alone"]) == SendResult(sent: ["alone"], notSent: []))
        terminal.failPanes()
        place("unlisted", pid: 157, screens: [Screens.empty, Screens.pasted])
        chats.byID["unlisted"]?.otherProcesses = [152]
        #expect(await writer.send("Ship it", to: ["unlisted"]) == SendResult(sent: [], notSent: [("unlisted", .couldNotBeReached)]))
        #expect(terminal.pastes == ["Ship it"])
    }

    @Test func readComposerRefusesAPaneAnotherChatRunsIn() async {
        place("nested", pid: 160, screens: [Screens.empty])
        chats.byID["nested"]?.otherProcesses = [161]
        terminal.addProcess(161, pane: "%160")
        #expect(await writer.readComposer(sessionID: "nested") == nil)
        #expect(!terminal.calls.contains { if case .capture = $0 { true } else { false } })
    }

    // MARK: The line of a reached plan limit (dialogs spec §5)

    @Test func aReachedLimitNeedsTwoCapturesThatShowIt() async {
        place("limited", pid: 170, screens: [Screens.limitReached])
        #expect(await writer.showsUsageLimit(sessionID: "limited"))
        #expect(terminal.calls(for: "%170").filter { $0 == .capture("%170") }.count == 2)
        #expect(clock.slept == [ControlRoomWriter.captureGap])

        place("working", pid: 171, screens: [Screens.working("✻ Pondering…")])
        #expect(await !writer.showsUsageLimit(sessionID: "working"))
        // Shown once only, either way round, or a capture that fails.
        place("gone-since", pid: 172, screens: [Screens.empty])
        terminal.queue([Screens.limitReached], pane: "%172")
        #expect(await !writer.showsUsageLimit(sessionID: "gone-since"))
        place("just-came", pid: 173, screens: [Screens.limitReached])
        terminal.queue([Screens.empty], pane: "%173")
        #expect(await !writer.showsUsageLimit(sessionID: "just-came"))
        place("failing", pid: 174, screens: [Screens.limitReached])
        terminal.queue([Screens.limitReached, nil], pane: "%174")
        #expect(await !writer.showsUsageLimit(sessionID: "failing"))

        #expect(terminal.pastes.isEmpty && terminal.keyPresses.isEmpty)
        #expect(log.lines.isEmpty)
    }

    @Test func aLimitIsReadOnlyInAClaudeChatsOwnPane() async {
        chats.byID["outside"] = WritableChat(agent: .claudeCode, pid: 175, isWaiting: false, isInTmux: false)
        terminal.add(pid: 175, pane: "%175", screens: [Screens.limitReached])
        place("codex", pid: 176, agent: .codex, screens: [Screens.limitReached])
        place("nested", pid: 177, screens: [Screens.limitReached])
        chats.byID["nested"]?.otherProcesses = [178]
        terminal.addProcess(178, pane: "%177")
        place("copying", pid: 179, screens: [Screens.limitReached])
        terminal.setMode(true, pane: "%179")
        for id in ["outside", "codex", "nested", "copying", "ended"] {
            #expect(await !writer.showsUsageLimit(sessionID: id), "\(id)")
        }
        #expect(await !makeWriter(terminal: nil).showsUsageLimit(sessionID: "codex"))
        #expect(!terminal.calls.contains { if case .capture = $0 { true } else { false } })
    }

    @Test func aReadingNotWantedAnyMoreMakesNoFurtherCall() async {
        chats.byID["limited"] = WritableChat(agent: .claudeCode, pid: 182, isWaiting: false, isInTmux: true, otherProcesses: [183])
        // Its pane, the other chats' panes, the mode and two captures.
        for wanted in 0...4 {
            let terminal = FakeChatTerminal()
            terminal.add(pid: 182, pane: "%182", screens: [Screens.limitReached])
            let shown = await makeWriter(terminal: terminal).showsUsageLimit(sessionID: "limited") { terminal.calls.count < wanted }
            #expect(!shown)
            #expect(terminal.calls.count == wanted)
        }
        terminal.add(pid: 182, pane: "%182", screens: [Screens.limitReached])
        #expect(await writer.showsUsageLimit(sessionID: "limited") { true })
        #expect(terminal.calls == [.pane(182), .panes([183]), .mode("%182"), .capture("%182"), .capture("%182")])
    }

    @Test(.timeLimit(.minutes(1))) func readingForALimitHoldsNoWriteUp() async {
        place("limited", pid: 180, screens: [Screens.limitReached])
        place("open", pid: 181, screens: [Screens.empty, Screens.pasted])
        let writer = writer
        let (held, hold) = AsyncStream.makeStream(of: Void.self)
        let (reached, reach) = AsyncStream.makeStream(of: Void.self)
        let terminal = terminal
        // The reading stops in its first capture; the write's captures go on.
        terminal.captureGate = {
            terminal.captureGate = nil
            reach.yield()
            for await _ in held { break }
        }
        let reading = Task { await writer.showsUsageLimit(sessionID: "limited") }
        for await _ in reached { break }
        #expect(await writer.send("Ship it", to: ["open"]) == SendResult(sent: ["open"], notSent: []))
        hold.yield()
        #expect(await reading.value)
    }

    // MARK: Privacy

    @Test func logsCarryNoText() async {
        place("chat-open", pid: 101, screens: [Screens.empty, Screens.pasted])
        place("chat-typed", pid: 102, screens: [Screens.draft])
        place("chat-waiting", pid: 103, waiting: true,
              screens: [Screens.lunch, Screens.lunchOtherTyped, Screens.lunchOtherTyped, Screens.empty])
        place("chat-asking", pid: 104, waiting: true, screens: [Screens.bash])

        let result = await writer.send("Secret plan: ship the garden", to: ["chat-open", "chat-typed", "chat-waiting", "chat-gone"])
        var marks = AnswerMarks()
        marks.toggle(question: 0, option: 3, allowsSeveral: false)
        marks.other[0] = "Secret pasta"
        #expect(await writer.answer(AnswerPlan.question([Screens.lunchAsked], marks: marks), sessionID: "chat-waiting"))
        #expect(await !writer.answer([.expect(.promptEmpty), .paste("Secret words", into: .promptBox)], sessionID: "chat-asking"))
        _ = await writer.readPermission(sessionID: "chat-asking", tool: "Bash", command: "npm run build", fileName: nil)

        #expect(log.lines == [
            "send: sent to 1 of 4 chats; not sent: waitingForYou 1, ended 1, somethingTyped 1",
            "answer: 3 steps done",
            "answer: stopped at step 1 of 2: screen",
        ])
        let secrets = ["Secret", "ship the garden", "pasta", "half a thought", "Tidy up", "Noodles", "npm run build",
                       "chat-", "%10"]
        for line in log.lines {
            for secret in secrets {
                #expect(!line.localizedCaseInsensitiveContains(secret), "a log line holds \(secret)")
            }
        }
        // The result names session IDs and reasons, nothing else.
        for text in [String(describing: result), String(reflecting: result), { var out = ""; dump(result, to: &out); return out }()] {
            #expect(!text.contains("Secret"))
            #expect(text.contains("chat-typed"))
        }
    }
}
