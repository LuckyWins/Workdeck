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
