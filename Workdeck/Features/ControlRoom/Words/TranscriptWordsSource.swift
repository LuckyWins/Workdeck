import Foundation

/// Where Control Room gets an agent's words, a turn's prompt, a waiting call and a chat's title, all for display only
/// (control room spec §6, §12.4, §12.5). Behind a protocol so the controller tests with a fake.
nonisolated protocol AgentWordsSource: Sendable {
    /// The words of each turn ending at one of `turnEnds`, read off the main actor; a turn without text is left out.
    /// `activeAt` is when the chat was last known active: a transcript not found before then is looked for again.
    func words(for chat: FeedChat, turnEnds: [Date], activeAt: Date) async -> [Date: AgentWords]
    /// The prompt of each turn started (`UserPromptSubmit`) at one of `starts`, read off the main actor; a start
    /// without one is left out, and a start whose line is not the user's (a subagent's hand-back, a task notification)
    /// is in `notYours`. `activeAt` as for `words`.
    func prompts(for chat: FeedChat, starts: [Date], activeAt: Date) async -> ReadPrompts
    /// The calls with these tool call IDs, as a "needs you" shows them, read in one go; an ID not in the transcript,
    /// or whose call shows only the hook's summary, is left out. `activeAt` as for `words`.
    func calls(for chat: FeedChat, ids: [String], activeAt: Date) async -> [String: PendingCall]
    /// The chat's title as the Chats window reads it, for a chat last active at `activeAt`; `nil` without one (Codex
    /// chats have none).
    func title(for chat: FeedChat, activeAt: Date) async -> String?
}

/// Reads words, prompts, calls and titles from the agents' own transcripts: a Claude Code chat's in its account's
/// folder, a Codex chat's session file under `~/.codex/sessions`. Lookups are cached, misses too: a miss is looked for
/// again after a minute, or at once for a turn that ended after it (a new chat's transcript appears after its first
/// prompt). Nothing read is kept.
nonisolated struct TranscriptWordsSource: AgentWordsSource {
    private let finder: TranscriptFinder

    /// `configDirectory` maps a chat's account label to its Claude Code folder (`nil` or "main": the main one).
    init(
        configDirectory: @escaping @Sendable (String?) -> URL?,
        codexSessions: URL,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        finder = TranscriptFinder(configDirectory: configDirectory, codexSessions: codexSessions, clock: clock)
    }

    /// `~/.claude` for the main account, `~/.claude-<name>` for an extra instance, as `ClaudeInstanceStore` names
    /// them; `nil` for a label no instance can have, so an edited event file cannot point anywhere else.
    static func instanceDirectory(home: URL) -> @Sendable (String?) -> URL? {
        { label in
            guard let label, label != ClaudeInstance.mainName else { return ClaudeInstance.main(home: home).directory }
            guard InstanceNameError.check(label, existing: []) == nil else { return nil }
            return ClaudeInstance.extra(named: label, home: home).directory
        }
    }

    func words(for chat: FeedChat, turnEnds: [Date], activeAt: Date) async -> [Date: AgentWords] {
        guard !turnEnds.isEmpty, let file = await finder.file(for: chat, activeAt: activeAt) else { return [:] }
        return await Self.read(file, agent: chat.agent, turnEnds: turnEnds)
    }

    func prompts(for chat: FeedChat, starts: [Date], activeAt: Date) async -> ReadPrompts {
        guard !starts.isEmpty, let file = await finder.file(for: chat, activeAt: activeAt) else { return ReadPrompts() }
        return await Self.readPrompts(file, agent: chat.agent, starts: starts)
    }

    func calls(for chat: FeedChat, ids: [String], activeAt: Date) async -> [String: PendingCall] {
        guard !ids.isEmpty, let file = await finder.file(for: chat, activeAt: activeAt) else { return [:] }
        return await Self.readCalls(file, agent: chat.agent, ids: ids)
    }

    func title(for chat: FeedChat, activeAt: Date) async -> String? {
        guard chat.agent == .claudeCode, let file = await finder.file(for: chat, activeAt: activeAt) else { return nil }
        return await Self.peekTitle(file)
    }

    @concurrent
    private static func read(_ file: URL, agent: AgentKind, turnEnds: [Date]) async -> [Date: AgentWords] {
        switch agent {
        case .claudeCode: AgentWordsReader.claudeWords(in: file, turnEnds: turnEnds)
        case .codex: AgentWordsReader.codexWords(in: file, turnEnds: turnEnds)
        }
    }

    @concurrent
    private static func readPrompts(_ file: URL, agent: AgentKind, starts: [Date]) async -> ReadPrompts {
        switch agent {
        case .claudeCode: PromptReader.claudeRead(in: file, starts: starts)
        case .codex: ReadPrompts(typed: PromptReader.codexPrompts(in: file, starts: starts))
        }
    }

    @concurrent
    private static func readCalls(_ file: URL, agent: AgentKind, ids: [String]) async -> [String: PendingCall] {
        switch agent {
        case .claudeCode: PendingCallReader.claudeCalls(in: file, ids: ids)
        case .codex: PendingCallReader.codexCalls(in: file, ids: ids)
        }
    }

    /// Only title lines are decoded: the head's first prompt, which `TranscriptPeek.peek` decodes for its `cwd`, never is.
    @concurrent
    private static func peekTitle(_ file: URL) async -> String? {
        TranscriptPeek.title(file)
    }
}

/// Finds and remembers each chat's transcript. A miss is remembered for a minute, since a Codex lookup walks up to 30
/// day folders; a request about activity after the miss looks again, as the file may have appeared since.
actor TranscriptFinder {
    static let missRetryInterval: TimeInterval = 60
    /// Past this many remembered chats the cache starts over.
    static let maxEntries = 1000

    private struct Key: Hashable {
        let agent: AgentKind
        let account: String?
        let sessionID: String
    }

    private let configDirectory: @Sendable (String?) -> URL?
    private let codexSessions: URL
    private let clock: @Sendable () -> Date
    private var found: [Key: URL] = [:]
    private var misses: [Key: Date] = [:]

    init(configDirectory: @escaping @Sendable (String?) -> URL?, codexSessions: URL, clock: @escaping @Sendable () -> Date) {
        self.configDirectory = configDirectory
        self.codexSessions = codexSessions
        self.clock = clock
    }

    func file(for chat: FeedChat, activeAt: Date) -> URL? {
        let key = Key(agent: chat.agent, account: chat.account, sessionID: chat.sessionID)
        if let url = found[key] {
            if FileManager.default.fileExists(atPath: url.path) { return url }
            found[key] = nil
        }
        let now = clock()
        if let missed = misses[key], now.timeIntervalSince(missed) < Self.missRetryInterval, activeAt <= missed { return nil }
        if found.count + misses.count >= Self.maxEntries {
            found = [:]
            misses = [:]
        }
        let url: URL? = switch chat.agent {
        case .claudeCode:
            configDirectory(chat.account).flatMap { AgentWordsReader.claudeTranscript(sessionID: chat.sessionID, configDirectory: $0) }
        case .codex:
            AgentWordsReader.codexSessionFile(sessionID: chat.sessionID, sessionsDirectory: codexSessions)
        }
        if let url {
            found[key] = url
            misses[key] = nil
        } else {
            misses[key] = now
        }
        return url
    }
}
