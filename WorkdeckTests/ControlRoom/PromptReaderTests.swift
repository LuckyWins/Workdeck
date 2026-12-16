import Testing
import Foundation
@testable import Workdeck

@Suite struct PromptReaderTests {
    private func at(_ seconds: Double) -> Date { TranscriptFixtures.at(seconds) }
    private func stamp(_ seconds: Double) -> String { TranscriptFixtures.stamp(seconds) }
    private func json(_ object: [String: Any]) -> String { TranscriptFixtures.json(object) }
    private func write(_ lines: [String]) throws -> URL { try TranscriptFixtures.write(lines) }

    private func user(_ seconds: Double, content: Any, extra: [String: Any] = [:]) -> String {
        var object: [String: Any] = ["type": "user", "timestamp": stamp(seconds), "message": ["role": "user", "content": content]]
        for (key, value) in extra { object[key] = value }
        return json(object)
    }

    private func queued(_ seconds: Double, prompt: Any, kind: String? = "human") -> String {
        var attachment: [String: Any] = ["type": "queued_command", "prompt": prompt, "commandMode": "prompt", "timestamp": stamp(seconds)]
        if let kind { attachment["origin"] = ["kind": kind] }
        return json(["type": "attachment", "attachment": attachment, "timestamp": stamp(seconds)])
    }

    @Test func aPeerOrNotificationTurnIsNotYours() throws {
        let url = try write([
            user(0, content: "The subagent is done", extra: ["origin": ["kind": "peer", "from": "explore"]]),
            user(20, content: "<task-notification>build finished</task-notification>", extra: ["origin": ["kind": "task-notification"]]),
            user(40, content: "Fix the limiter", extra: ["origin": ["kind": "human"]]),
            user(60, content: "No origin here"),
            queued(80, prompt: "A queued line", kind: "peer"),
        ])
        let read = PromptReader.claudeRead(in: url, starts: [at(0), at(20), at(40), at(60), at(80)])
        #expect(read.notYours == [at(0), at(20), at(80)])
        #expect(read.typed == [at(40): AgentWords(text: "Fix the limiter"), at(60): AgentWords(text: "No origin here")])
    }

    @Test func aNotificationNearAHumanStartDoesNotTakeItButAPeerLineDoes() throws {
        // A prompt queued while the agent works: its own line is not written yet; a notification 5 s later is not its.
        let waiting = try write([user(5, content: "<task-notification>done</task-notification>", extra: ["origin": ["kind": "task-notification"]])])
        #expect(PromptReader.claudeRead(in: waiting, starts: [at(0)]) == ReadPrompts())
        let peer = try write([user(0.3, content: "Back from the subagent", extra: ["origin": ["kind": "peer"]])])
        #expect(PromptReader.claudeRead(in: peer, starts: [at(0)]).notYours == [at(0)])
        // Both reach the start: the user's prompt wins.
        let both = try write([
            user(0.1, content: "Back from the subagent", extra: ["origin": ["kind": "peer"]]),
            user(0.5, content: "Fix it", extra: ["origin": ["kind": "human"]]),
        ])
        #expect(PromptReader.claudeRead(in: both, starts: [at(0)]) == ReadPrompts(typed: [at(0): AgentWords(text: "Fix it")]))
    }

    @Test func aQueuedPromptIsAPrompt() throws {
        let url = try write([queued(0, prompt: "Also run the linter")])
        #expect(PromptReader.claudePrompts(in: url, starts: [at(0)]) == [at(0): AgentWords(text: "Also run the linter")])
    }

    @Test func aQueuedNonHumanCommandIsNotAPrompt() throws {
        let url = try write([queued(0, prompt: "Build finished", kind: "task-notification")])
        #expect(PromptReader.claudePrompts(in: url, starts: [at(0)]).isEmpty)
    }

