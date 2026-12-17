import Foundation
import Testing
@testable import Workdeck

/// Made-up screens with the structure Claude Code 2.1.349 and Codex 0.162.1 draw, as `tmux capture-pane -p -e` gives
/// them (the fixtures of `ChatScreenTests`).
private enum Screens {
    static let nbsp = "\u{A0}"
    static func dim(_ text: String) -> String { "\u{1B}[2m\(text)\u{1B}[0m" }
    static func bold(_ text: String) -> String { "\u{1B}[1m\(text)\u{1B}[0m" }
    static func gray(_ text: String) -> String { "\u{1B}[38;5;248m\(text)\u{1B}[39m" }
    static let rule = "\u{1B}[38;5;244m" + String(repeating: "─", count: 60) + "\u{1B}[39m"
    static let padding = ["", "", ""]

    static let history = [
        "\u{1B}[38;5;174m ▐▛███▜▌\u{1B}[39m   Claude Code v2.1.349",
        "",
        "❯ Tidy up the readme",
        "",
        "\u{1B}[38;5;231m⏺ \u{1B}[39mThe readme is tidy now.",
        "",
        "\u{1B}[38;5;248m✻ Worked for 3s\u{1B}[39m",
        "",
    ]
    static let claudeFooter = ["\u{1B}[39m  \u{1B}[38;5;248m5h 12%\u{1B}[39m", "  \u{1B}[38;5;248m⏸ manual mode on\u{1B}[39m"]

    static func claudeBox(_ box: String, above: [String] = history, footer: [String] = claudeFooter) -> [String] {
        above + [rule, "\u{1B}[39m" + box, rule] + footer + padding
    }

    static let empty = claudeBox("❯" + nbsp + dim("Try \"fix the flaky test\""))
    static let draft = claudeBox("❯" + nbsp + "half a thought")
    /// While the agent works its spinner moves: two captures differ, the box stays empty.
    static func working(_ spinner: String) -> [String] {
        claudeBox("❯" + nbsp, above: history + ["\u{1B}[38;5;174m\(spinner)\u{1B}[39m"],
                  footer: ["  5h 12%", "  ⏸ manual mode on · esc to interrupt"])
    }
    /// The box without its bottom rule.
    static let halfDrawn = history + [rule, "❯" + nbsp] + padding
    static let unknown = claudeBox("❯" + nbsp, footer: ["  5h 12%", "  -- NORMAL --"])

    static let codexEmpty: [String] = [
        "\u{1B}[38;2;99;168;248m>_ \u{1B}[1m\u{1B}[39mOpenAI Codex\u{1B}[0;2m (v0.162.1)\u{1B}[0m",
        "",
        "\u{1B}[1;2m› \u{1B}[0mRename the helper",
        "",
        "\u{1B}[2m• \u{1B}[0mRenamed it.",
        "",
        "\u{1B}[2m  Worked for 3s • 10:02",
        "\u{1B}[0m",
        "",
        "\u{1B}[1m›\u{1B}[0m " + dim("Explain this codebase"),
        "",
        "  \u{1B}[38;2;246;226;183mmodel-x high\u{1B}[39m · ~/code/garden",
        "\u{1B}[39m  \u{1B}[1m?\u{1B}[0m for shortcuts",
    ] + padding

    // MARK: Permission

    static let bash = history + ["\u{1B}[38;5;153m" + String(repeating: "─", count: 60), " " + bold("Bash command"),
                                 " \u{1B}[38;5;248mBuild the app\u{1B}[39m", "",
                                 "\u{1B}[38;5;239m" + String(repeating: "╌", count: 60) + "\u{1B}[39m",
                                 " \u{1B}[39mnpm run build",
                                 "\u{1B}[38;5;239m" + String(repeating: "╌", count: 60) + "\u{1B}[39m",
                                 "", " \u{1B}[39mDo you want to proceed?",
                                 " ❯ 1. Yes",
                                 "   2. Yes, and don’t ask again for: npm run build *",
                                 "   3. Yes, and switch to auto mode · auto mode handles these prompts for you",
                                 "   4. No",
                                 "", " \u{1B}[38;5;248mtab to amend · ctrl+x r to report unwanted prompt · esc to cancel\u{1B}[39m"]
        + padding

    // MARK: Questions

    static func question(header: String, lines: [String], options: [String], submit: String? = nil,
                         footer: String = "↑/↓ to navigate · enter to select · esc to cancel") -> [String] {
        let rows = options + (submit.map { ["\u{1B}[38;5;248m       \u{1B}[1m\u{1B}[39m\($0)\u{1B}[0m"] } ?? [])
        return history + ["\u{1B}[49m" + String(repeating: "─", count: 60), header, ""] + lines + rows
            + ["", "  \u{1B}[38;5;248m\(footer)\u{1B}[39m"] + padding
    }

