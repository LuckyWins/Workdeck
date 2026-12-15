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

        #expect(await source.words(for: chat("s1"), turnEnds: [end])[end] == AgentWords(text: "Main words."))
        #expect(await source.words(for: chat("s1", account: "main"), turnEnds: [end])[end] == AgentWords(text: "Main words."))
        #expect(await source.words(for: chat("s2", account: "work"), turnEnds: [end])[end] == AgentWords(text: "Work words."))
        #expect(await source.words(for: chat("s2"), turnEnds: [end]).isEmpty)
        #expect(await source.title(for: chat("s1"), activeAt: fixedNow) == "Main chat")
    }

    @Test func readsACodexChatsSessionFile() async throws {
        let line = json(["timestamp": stamp(3), "type": "event_msg", "payload": ["type": "task_complete", "last_agent_message": "Codex words."]])
        try write([line], to: codexSessions.appending(path: "2026/10/05/rollout-2026-10-05T12-00-00-cx1.jsonl"))
        let source = makeSource()
        let end = fixedNow.addingTimeInterval(4)
        #expect(await source.words(for: chat("cx1", agent: .codex), turnEnds: [end])[end] == AgentWords(text: "Codex words."))
        #expect(await source.title(for: chat("cx1", agent: .codex), activeAt: fixedNow) == nil)
    }

    @Test func aMissIsLookedForAgainAfterAMinute() async throws {
        let source = makeSource()
        let end = fixedNow.addingTimeInterval(2)
        clock.now = fixedNow.addingTimeInterval(5)
        #expect(await source.words(for: chat("late"), turnEnds: [end]).isEmpty)
        try write(claudeTranscript("Now here."), to: home.appending(path: ".claude/projects/-p-Workdeck/late.jsonl"))

        clock.now = fixedNow.addingTimeInterval(30)
        #expect(await source.words(for: chat("late"), turnEnds: [end]).isEmpty)
        clock.now = fixedNow.addingTimeInterval(66)
        #expect(await source.words(for: chat("late"), turnEnds: [end])[end] == AgentWords(text: "Now here."))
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
        #expect(await source.words(for: chat("new"), turnEnds: [end])[end] == AgentWords(text: "First turn done."))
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
