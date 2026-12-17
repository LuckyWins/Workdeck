import Testing
import Foundation
@testable import Workdeck

/// Made-up screens with the structure Claude Code 2.1.349 and Codex 0.162.1 draw (verified on scratch chats,
/// 2026-12-17), as `tmux capture-pane -p -e` gives them: the text with its SGR attributes.
@Suite struct ChatScreenTests {
    // MARK: Pieces

    private let nbsp = "\u{A0}"
    private func dim(_ text: String) -> String { "\u{1B}[2m\(text)\u{1B}[0m" }
    private func bold(_ text: String) -> String { "\u{1B}[1m\(text)\u{1B}[0m" }
    private func gray(_ text: String) -> String { "\u{1B}[38;5;248m\(text)\u{1B}[39m" }
    private func rule(_ width: Int = 60) -> String { "\u{1B}[38;5;244m" + String(repeating: "─", count: width) + "\u{1B}[39m" }
    private func dashes(_ width: Int = 60) -> String { "\u{1B}[38;5;239m" + String(repeating: "╌", count: width) + "\u{1B}[39m" }
    /// tmux pads a capture to the pane's height.
    private let padding = ["", "", ""]

    private let history = [
        "\u{1B}[38;5;174m ▐▛███▜▌\u{1B}[39m   Claude Code v2.1.349",
        "",
        "❯ Tidy up the readme",
        "",
        "\u{1B}[38;5;231m⏺ \u{1B}[39mThe readme is tidy now.",
        "",
        "\u{1B}[38;5;248m✻ Worked for 3s\u{1B}[39m",
        "",
    ]

    private let claudeFooter = ["\u{1B}[39m  \u{1B}[38;5;248m5h 12%\u{1B}[39m", "  \u{1B}[38;5;248m⏸ manual mode on\u{1B}[39m"]

    /// Claude Code's prompt box between its two rules, the status lines under it.
    private func claudePrompt(_ box: [String], above: [String]? = nil, footer: [String]? = nil) -> [String] {
        (above ?? history) + [rule()] + box.map { "\u{1B}[39m" + $0 } + [rule()] + (footer ?? claudeFooter) + padding
    }

    private func claude(_ lines: [String]) -> ChatScreen { ChatScreen.recognize(lines, agent: .claudeCode) }
    private func codex(_ lines: [String]) -> ChatScreen { ChatScreen.recognize(lines, agent: .codex) }

    // MARK: The prompt box

    @Test func anEmptyPromptIsRecognized() {
        // The placeholder and the suggested next message are dimmed.
        #expect(claude(claudePrompt(["❯" + nbsp + dim("Try \"fix the flaky test\"")])) == .promptEmpty)
        #expect(claude(claudePrompt(["❯" + nbsp + dim("Run the tests again")])) == .promptEmpty)
        #expect(claude(claudePrompt(["❯" + nbsp])) == .promptEmpty)
        // A note at the right above the box.
        let note = String(repeating: " ", count: 30) + "\u{1B}[38;5;114m✔ Update installed · Restart to update\u{1B}[39m"
        #expect(claude(claudePrompt(["❯" + nbsp], above: history + [note])) == .promptEmpty)
        // While the agent works the box stays; what is typed there is queued.
        let working = claudePrompt(["❯" + nbsp], above: history + ["\u{1B}[38;5;174m· Pondering…\u{1B}[39m"],
                                   footer: ["  5h 12%", "  ⏸ manual mode on · esc to interrupt"])
        #expect(claude(working) == .promptEmpty)
    }

    @Test func aDraftIsNotEmpty() {
        #expect(claude(claudePrompt(["❯" + nbsp + "half a thought"])) == .promptWithDraft)
        #expect(claude(claudePrompt(["❯" + nbsp + "a draft long enough to run over the right edge of", "  the box"])) == .promptWithDraft)
        // A new line typed and nothing else.
        #expect(claude(claudePrompt(["❯" + nbsp, ""])) == .promptWithDraft)
        // Typed text after a dimmed run is still typed.
        #expect(claude(claudePrompt(["❯" + nbsp + dim("[Pasted text #1]") + " and more"])) == .promptWithDraft)
        // Without attributes a placeholder cannot be told from typed text: it counts as a draft.
        let plain = ["❯ Tidy up the readme", "", "────────────────────────────────────────",
                     "❯" + nbsp + "Try \"fix the flaky test\"", "────────────────────────────────────────", "  ⏸ manual mode on"]
        #expect(claude(plain) == .promptWithDraft)
    }