    static let lunchOptions = [
        "  \u{1B}[38;5;153m❯ \u{1B}[38;5;248m1. \u{1B}[38;5;153mNoodles\u{1B}[39m",
        "       \u{1B}[38;5;248mQuick and warm.\u{1B}[39m",
        "\u{1B}[38;5;248m    2. \u{1B}[39mSalad",
        "       \u{1B}[38;5;248mLight and fresh, a little dull.\u{1B}[39m",
        "\u{1B}[38;5;248m    3. Type something else\u{1B}[39m",
    ]
    static let toppings = [
        "  \u{1B}[38;5;153m❯ \u{1B}[38;5;248m1. \u{1B}[39m[ ] \u{1B}[38;5;153mOlives\u{1B}[39m",
        "           \u{1B}[38;5;248mSalty.\u{1B}[39m",
        "    \u{1B}[38;5;248m2. \u{1B}[39m[ ] Basil",
        "           \u{1B}[38;5;248mFragrant.\u{1B}[39m",
        "\u{1B}[38;5;248m    3. \u{1B}[39m[ ] Chili flakes",
        "    \u{1B}[38;5;248m4. \u{1B}[39m[ ] \u{1B}[38;5;248mType something else\u{1B}[39m",
    ]

    static let lunch = question(header: "  " + bold("Ask ") + gray("· ") + "Lunch", lines: ["  Where should we eat today?"],
                                options: lunchOptions)

    static let switching = "↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel"
    static let twoFirst = question(header: "  \u{1B}[1mAsk \u{1B}[7m Pizza \u{1B}[0m  Toppings   Submit",
                                   lines: ["  Where should we eat today?"], options: lunchOptions, footer: switching)
    static let twoSecond = question(header: "  \u{1B}[1mAsk  \u{1B}[0mPizza ✔  \u{1B}[1;7m Toppings \u{1B}[0m  Submit",
                                    lines: ["  Which toppings go on the pizza?"], options: toppings, submit: "Next",
                                    footer: "↑/↓ to navigate · ←/→ to switch · space to toggle · esc to cancel")
    static let twoReview = history + ["\u{1B}[49m" + String(repeating: "─", count: 60),
                                      "  \u{1B}[1mAsk  \u{1B}[0mPizza ✔   Toppings ✔  \u{1B}[1;7m Submit \u{1B}[0m", "",
                                      "  " + bold("Pizza:     ") + "Noodles",
                                      "  " + bold("Toppings:  ") + "Olives, Basil", "",
                                      "  \u{1B}[38;5;153m❯ \u{1B}[38;5;248m1. \u{1B}[38;5;153mSubmit answers\u{1B}[39m",
                                      "\u{1B}[38;5;153m    \u{1B}[38;5;248m2. \u{1B}[39mCancel", "",
                                      "  \u{1B}[38;5;248m\(switching)\u{1B}[39m"] + padding

