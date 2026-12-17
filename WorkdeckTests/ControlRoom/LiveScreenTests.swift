import Foundation
import Testing
@testable import Workdeck

/// `make verify-screens` (docs/testing.md): Control Room's screen recognizers against the `claude` installed here, so a
/// screen a new Claude Code version changed is caught in minutes instead of in a user's chats. It does nothing unless
/// `WORKDECK_VERIFY_SCREENS=1` (`TEST_RUNNER_WORKDECK_VERIFY_SCREENS=1` from `make`): it is the one test that runs a real
/// `claude`, with the account a login shell's `claude` uses and a few short haiku turns.
///
/// One chat in a new temporary folder on a tmux server of its own (`workdeck-test-<random>`, Workdeck's configuration,
/// never the `workdeck` socket), named with `/rename`, at 53 and then 120 columns. It reaches the screens one by one with
/// its own test prompts and checks each capture with `ChatScreen.recognize` (and `shows`, `holdingPaste`): recognized,
/// not recognized (the test fails), or not reached (the model did something else twice, or a setting skipped the
/// screen: a warning). The chat ends with `/exit`, then the server is killed and the folder removed, in every outcome.
/// A capture's text is never printed or kept: a screen not recognized prints its lines' shapes only.
@MainActor
@Suite(.serialized, .enabled(if: LiveScreenSwitch.isOn))
struct LiveScreenTests {
    @Test(.timeLimit(.minutes(20))) func theInstalledClaudesScreensAreRecognized() async throws {
        let tmux = try #require(WorkdeckTmuxController.installedTmux(), "make verify-screens needs tmux")
        let chat = LiveChat(tmux: tmux)
        defer { chat.tearDown() }
        try chat.start()
        let report = LiveReport()
        let check = LiveCheck(chat: chat, report: report)
        await check.run()
        await chat.exit()
        report.printSummary()
        for failure in report.failures {
            Issue.record("not recognized: \(failure)")
        }
    }
}

/// Set by `make verify-screens`; without it the suite is skipped.
nonisolated enum LiveScreenSwitch {
    static var isOn: Bool { ProcessInfo.processInfo.environment["WORKDECK_VERIFY_SCREENS"] == "1" }
}

// MARK: - The chat

/// One `claude --model haiku` in a new temporary folder, on a tmux server of the test's own.
@MainActor
private final class LiveChat {
    let tmux: URL
    let socket = "workdeck-test-" + String(format: "%08x", UInt32.random(in: .min ... .max))
    let session = "verify-screens"
    let folder = makeTemporaryDirectory()
    private var target: String { "=" + session + ":" }

    init(tmux: URL) {
        self.tmux = tmux
    }

    func start() throws {
        try #require(socket != WorkdeckTmux.socketName && socket.hasPrefix("workdeck-test-"))
        let configuration = folder.appending(path: "tmux.conf")
        try WorkdeckTmux.configuration.write(to: configuration, atomically: true, encoding: .utf8)
        let chatFolder = folder.appending(path: "chat")
        try FileManager.default.createDirectory(at: chatFolder, withIntermediateDirectories: true)
        // As the app starts a chat in its tmux: Claude Code's session variables dropped, a login shell, true color.
        let script = folder.appending(path: "run.zsh")
        try """
        unset -m 'CLAUDE*'
        cd \(ShellCommand.quoted(chatFolder.path)) || exit 1
        exec /bin/zsh -il -c 'CLAUDE_CODE_TMUX_TRUECOLOR=1 exec claude --model haiku'

        """.write(to: script, atomically: true, encoding: .utf8)
        let start = ["/usr/bin/env", "-u", "TMUX", "-u", "TMUX_TMPDIR", tmux.path, "-u", "-L", socket,
                     "-f", configuration.path, "new-session", "-d", "-s", session, "-x", "53", "-y", "50",
                     "/bin/zsh " + ShellCommand.quoted(script.path)]
        let result = try #require(TmuxSessions.runProcess(start))
        try #require(result.status == 0, "the test's tmux session did not start")
    }

    @discardableResult
    private func call(_ command: [String], input: Data? = nil) -> TmuxCallResult? {
        TmuxSessions.runProcess(WorkdeckTmux.clientArguments(tmux, command, socketName: socket), input: input)
    }

    var isRunning: Bool { call(["has-session", "-t", "=" + session])?.status == 0 }

