import Foundation
import Synchronization
import Testing
@testable import Workdeck

/// The source's clock, moved by the test.
final class SourceTestClock: Sendable {
    private let time = Mutex(fixedNow)

    var now: Date {
        get { time.withLock { $0 } }
        set { time.withLock { $0 = newValue } }
    }
}

struct TranscriptWordsSourceTests {
    let home = makeTemporaryDirectory()
    let clock = SourceTestClock()

    private var codexSessions: URL { home.appending(path: ".codex/sessions") }

    private func stamp(_ seconds: Double) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: fixedNow.addingTimeInterval(seconds))
    }

    private func json(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    private func write(_ lines: [String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func claudeTranscript(_ text: String, title: String? = nil) -> [String] {
        var lines = [
            json(["type": "user", "timestamp": stamp(0), "message": ["role": "user", "content": "go"]]),
            json(["type": "assistant", "timestamp": stamp(1), "message": ["role": "assistant", "content": [["type": "text", "text": text]]]]),
        ]
        if let title {
            lines.append(json(["type": "ai-title", "aiTitle": title, "sessionId": "s1"]))
        }
        return lines
    }

    private func makeSource() -> TranscriptWordsSource {
        let clock = clock
        return TranscriptWordsSource(
            configDirectory: TranscriptWordsSource.instanceDirectory(home: home),
            codexSessions: codexSessions,
            clock: { clock.now }
        )
    }

    private func chat(_ id: String, agent: AgentKind = .claudeCode, account: String? = nil) -> FeedChat {
        FeedChat(sessionID: id, agent: agent, project: "Workdeck", account: account)
    }

    @Test func readsAClaudeChatInItsAccountsFolder() async throws {
        try write(claudeTranscript("Main words.", title: "Main chat"), to: home.appending(path: ".claude/projects/-p-Workdeck/s1.jsonl"))
        try write(claudeTranscript("Work words."), to: home.appending(path: ".claude-work/projects/-p-Workdeck/s2.jsonl"))
        let source = makeSource()
        let end = fixedNow.addingTimeInterval(2)

        #expect(await source.words(for: chat("s1"), turnEnds: [end], activeAt: end)[end] == AgentWords(text: "Main words."))
        #expect(await source.words(for: chat("s1", account: "main"), turnEnds: [end], activeAt: end)[end] == AgentWords(text: "Main words."))
        #expect(await source.words(for: chat("s2", account: "work"), turnEnds: [end], activeAt: end)[end] == AgentWords(text: "Work words."))
        #expect(await source.words(for: chat("s2"), turnEnds: [end], activeAt: end).isEmpty)
        #expect(await source.title(for: chat("s1"), activeAt: fixedNow) == "Main chat")
    }

    @Test func readsACodexChatsSessionFile() async throws {
        let line = json(["timestamp": stamp(3), "type": "event_msg", "payload": ["type": "task_complete", "last_agent_message": "Codex words."]])
        try write([line], to: codexSessions.appending(path: "2026/10/05/rollout-2026-10-05T12-00-00-cx1.jsonl"))
        let source = makeSource()
        let end = fixedNow.addingTimeInterval(4)
        #expect(await source.words(for: chat("cx1", agent: .codex), turnEnds: [end], activeAt: end)[end] == AgentWords(text: "Codex words."))
        #expect(await source.title(for: chat("cx1", agent: .codex), activeAt: fixedNow) == nil)
    }

    @Test func aMissIsLookedForAgainAfterAMinute() async throws {
        let source = makeSource()
        let end = fixedNow.addingTimeInterval(2)
        clock.now = fixedNow.addingTimeInterval(5)
        #expect(await source.words(for: chat("late"), turnEnds: [end], activeAt: end).isEmpty)
        try write(claudeTranscript("Now here."), to: home.appending(path: ".claude/projects/-p-Workdeck/late.jsonl"))

        clock.now = fixedNow.addingTimeInterval(30)
        #expect(await source.words(for: chat("late"), turnEnds: [end], activeAt: end).isEmpty)
        clock.now = fixedNow.addingTimeInterval(66)
        #expect(await source.words(for: chat("late"), turnEnds: [end], activeAt: end)[end] == AgentWords(text: "Now here."))
    }

    @Test func aMissDoesNotHideALaterTurn() async throws {
        let source = makeSource()
        // The title is looked for at the first prompt, before Claude Code has written the transcript.
        #expect(await source.title(for: chat("new"), activeAt: fixedNow) == nil)
        try write([
            json(["type": "user", "timestamp": stamp(1), "message": ["role": "user", "content": "go"]]),
            json(["type": "assistant", "timestamp": stamp(8), "message": ["role": "assistant", "content": [["type": "text", "text": "First turn done."]]]]),
        ], to: home.appending(path: ".claude/projects/-p-Workdeck/new.jsonl"))

        clock.now = fixedNow.addingTimeInterval(10)
        let end = fixedNow.addingTimeInterval(10)
        #expect(await source.words(for: chat("new"), turnEnds: [end], activeAt: end)[end] == AgentWords(text: "First turn done."))
    }

    @Test func promptsAndCallsComeFromTheFoundTranscript() async throws {
        try write([
            json(["type": "user", "timestamp": stamp(0), "message": ["role": "user", "content": "Run the tests"]]),
            json(["type": "assistant", "timestamp": stamp(1), "message": ["role": "assistant", "content": [
                ["type": "tool_use", "id": "toolu_1", "name": "Bash", "input": ["command": "make test"]],
            ]]]),
        ], to: home.appending(path: ".claude-work/projects/-p-Workdeck/s1.jsonl"))
        let source = makeSource()
        // Claude Code stamps the prompt a moment before the hook runs.
        let start = fixedNow.addingTimeInterval(0.03)
        let work = chat("s1", account: "work")

        #expect(await source.prompts(for: work, starts: [start], activeAt: start)[start] == AgentWords(text: "Run the tests"))
        #expect(await source.call(for: work, id: "toolu_1", activeAt: start) == .command("make test"))
        #expect(await source.call(for: work, id: "toolu_2", activeAt: start) == nil)
        // Another account's folder has no such chat.
        #expect(await source.prompts(for: chat("s1"), starts: [start], activeAt: start).isEmpty)
        #expect(await source.call(for: chat("s1"), id: "toolu_1", activeAt: start) == nil)
    }

    @Test func promptsAndCallsComeFromACodexSessionFile() async throws {
        try write([
            json(["timestamp": stamp(0), "type": "event_msg", "payload": ["type": "user_message", "message": "Run the tests"]]),
            json(["timestamp": stamp(1), "type": "response_item", "payload": [
                "type": "function_call", "name": "exec_command", "call_id": "call_1", "arguments": json(["cmd": "make test"]),
            ]]),
        ], to: codexSessions.appending(path: "2026/10/05/rollout-2026-10-05T12-00-00-cx1.jsonl"))
        let source = makeSource()
        let start = fixedNow.addingTimeInterval(0.03)
        let codex = chat("cx1", agent: .codex)

        #expect(await source.prompts(for: codex, starts: [start], activeAt: start)[start] == AgentWords(text: "Run the tests"))
        #expect(await source.call(for: codex, id: "call_1", activeAt: start) == .command("make test"))
    }

    @MainActor
    @Test func aNeedsYouRetryLooksForTheTranscriptAgain() async throws {
        let source = makeSource()
        let clock = clock
        let transcript = home.appending(path: ".claude/projects/-p-Workdeck/ask.jsonl")
        let lines = [
            json(["type": "user", "timestamp": stamp(1), "message": ["role": "user", "content": "go"]]),
            json(["type": "assistant", "timestamp": stamp(4), "message": ["role": "assistant", "content": [["type": "text", "text": "May I run the tests?"]]]]),
        ]
        // The first read misses: the transcript is written during the retry's wait.
        let reader = ControlRoomReader(source: source, sleep: { _ in
            try? FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? (lines.joined(separator: "\n") + "\n").write(to: transcript, atomically: true, encoding: .utf8)
            clock.now = fixedNow.addingTimeInterval(11)
        }, clock: { clock.now })
        clock.now = fixedNow.addingTimeInterval(10)
        let key = TurnKey(sessionID: "ask", end: fixedNow.addingTimeInterval(5))
        let chat = chat("ask")
        reader.noteFresh(key)
        reader.readWords([key], of: chat, events: [
            HookEvent(time: fixedNow.addingTimeInterval(1), name: .userPromptSubmit, sessionID: "ask"),
            HookEvent(time: fixedNow.addingTimeInterval(5), name: .permissionRequest, sessionID: "ask"),
        ])
        await reader.settle()
        #expect(reader.words[key] == AgentWords(text: "May I run the tests?"))
    }

    @Test func anAccountLabelNeverLeavesTheHomeFolder() {
        let directory = TranscriptWordsSource.instanceDirectory(home: home)
        #expect(directory(nil) == home.appending(path: ".claude"))
        #expect(directory("main") == home.appending(path: ".claude"))
        #expect(directory("work") == home.appending(path: ".claude-work"))
        #expect(directory("../etc") == nil)
        #expect(directory("a/b") == nil)
        #expect(directory("") == nil)
    }
}