    static let lunchAsked = AskedQuestion(header: "Lunch", question: "Where should we eat today?", options: [
        AskedOption(label: "Noodles", detail: "Quick and warm."),
        AskedOption(label: "Salad", detail: "Light and fresh, a little dull."),
    ], allowsSeveral: false)
    static let toppingsAsked = AskedQuestion(header: "Toppings", question: "Which toppings go on the pizza?", options: [
        AskedOption(label: "Olives", detail: "Salty."),
        AskedOption(label: "Basil", detail: "Fragrant."),
        AskedOption(label: "Chili flakes", detail: nil),
    ], allowsSeveral: true)
}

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
        place("open", pid: 13, screens: [Screens.empty])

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
        place("empty", pid: 25, screens: [Screens.empty])
        place("codex", pid: 26, agent: .codex, screens: [Screens.codexEmpty])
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
        // Each screen was read twice, a moment apart, before anything was written.
        #expect(terminal.calls(for: "%25").filter { $0 == .capture("%25") }.count == 2)
        #expect(clock.slept.allSatisfy { $0 == ControlRoomWriter.captureGap })
        #expect(clock.slept.count == ids.count)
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
        place("working", pid: 41, screens: [Screens.working("· Pondering…")])
        terminal.queue([Screens.working("✢ Pondering…")], pane: "%41")

        #expect(await writer.send("Ship it", to: ["working"]) == SendResult(sent: ["working"], notSent: []))
    }

    @Test func aFailedPasteIsCouldNotBeReached() async {
        place("failed", pid: 51, screens: [Screens.empty])
        terminal.setPasteOutcome(.failed, pane: "%51")
        place("half", pid: 52, screens: [Screens.empty])
        terminal.setPasteOutcome(.pastedNotSubmitted, pane: "%52")
        place("nothing", pid: 53, screens: [Screens.empty])
        terminal.setPasteOutcome(.empty, pane: "%53")
        // No pane runs the process, the mode cannot be told, the screen cannot be read.
        chats.byID["lost"] = WritableChat(agent: .claudeCode, pid: 54, isWaiting: false, isInTmux: true)
        place("modeless", pid: 55, screens: [Screens.empty])
        terminal.setMode(nil, pane: "%55")
        place("unreadable", pid: 56, screens: [])
        place("fine", pid: 57, screens: [Screens.empty])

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
        place("b", pid: 61, screens: [Screens.empty])
        place("a", pid: 62, screens: [Screens.empty])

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
        place("a", pid: 68, screens: [Screens.empty])
        place("b", pid: 69, screens: [Screens.draft])
        place("c", pid: 70, screens: [Screens.empty])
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
        #expect(reported[0].callsSoFar == calls.lastIndex(of: .paste("Ship it", pane: "%68")).map { $0 + 1 })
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
        place("a", pid: 65, screens: [Screens.empty])
        place("b", pid: 66, screens: [Screens.empty])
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
        let second = Task { await writer.answer([.expect(.promptEmpty), .paste("two")], sessionID: "b") }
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
        place("q", pid: 71, waiting: true,
                    screens: [Screens.twoFirst, Screens.twoSecond, Screens.twoSecond, Screens.twoReview, Screens.empty])
        terminal.queue([Screens.halfDrawn], pane: "%71", afterWrites: 1)

        #expect(await writer.answer(steps, sessionID: "q"))
        #expect(terminal.keyPresses == [["1"], ["1", "2"], ["Right"], ["1"]])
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
                                 .expect(.promptEmpty), .paste("Pasta instead")]
        #expect(await !writer.answer(steps, sessionID: "keys"))
        #expect(terminal.pastes.isEmpty)

        // Copy mode: no key goes out.
        place("scrolled", pid: 75, waiting: true, screens: [Screens.lunch])
        terminal.setMode(true, pane: "%75")
        #expect(await !writer.answer(steps, sessionID: "scrolled"))
        #expect(!terminal.calls(for: "%75").contains { if case .keys = $0 { true } else { false } })

        // A paste that was not submitted ends the answer.
        place("paste", pid: 76, waiting: true, screens: [Screens.lunch, Screens.lunch, Screens.empty])
        terminal.setPasteOutcome(.pastedNotSubmitted, pane: "%76")
        let other: [ChatStep] = [.expect(.question(index: 0, count: 1, asked: Screens.lunchAsked)), .keys(["3"]),
                                 .paste("Pasta instead"), .keys(["Enter"])]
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
                                 .paste("Pasta instead")]
        #expect(await !writer.answer(steps, sessionID: "scrolled"))
        #expect(terminal.keyPresses == [["3"]])
        #expect(terminal.pastes.isEmpty)
    }

    @Test func anAnswerWithABlankPasteOrNoStepsIsRefused() async {
        place("asking", pid: 116, waiting: true, screens: [Screens.lunch])
        let blank: [ChatStep] = [.expect(.question(index: 0, count: 1, asked: Screens.lunchAsked)), .keys(["3"]),
                                 .paste(" \u{1B}\u{7F}\n ")]
        #expect(await !writer.answer(blank, sessionID: "asking"))
        #expect(await !writer.answer([], sessionID: "asking"))
        #expect(terminal.calls.isEmpty)
        #expect(log.lines == ["answer: stopped at step 3 of 3: blank text"])
    }

    @Test func quickAnswersAreForClaudeCodeChatsInTmux() async {
        let steps: [ChatStep] = [.expect(.promptEmpty), .paste("Go on")]
        place("codex", pid: 81, agent: .codex, screens: [Screens.codexEmpty])
        chats.byID["outside"] = WritableChat(agent: .claudeCode, pid: 82, isWaiting: true, isInTmux: false)
        terminal.add(pid: 82, pane: "%82", screens: [Screens.empty])

        #expect(await !writer.answer(steps, sessionID: "codex"))
        #expect(await !writer.answer(steps, sessionID: "outside"))
        #expect(await !writer.answer(steps, sessionID: "gone"))
        #expect(terminal.calls.isEmpty)
        #expect(await !makeWriter(terminal: nil).answer(steps, sessionID: "outside"))

        // The words after No… go to a chat the hook still says waits, once its box is empty.
        place("after-no", pid: 83, waiting: true, screens: [Screens.empty])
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

    // MARK: Privacy

    @Test func logsCarryNoText() async {
        place("chat-open", pid: 101, screens: [Screens.empty])
        place("chat-typed", pid: 102, screens: [Screens.draft])
        place("chat-waiting", pid: 103, waiting: true, screens: [Screens.lunch, Screens.lunch, Screens.empty])
        place("chat-asking", pid: 104, waiting: true, screens: [Screens.bash])

        let result = await writer.send("Secret plan: ship the garden", to: ["chat-open", "chat-typed", "chat-waiting", "chat-gone"])
        var marks = AnswerMarks()
        marks.toggle(question: 0, option: 3, allowsSeveral: false)
        marks.other[0] = "Secret pasta"
        #expect(await writer.answer(AnswerPlan.question([Screens.lunchAsked], marks: marks), sessionID: "chat-waiting"))
        #expect(await !writer.answer([.expect(.promptEmpty), .paste("Secret words")], sessionID: "chat-asking"))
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