    @Test func aQueuedPromptKeepsTheFilters() throws {
        let url = try write([queued(0, prompt: "<task-notification>done</task-notification>")])
        #expect(PromptReader.claudePrompts(in: url, starts: [at(0)]).isEmpty)
        let blocks: [[String: Any]] = [["type": "text", "text": "Look"], ["type": "image", "source": [:]]]
        let second = try write([queued(5, prompt: blocks)])
        #expect(PromptReader.claudePrompts(in: second, starts: [at(5)])[at(5)]?.text == "Look\n\n[image]")
    }

    @Test func anOldQueuedLineNeverEndsTheScan() throws {
        // Written last, stamped long before the window; the user line before it is still found.
        let url = try write([user(-0.03, content: "Fix the limiter"), queued(-100, prompt: "Old queued")])
        #expect(PromptReader.claudePrompts(in: url, starts: [at(0)]) == [at(0): AgentWords(text: "Fix the limiter")])
    }

    @Test func aQueuedLineWrittenAfterNewerLinesMatchesItsOwnStart() throws {
        let url = try write([user(-0.03, content: "First"), user(30, content: "Second"), queued(10, prompt: "Queued between")])
        let prompts = PromptReader.claudePrompts(in: url, starts: [at(0), at(10), at(30)])
        #expect(prompts == [at(0): AgentWords(text: "First"), at(10): AgentWords(text: "Queued between"), at(30): AgentWords(text: "Second")])
    }

    @Test func aStringPromptMatchesItsStart() throws {
        let url = try write([user(-0.03, content: "Fix the limiter")])
        let prompts = PromptReader.claudePrompts(in: url, starts: [at(0)])
        #expect(prompts == [at(0): AgentWords(text: "Fix the limiter")])
    }

    @Test func textBlocksAndImagesJoin() throws {
        let content: [[String: Any]] = [["type": "text", "text": "Look"], ["type": "image", "source": [:]], ["type": "image", "source": [:]]]
        let url = try write([user(-0.02, content: content)])
        #expect(PromptReader.claudePrompts(in: url, starts: [at(0)])[at(0)]?.text == "Look\n\n[image]\n\n[image]")
    }

    @Test func aSlashCommandShowsAsTyped() throws {
        let typed = "<command-name>/rename</command-name>\n<command-message>rename</command-message>\n<command-args>control room</command-args>"
        let bare = "<command-name>/rename</command-name>\n<command-message>rename</command-message>\n<command-args></command-args>"
        let url = try write([user(-0.02, content: typed), user(4.98, content: bare)])
        let prompts = PromptReader.claudePrompts(in: url, starts: [at(0), at(5)])
        #expect(prompts[at(0)]?.text == "/rename control room")
        #expect(prompts[at(5)]?.text == "/rename")
    }

    @Test func nonPromptUserLinesAreSkipped() throws {
        let lines = [
            user(-0.5, content: "meta", extra: ["isMeta": true]),
            user(-0.45, content: "summary", extra: ["isCompactSummary": true]),
            user(-0.4, content: "transcript only", extra: ["isVisibleInTranscriptOnly": true]),
            user(-0.3, content: [["type": "tool_result", "tool_use_id": "t", "content": "ok"]]),
            user(-0.2, content: "<local-command-stdout>out</local-command-stdout>"),
            user(-0.1, content: "[Request interrupted by user]"),
            user(-0.09, content: "<local-command-stderr>err</local-command-stderr>"),
            user(-0.08, content: "<bash-stdout>out</bash-stdout>"),
            user(-0.07, content: "<bash-stderr>err</bash-stderr>"),
            user(-0.06, content: "<bash-input>ls</bash-input>"),
            user(-0.05, content: [["type": "text", "text": "<local-command-caveat>Caveat</local-command-caveat>"]]),
            user(-0.04, content: [["type": "text", "text": "[Request interrupted by user for tool use]"]]),
            user(-0.03, content: [["type": "text", "text": "[Request interrupted by user]"]]),
        ]
        let url = try write(lines)
        #expect(PromptReader.claudePrompts(in: url, starts: [at(0)]).isEmpty)
    }

