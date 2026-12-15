import Testing
import Foundation
@testable import Workdeck

@Suite struct AgentWordsReaderTests {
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

    private func user(_ seconds: Double) -> String {
        json(["type": "user", "timestamp": stamp(seconds), "message": ["role": "user", "content": "go"]])
    }

    private func assistant(_ seconds: Double, blocks: [[String: Any]]) -> String {
        json(["type": "assistant", "timestamp": stamp(seconds), "message": ["role": "assistant", "content": blocks]])
    }

    private func text(_ value: String) -> [String: Any] { ["type": "text", "text": value] }
    private let toolUse: [String: Any] = ["type": "tool_use", "id": "t1", "name": "Bash", "input": [:]]

    private func write(_ lines: [String], trailingNewline: Bool = true) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "words-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "t.jsonl")
        try (lines.joined(separator: "\n") + (trailingNewline ? "\n" : "")).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func twoTurns() -> [String] {
        [user(0), assistant(1, blocks: [text("first draft")]), assistant(2, blocks: [toolUse]),
         assistant(3, blocks: [text("done one")]),
         user(10), assistant(11, blocks: [text("done two")])]
    }

    @Test func theLastAssistantTextOfEachTurn() throws {
        let url = try write(twoTurns())
        let words = AgentWordsReader.claudeWords(in: url, turnEnds: [at(4), at(12)])
        #expect(words[at(4)]?.text == "done one")
        #expect(words[at(12)]?.text == "done two")
    }

    @Test func textBlocksAreJoined() throws {
        let url = try write([user(0), assistant(1, blocks: [text("one"), toolUse, text("two")])])
        #expect(AgentWordsReader.claudeWords(in: url, turnEnds: [at(2)])[at(2)]?.text == "one\n\ntwo")
    }

    @Test func aTurnWithoutTextHasNoWords() throws {
        let url = try write([user(0), assistant(1, blocks: [toolUse])])
        #expect(AgentWordsReader.claudeWords(in: url, turnEnds: [at(2)]).isEmpty)
    }

    @Test func aHalfWrittenLastLineIsSkipped() throws {
        let url = try write(twoTurns() + [String(assistant(12, blocks: [text("half")]).dropLast(9))], trailingNewline: false)
        let words = AgentWordsReader.claudeWords(in: url, turnEnds: [at(13)])
        #expect(words[at(13)]?.text == "done two")
    }

    @Test func onlyTheTailIsReadWithinTheCap() throws {
        let filler = String(repeating: "x", count: 1000)
        var lines = [user(0), assistant(1, blocks: [text("old answer")])]
        for index in 0..<2000 {
            lines.append(assistant(Double(10 + index), blocks: [toolUse, ["type": "thinking", "thinking": filler]]))
        }
        lines.append(assistant(5000, blocks: [text("new answer")]))
        let url = try write(lines)
        let size = try #require(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        #expect(size > 2 << 20)
        let words = AgentWordsReader.claudeWords(in: url, turnEnds: [at(2), at(5001)], maxBytes: 256 << 10)
        #expect(words[at(5001)]?.text == "new answer")
        #expect(words[at(2)] == nil)
    }

