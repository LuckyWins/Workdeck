import Foundation
@testable import Workdeck

/// Made-up screens with the structure Claude Code 2.1.349 and Codex 0.162.1 draw, as `tmux capture-pane -p -e` gives
/// them (the fixtures of `ChatScreenTests`), for the writer's and the controller's tests.
enum ChatScreenFixtures {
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
    /// The box holding a message just pasted (`Ship it`).
    static let pasted = claudeBox("❯" + nbsp + "Ship it")
    /// While the agent works, with a message just pasted.
    static func workingPasted(_ spinner: String) -> [String] {
        claudeBox("❯" + nbsp + "Ship it", above: history + ["\u{1B}[38;5;174m\(spinner)\u{1B}[39m"],
                  footer: ["  5h 12%", "  ⏸ manual mode on · esc to interrupt"])
    }
    /// A chat that waits at its plan limit for the reset (its line as the docs quote it; how it is drawn is made up).
    static let limitReached = claudeBox("❯" + nbsp, above: history + [gray("Usage limit reached · limit resets 3:45pm"), ""])
    /// A pasted text that starts with `!`: Claude Code's bash mode, which the recognizers do not know.
    static let bashMode = claudeBox("\u{1B}[38;5;211m!" + nbsp + "\u{1B}[39mls -la", footer: ["  5h 12%", "  ! for bash mode"])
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
    /// Codex's composer holding a message just pasted (`? for shortcuts` hides while a draft is typed).
    static let codexPasted: [String] = Array(codexEmpty.prefix(9)) + [
        "\u{1B}[1m›\u{1B}[0m Ship it",
        "",
        "  \u{1B}[38;2;246;226;183mmodel-x high\u{1B}[39m · ~/code/garden",
    ] + padding
    /// One of Codex's own selection menus where its composer was.
    static let codexMenu: [String] = Array(codexEmpty.prefix(9)) + [
        "\u{1B}[7m› 1. Update now\u{1B}[0m",
        "  2. Skip",
        "",
        "  \u{1B}[2menter continue · esc skip\u{1B}[0m",
    ] + padding

    // MARK: Permission

    static let bash = bashMenu([
        " ❯ 1. Yes",
        "   2. Yes, and don’t ask again for: npm run build *",
        "   3. Yes, and switch to auto mode · auto mode handles these prompts for you",
        "   4. No",
    ])
    /// The same command's menu without a "don't ask again" choice.
    static let bashYesNo = bashMenu([" ❯ 1. Yes", "   2. No"])

    /// `npm run build`'s permission menu with these choices.
    static func bashMenu(_ choices: [String]) -> [String] {
        history + ["\u{1B}[38;5;153m" + String(repeating: "─", count: 60), " " + bold("Bash command"),
                   " \u{1B}[38;5;248mBuild the app\u{1B}[39m", "",
                   "\u{1B}[38;5;239m" + String(repeating: "╌", count: 60) + "\u{1B}[39m",
                   " \u{1B}[39mnpm run build",
                   "\u{1B}[38;5;239m" + String(repeating: "╌", count: 60) + "\u{1B}[39m",
                   "", " \u{1B}[39mDo you want to proceed?"]
            + choices
            + ["", " \u{1B}[38;5;248mtab to amend · ctrl+x r to report unwanted prompt · esc to cancel\u{1B}[39m"]
            + padding
    }