    /// The visible screen with its attributes, as the writer captures it.
    func capture() -> [String] {
        guard let result = call(["capture-pane", "-p", "-e", "-t", target]), result.status == 0 else { return [] }
        var lines = result.output.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    func type(_ text: String) { call(["send-keys", "-t", target, "-l", text]) }
    func press(_ keys: String...) { call(["send-keys", "-t", target] + keys) }

    /// As the writer pastes: a buffer, then a bracketed paste that deletes it.
    func paste(_ text: String) {
        let name = "verify-screens-" + UUID().uuidString
        call(["load-buffer", "-b", name, "-"], input: Data(text.utf8))
        call(["paste-buffer", "-p", "-d", "-b", name, "-t", target])
    }

    func resize(columns: Int) { call(["resize-window", "-t", target, "-x", String(columns), "-y", "50"]) }

    /// `/exit` from the box (a menu cancelled first), then up to 10 s for the chat to end.
    func exit() async {
        guard isRunning else { return }
        press("Escape")
        try? await Task.sleep(for: .milliseconds(500))
        press("C-u")
        type("/exit")
        try? await Task.sleep(for: .milliseconds(500))
        press("Enter")
        for _ in 0..<20 where isRunning {
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Kills the test's server (the chat with it, if `/exit` did not end it), removes its socket and the folder.
    func tearDown() {
        _ = call(["kill-server"])
        if socket.hasPrefix("workdeck-test-") {
            try? FileManager.default.removeItem(atPath: "/tmp/tmux-\(getuid())/\(socket)")
        }
        try? FileManager.default.removeItem(at: folder)
    }
}

// MARK: - The checks

private enum LiveOutcome: Equatable {
    case recognized
    case notRecognized
    case notReached
}

@MainActor
private final class LiveReport {
    private(set) var lines: [String] = []
    private(set) var failures: [String] = []

    func add(_ name: String, _ outcome: LiveOutcome, shapes: [String] = []) {
        let word = switch outcome {
        case .recognized: "recognized"
        case .notRecognized: "NOT RECOGNIZED"
        case .notReached: "not reached (warning)"
        }
        let line = "LiveScreen: \(name): \(word)"
        lines.append(line)
        print(line)
        if outcome == .notRecognized {
            failures.append(name)
            // The structure only: letters as `a`, digits as `9`, every other character as drawn.
            for shape in shapes { print("LiveScreen:   | \(shape)") }
        }
    }

    func printSummary() {
        let count = { (word: String) in self.lines.count { $0.hasSuffix(word) } }
        print("LiveScreen: \(count(": recognized")) recognized, \(failures.count) not recognized, "
              + "\(count("(warning)")) not reached")
    }
}

/// The screens, one by one, at 53 and then 120 columns.
@MainActor
private final class LiveCheck {
    let chat: LiveChat
    let report: LiveReport
    private var width = 53

    /// How long a screen may take to show after a prompt (a haiku turn) or a key.
    static let promptWait: Duration = .seconds(60)
    static let keyWait: Duration = .seconds(5)
    /// How long a reached screen may take to settle into the one expected (the writer's `stepWait`).
    static let settle: Duration = .seconds(3)

    init(chat: LiveChat, report: LiveReport) {
        self.chat = chat
        self.report = report
    }

    static let fruit = AskedQuestion(header: "Fruit", question: "Which fruit should we buy for the office kitchen this week?",
                                     options: [AskedOption(label: "Apples", detail: "Crisp and sweet."),
                                               AskedOption(label: "Pears", detail: "Soft and juicy.")],
                                     allowsSeveral: false)
    static let toppings = AskedQuestion(header: "Toppings", question: "Which toppings should go on the pizza for the team lunch?",
                                        options: [AskedOption(label: "Olives", detail: "Salty."),
                                                  AskedOption(label: "Basil", detail: "Fragrant."),
                                                  AskedOption(label: "Chili flakes", detail: "Hot.")],
                                        allowsSeveral: true)
    static let place = AskedQuestion(header: "Place", question: "Where should we eat today?",
                                     options: [AskedOption(label: "Noodles", detail: "Quick and warm."),
                                               AskedOption(label: "Salad", detail: "Light and fresh.")],
                                     allowsSeveral: false)
    static let extras = AskedQuestion(header: "Extras", question: "Which extras go on the pizza?",
                                      options: [AskedOption(label: "Olives", detail: "Salty."),
                                                AskedOption(label: "Basil", detail: "Fragrant."),
                                                AskedOption(label: "Chili flakes", detail: "Hot.")],
                                      allowsSeveral: true)

    func run() async {
        guard await startUp() else {
            report.add("start (folder trust, the prompt box)", .notReached)
            return
        }
        for columns in [53, 120] {
            width = columns
            chat.resize(columns: columns)
            try? await Task.sleep(for: .seconds(1))
            await pass()
        }
    }

    // MARK: Starting

    /// Accepts the new folder's trust, waits for the box and names the chat.
    private func startUp() async -> Bool {
        let shown = await waitFor(Self.promptWait) { plain, _ in
            plain.contains { $0.contains("Yes, I trust this folder") } || Self.isIdleBox(plain)
        }
        guard let shown else { return false }
        if shown.plain.contains(where: { $0.contains("Yes, I trust this folder") }) {
            // Down to "Yes" if it is not highlighted; never Enter on "No, exit".
            for _ in 0..<3 {
                let plain = Self.plain(chat.capture())
                if plain.contains(where: { $0.contains("❯ Yes, I trust this folder") }) { break }
                chat.press("Down")
                try? await Task.sleep(for: .milliseconds(400))
            }
            guard Self.plain(chat.capture()).contains(where: { $0.contains("❯ Yes, I trust this folder") }) else { return false }
            chat.press("Enter")
        }
        guard await waitForIdleBox(Self.promptWait) else { return false }
        chat.type("/rename verify screens")
        try? await Task.sleep(for: .milliseconds(600))
        chat.press("Enter")
        let named = await waitFor(.seconds(15)) { plain, _ in
            plain.contains { $0.hasSuffix(" verify screens ─") && $0.hasPrefix("─") }
        }
        if named == nil { print("LiveScreen: warning: the chat was not named; its box shows no name") }
        return await waitForIdleBox(.seconds(15))
    }

    // MARK: One width

    private func pass() async {
        // The box, empty and with a draft, in manual mode.
        if await mode("manual mode on") {
            await check("empty box, manual mode", reached: { plain, _ in Self.isIdleBox(plain) },
                        expected: { screen, _ in screen == .promptEmpty })
            chat.type("half a thought")
            await check("draft", reached: { plain, _ in plain.contains { $0.hasPrefix("❯\u{A0}half a thought") } },
                        expected: { screen, _ in screen == .promptWithDraft })
            chat.press("C-u")
            _ = await waitForIdleBox(Self.keyWait)
            await permissions()
        } else {
            for name in ["empty box, manual mode", "draft", "Bash permission", "Write permission"] {
                report.add("\(width) columns · \(name)", .notReached)
            }
        }
        // Working, and the questions, in auto mode (no permission stops them).
        if await mode("auto mode on") {
            await check("empty box, auto mode", reached: { plain, _ in Self.isIdleBox(plain) },
                        expected: { screen, _ in screen == .promptEmpty })
            await working()
        } else {
            for name in ["empty box, auto mode", "working, empty box", "working, draft"] {
                report.add("\(width) columns · \(name)", .notReached)
            }
        }
        await singleChoice()
        await severalChoice()
        await twoQuestions()
        await backgroundAgent()
    }

    private func permissions() async {
        let command = "mkdir -p made-by-check"
        let bash = await check(
            "Bash permission",
            prompt: "Run the shell command: \(command)   (use the Bash tool with the description 'Make a folder'). Do nothing else.",
            reached: { _, region in
                region.contains("Bash command") && region.contains("Do you want to proceed?") && Self.squeezed(region).contains(Self.squeezed(command))
            },
            expected: { screen, _ in
                guard case .permission(let menu) = screen else { return false }
                return menu.shows(tool: "Bash", command: command, fileName: nil)
            })
        await answerNo(bash)
        let write = await check(
            "Write permission",
            prompt: "Use the Write tool to create the file note.txt containing the single line: hello. Do nothing else.",
            reached: { _, region in region.contains("Create file") && region.contains("Do you want to create note.txt?") },
            expected: { screen, _ in
                guard case .permission(let menu) = screen else { return false }
                return menu.shows(tool: "Write", command: nil, fileName: "note.txt")
            })
        await answerNo(write)
    }

    /// Presses the menu's own `No` (Escape when it was not recognized), then waits for the box.
    private func answerNo(_ screen: ChatScreen?) async {
        guard let screen else { return }
        if case .permission(let menu) = screen {
            chat.press(String(menu.no))
        } else {
            chat.press("Escape")
        }
        _ = await waitForIdleBox(Self.promptWait)
    }

    private func working() async {
        chat.type("Run the shell command: sleep 10   (use the Bash tool with the description 'Wait a bit'), then reply done.")
        try? await Task.sleep(for: .milliseconds(500))
        chat.press("Enter")
        // Working: the box shows and the screen moves (the spinner and its timer).
        let isWorking: ([String], String) -> Bool = { plain, _ in
            plain.contains { $0.hasPrefix("❯\u{A0}") } && !plain.contains { $0.contains("Do you want") }
        }
        await check("working, empty box", reached: isWorking, expected: { screen, _ in screen == .promptEmpty },
                    moving: true)
        chat.type("a queued note")
        await check("working, draft", reached: { plain, _ in plain.contains { $0.hasPrefix("❯\u{A0}a queued note") } },
                    expected: { screen, _ in screen == .promptWithDraft })
        chat.press("C-u")
        _ = await waitForIdleBox(Self.promptWait)
    }

    /// The box while a background agent runs: Claude Code 2.1.352 lists the agents under the mode line.
    private func backgroundAgent() async {
        guard await mode("auto mode on") else {
            report.add("\(width) columns · empty box, a background agent running", .notReached)
            return
        }
        let listed: ([String], String) -> Bool = { plain, region in
            Self.isIdleBox(plain) && region.contains("◯")
        }
        await check("empty box, a background agent running",
                    prompt: "Use the Agent tool with run_in_background set to true to start one general-purpose agent "
                        + "that runs the shell command sleep 25 and then replies done. Do not wait for it: reply started.",
                    reached: listed, expected: { screen, _ in screen == .promptEmpty })
        chat.type("half a thought")
        await check("draft, a background agent running",
                    reached: { plain, region in listed(plain, region) && plain.contains { $0.hasPrefix("❯\u{A0}half a thought") } },
                    expected: { screen, _ in screen == .promptWithDraft })
        chat.press("C-u")
        // The agent's end, before the next width.
        _ = await waitFor(.seconds(90)) { plain, region in Self.isIdleBox(plain) && !region.contains("◯") }
        _ = await waitForIdleBox(Self.promptWait)
    }

    private func singleChoice() async {
        let asked = Self.fruit
        let menu = await check("single-choice question", prompt: Self.prompt(for: [asked]),
                               reached: { _, region in Self.shows(asked, in: region) },
                               expected: { screen, _ in Self.isQuestion(screen, asked, index: 0, count: 1) })
        guard menu != nil else { return }
        if case .question = menu {
            // The "Other" row after its digit and a paste, as a quick answer does it.
            chat.press(String(asked.options.count + 1))
            try? await Task.sleep(for: .milliseconds(500))
            chat.paste("Somewhere sunny")
            await check("Other row after a paste",
                        reached: { _, region in region.contains("Somewhere sunny") },
                        expected: { _, lines in
                            ChatScreen.holdingPaste(lines, agent: .claudeCode,
                                                    in: .otherField(index: 0, count: 1, asked: asked)) != nil
                        })
            chat.press("Enter")
        } else {
            chat.press("Escape")
        }
        _ = await waitForIdleBox(Self.promptWait)
    }

    private func severalChoice() async {
        let asked = Self.toppings
        let menu = await check("several-choice question", prompt: Self.prompt(for: [asked]),
                               reached: { _, region in Self.shows(asked, in: region) && region.contains("[ ]") },
                               expected: { screen, _ in Self.isQuestion(screen, asked, index: 0, count: 1) })
        guard menu != nil else { return }
        if case .question = menu {
            // Two marks, one digit at a time, `keyGap` apart, as the writer sends them.
            chat.press("1")
            try? await Task.sleep(for: ControlRoomWriter.keyGap)
            chat.press("3")
            await check("several-choice marks, a digit at a time",
                        reached: { _, region in region.contains("[✔]") },
                        expected: { _, lines in
                            let marked = Self.region(Self.plain(lines)).components(separatedBy: "\n").filter { $0.contains("[✔]") }
                            return marked.count == 2 && marked.contains { $0.contains("1. ") } && marked.contains { $0.contains("3. ") }
                        })
            chat.press(contentsOf: Array(repeating: "Down", count: asked.options.count + 1) + ["Enter"])
        } else {
            chat.press("Escape")
        }
        _ = await waitForIdleBox(Self.promptWait)
    }

    private func twoQuestions() async {
        let first = Self.place
        let second = Self.extras
        let menu = await check("two questions, the first", prompt: Self.prompt(for: [first, second]),
                               reached: { _, region in Self.shows(first, in: region) && region.contains("Submit") },
                               expected: { screen, _ in Self.isQuestion(screen, first, index: 0, count: 2) })
        guard menu != nil else { return }
        guard case .question = menu else {
            chat.press("Escape")
            _ = await waitForIdleBox(Self.promptWait)
            return
        }
        chat.press("1")
        let next = await check("two questions, the second",
                               reached: { _, region in Self.shows(second, in: region) && region.contains("Next") },
                               expected: { screen, _ in Self.isQuestion(screen, second, index: 1, count: 2) })
        if case .question = next {
            chat.press("1")
            try? await Task.sleep(for: ControlRoomWriter.keyGap)
            chat.press("Right")
            let review = await check("the review of two questions",
                                     reached: { _, region in region.contains("Submit answers") },
                                     expected: { screen, _ in screen == .review(QuestionReview(count: 2, unanswered: 0)) })
            chat.press(review == .review(QuestionReview(count: 2, unanswered: 0)) ? "1" : "Escape")
        } else {
            chat.press("Escape")
        }
        _ = await waitForIdleBox(Self.promptWait)
    }

    // MARK: One check

    /// Sends `prompt` (once more when the screen was not reached), waits for `reached` (read on the plain lines and
    /// on the lines under the last rule as one text), then up to `settle` for `expected`. Reports the outcome under this
    /// width and answers the screen as recognized, `.unknown` for one not recognized, `nil` when not reached.
    /// `moving`: reached only once two captures half a second apart differ (a working chat's spinner).
    @discardableResult
    private func check(_ name: String, prompt: String? = nil, reached: @escaping ([String], String) -> Bool,
                       expected: @escaping (ChatScreen, [String]) -> Bool, moving: Bool = false) async -> ChatScreen? {
        let label = "\(width) columns · \(name)"
        var shown: (lines: [String], plain: [String])?
        for attempt in 0..<(prompt == nil ? 1 : 2) {
            if let prompt {
                if attempt > 0 { await backToTheBox() }
                chat.type(prompt)
                try? await Task.sleep(for: .milliseconds(500))
                chat.press("Enter")
            }
            shown = await waitFor(prompt == nil ? Self.keyWait : Self.promptWait, moving: moving) { plain, region in
                reached(plain, region)
            }
            if shown != nil { break }
        }
        guard shown != nil else {
            report.add(label, .notReached)
            return nil
        }
        var last: [String] = []
        let deadline = ContinuousClock.now + Self.settle
        repeat {
            last = chat.capture()
            let screen = ChatScreen.recognize(last, agent: .claudeCode)
            if expected(screen, last) {
                report.add(label, .recognized)
                return screen
            }
            try? await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        report.add(label, .notRecognized, shapes: Self.plain(last).map(Self.shape))
        return .unknown
    }

    /// Polls the screen every half second until `condition` holds on its plain lines and the text under its last rule,
    /// or `budget` runs out.
    private func waitFor(_ budget: Duration, moving: Bool = false,
                         _ condition: ([String], String) -> Bool) async -> (lines: [String], plain: [String])? {
        let deadline = ContinuousClock.now + budget
        var previous: [String]?
        while ContinuousClock.now < deadline {
            let lines = chat.capture()
            let plain = Self.plain(lines)
            if condition(plain, Self.region(plain)), !moving || (previous != nil && previous != lines) {
                return (lines, plain)
            }
            previous = lines
            try? await Task.sleep(for: .milliseconds(500))
        }
        return nil
    }

    /// The box, empty, with nothing moving: two captures a second apart agree.
    private func waitForIdleBox(_ budget: Duration) async -> Bool {
        let deadline = ContinuousClock.now + budget
        var previous: [String]?
        while ContinuousClock.now < deadline {
            let lines = chat.capture()
            if Self.isIdleBox(Self.plain(lines)), lines == previous { return true }
            previous = Self.isIdleBox(Self.plain(lines)) ? lines : nil
            try? await Task.sleep(for: .seconds(1))
        }
        return false
    }

    /// A menu left open is cancelled (the box itself gets no Escape: twice opens the rewind list).
    private func backToTheBox() async {
        for _ in 0..<3 where !Self.isIdleBox(Self.plain(chat.capture())) {
            chat.press("Escape")
            try? await Task.sleep(for: .seconds(1))
        }
        _ = await waitForIdleBox(.seconds(20))
    }

    /// Shift+Tab until the mode line shows `mode`.
    private func mode(_ mode: String) async -> Bool {
        _ = await waitForIdleBox(Self.keyWait)
        let shows = { Self.region(Self.plain(self.chat.capture())).contains(mode) }
        for _ in 0..<6 {
            if shows() { return true }
            chat.press("BTab")
            try? await Task.sleep(for: .milliseconds(800))
        }
        return shows()
    }

    // MARK: Screen pieces (plain text, read for the test's own markers only)

    private static func prompt(for questions: [AskedQuestion]) -> String {
        let described = questions.map { asked in
            let options = asked.options.map { "'\($0.label)' (description '\($0.detail ?? "")')" }.joined(separator: ", ")
            return "header '\(asked.header ?? "")', \(asked.allowsSeveral ? "multiSelect true" : "single-choice"), "
                + "question '\(asked.question)', with exactly these options: \(options)"
        }
        let count = questions.count == 1 ? "exactly one question" : "exactly \(questions.count) questions in one call"
        return "Use the AskUserQuestion tool now to ask me \(count). "
            + described.enumerated().map { "Question \($0.offset + 1): \($0.element)." }.joined(separator: " ")
            + " Use these texts exactly. Do nothing else."
    }

    private static func isQuestion(_ screen: ChatScreen, _ asked: AskedQuestion, index: Int, count: Int) -> Bool {
        guard case .question(let menu) = screen else { return false }
        return menu.index == index && menu.count == count && menu.shows(asked)
    }

    /// The question and its labels under the last rule, whitespace and a quote's `│` aside: the model asked it as told.
    private static func shows(_ asked: AskedQuestion, in region: String) -> Bool {
        let text = squeezed(region)
        return region.contains("Type something else") && text.contains(squeezed(asked.question))
            && asked.options.allSatisfy { text.contains(squeezed($0.label)) }
    }

    private static func squeezed(_ text: String) -> String {
        text.filter { !$0.isWhitespace && $0 != "│" }
    }

    /// The prompt box: a line starting with the marker and its no-break space, a mode line under the box (the agents
    /// list may follow it), no menu's footer.
    private static func isIdleBox(_ plain: [String]) -> Bool {
        plain.contains { $0.hasPrefix("❯\u{A0}") } && region(plain).contains("mode on")
            && !plain.contains { $0.hasSuffix("esc to cancel") }
    }

    /// The plain lines under the last rule across the pane, as one text: a menu, or the box's status lines.
    private static func region(_ plain: [String]) -> String {
        guard let rule = plain.lastIndex(where: { $0.count >= 10 && $0.allSatisfy { $0 == "─" } }) else { return "" }
        return plain[(rule + 1)...].joined(separator: "\n")
    }

    /// The lines without escape sequences, trailing spaces trimmed.
    static func plain(_ lines: [String]) -> [String] {
        lines.map { line in
            var text = ""
            var characters = Array(line)[...]
            while let character = characters.popFirst() {
                guard character == "\u{1B}" else {
                    text.append(character)
                    continue
                }
                switch characters.popFirst() {
                case "[":
                    while let next = characters.popFirst(), !(next.asciiValue.map { (0x40...0x7E).contains($0) } ?? false) {}
                case "]":
                    while let next = characters.popFirst() {
                        if next == "\u{07}" { break }
                        if next == "\u{1B}" { _ = characters.popFirst(); break }
                    }
                default:
                    break
                }
            }
            while text.last == " " { text.removeLast() }
            return text
        }
    }

    /// A line's structure without its text: letters as `a`, digits as `9`, everything else as drawn.
    static func shape(_ line: String) -> String {
        String(line.map { $0.isLetter ? "a" : $0.isNumber ? "9" : $0 })
    }
}

private extension LiveChat {
    func press(contentsOf keys: [String]) {
        guard !keys.isEmpty else { return }
        _ = TmuxSessions.runProcess(WorkdeckTmux.clientArguments(tmux, ["send-keys", "-t", "=" + session + ":"] + keys,
                                                                 socketName: socket))
    }
}
