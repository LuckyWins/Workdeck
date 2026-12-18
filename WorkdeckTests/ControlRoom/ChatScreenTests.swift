import Testing
import Foundation
@testable import Workdeck

/// Made-up screens with the structure Claude Code 2.1.349 and Codex 0.162.1 draw (verified on scratch chats,
/// 2026-12-17; Claude Code's again on 2.1.352, 2026-12-18), as `tmux capture-pane -p -e` gives them: the text with its
/// SGR attributes.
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

    /// The four modes Shift+Tab cycles through, as their mode lines read idle, while working and at a session's start.
    private let modes = [
        "⏸ manual mode on",
        "⏵⏵ accept edits on (shift+tab to cycle)",
        "⏸ plan mode on (shift+tab to cycle)",
        "  \u{1B}[38;5;220m⏵⏵ auto mode on \u{1B}[38;5;248m(shift+tab to cycle)\u{1B}[39m",
    ]

    @Test func everyModeLetsAnEmptyBoxBeEmpty() {
        for mode in modes {
            let line = mode.hasPrefix("  ") ? mode : "  \u{1B}[38;5;248m" + mode + "\u{1B}[39m"
            for footer in [line, line + " \u{1B}[38;5;248m· esc to interrupt\u{1B}[39m", line + " · ← for agents"] {
                #expect(claude(claudePrompt(["❯" + nbsp + dim("Try \"fix the flaky test\"")], footer: ["  5h 12%", footer])) == .promptEmpty)
                #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  5h 12%", footer])) == .promptEmpty)
                #expect(claude(claudePrompt(["❯" + nbsp], footer: [footer])) == .promptEmpty)
                // A draft stays a draft in every mode.
                #expect(claude(claudePrompt(["❯" + nbsp + "half a thought"], footer: ["  5h 12%", footer])) == .promptWithDraft)
            }
        }
        // A mode's words running on into something else, and a mode not in the cycle.
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  ⏵⏵ auto mode on (shift+tab to cycle) for now"])) == .unknown)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  ⏸ manual mode only"])) == .unknown)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  ⏵⏵ auto modes on"])) == .unknown)
        // Hints after a mode line change between versions and say nothing about the box (seen on 2.1.352: the cycle hint
        // left out, a tip and a remote session after it, cut at the pane's edge); one that awaits a key does.
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  ⏵⏵ auto mode on"])) == .promptEmpty)
        #expect(claude(claudePrompt(["❯" + nbsp + dim("Try \"fix the flaky test\"")], footer: [
            "  \u{1B}[38;2;153;153;153m7d 23%\u{1B}[39m",
            "  \u{1B}[38;2;255;193;7m⏵⏵ auto mode on\u{1B}[38;2;153;153;153m · install the tool for status · "
                + "\u{1B}[38;2;215;119;87m✉\u{1B}[39m \u{1B}[38;2;153;153;153m0a1b2c3d-4e5f-6a7b-\u{1B}[39m",
        ])) == .promptEmpty)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  ⏸ manual mode on · ctrl+t to hide tasks"])) == .promptEmpty)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  ⏵⏵ auto mode on (shift+tab to cycle) · esc to interrupt · ← for agents"]))
                == .promptEmpty)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  ⏵⏵ auto mode on · 2 local agents · ↓ to manage"])) == .promptEmpty)
        #expect(claude(claudePrompt(["❯" + nbsp + "half a thought"], footer: ["  ⏵⏵ auto mode on · a tip"])) == .promptWithDraft)
        // A hint that awaits a key, and a hint glued to the mode's words.
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  ⏸ manual mode on · esc again to cancel"])) == .unknown)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  ⏵⏵ auto mode on · press Enter to confirm"])) == .unknown)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  ⏵⏵ auto mode on · Press Ctrl-C again to exit"])) == .unknown)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  ⏵⏵ auto mode on· a tip"])) == .unknown)
    }

    @Test func theAgentsListUnderTheModeLineIsNotRead() {
        // While background agents run, Claude Code lists them under the mode line (seen on 2.1.352).
        let mode = "  \u{1B}[38;2;255;193;7m⏵⏵ auto mode on\u{1B}[38;2;153;153;153m · a tip\u{1B}[39m"
        let agents = ["", "  \u{1B}[1m⏺ main\u{1B}[0m",
                      "  \u{1B}[38;2;153;153;153m◯ general-purpose\u{1B}[39m  \u{1B}[38;2;153;153;153mReading a file 2m 3s · ↓ 10k tokens\u{1B}[39m"]
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  5h 12%", mode] + agents)) == .promptEmpty)
        #expect(claude(claudePrompt(["❯" + nbsp + dim("Try \"fix the flaky test\"")], footer: [mode] + agents)) == .promptEmpty)
        #expect(claude(claudePrompt(["❯" + nbsp + "half a thought"], footer: [mode] + agents)) == .promptWithDraft)
        // Anything else after the mode line: no blank before it, a line of words, a menu's line, two blanks.
        #expect(claude(claudePrompt(["❯" + nbsp], footer: [mode, "  ⏺ main"])) == .unknown)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: [mode, "", "  some words"])) == .unknown)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: [mode, "", "  ❯ 1. Yes"])) == .unknown)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: [mode, "", "", "  ⏺ main"])) == .unknown)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: [mode, "", "  ⏺ main", "  -- INSERT --"])) == .unknown)
    }

    @Test func aNamedChatsBoxIsRecognized() {
        // Once a chat is named, Claude Code draws its name in the box's top rule (seen on 2.1.352).
        func named(_ top: String, _ box: [String], bottom: String? = nil) -> [String] {
            history + ["\u{1B}[38;5;244m" + top + "\u{1B}[39m"] + box.map { "\u{1B}[39m" + $0 } + [bottom ?? rule()]
                + claudeFooter + padding
        }
        let top = String(repeating: "─", count: 51) + " a chat ─"
        #expect(claude(named(top, ["❯" + nbsp])) == .promptEmpty)
        #expect(claude(named(top, ["❯" + nbsp + dim("Try \"fix the flaky test\"")])) == .promptEmpty)
        #expect(claude(named(top, ["❯" + nbsp + "half a thought"])) == .promptWithDraft)
        // Not the same width, a name glued to the dashes, no dashes after it, a name as the bottom rule.
        #expect(claude(named(String(repeating: "─", count: 40) + " a chat ─", ["❯" + nbsp])) == .unknown)
        #expect(claude(named(String(repeating: "─", count: 52) + "a chat ─", ["❯" + nbsp])) == .unknown)
        #expect(claude(named(String(repeating: "─", count: 53) + " a chat", ["❯" + nbsp])) == .unknown)
        #expect(claude(named(rule(), ["❯" + nbsp], bottom: top)) == .unknown)
    }

    @Test func onlyTheVerifiedEmptyBoxIsEmpty() {
        // Dimmed text not right after the marker.
        #expect(claude(claudePrompt(["❯" + nbsp + " " + dim("Try \"fix the flaky test\"")])) == .unknown)
        // A mode line not seen while verifying, vim mode, or no mode line at all.
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  5h 12%", "  -- NORMAL --"])) == .unknown)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  -- INSERT --", "  ⏸ manual mode on"])) == .unknown)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  5h 12%", "  ⏵⏵ bypass permissions on"])) == .unknown)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: ["  Press Ctrl-C again to exit"])) == .unknown)
        #expect(claude(claudePrompt(["❯" + nbsp], footer: [])) == .unknown)
        // A draft stays a draft whatever the lines under the box (a paste hint takes the mode line's place).
        #expect(claude(claudePrompt(["❯" + nbsp + "half a thought"], footer: ["  5h 12%", "  paste again to expand"])) == .promptWithDraft)
    }

    @Test func aChipAloneIsADraft() {
        // Claude Code draws a collapsed paste or an image as a chip, in the text's color; a dimmed one is typed too.
        for chip in ["[Pasted text #1 +29 lines]", "[Image #2]"] {
            #expect(claude(claudePrompt(["❯" + nbsp + chip], footer: ["  5h 12%", "  paste again to expand"])) == .promptWithDraft)
            #expect(claude(claudePrompt(["❯" + nbsp + dim(chip)])) == .promptWithDraft)
        }
        // Codex draws its chips in cyan.
        for chip in ["[Pasted Content 2389 chars]", "[Image #1]"] {
            #expect(codex(codexScreen(composer: "\u{1B}[1m›\u{1B}[0m \u{1B}[38;5;6m\(chip)\u{1B}[39m", footer: codexDraftFooter)) == .promptWithDraft)
            #expect(codex(codexScreen(composer: "\u{1B}[1m›\u{1B}[0m " + dim(chip))) == .promptWithDraft)
        }
    }

    @Test func aMenusRemainsAboveTheBoxMakeItUnknown() {
        // Highlighted options at any indent, `/model`'s two spaces after the number, footers.
        for remains in ["  ❯ 5.  Haiku 5.5 ✔            Fastest", "❯ 1. Yes", "   ❯ 2. No", " ❯ 3. No", "❯" + nbsp + "4. Other",
                        "  ↑/↓ to navigate · enter to save · esc to cancel", " enter to confirm"] {
            #expect(claude(claudePrompt(["❯" + nbsp], above: history + [remains])) == .unknown)
        }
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
                            footer: String = " \u{1B}[38;5;248mtab to amend · ctrl+x r to report unwanted prompt · esc to cancel\u{1B}[39m",
                            width: Int = 60) -> [String] {
        history + ["\u{1B}[38;5;153m" + String(repeating: "─", count: width), " " + bold(title)] + detail
            + ["", " \u{1B}[39m" + question] + options + ["", footer] + padding
    }

    private let bashDetail = [" \u{1B}[38;5;248mBuild the app\u{1B}[39m", "", "\u{1B}[38;5;239m" + String(repeating: "╌", count: 60),
                              " \u{1B}[39mnpm run build", "\u{1B}[38;5;239m" + String(repeating: "╌", count: 60)]

    /// A recognized permission's numbers and rule, without the lines it keeps for `shows`.
    private func numbers(_ screen: ChatScreen) -> PermissionMenu? {
        guard case .permission(var menu) = screen else { return nil }
        menu.shown = []
        return menu
    }

    private func bashMenu(_ always: [String]) -> [String] {
        permission(title: "Bash command", detail: bashDetail, question: "Do you want to proceed?",
                   options: [" ❯ 1. Yes"] + always + ["   3. Yes, and switch to auto mode · auto mode handles these prompts for you", "   4. No"])
    }

    @Test func aBashPermissionShowsItsAlwaysRule() throws {
        let menu = permission(title: "Bash command", detail: bashDetail, question: "Do you want to proceed?", options: [
            " \u{1B}[38;5;153m❯ \u{1B}[38;5;248m1. \u{1B}[38;5;153mYes\u{1B}[39m",
            "   \u{1B}[38;5;248m2. \u{1B}[39mYes, and don’t ask again for: npm run build *",
            "   \u{1B}[38;5;248m3. \u{1B}[39mYes, and switch to auto mode \u{1B}[38;5;248m· auto mode handles these prompts for you\u{1B}[39m",
            "\u{1B}[38;5;248m   4. \u{1B}[39mNo",
        ])
        #expect(numbers(claude(menu)) == PermissionMenu(yes: 1, alwaysRule: "npm run build *", always: 2, autoMode: 3, no: 4))

        // The highlight may be anywhere: a digit picks its option wherever it is.
        let onNo = permission(title: "Bash command", detail: bashDetail, question: "Do you want to proceed?", options: [
            "   1. Yes", "   2. Yes, and don't ask again for: npm run build *", " ❯ 3. No",
        ], footer: " ctrl+x r to report unwanted prompt · esc to cancel")
        #expect(numbers(claude(onNo)) == PermissionMenu(yes: 1, alwaysRule: "npm run build *", always: 2, no: 3))

        // A folder access rule on one line.
        let access = bashMenu(["   2. Yes, and always allow access to /srv/garden from this project"])
        #expect(numbers(claude(access)) == PermissionMenu(yes: 1, alwaysRule: "/srv/garden", always: 2, autoMode: 3, no: 4))
    }

    @Test func aWrappedRuleIsReadAsTheScreenMostLikelyMeansIt() throws {
        // The menu's text ends a column short of the pane (59 of 60) and spans 53 columns after `   2. `.
        // A line ending short of that broke at a space.
        let short = "   2. Yes, and always allow access to /srv/garden from"
        try #require(short.count < 59)
        #expect(numbers(claude(bashMenu([short, "      this project"])))
                == PermissionMenu(yes: 1, alwaysRule: "/srv/garden", always: 2, autoMode: 3, no: 4))
        // A full line whose last word and the next line's first fit the width together broke at a space too.
        let full = "   2. Yes, and always allow access to /srv/garden from this"
        try #require(full.count == 59)
        #expect(numbers(claude(bashMenu([full, "      project"])))
                == PermissionMenu(yes: 1, alwaysRule: "/srv/garden", always: 2, autoMode: 3, no: 4))
        // A full line whose words do not fit together was cut inside one long word (C50): glued back.
        let cut = "   2. Yes, and always allow access to /Users/someone/projec"
        try #require(cut.count == 59)
        let long = bashMenu([cut, "      ts/a-very-long-folder-name-for-the-garden-planner from", "      this project"])
        #expect(numbers(claude(long)) == PermissionMenu(
            yes: 1, alwaysRule: "/Users/someone/projects/a-very-long-folder-name-for-the-garden-planner", always: 2, autoMode: 3, no: 4))
        // The choice's own words before the rule end at a space, even on a full line before a long word (a pane 36
        // columns wide: lines end at 35, 29 columns after `   2. `).
        let edge = "   2. Yes, and don’t ask again for:"
        try #require(edge.count == 35)
        let narrow = permission(title: "Bash command", detail: bashDetail, question: "Do you want to proceed?", options: [
            " ❯ 1. Yes", edge, "      " + String(repeating: "x", count: 29), "      yyyy *", "   3. No",
        ], width: 36)
        #expect(numbers(claude(narrow)) == PermissionMenu(
            yes: 1, alwaysRule: String(repeating: "x", count: 29) + "yyyy *", always: 2, no: 3))
        // Characters whose width is not certain (wide East Asian ones) on a wrapped line: a break at a space, as most are.
        let wide = bashMenu(["   2. Yes, and don’t ask again for: echo 花園の計画 and then", "      some more *"])
        #expect(numbers(claude(wide)) == PermissionMenu(
            yes: 1, alwaysRule: "echo 花園の計画 and then some more *", always: 2, autoMode: 3, no: 4))
        // On one line nothing is joined: the rule is read as it is.
        let oneLine = bashMenu(["   2. Yes, and don’t ask again for: echo 花園 *"])
        #expect(numbers(claude(oneLine)) == PermissionMenu(yes: 1, alwaysRule: "echo 花園 *", always: 2, autoMode: 3, no: 4))
    }

    /// Claude Code 2.1.352 in a pane 53 columns wide (a scratch chat, 2026-12-18; the path made up, as long as the real
    /// one): the folder's path is cut inside a word over two lines, the auto mode choice wraps too.
    @Test func aNarrowPanesCutFolderIsGluedBack() throws {
        let command = "touch /Users/person/Development/xcodeProjects/Workdeck/.superpowers/permission-test-2.txt"
        let detail = [" \u{1B}[0m\u{1B}[38;2;168;168;168mMake a test file\u{1B}[39m", "", "\u{1B}[38;2;80;80;80m" + String(repeating: "╌", count: 53),
                      " \u{1B}[2m\u{1B}[39m│ \u{1B}[0mtouch /Users/person/Development/xcodeProjects/Wor",
                      " \u{1B}[2m│ \u{1B}[0mkdeck/.superpowers/permission-test-2.txt",
                      "\u{1B}[38;2;80;80;80m" + String(repeating: "╌", count: 53)]
        let menu = permission(title: "Bash command", detail: detail, question: "Do you want to proceed?", options: [
            " \u{1B}[38;2;177;185;249m❯ \u{1B}[38;2;168;168;168m1. \u{1B}[38;2;177;185;249mYes\u{1B}[39m",
            "\u{1B}[38;2;177;185;249m   \u{1B}[38;2;168;168;168m2. \u{1B}[39mYes, and always allow access to",
            "      \u{1B}[1m/Users/person/Development/xcodeProjects/Workde\u{1B}[0m",
            "      \u{1B}[1mck/.superpowers \u{1B}[0mfrom this project",
            "   \u{1B}[38;2;168;168;168m3. \u{1B}[39mYes, and switch to auto mode \u{1B}[38;2;168;168;168m· auto mode\u{1B}[39m",
            "      \u{1B}[38;2;168;168;168mhandles these prompts for you\u{1B}[39m",
            "\u{1B}[38;2;168;168;168m   4. \u{1B}[39mNo",
        ], footer: " \u{1B}[38;2;168;168;168mtab to amend · esc to cancel\u{1B}[39m", width: 53)
        try #require(("      /Users/person/Development/xcodeProjects/Workde").count == 52)
        guard case .permission(let read) = claude(menu) else { Issue.record("not a permission"); return }
        #expect(read.alwaysRule == "/Users/person/Development/xcodeProjects/Workdeck/.superpowers")
        #expect(read.always == 2 && read.autoMode == 3 && read.no == 4)
        #expect(read.shows(tool: "Bash", command: command, fileName: nil))
    }

    @Test func anEditPermissionWithoutAlwaysHasNone() {
        let diff = [" notes.md", "", dashes(), "  3 -an old line", "  3 +a new line", dashes()]
        let edit = permission(title: "Edit file", detail: diff, question: "Do you want to make this edit to notes.md?", options: [
            " ❯ 1. Yes",
            "   2. Yes, and switch to accept edits (auto-approve file edits and",
            "      common file commands) for this session (shift+tab)",
            "   3. No",
        ])
        #expect(numbers(claude(edit)) == PermissionMenu(yes: 1, alwaysRule: nil, always: nil, no: 3))

        let create = permission(title: "Create file", detail: [" notes.md", "", dashes(), "  1 hello", dashes()],
                                question: "Do you want to create notes.md?", options: [" ❯ 1. Yes", "   2. No"])
        #expect(numbers(claude(create)) == PermissionMenu(yes: 1, alwaysRule: nil, always: nil, no: 2))
    }

    @Test func aPermissionShowsItsCall() throws {
        let bash = claude(bashMenu(["   2. Yes, and don’t ask again for: npm run build *"]))
        guard case .permission(let menu) = bash else { Issue.record("not a permission: \(bash)"); return }
        #expect(menu.shows(tool: "Bash", command: "npm run build", fileName: nil))
        #expect(!menu.shows(tool: "Bash", command: "npm run test", fileName: nil))
        #expect(!menu.shows(tool: "Bash", command: nil, fileName: nil))
        #expect(!menu.shows(tool: "Edit", command: nil, fileName: "npm run build"))
        #expect(!menu.shows(tool: "WebFetch", command: "npm run build", fileName: nil))

        // A long command is drawn as a quote, wrapped.
        let quoted = claude(permission(title: "Bash command", detail: [
            " Make the folder", "", dashes(),
            " " + dim("│ ") + "mkdir -p \"/Users/someone/garden/a-long-folder-na",
            " " + dim("│ ") + "me/inside\" && pwd", dashes(),
        ], question: "Do you want to proceed?", options: [" ❯ 1. Yes", "   2. No"]))
        guard case .permission(let long) = quoted else { Issue.record("not a permission: \(quoted)"); return }
        #expect(long.shows(tool: "Bash", command: "mkdir -p \"/Users/someone/garden/a-long-folder-name/inside\" && pwd", fileName: nil))
        #expect(!long.shows(tool: "Bash", command: "mkdir -p \"/Users/someone/garden\" && pwd", fileName: nil))

        // Two edits of different files never match each other's call; the path under the title ends in the name.
        func edit(_ path: String, _ name: String) -> PermissionMenu? {
            let screen = claude(permission(title: "Edit file", detail: [" " + gray(path), "", dashes(), "  3 -old", "  3 +new", dashes()],
                                           question: "Do you want to make this edit to " + bold(name) + "?",
                                           options: [" ❯ 1. Yes", "   2. No"]))
            guard case .permission(let menu) = screen else { return nil }
            return menu
        }
        let notes = try #require(edit("docs/notes.md", "notes.md"))
        let readme = try #require(edit("README.md", "README.md"))
        #expect(notes.shows(tool: "Edit", command: nil, fileName: "notes.md"))
        #expect(!notes.shows(tool: "Edit", command: nil, fileName: "README.md"))
        #expect(readme.shows(tool: "Edit", command: nil, fileName: "README.md"))
        #expect(!readme.shows(tool: "Edit", command: nil, fileName: "notes.md"))
        #expect(!notes.shows(tool: "Write", command: nil, fileName: "notes.md"))
        #expect(!notes.shows(tool: "Edit", command: nil, fileName: nil))
        #expect(!notes.shows(tool: "Bash", command: "notes.md", fileName: nil))
        // A path whose name differs from the question's.
        let mixed = try #require(edit("docs/other.md", "notes.md"))
        #expect(!mixed.shows(tool: "Edit", command: nil, fileName: "notes.md"))
        let asksAnother = try #require(edit("docs/notes.md", "other.md"))
        #expect(!asksAnother.shows(tool: "Edit", command: nil, fileName: "notes.md"))

        let create = claude(permission(title: "Create file", detail: [" sub/inner.txt", "", dashes(), "  1 hi", dashes()],
                                       question: "Do you want to create " + bold("inner.txt") + "?",
                                       options: [" ❯ 1. Yes", "   2. No"]))
        guard case .permission(let created) = create else { Issue.record("not a permission: \(create)"); return }
        #expect(created.shows(tool: "Write", command: nil, fileName: "inner.txt"))
        #expect(!created.shows(tool: "Edit", command: nil, fileName: "inner.txt"))
        #expect(!created.shows(tool: "Write", command: nil, fileName: "outer.txt"))

        // A menu built without its screen lines matches nothing.
        #expect(!PermissionMenu(yes: 1, alwaysRule: nil, always: nil, no: 2).shows(tool: "Bash", command: "ls", fileName: nil))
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

    @Test func aWrappedLabelIsReadInPartAndShowsNothing() {
        // The rest of a wrapped label sits where a description does: only its first line is read.
        let screen = question(header: single("Lunch"), lines: ["  Where should we eat today?"], options: [
            "  ❯ 1. The noodle bar on the corner that opens early and closes very",
            "       late",
            "       Quick and warm.",
            "    2. Salad",
            "    3. Type something else",
        ])
        let menu = QuestionMenu(question: "Where should we eat today?",
                                options: ["The noodle bar on the corner that opens early and closes very", "Salad"],
                                allowsSeveral: false, index: 0, count: 1)
        #expect(claude(screen) == .question(menu))
        let asked = AskedQuestion(header: "Lunch", question: "Where should we eat today?", options: [
            AskedOption(label: "The noodle bar on the corner that opens early and closes very late", detail: "Quick and warm."),
            AskedOption(label: "Salad", detail: nil),
        ], allowsSeveral: false)
        #expect(!menu.shows(asked))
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

    // MARK: A named chat, a narrow pane

    /// `menu` with a named chat's name in a rule under it (seen on Claude Code 2.1.352): `──── name ─`, as wide as the
    /// menu's rule, at the very bottom; `blank` lines above it, which a menu shorter than the one before it leaves.
    private func named(_ menu: [String], blank: Int = 0, width: Int = 60, label: String = " a chat ─") -> [String] {
        Array(menu.dropLast(padding.count)) + Array(repeating: "", count: blank)
            + ["\u{1B}[38;2;136;136;136m" + String(repeating: "─", count: width - label.count) + label + "\u{1B}[39m"]
    }

    @Test func aNamedChatsMenusAreRecognized() {
        let lunch = question(header: single("Lunch"), lines: ["  Where should we eat today?"], options: lunchOptions)
        #expect(claude(named(lunch)) == .question(QuestionMenu(question: "Where should we eat today?",
                                                                options: ["Noodles", "Salad"], allowsSeveral: false,
                                                                index: 0, count: 1)))
        let several = question(header: single("Toppings"), lines: ["  Which toppings go on the pizza?"], options: toppings,
                               submit: "Submit", footer: "↑/↓ to navigate · space to toggle · esc to cancel")
        #expect(claude(named(several)) == .question(QuestionMenu(question: "Which toppings go on the pizza?",
                                                                  options: ["Olives", "Basil", "Chili flakes"],
                                                                  allowsSeveral: true, index: 0, count: 1)))
        let second = question(header: twoSecond, lines: ["  Which toppings go on the pizza?"], options: toppings, submit: "Next",
                              footer: "↑/↓ to navigate · ←/→ to switch · space to toggle · esc to cancel")
        #expect(claude(named(second)) == .question(QuestionMenu(question: "Which toppings go on the pizza?",
                                                                 options: ["Olives", "Basil", "Chili flakes"],
                                                                 allowsSeveral: true, index: 1, count: 2)))
        // The review keeps the height of the question before it: blank lines between its footer and the name.
        #expect(claude(named(reviewLines, blank: 4)) == .review(QuestionReview(count: 2, unanswered: 0)))
        let bash = permission(title: "Bash command", detail: bashDetail, question: "Do you want to proceed?", options: [
            " ❯ 1. Yes", "   2. Yes, and don’t ask again for: npm run build *", "   3. No"],
                              footer: " tab to amend · esc to cancel")
        #expect(numbers(claude(named(bash))) == PermissionMenu(yes: 1, alwaysRule: "npm run build *", always: 2, no: 3))

        // Only that shape, at the very bottom, as wide as the menu's rule, under the menu's footer.
        #expect(claude(named(lunch, width: 50)) == .unknown)
        #expect(claude(named(lunch, label: "a chat ─")) == .unknown)
        #expect(claude(named(lunch, label: " a chat")) == .unknown)
        #expect(claude(Array(lunch.dropLast(padding.count)) + [rule()]) == .unknown)
        #expect(claude(named(lunch) + ["  7d 23%"]) == .unknown)
        #expect(claude(named(lunch) + named(lunch).suffix(1)) == .unknown)
        // A footer wrapped onto a second line ends in no footer.
        let wrapped = Array(lunch.dropLast(padding.count + 1)) + ["  \u{1B}[38;5;248m↑/↓ to navigate · enter to select · esc",
                                                                   "  to cancel\u{1B}[39m"]
        #expect(claude(named(wrapped + padding)) == .unknown)
        // A prompt box keeps its status lines last: a name rule under them is no box.
        #expect(claude(named(claudePrompt(["❯" + nbsp]))) == .unknown)
    }

    /// The review after two questions, as `theSecondOfTwoQuestions` has it.
    private var reviewLines: [String] {
        history + ["\u{1B}[49m" + String(repeating: "─", count: 60), twoReview, "",
                   "  " + bold("Pizza:     ") + "Noodles", "  " + bold("Toppings:  ") + "Olives, Basil", "",
                   "  \u{1B}[38;5;153m❯ \u{1B}[38;5;248m1. \u{1B}[38;5;153mSubmit answers\u{1B}[39m",
                   "\u{1B}[38;5;153m    \u{1B}[38;5;248m2. \u{1B}[39mCancel", "",
                   "  \u{1B}[38;5;248m\(switching)\u{1B}[39m"] + padding
    }

    @Test func aNarrowPaneLeavesHintsOutOfTheFooter() {
        // Claude Code 2.1.352 leaves a question's hints out from the front when its footer does not fit the pane: at 53
        // columns `↑/↓ to navigate`, at 42 `←/→ to switch` too.
        let lunch = QuestionMenu(question: "Where should we eat today?", options: ["Noodles", "Salad"], allowsSeveral: false,
                                 index: 0, count: 1)
        let firstOfTwo = QuestionMenu(question: "Where should we eat today?", options: ["Noodles", "Salad"],
                                      allowsSeveral: false, index: 0, count: 2)
        let secondOfTwo = QuestionMenu(question: "Which toppings go on the pizza?", options: ["Olives", "Basil", "Chili flakes"],
                                       allowsSeveral: true, index: 1, count: 2)
        func first(_ footer: String) -> [String] {
            question(header: twoFirst, lines: ["  Where should we eat today?"], options: lunchOptions, footer: footer)
        }
        func second(_ footer: String) -> [String] {
            question(header: twoSecond, lines: ["  Which toppings go on the pizza?"], options: toppings, submit: "Next", footer: footer)
        }
        func review(_ footer: String) -> [String] {
            reviewLines.map { $0.contains(switching) ? "  \u{1B}[38;5;248m\(footer)\u{1B}[39m" : $0 }
        }
        #expect(claude(first("←/→ to switch · enter to select · esc to cancel")) == .question(firstOfTwo))
        #expect(claude(first("enter to select · esc to cancel")) == .question(firstOfTwo))
        #expect(claude(second("←/→ to switch · space to toggle · esc to cancel")) == .question(secondOfTwo))
        #expect(claude(second("space to toggle · esc to cancel")) == .question(secondOfTwo))
        #expect(claude(review("←/→ to switch · enter to select · esc to cancel")) == .review(QuestionReview(count: 2, unanswered: 0)))
        #expect(claude(review("enter to select · esc to cancel")) == .review(QuestionReview(count: 2, unanswered: 0)))
        let narrowSingle = question(header: single("Lunch"), lines: ["  Where should we eat today?"], options: lunchOptions,
                                    footer: "enter to select · esc to cancel")
        #expect(claude(narrowSingle) == .question(lunch))
        // As the user's chat showed it: named, narrow, the question quoted.
        let quoted = question(header: single("Lunch"), lines: ["  " + dim("│ ") + "Where should we eat", "  " + dim("│ ") + "today?"],
                              options: lunchOptions, footer: "↑/↓ to navigate · enter to select · esc to cancel")
        #expect(claude(named(quoted, width: 53)) == .unknown)
        #expect(claude(named(quoted.map { $0.hasPrefix("\u{1B}[49m") ? "\u{1B}[49m" + String(repeating: "─", count: 53) : $0 },
                             width: 53)) == .question(lunch))

        // Only hints left out from the front, never the one that tells the menu's kind; nothing unknown.
        #expect(claude(first("↑/↓ to navigate · enter to select · esc to cancel")) == .unknown)
        #expect(claude(first("esc to cancel")) == .unknown)
        #expect(claude(first("space to toggle · esc to cancel")) == .unknown)
        #expect(claude(first("tab to add notes · enter to select · esc to cancel")) == .unknown)
        #expect(claude(first("enter to select · enter to select · esc to cancel")) == .unknown)
        #expect(claude(second("enter to select · esc to cancel")) == .unknown)
        #expect(claude(review("space to toggle · esc to cancel")) == .unknown)
        let switchingSingle = question(header: single("Lunch"), lines: ["  Where should we eat today?"], options: lunchOptions,
                                       footer: "←/→ to switch · enter to select · esc to cancel")
        #expect(claude(switchingSingle) == .unknown)
        let toggling = question(header: single("Lunch"), lines: ["  Where should we eat today?"], options: lunchOptions,
                                footer: "space to toggle · esc to cancel")
        #expect(claude(toggling) == .unknown)
        // A footer indented otherwise.
        let indented = question(header: single("Lunch"), lines: ["  Where should we eat today?"], options: lunchOptions)
        for footer in ["enter to select · esc to cancel", " enter to select · esc to cancel", "   enter to select · esc to cancel"] {
            var screen = indented
            screen[screen.count - padding.count - 1] = footer
            #expect(claude(screen) == .unknown)
        }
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

    /// While something is typed the hint gives way to the warnings.
    private let codexDraftFooter = ["  model-x high · ~/code/garden", "    ⚠ 3 warnings · f2 to view"]

    @Test func codexScreensThatAreNoEmptyComposer() {
        let empty = "\u{1B}[1m›\u{1B}[0m " + dim("Explain this codebase")
        // A draft whose first lines are empty: a blank line between the status lines.
        #expect(codex(codexScreen(composer: "\u{1B}[1m›\u{1B}[0m", footer: ["  hello", "", "  model-x high · ~/code/garden"])) == .unknown)
        #expect(codex(codexScreen(composer: "\u{1B}[1m›\u{1B}[0m",
                                  footer: ["  hello", "", "  model-x high · ~/code/garden", "  ? for shortcuts"])) == .unknown)
        #expect(codex(codexScreen(composer: "\u{1B}[1m›\u{1B}[0m", footer: ["  hello", "", "  ? for shortcuts"])) == .unknown)
        // No `? for shortcuts` under an empty-looking composer.
        #expect(codex(codexScreen(composer: empty, footer: codexDraftFooter)) == .unknown)
        // Dimmed text not right after the marker.
        #expect(codex(codexScreen(composer: "\u{1B}[1m›\u{1B}[0m  " + dim("Explain this codebase"))) == .unknown)
        // A plain capture: the sent messages' `›` cannot be told from a menu's; alone, the placeholder reads as typed.
        let plain = ["› Rename the helper", "", "• Renamed it.", "", "› Explain this codebase", "",
                     "  model-x high · ~/code/garden", "  ? for shortcuts"]
        #expect(codex(plain) == .unknown)
        #expect(codex(["", "› Explain this codebase", "", "  model-x high · ~/code/garden", "  ? for shortcuts"]) == .promptWithDraft)
        // A menu's highlighted row (inverse), or a `›` row that is no sent message above the composer, or a menu's footer.
        #expect(codex(codexScreen(composer: "\u{1B}[1;7m›\u{1B}[0m " + dim("Yes, proceed"))) == .unknown)
        let rowAbove = codexScreen(composer: empty, above: ["\u{1B}[1;2m› \u{1B}[0mRename the helper", "",
                                                            "\u{1B}[1m›\u{1B}[0m Allow this command", ""])
        #expect(codex(rowAbove) == .unknown)
        let footerAbove = codexScreen(composer: empty, above: ["\u{1B}[1;2m› \u{1B}[0mRename the helper", "",
                                                               "  enter to confirm · esc to cancel", ""])
        #expect(codex(footerAbove) == .unknown)
    }

    // MARK: Privacy

    @Test func descriptionsCarryNoScreenText() {
        let secret = "zebra-secret"
        let menu = QuestionMenu(question: secret, options: [secret, secret], allowsSeveral: true, index: 1, count: 2)
        let permission = PermissionMenu(yes: 1, alwaysRule: secret, always: 2, no: 3, shown: ["Bash command", secret, "Do you want to proceed?"])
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

/// The check before a paste's Enter (C47): the pasted text waits where its Enter should go, and no menu opened.
@Suite struct ChatScreenHoldingPasteTests {
    private typealias Screens = ChatScreenFixtures

    private func box(_ lines: [String], _ agent: AgentKind = .claudeCode) -> ChatScreen? {
        ChatScreen.holdingPaste(lines, agent: agent, in: .promptBox)
    }

    private func other(_ lines: [String], index: Int = 0, count: Int = 1, asked: AskedQuestion = Screens.lunchAsked) -> ChatScreen? {
        ChatScreen.holdingPaste(lines, agent: .claudeCode, in: .otherField(index: index, count: count, asked: asked))
    }

    @Test func aPastedMessageInTheBoxWaitsForItsEnter() {
        #expect(box(Screens.pasted) == .promptWithDraft)
        #expect(box(Screens.workingPasted("· Pondering…")) == .promptWithDraft)
        #expect(box(Screens.codexPasted, .codex) == .promptWithDraft)
        // Not the verified box, but no menu either: `!` turns the box to bash mode.
        #expect(ChatScreen.recognize(Screens.bashMode, agent: .claudeCode) == .unknown)
        #expect(box(Screens.bashMode) == .unknown)
        // The words' own lines are not read for a menu's footer.
        #expect(box(Screens.claudeBox("❯" + Screens.nbsp + "Run it, but ask me to confirm")) == .promptWithDraft)
        #expect(box(Screens.claudeBox("❯" + Screens.nbsp + "Ship it", footer: ["  ⏸ manual mode on"])) == .promptWithDraft)
    }

    @Test func noEnterIntoAMenuOrABoxStillEmpty() {
        // A box that still reads as empty has not shown the paste.
        #expect(box(Screens.empty) == nil)
        #expect(box(Screens.codexEmpty, .codex) == nil)
        // The menus the recognizers know.
        #expect(box(Screens.bash) == nil)
        #expect(box(Screens.editNotes) == nil)
        #expect(box(Screens.lunch) == nil)
        #expect(box(Screens.twoReview) == nil)
        // Menus they do not know: a note under a permission's footer, a footer that confirms, Codex's own menus.
        let noted = Array(Screens.bash.dropLast(3)) + ["                                  ✔ Update installed"] + Screens.padding
        #expect(ChatScreen.recognize(noted, agent: .claudeCode) == .unknown)
        #expect(box(noted) == nil)
        let confirming = Screens.history + [Screens.rule, "   Pick a model", " ❯ Haiku", "   Sonnet", "",
                                            "  enter to confirm"] + Screens.padding
        #expect(box(confirming) == nil)
        #expect(box(Screens.codexMenu, .codex) == nil)
        // A menu caught over the box, the survey above it, an empty capture, the other agent's screen.
        #expect(box(Screens.history + [" ❯ 1. Yes", "   2. No", Screens.rule, "❯" + Screens.nbsp + "Ship it",
                                       Screens.rule, "  ⏸ manual mode on"]) == nil)
        #expect(box(Screens.claudeBox("❯" + Screens.nbsp + "Ship it",
                                      above: Screens.history + ["  How is Claude doing this session? (optional)",
                                                                "  1: Bad    2: Fine   3: Good   0: Dismiss"])) == nil)
        #expect(box([]) == nil)
        #expect(box(Screens.codexPasted) == nil)
    }

    @Test func otherWaitsForItsEnterInItsOwnQuestion() {
        #expect(other(Screens.lunchOtherTyped) == .unknown)
        #expect(other(Screens.twoFirstOtherTyped, index: 0, count: 2) == .unknown)
        #expect(other(Screens.twoSecondOtherTyped, index: 1, count: 2, asked: Screens.toppingsAsked) == .unknown)
        // Its field focused but empty: the paste did not land. Enter there does nothing in a single-choice question
        // and, in a several-choice one, moves to Submit or Next with "Other" unmarked (verified): no Enter.
        #expect(other(Screens.lunchOtherFocused) == nil)
        #expect(other(Screens.twoSecondOther(nil), index: 1, count: 2, asked: Screens.toppingsAsked) == nil)
        #expect(other(Screens.twoSecondOther(nil, onNext: true), index: 1, count: 2, asked: Screens.toppingsAsked) == nil)
        // Words typed in another option's place, or the highlight on another option: not "Other"'s field.
        #expect(other(Screens.lunchOther("Somewhere sunny").map { $0.replacingOccurrences(of: " 3. ", with: " 2. ") }) == nil)
        // A question with another number of options than asked.
        let fewer = AskedQuestion(header: "Lunch", question: "Where should we eat today?",
                                  options: [AskedOption(label: "Noodles", detail: nil)], allowsSeveral: false)
        #expect(other(Screens.lunchOtherTyped, asked: fewer) == nil)
        // The menu as it first showed: the digit or the paste did not take, and Enter would pick option 1.
        #expect(other(Screens.lunch) == nil)
        #expect(other(Screens.twoSecond, index: 1, count: 2, asked: Screens.toppingsAsked) == nil)
        // Another question, another tab, another count.
        #expect(other(Screens.lunchOtherTyped, asked: Screens.toppingsAsked) == nil)
        #expect(other(Screens.twoSecondOtherTyped, index: 0, count: 2, asked: Screens.toppingsAsked) == nil)
        #expect(other(Screens.twoSecondOtherTyped, index: 1, count: 3, asked: Screens.toppingsAsked) == nil)
        #expect(other(Screens.lunchOtherTyped, index: 0, count: 2) == nil)
        // No question at all: a permission, the review, the prompt box, a Codex screen.
        #expect(other(Screens.bash) == nil)
        #expect(other(Screens.twoReview, index: 1, count: 2, asked: Screens.toppingsAsked) == nil)
        #expect(other(Screens.pasted) == nil)
        #expect(other(Screens.empty) == nil)
        #expect(ChatScreen.holdingPaste(Screens.lunchOtherTyped, agent: .codex,
                                        in: .otherField(index: 0, count: 1, asked: Screens.lunchAsked)) == nil)
        // The question with a prompt box left on the screen: caught while redrawn.
        #expect(other(Array(Screens.lunchOtherTyped.dropLast(3)) + ["❯" + Screens.nbsp]) == nil)
    }

    @Test func otherInANamedChatOnANarrowPane() {
        // As Claude Code 2.1.352 draws it at 53 columns: the field's footer, its `↑/↓ to navigate` left out, wraps, and
        // the chat's name follows in a rule. The footer is not read.
        func narrow(_ screen: [String]) -> [String] {
            Array(screen.dropLast(Screens.padding.count + 1))
                + ["  \u{1B}[38;5;248menter to submit · ctrl+g to edit in VS Code · esc\u{1B}[39m",
                   "\u{1B}[38;5;248m  to cancel\u{1B}[39m",
                   "\u{1B}[38;2;136;136;136m" + String(repeating: "─", count: 51) + " a chat ─\u{1B}[39m"]
        }
        #expect(ChatScreen.recognize(narrow(Screens.lunchOtherTyped), agent: .claudeCode) == .unknown)
        #expect(other(narrow(Screens.lunchOtherTyped)) == .unknown)
        #expect(other(narrow(Screens.lunchOtherFocused)) == nil)
        // The menu as it first showed, named: a known menu, no Enter into it.
        let named = Array(Screens.lunch.dropLast(Screens.padding.count))
            + ["\u{1B}[38;2;136;136;136m" + String(repeating: "─", count: 51) + " a chat ─\u{1B}[39m"]
        #expect(ChatScreen.recognize(named, agent: .claudeCode) != .unknown)
        #expect(other(named) == nil)
        #expect(box(named) == nil)
    }
}