    // MARK: Permission menus

    private func permission(title: String, detail: [String], question: String, options: [String],
                            footer: String = " \u{1B}[38;5;248mtab to amend · ctrl+x r to report unwanted prompt · esc to cancel\u{1B}[39m") -> [String] {
        history + ["\u{1B}[38;5;153m" + String(repeating: "─", count: 60), " " + bold(title)] + detail
            + ["", " \u{1B}[39m" + question] + options + ["", footer] + padding
    }

    private let bashDetail = [" \u{1B}[38;5;248mBuild the app\u{1B}[39m", "", "\u{1B}[38;5;239m" + String(repeating: "╌", count: 60),
                              " \u{1B}[39mnpm run build", "\u{1B}[38;5;239m" + String(repeating: "╌", count: 60)]

    @Test func aBashPermissionShowsItsAlwaysRule() throws {
        let menu = permission(title: "Bash command", detail: bashDetail, question: "Do you want to proceed?", options: [
            " \u{1B}[38;5;153m❯ \u{1B}[38;5;248m1. \u{1B}[38;5;153mYes\u{1B}[39m",
            "   \u{1B}[38;5;248m2. \u{1B}[39mYes, and don’t ask again for: npm run build *",
            "   \u{1B}[38;5;248m3. \u{1B}[39mYes, and switch to auto mode \u{1B}[38;5;248m· auto mode handles these prompts for you\u{1B}[39m",
            "\u{1B}[38;5;248m   4. \u{1B}[39mNo",
        ])
        #expect(claude(menu) == .permission(PermissionMenu(yes: 1, alwaysRule: "npm run build *", always: 2, no: 4)))

        // The highlight may be anywhere: a digit picks its option wherever it is.
        let onNo = permission(title: "Bash command", detail: bashDetail, question: "Do you want to proceed?", options: [
            "   1. Yes", "   2. Yes, and don't ask again for: npm run build *", " ❯ 3. No",
        ], footer: " ctrl+x r to report unwanted prompt · esc to cancel")
        #expect(claude(onNo) == .permission(PermissionMenu(yes: 1, alwaysRule: "npm run build *", always: 2, no: 3)))

        // A folder access rule, its path cut where the menu's width ends (a column short of the pane's).
        let first = "   2. Yes, and always allow access to /Users/someone/projec"
        try #require(first.count == 59)
        let access = permission(title: "Bash command", detail: bashDetail, question: "Do you want to proceed?", options: [
            " ❯ 1. Yes", first, "      ts/garden-planner from this project",
            "   3. Yes, and switch to auto mode · auto mode handles these prompts for you", "   4. No",
        ])
        #expect(claude(access) == .permission(PermissionMenu(yes: 1, alwaysRule: "/Users/someone/projects/garden-planner",
                                                             always: 2, no: 4)))
    }

    @Test func anEditPermissionWithoutAlwaysHasNone() {
        let diff = [" notes.md", "", dashes(), "  3 -an old line", "  3 +a new line", dashes()]
        let edit = permission(title: "Edit file", detail: diff, question: "Do you want to make this edit to notes.md?", options: [
            " ❯ 1. Yes",
            "   2. Yes, and switch to accept edits (auto-approve file edits and",
            "      common file commands) for this session (shift+tab)",
            "   3. No",
        ])
        #expect(claude(edit) == .permission(PermissionMenu(yes: 1, alwaysRule: nil, always: nil, no: 3)))

        let create = permission(title: "Create file", detail: [" notes.md", "", dashes(), "  1 hello", dashes()],
                                question: "Do you want to create notes.md?", options: [" ❯ 1. Yes", "   2. No"])
        #expect(claude(create) == .permission(PermissionMenu(yes: 1, alwaysRule: nil, always: nil, no: 2)))
    }

    // MARK: Questions

    private func question(header: String, lines: [String], options: [String], submit: String? = nil,
                          footer: String = "↑/↓ to navigate · enter to select · esc to cancel") -> [String] {
        let rows = options + (submit.map { ["\u{1B}[38;5;248m       \u{1B}[1m\u{1B}[39m\($0)\u{1B}[0m"] } ?? [])
        return history + ["\u{1B}[49m" + String(repeating: "─", count: 60), header, ""] + lines + rows
            + ["", "  \u{1B}[38;5;248m\(footer)\u{1B}[39m"] + padding
    }

    private func single(_ name: String) -> String { "  " + bold("Ask ") + gray("· ") + name }

    private let lunchOptions = [
        "  \u{1B}[38;5;153m❯ \u{1B}[38;5;248m1. \u{1B}[38;5;153mNoodles\u{1B}[39m",
        "       \u{1B}[38;5;248mQuick and warm.\u{1B}[39m",
        "\u{1B}[38;5;248m    2. \u{1B}[39mSalad",
        "       \u{1B}[38;5;248mLight and fresh, a little dull.\u{1B}[39m",
        "\u{1B}[38;5;248m    3. Type something else\u{1B}[39m",
    ]

    @Test func aSingleChoiceQuestion() {
        let screen = question(header: single("Lunch"), lines: ["  Where should we eat today?"], options: lunchOptions)
        let menu = QuestionMenu(question: "Where should we eat today?", options: ["Noodles", "Salad"],
                                allowsSeveral: false, index: 0, count: 1)
        #expect(claude(screen) == .question(menu))

        // A long question is drawn as a quote, wrapped.
        let long = question(header: single("Lunch"), lines: [
            "  " + dim("│ ") + "Imagine the whole team is out for lunch on a sunny day and only one",
            "  " + dim("│ ") + "place can take all of us. Where should we eat?",
        ], options: lunchOptions)
        #expect(claude(long) == .question(QuestionMenu(
            question: "Imagine the whole team is out for lunch on a sunny day and only one place can take all of us. Where should we eat?",
            options: ["Noodles", "Salad"], allowsSeveral: false, index: 0, count: 1)))
    }

    @Test func aQuestionMenuShowsItsAskedQuestion() {
        let menu = QuestionMenu(question: "Imagine the whole team is out for lunch on a sunny day and only one place can take all of us.",
                                options: ["Noodles", "Salad"], allowsSeveral: false, index: 0, count: 1)
        let asked = AskedQuestion(header: "Lunch", question: "Imagine the whole team is out for lunch on a sunny day and only one place can take\nall of us.",
                                  options: [AskedOption(label: "Noodles", detail: nil), AskedOption(label: "Salad", detail: "Light")],
                                  allowsSeveral: false)
        #expect(menu.shows(asked))
        let other = AskedQuestion(header: "Lunch", question: asked.question,
                                  options: [AskedOption(label: "Noodles", detail: nil), AskedOption(label: "Soup", detail: nil)],
                                  allowsSeveral: false)
        #expect(!menu.shows(other))
        let several = AskedQuestion(header: "Lunch", question: asked.question, options: asked.options, allowsSeveral: true)
        #expect(!menu.shows(several))
        let fewer = AskedQuestion(header: "Lunch", question: asked.question, options: [AskedOption(label: "Noodles", detail: nil)],
                                  allowsSeveral: false)
        #expect(!menu.shows(fewer))
    }

    private let toppings = [
        "  \u{1B}[38;5;153m❯ \u{1B}[38;5;248m1. \u{1B}[39m[ ] \u{1B}[38;5;153mOlives\u{1B}[39m",
        "           \u{1B}[38;5;248mSalty.\u{1B}[39m",
        "    \u{1B}[38;5;248m2. \u{1B}[39m[ ] Basil",
        "           \u{1B}[38;5;248mFragrant.\u{1B}[39m",
        "\u{1B}[38;5;248m    3. \u{1B}[39m[ ] Chili flakes",
        "    \u{1B}[38;5;248m4. \u{1B}[39m[ ] \u{1B}[38;5;248mType something else\u{1B}[39m",
    ]

    @Test func aSeveralChoiceQuestion() {
        let screen = question(header: single("Toppings"), lines: ["  Which toppings go on the pizza?"], options: toppings,
                              submit: "Submit", footer: "↑/↓ to navigate · space to toggle · esc to cancel")
        #expect(claude(screen) == .question(QuestionMenu(question: "Which toppings go on the pizza?",
                                                         options: ["Olives", "Basil", "Chili flakes"],
                                                         allowsSeveral: true, index: 0, count: 1)))
    }

    private let twoFirst = "  \u{1B}[1mAsk \u{1B}[7m Pizza \u{1B}[0m  Toppings   Submit"
    private let twoSecond = "  \u{1B}[1mAsk  \u{1B}[0mPizza ✔  \u{1B}[1;7m Toppings \u{1B}[0m  Submit"
    private let twoReview = "  \u{1B}[1mAsk  \u{1B}[0mPizza ✔   Toppings ✔  \u{1B}[1;7m Submit \u{1B}[0m"
    private let switching = "↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel"

    @Test func theSecondOfTwoQuestions() {
        let first = question(header: twoFirst, lines: ["  Where should we eat today?"], options: lunchOptions, footer: switching)
        #expect(claude(first) == .question(QuestionMenu(question: "Where should we eat today?", options: ["Noodles", "Salad"],
                                                        allowsSeveral: false, index: 0, count: 2)))

        let second = question(header: twoSecond, lines: ["  Which toppings go on the pizza?"], options: toppings, submit: "Next",
                              footer: "↑/↓ to navigate · ←/→ to switch · space to toggle · esc to cancel")
        #expect(claude(second) == .question(QuestionMenu(question: "Which toppings go on the pizza?",
                                                         options: ["Olives", "Basil", "Chili flakes"],
                                                         allowsSeveral: true, index: 1, count: 2)))

        // The review after the last question: `1. Submit answers` sends them all.
        let reviewLines = history + ["\u{1B}[49m" + String(repeating: "─", count: 60), twoReview, "",
                                     "  " + bold("Pizza:     ") + "Noodles",
                                     "  " + bold("Toppings:  ") + "Olives, Basil", "",
                                     "  \u{1B}[38;5;153m❯ \u{1B}[38;5;248m1. \u{1B}[38;5;153mSubmit answers\u{1B}[39m",
                                     "\u{1B}[38;5;153m    \u{1B}[38;5;248m2. \u{1B}[39mCancel", "",
                                     "  \u{1B}[38;5;248m\(switching)\u{1B}[39m"] + padding
        #expect(claude(reviewLines) == .review(QuestionReview(count: 2, unanswered: 0)))
        var unanswered = reviewLines
        unanswered[unanswered.firstIndex(of: "  " + bold("Toppings:  ") + "Olives, Basil")!] = "  " + bold("Toppings:  ") + "Not answered"
        #expect(claude(unanswered) == .review(QuestionReview(count: 2, unanswered: 1)))

        // Without attributes the shown question's tab cannot be told.
        let plainHeader = question(header: "  Ask  Pizza ✔   Toppings   Submit", lines: ["  Which toppings go on the pizza?"],
                                   options: toppings, submit: "Next",
                                   footer: "↑/↓ to navigate · ←/→ to switch · space to toggle · esc to cancel")
        #expect(claude(plainHeader) == .unknown)
    }

    // MARK: Unknown

    @Test func anUnknownMenuIsUnknown() {
        // A `/model`-like list.
        let model = history + [
            "\u{1B}[38;5;244m" + String(repeating: "▔", count: 60) + "\u{1B}[39m",
            "  " + bold("Select model"),
            "  Your pick is the default for new chats.",
            "    1.  Default (recommended)  Big model · For most work",
            "  ❯ 2.  Small model ✔          Quick answers",
            "    ▸   More models",
            "  ◐ Medium effort (default) ←/→ to adjust",
            "  ↑/↓ to navigate · s to use this session only · enter to save · esc to cancel",
        ] + padding
        #expect(claude(model) == .unknown)

        // A feedback survey above the prompt box takes digits.
        let survey = claudePrompt(["❯" + nbsp], above: history + [
            "\u{1B}[38;5;153m●\u{1B}[39m How is Claude doing this session? (optional)",
            "  1: Bad    2: Fine   3: Good   0: Dismiss",
        ])
        #expect(claude(survey) == .unknown)

        // The folder trust dialog: unnumbered choices.
        let trust = [rule(), " Accessing workspace:", "", " /Users/someone/projects/garden", "",
                     " Quick safety check: Is this a project you created or one you trust?", "",
                     " ❯ No, exit", "   Yes, I trust this folder", "", " enter to confirm · esc to cancel"] + padding
        #expect(claude(trust) == .unknown)

        // A menu already touched in the terminal: an option chosen on a revisit, a mark, typed "Other" text, the highlight
        // moved, a permission being amended.
        let revisited = question(header: twoFirst, lines: ["  Where should we eat today?"], options: [
            "    1. Noodles", "  ❯ 2. Salad ✔", "    3. Type something else"], footer: switching)
        #expect(claude(revisited) == .unknown)
        var markedOptions = toppings
        markedOptions[2] = "    2. [✔] Basil"
        let marked = question(header: single("Toppings"), lines: ["  Which toppings?"], options: markedOptions,
                              submit: "Submit", footer: "↑/↓ to navigate · space to toggle · esc to cancel")
        #expect(claude(marked) == .unknown)
        let typed = question(header: single("Lunch"), lines: ["  Where should we eat today?"], options: [
            "  ❯ 1. Noodles", "    2. Salad", "    3. the taco truck"])
        #expect(claude(typed) == .unknown)
        let moved = question(header: single("Lunch"), lines: ["  Where should we eat today?"], options: [
            "    1. Noodles", "  ❯ 2. Salad", "    3. Type something else"])
        #expect(claude(moved) == .unknown)
        let onOther = question(header: single("Lunch"), lines: ["  Where should we eat today?"], options: [
            "    1. Noodles", "    2. Salad", "  ❯ 3. " + dim("Type something else")],
                               footer: "↑/↓ to navigate · enter to submit · ctrl+g to edit in VS Code · esc to cancel")
        #expect(claude(onOther) == .unknown)
        let amended = permission(title: "Bash command", detail: bashDetail, question: "Do you want to proceed?", options: [
            " ❯ 1. Yes, " + dim("and tell Claude what to do next"), "   2. No"], footer: " ctrl+x r to report unwanted prompt · esc to cancel")
        #expect(claude(amended) == .unknown)
        // An older layout whose last choice is not a plain `No`.
        let older = permission(title: "Bash command", detail: bashDetail, question: "Do you want to proceed?", options: [
            " ❯ 1. Yes", "   2. No, and tell Claude what to do differently (esc)"])
        #expect(claude(older) == .unknown)
        // A choice that is no `Yes, …` between them.
        let strange = permission(title: "Bash command", detail: bashDetail, question: "Do you want to proceed?", options: [
            " ❯ 1. Yes", "   2. Maybe later", "   3. No"])
        #expect(claude(strange) == .unknown)

        // A box drawn without the prompt marker (another input mode).
        #expect(claude(claudePrompt(["! "])) == .unknown)

        // Nothing at all, and one agent's screen read as the other's.
        #expect(claude([]) == .unknown)
        #expect(claude(padding) == .unknown)
        #expect(codex(claudePrompt(["❯" + nbsp])) == .unknown)
        #expect(claude(codexScreen(composer: "\u{1B}[1m›\u{1B}[0m " + dim("Explain this codebase"))) == .unknown)
    }

    @Test func aHalfDrawnScreenIsUnknown() {
        // The box without its bottom rule.
        #expect(claude(history + [rule(), "❯" + nbsp] + padding) == .unknown)
        // Rules of different widths.
        #expect(claude(history + [rule(60), "❯" + nbsp, rule(40)] + claudeFooter) == .unknown)
        // A question without its footer, and one cut at the top (no rule, no header).
        let cutBottom = Array(question(header: single("Lunch"), lines: ["  Where should we eat today?"], options: lunchOptions)
            .dropLast(padding.count + 1))
        #expect(claude(cutBottom) == .unknown)
        let full = question(header: single("Lunch"), lines: ["  Where should we eat today?"], options: lunchOptions)
        let cutTop = Array(full.drop(while: { !$0.contains("Where should") }))
        #expect(claude(cutTop) == .unknown)
        // A permission menu with its choices cut.
        let menu = permission(title: "Bash command", detail: bashDetail, question: "Do you want to proceed?",
                              options: [" ❯ 1. Yes", "   2. No"])
        #expect(claude(Array(menu.dropLast(padding.count + 2))) == .unknown)
        // A menu's remains above a prompt box being drawn.
        let remains = claudePrompt(["❯" + nbsp], above: history + [" Do you want to proceed?", " ❯ 1. Yes", "   2. No"])
        #expect(claude(remains) == .unknown)
        // A footer too long for the prompt box's status lines.
        #expect(claude(claudePrompt(["❯" + nbsp], footer: Array(repeating: "  status", count: 12))) == .unknown)
    }

    // MARK: Codex

    private func codexScreen(composer: String, continuation: [String] = [], above: [String]? = nil,
                             footer: [String]? = nil) -> [String] {
        let history = above ?? [
            "\u{1B}[38;2;99;168;248m>_ \u{1B}[1m\u{1B}[39mOpenAI Codex\u{1B}[0;2m (v0.162.1)\u{1B}[0m",
            "",
            "\u{1B}[1;2m› \u{1B}[0mRename the helper",
            "",
            "\u{1B}[2m• \u{1B}[0mRenamed it.",
            "",
            "\u{1B}[2m  Worked for 3s • 10:02",
            "\u{1B}[0m",
            "",
        ]
        let lines = footer ?? ["  \u{1B}[38;2;246;226;183mmodel-x high\u{1B}[39m · ~/code/garden",
                               "\u{1B}[39m  \u{1B}[1m?\u{1B}[0m for shortcuts"]
        return history + [composer] + continuation + [""] + lines + padding
    }

    @Test func codexEmptyPrompt() {
        #expect(codex(codexScreen(composer: "\u{1B}[1m›\u{1B}[0m " + dim("Explain this codebase"))) == .promptEmpty)
        #expect(codex(codexScreen(composer: "\u{1B}[1m›\u{1B}[0m")) == .promptEmpty)
        // While it works.
        let working = codexScreen(composer: "\u{1B}[1m›\u{1B}[0m " + dim("Explain this codebase"), above: [
            "\u{1B}[1;2m› \u{1B}[0mRename the helper", "", "• Working (3s • esc to interrupt)", ""])
        #expect(codex(working) == .promptEmpty)

        // A draft.
        let draft = codexScreen(composer: "\u{1B}[1m›\u{1B}[0m rename the other helper too",
                                footer: ["  model-x high · ~/code/garden", "    ⚠ 3 warnings · f2 to view"])
        #expect(codex(draft) == .promptWithDraft)
        #expect(codex(codexScreen(composer: "\u{1B}[1m›\u{1B}[0m a long draft running over the edge",
                                  continuation: ["  onto a second row"])) == .promptWithDraft)

        // The last `›` is a sent message (its marker dimmed): the composer is not on the screen.
        let sentLast = ["• Earlier words.", "", "\u{1B}[1;2m› \u{1B}[0mRename the helper", "",
                        "\u{1B}[2m  Worked for 3s • 10:02", "\u{1B}[0m"] + padding
        #expect(codex(sentLast) == .unknown)
        // A numbered menu drawn with `›` as its highlight.
        let menu = ["  Trust this folder?", "", "\u{1B}[1m›\u{1B}[0m 1. Trust and continue", "  2. Quit", "",
                    "  enter continue · esc quit"] + padding
        #expect(codex(menu) == .unknown)
        let menuSpaced = codexScreen(composer: "\u{1B}[1m›\u{1B}[0m 1. Update now", footer: ["  enter continue · esc skip"])
        #expect(codex(menuSpaced) == .unknown)
        // A composer whose footer holds more than the status lines (a draft's first line empty, its text below).
        let hidden = codexScreen(composer: "\u{1B}[1m›\u{1B}[0m",
                                 footer: ["  the rest of a draft", "  model-x high · ~/code/garden", "  ? for shortcuts"])
        #expect(codex(hidden) == .unknown)
    }

    // MARK: Privacy

    @Test func descriptionsCarryNoScreenText() {
        let secret = "zebra-secret"
        let menu = QuestionMenu(question: secret, options: [secret, secret], allowsSeveral: true, index: 1, count: 2)
        let permission = PermissionMenu(yes: 1, alwaysRule: secret, always: 2, no: 3)
        let review = QuestionReview(count: 2, unanswered: 0)
        let values: [Any] = [menu, permission, review, ChatScreen.question(menu), ChatScreen.permission(permission),
                             ChatScreen.review(review), ChatScreen.promptEmpty]
        for value in values {
            #expect(!String(describing: value).contains(secret))
            #expect(!String(reflecting: value).contains(secret))
            #expect(Mirror(reflecting: value).children.isEmpty)
            var dumped = ""
            dump(value, to: &dumped)
            #expect(!dumped.contains(secret))
        }
        // A recognized screen's own text stays out too.
        let screen = claude(question(header: single("Lunch"), lines: ["  Where should we eat, \(secret)?"], options: lunchOptions))
        #expect(screen != .unknown)
        #expect(!String(describing: screen).contains(secret))
        var dumped = ""
        dump(screen, to: &dumped)
        #expect(!dumped.contains(secret))
    }
}
