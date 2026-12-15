import Testing
import Foundation
@testable import Workdeck

@Suite struct PromptReaderTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: Double) -> Date { base.addingTimeInterval(seconds) }

    private func stamp(_ seconds: Double) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: at(seconds))
    }

    private func json(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    private func user(_ seconds: Double, content: Any, extra: [String: Any] = [:]) -> String {
        var object: [String: Any] = ["type": "user", "timestamp": stamp(seconds), "message": ["role": "user", "content": content]]
        for (key, value) in extra { object[key] = value }
        return json(object)
    }

    private func write(_ lines: [String]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "prompts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "t.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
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
            user(-0.4, content: "summary", extra: ["isCompactSummary": true, "isVisibleInTranscriptOnly": true]),
            user(-0.3, content: [["type": "tool_result", "tool_use_id": "t", "content": "ok"]]),
            user(-0.2, content: "<local-command-stdout>out</local-command-stdout>"),
            user(-0.1, content: "[Request interrupted by user]"),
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
}