    @Test func aFinishedBackgroundTaskIsNotAPrompt() throws {
        let notification = "<task-notification>\n<task-id>b1</task-id>\n<status>completed</status>\n</task-notification>"
        // As Claude Code writes it, and the same text without the origin (older lines) or as a text block.
        let lines = [
            user(-0.3, content: notification, extra: ["origin": ["kind": "task-notification"]]),
            user(-0.2, content: notification),
            user(-0.1, content: [["type": "text", "text": notification]]),
        ]
        for line in lines {
            let url = try write([line])
            #expect(PromptReader.claudePrompts(in: url, starts: [at(0)]).isEmpty)
        }
    }

    @Test func onlyATypedOriginIsAPrompt() throws {
        // Typed prompts carry `origin.kind` "human"; any other kind is not the user's, whatever its text.
        let typed = try write([user(-0.02, content: "Fix the limiter", extra: ["origin": ["kind": "human"]])])
        #expect(PromptReader.claudePrompts(in: typed, starts: [at(0)])[at(0)]?.text == "Fix the limiter")
        for kind in ["task-notification", "peer", "auto-continuation", "something-new"] {
            let url = try write([user(-0.02, content: "Looks like a prompt", extra: ["origin": ["kind": kind]])])
            #expect(PromptReader.claudePrompts(in: url, starts: [at(0)]).isEmpty, "\(kind)")
        }
        // A slash command and an SDK prompt carry no origin: still prompts.
        let command = try write([user(-0.02, content: "<command-name>/compact</command-name>\n<command-args></command-args>")])
        #expect(PromptReader.claudePrompts(in: command, starts: [at(0)])[at(0)]?.text == "/compact")
    }

    @Test func theEditorsContextIsLeftOut() throws {
        let blocks: [[String: Any]] = [
            ["type": "text", "text": "<ide_opened_file>The user opened the file /x/Limiter.swift in the IDE.</ide_opened_file>"],
            ["type": "text", "text": "<ide_selection>The user selected lines 1 to 4.</ide_selection>"],
            ["type": "text", "text": "<ide_diagnostics>1 warning</ide_diagnostics>"],
            ["type": "text", "text": "<system-reminder>Be brief.</system-reminder>"],
            ["type": "text", "text": "Why is this slow?"],
            ["type": "text", "text": "And keep the API."],
        ]
        let url = try write([user(-0.02, content: blocks, extra: ["origin": ["kind": "human"]])])
        #expect(PromptReader.claudePrompts(in: url, starts: [at(0)])[at(0)]?.text == "Why is this slow?\n\nAnd keep the API.")
        // Context and the prompt in one block, or in a string: the prompt alone.
        let joined = "<ide_selection>lines 1 to 4</ide_selection>\n\nWhy is this slow?"
        let inOne = try write([user(-0.02, content: [["type": "text", "text": joined]])])
        #expect(PromptReader.claudePrompts(in: inOne, starts: [at(0)])[at(0)]?.text == "Why is this slow?")
        let inString = try write([user(-0.02, content: joined)])
        #expect(PromptReader.claudePrompts(in: inString, starts: [at(0)])[at(0)]?.text == "Why is this slow?")
        // Context alone, or context never closed, is no prompt.
        let alone = try write([user(-0.02, content: [blocks[0], blocks[1]])])
        #expect(PromptReader.claudePrompts(in: alone, starts: [at(0)]).isEmpty)
        let open = try write([user(-0.02, content: [["type": "text", "text": "<ide_selection>lines 1 to 4"]])])
        #expect(PromptReader.claudePrompts(in: open, starts: [at(0)]).isEmpty)
    }

    @Test func anImageTheTextNamesIsNotNotedTwice() throws {
        let named: [[String: Any]] = [["type": "text", "text": "Look at [Image #1] and [Image #2]"], ["type": "image", "source": [:]], ["type": "image", "source": [:]]]
        let url = try write([user(-0.02, content: named)])
        #expect(PromptReader.claudePrompts(in: url, starts: [at(0)])[at(0)]?.text == "Look at [Image #1] and [Image #2]")
        // An image alone is still shown.
        let alone = try write([user(-0.02, content: [["type": "image", "source": [:]]])])
        #expect(PromptReader.claudePrompts(in: alone, starts: [at(0)])[at(0)]?.text == "[image]")
    }