    /// Editing `notes.md`: Yes, accept edits for the session (no rule), No.
    static let editNotes = history + ["\u{1B}[38;5;153m" + String(repeating: "─", count: 60), " " + bold("Edit file"),
                                      " notes.md", "",
                                      "\u{1B}[38;5;239m" + String(repeating: "╌", count: 60) + "\u{1B}[39m",
                                      "  3 -an old line", "  3 +a new line",
                                      "\u{1B}[38;5;239m" + String(repeating: "╌", count: 60) + "\u{1B}[39m",
                                      "", " \u{1B}[39mDo you want to make this edit to notes.md?",
                                      " ❯ 1. Yes",
                                      "   2. Yes, and switch to accept edits (auto-approve file edits and",
                                      "      common file commands) for this session (shift+tab)",
                                      "   3. No",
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

    /// The toppings as the one question of its message, several-choice.
    static let toppingsAlone = question(header: "  " + bold("Ask ") + gray("· ") + "Toppings",
                                        lines: ["  Which toppings go on the pizza?"], options: toppings, submit: "Submit",
                                        footer: "↑/↓ to navigate · space to toggle · esc to cancel")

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

    /// The lunch question after its `3`: "Type something else" is a field now, highlighted, its dimmed placeholder
    /// showing while empty. As verified on Claude Code 2.1.351 (made-up words): option 1 loses its `❯`, the footer
    /// reads `enter to submit · ctrl+g to edit in <editor>`, the rule, header and question stay.
    static func lunchOther(_ typed: String?) -> [String] {
        question(
            header: "  " + bold("Ask ") + gray("· ") + "Lunch", lines: ["  Where should we eat today?"],
            options: [
                "   \u{1B}[38;5;153m \u{1B}[38;5;248m1. \u{1B}[39mNoodles",
                "       \u{1B}[38;5;248mQuick and warm.\u{1B}[39m",
                "    \u{1B}[38;5;248m2. \u{1B}[39mSalad",
                "       \u{1B}[38;5;248mLight and fresh, a little dull.\u{1B}[39m",
                "  \u{1B}[38;5;153m❯\u{1B}[38;5;248m 3. "
                    + (typed.map { "\u{1B}[39m\($0)" } ?? "\u{1B}[2m\u{1B}[39mType something else\u{1B}[0m"),
            ],
            footer: "↑/↓ to navigate · enter to submit · ctrl+g to edit in Vim · esc to cancel")
    }
    static let lunchOtherFocused = lunchOther(nil)
    static let lunchOtherTyped = lunchOther("Somewhere sunny")
    /// The first of two questions with "Type something else" typed in: the tab bar stays, the footer loses
    /// `←/→ to switch` (the arrows move in the field), as verified.
    static let twoFirstOtherTyped = question(
        header: "  \u{1B}[1mAsk \u{1B}[7m Pizza \u{1B}[0m  Toppings   Submit", lines: ["  Where should we eat today?"],
        options: Array(lunchOther("Somewhere sunny").dropFirst(history.count + 4).prefix(5)),
        footer: "↑/↓ to navigate · enter to submit · ctrl+g to edit in Vim · esc to cancel")
    /// The second of two questions, several-choice, after Down to "Type something else": empty, then typed in (the
    /// paste marks it `[✔]`; long words wrap at 11), then after Enter on it empty (the highlight goes to `Next`,
    /// unmarked). As verified on a single several-choice question (made-up words).
    static func twoSecondOther(_ typed: String?, onNext: Bool = false) -> [String] {
        let other: String
        if let typed {
            other = "  \u{1B}[38;5;153m❯ \u{1B}[38;5;248m4. \u{1B}[38;5;114m[✔] \u{1B}[39m\(typed)"
        } else if onNext {
            other = "    \u{1B}[38;5;248m4. \u{1B}[39m[ ] \u{1B}[38;5;248mType something else\u{1B}[39m"
        } else {
            other = "  \u{1B}[38;5;153m❯\u{1B}[39m \u{1B}[38;5;248m4. \u{1B}[39m[ ] \u{1B}[2mType something else\u{1B}[0m"
        }
        let next = onNext ? "\u{1B}[38;5;248m  \u{1B}[38;5;153m❯    \u{1B}[1mNext\u{1B}[0m" : "\u{1B}[38;5;248m       \u{1B}[1m\u{1B}[39mNext\u{1B}[0m"
        let rows = [
            "   \u{1B}[38;5;153m \u{1B}[38;5;248m1. \u{1B}[39m[ ] Olives",
            "           \u{1B}[38;5;248mSalty.\u{1B}[39m",
            "\u{1B}[38;5;248m    2. \u{1B}[38;5;114m[✔]\u{1B}[39m Basil",
            "           \u{1B}[38;5;248mFragrant.\u{1B}[39m",
            "    \u{1B}[38;5;248m3. \u{1B}[39m[ ] Chili flakes",
            other,
        ] + (typed == nil ? [] : ["           and a long note that wraps"]) + [next]
        return history + ["\u{1B}[49m" + String(repeating: "─", count: 60),
                          "  \u{1B}[1mAsk  \u{1B}[0mPizza ✔  \u{1B}[1;7m Toppings \u{1B}[0m  Submit", "",
                          "  Which toppings go on the pizza?"]
            + rows + ["", "  \u{1B}[38;5;248m↑/↓ to navigate · enter to confirm · ctrl+g to edit in Vim · esc to cancel\u{1B}[39m"]
            + padding
    }
    static let twoSecondOtherTyped = twoSecondOther("Extra cheese")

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