    @Test func codexAssistantMessages() throws {
        func item(_ seconds: Double, _ payload: [String: Any], type: String = "response_item") -> String {
            json(["timestamp": stamp(seconds), "type": type, "payload": payload])
        }
        let message: (String) -> [String: Any] = { ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": $0]]] }
        let url = try write([
            item(0, ["id": "x"], type: "session_meta"),
            item(1, ["type": "message", "role": "user", "content": [["type": "input_text", "text": "go"]]]),
            item(2, message("working on it")),
            item(3, ["type": "task_complete", "last_agent_message": "final one"], type: "event_msg"),
            item(10, message("second answer")),
        ])
        let words = AgentWordsReader.codexWords(in: url, turnEnds: [at(4), at(11)])
        #expect(words[at(4)]?.text == "final one")
        #expect(words[at(11)]?.text == "second answer")
    }

    @Test func aLineStampedJustAfterTheStopIsTheTurnsWhenItHasNoOther() throws {
        func item(_ seconds: Double, _ payload: [String: Any], type: String = "response_item") -> String {
            json(["timestamp": stamp(seconds), "type": type, "payload": payload])
        }
        func closing(_ seconds: Double, _ text: String) -> String {
            item(seconds, ["type": "task_complete", "last_agent_message": text], type: "event_msg")
        }
        let prompt = item(0, ["type": "message", "role": "user", "content": [["type": "input_text", "text": "go"]]])
        // The prompt at 0, the Stop hook at 5, Codex's closing line a second later.
        let late = try write([prompt, closing(6, "closing words")])
        #expect(AgentWordsReader.codexWords(in: late, turnEnds: [at(0), at(5)])[at(5)]?.text == "closing words")
        // Past the grace it is not the turn's.
        let tooLate = try write([prompt, closing(5 + AgentWordsReader.lateGrace + 0.5, "later words")])
        #expect(AgentWordsReader.codexWords(in: tooLate, turnEnds: [at(0), at(5)])[at(5)] == nil)
        // Never at or past the next bound: the next prompt came at 5.5.
        #expect(AgentWordsReader.codexWords(in: late, turnEnds: [at(0), at(5), at(5.5)])[at(5)] == nil)
        // A turn with a line of its own keeps it.
        let own = try write([prompt, item(3, ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "own words"]]]), closing(6, "next turn's")])
        #expect(AgentWordsReader.codexWords(in: own, turnEnds: [at(0), at(5)])[at(5)]?.text == "own words")
    }

    @Test func findsTheClaudeTranscriptInAnyProject() throws {
        let config = FileManager.default.temporaryDirectory.appending(path: "cfg-\(UUID().uuidString)")
        let project = config.appending(path: "projects/-some-project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: config.appending(path: "projects/-other"), withIntermediateDirectories: true)
        try "".write(to: project.appending(path: "abc-123.jsonl"), atomically: true, encoding: .utf8)
        #expect(AgentWordsReader.claudeTranscript(sessionID: "abc-123", configDirectory: config)?.resolvingSymlinksInPath() == project.appending(path: "abc-123.jsonl").resolvingSymlinksInPath())
        #expect(AgentWordsReader.claudeTranscript(sessionID: "missing", configDirectory: config) == nil)
        #expect(AgentWordsReader.claudeTranscript(sessionID: "../x", configDirectory: config) == nil)
    }

    @Test func findsTheCodexFileByID() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "codex-\(UUID().uuidString)")
        let day = root.appending(path: "2026/12/15")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let file = day.appending(path: "rollout-2026-12-15T10-00-00-0190aaaa-bbbb.jsonl")
        try "".write(to: file, atomically: true, encoding: .utf8)
        #expect(AgentWordsReader.codexSessionFile(sessionID: "0190aaaa-bbbb", sessionsDirectory: root)?.resolvingSymlinksInPath() == file.resolvingSymlinksInPath())
        #expect(AgentWordsReader.codexSessionFile(sessionID: "other", sessionsDirectory: root) == nil)
    }

    @Test func codexNamesMatchTheWholeID() {
        #expect(AgentWordsReader.isRollout("rollout-2026-12-15T10-00-00-aaaa-bbbb.jsonl", sessionID: "aaaa-bbbb"))
        #expect(!AgentWordsReader.isRollout("rollout-2026-12-15T10-00-00-aaaa-bbbb.jsonl", sessionID: "bbbb"))
        #expect(!AgentWordsReader.isRollout("rollout-XXXXXXXXXXXXXXXXXXX-aaaa.jsonl", sessionID: "aaaa"))
    }

    @Test func codexSearchStopsAtTheNewestDays() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "codex-\(UUID().uuidString)")
        for day in 1...31 {
            let folder = root.appending(path: "2026/10/\(String(format: "%02d", day))")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = "rollout-2026-10-\(String(format: "%02d", day))T10-00-00-id\(day).jsonl"
            try "".write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }
        #expect(AgentWordsReader.codexSessionFile(sessionID: "id31", sessionsDirectory: root) != nil)
        #expect(AgentWordsReader.codexSessionFile(sessionID: "id2", sessionsDirectory: root) != nil)
        #expect(AgentWordsReader.codexSessionFile(sessionID: "id1", sessionsDirectory: root) == nil)
    }

    @Test func thePrefilterRejectsUserLines() {
        let user = Data(#"{"type":"user","message":{"content":"my prompt"}}"#.utf8)
        #expect(!AgentWordsReader.mightBeClaudeAssistant(user))
        #expect(AgentWordsReader.mightBeClaudeAssistant(Data(assistant(1, blocks: [text("x")]).utf8)))
        let codexUser = Data(#"{"type":"response_item","payload":{"type":"message","role":"user"}}"#.utf8)
        #expect(!AgentWordsReader.mightBeCodexAnswer(codexUser))
        #expect(AgentWordsReader.mightBeCodexAnswer(Data(#"{"type":"event_msg","payload":{"type":"task_complete"}}"#.utf8)))
        let mentions = Data(#"{"type":"response_item","payload":{"type":"message","role":"user","content":"say \"role\":\"assistant\" and \"type\":\"task_complete\""}}"#.utf8)
        #expect(!AgentWordsReader.mightBeCodexAnswer(mentions))
        #expect(AgentWordsReader.mightBeCodexAnswer(Data(#"{"type":"response_item","payload":{"type":"message","role":"assistant"}}"#.utf8)))
        #expect(AgentWordsReader.mightBeCodexAnswer(Data(#"{"type": "response_item", "payload": {"type": "message", "role": "assistant"}}"#.utf8)))
    }

    @Test func theCodexPrefilterReadsOnlyTheLinesOwnType() {
        // As Codex writes them now: `timestamp`, `ordinal`, `type`, `payload`, `metadata`.
        let answer = #"{"timestamp":"2026-12-15T10:00:00.000Z","ordinal":7,"type":"response_item","payload":{"type":"message","role":"assistant","content":[]},"metadata":{}}"#
        let done = #"{"timestamp":"2026-12-15T10:00:01.000Z","ordinal":8,"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"ok"}}"#
        #expect(AgentWordsReader.mightBeCodexAnswer(Data(answer.utf8)))
        #expect(AgentWordsReader.mightBeCodexAnswer(Data(done.utf8)))
        // Another key order: the own `type` after `payload`, whose nested `type`s do not count.
        let reordered = #"{"payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"a \"type\":\"x\" {"}]},"timestamp":"2026-12-15T10:00:00Z","type":"response_item"}"#
        #expect(AgentWordsReader.topLevelType(of: Data(reordered.utf8)) == Data("response_item".utf8))
        #expect(AgentWordsReader.mightBeCodexAnswer(Data(reordered.utf8)))
        // A compaction: its history holds the user's messages and whole assistant messages, unescaped.
        let compacted = #"{"timestamp":"2026-12-15T10:00:02.000Z","ordinal":9,"type":"compacted","payload":{"message":"","replacement_history":[{"type":"message","role":"user","content":[{"type":"input_text","text":"my prompt"}]},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"done"}]},{"type":"event_msg","payload":{"type":"task_complete"}}]}}"#
        #expect(!AgentWordsReader.mightBeCodexAnswer(Data(compacted.utf8)))
        #expect(AgentWordsReader.topLevelType(of: Data(compacted.utf8)) == Data("compacted".utf8))
        // No own `type`, a value that is not a string, a cut line.
        #expect(AgentWordsReader.topLevelType(of: Data(#"{"payload":{"type":"task_complete"}}"#.utf8)) == nil)
        #expect(AgentWordsReader.topLevelType(of: Data(#"{"type":7,"payload":{"type":"message"}}"#.utf8)) == nil)
        #expect(AgentWordsReader.topLevelType(of: Data(#"{"timestamp":"2026-12-15T10:00:0"#.utf8)) == nil)
        #expect(AgentWordsReader.topLevelType(of: Data(#"{"kind":"type","type":"event_msg"}"#.utf8)) == Data("event_msg".utf8))
    }

    @Test func aCompactedLineIsNotTakenForTheTurnsWords() throws {
        let compacted = #"{"timestamp":"\#(stamp(2))","type":"compacted","payload":{"message":"","replacement_history":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"from the history"}]}]}}"#
        let answer = json(["timestamp": stamp(1), "type": "response_item", "payload": ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "the turn's answer"]]]])
        let url = try write([answer, compacted])
        #expect(AgentWordsReader.codexWords(in: url, turnEnds: [at(3)])[at(3)]?.text == "the turn's answer")
    }

    @Test func idsOutsideASCIIAreUnsafe() {
        #expect(!TranscriptLocator.isSafe("абв"))
        #expect(TranscriptLocator.isSafe("abc-12_x"))
    }

    @Test func wordsStayOutOfDescriptions() {
        let words = AgentWords(text: "secret plan")
        #expect(!String(describing: words).contains("secret"))
        #expect(!String(reflecting: words).contains("secret"))
        #expect(Mirror(reflecting: words).children.isEmpty)
        #expect(words.description == "AgentWords(11 characters)")
    }
}