    @Test func twoPromptsSecondsApartKeepTheirOwnText() throws {
        let url = try write([user(-0.02, content: "one"), user(2.98, content: "two")])
        let prompts = PromptReader.claudePrompts(in: url, starts: [at(0), at(3)])
        #expect(prompts == [at(0): AgentWords(text: "one"), at(3): AgentWords(text: "two")])
    }

    @Test func aPromptFarFromAnyStartIsIgnored() throws {
        let url = try write([user(-30, content: "far")])
        #expect(PromptReader.claudePrompts(in: url, starts: [at(0)]).isEmpty)
    }

    @Test func codexUserMessage() throws {
        let message = json(["type": "event_msg", "timestamp": stamp(-0.02),
                            "payload": ["type": "user_message", "message": "Run the tests", "images": ["data:image/png;base64,AA"]]])
        let context = json(["type": "response_item", "timestamp": stamp(-0.03),
                            "payload": ["type": "message", "role": "user",
                                        "content": [["type": "input_text", "text": "<environment_context>x</environment_context>"]]]])
        let url = try write([context, message])
        #expect(PromptReader.codexPrompts(in: url, starts: [at(0)]) == [at(0): AgentWords(text: "Run the tests\n\n[image]")])
    }

    @Test func theReadIsBounded() throws {
        let filler = String(repeating: "x", count: 1000)
        var lines = [user(-0.02, content: "old prompt")]
        for index in 0..<400 {
            lines.append(json(["type": "assistant", "timestamp": stamp(Double(index) / 100), "message": ["content": [["type": "thinking", "thinking": filler]]]]))
        }
        let url = try write(lines)
        #expect(PromptReader.claudePrompts(in: url, starts: [at(0)], maxBytes: 64 << 10).isEmpty)
        #expect(PromptReader.claudePrompts(in: url, starts: [at(0)]).count == 1)
    }

    @Test func eachMarkerAloneIsNotAPrompt() throws {
        for extra in [["isCompactSummary": true], ["isVisibleInTranscriptOnly": true], ["isMeta": true]] as [[String: Any]] {
            let url = try write([user(-0.02, content: "hidden", extra: extra)])
            #expect(PromptReader.claudePrompts(in: url, starts: [at(0)]).isEmpty)
        }
    }

    @Test func aLaterStartWithoutALineGetsNothing() throws {
        let url = try write([user(-0.02, content: "one")])
        let prompts = PromptReader.claudePrompts(in: url, starts: [at(0), at(3)])
        #expect(prompts == [at(0): AgentWords(text: "one")])
    }

    @Test func codexResponseItemUserMessage() throws {
        func item(_ seconds: Double, _ blocks: [[String: Any]]) -> String {
            json(["type": "response_item", "timestamp": stamp(seconds), "payload": ["type": "message", "role": "user", "content": blocks]])
        }
        let url = try write([
            item(-0.05, [["type": "input_text", "text": "<environment_context>\n<cwd>/x</cwd>\n</environment_context>"]]),
            item(-0.04, [["type": "input_text", "text": "<external_codex_apps_open_page>p</external_codex_apps_open_page>"]]),
            item(-0.03, [["type": "input_text", "text": "Fix it"], ["type": "input_image", "image_url": "x"]]),
        ])
        #expect(PromptReader.codexPrompts(in: url, starts: [at(0)]) == [at(0): AgentWords(text: "Fix it\n\n[image]")])
    }

    @Test func aCodexPromptInBothShapesGivesOneText() throws {
        let item = json(["type": "response_item", "timestamp": stamp(-0.03),
                         "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": "Run it"]]]])
        let event = json(["type": "event_msg", "timestamp": stamp(-0.02), "payload": ["type": "user_message", "message": "Run it"]])
        let url = try write([item, event])
        #expect(PromptReader.codexPrompts(in: url, starts: [at(0)]) == [at(0): AgentWords(text: "Run it")])
    }
}
