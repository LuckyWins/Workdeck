import Foundation

/// A chat as the feed knows it. `project` is the last path component of the session's `cwd`.
nonisolated struct FeedChat: Hashable, Sendable {
    let sessionID: String
    let agent: AgentKind
    let project: String
    let account: String?
}

/// Names the turn whose words the view looks up in the transcript: the session and the time the turn ended.
nonisolated struct TurnKey: Hashable, Sendable {
    let sessionID: String
    let end: Date
}

/// Names the turn whose prompt the view looks up in the transcript: the session and the time of its `UserPromptSubmit`.
nonisolated struct PromptKey: Hashable, Sendable {
    let sessionID: String
    let at: Date
}

/// What a step did, for its icon.
nonisolated enum FeedStepKind: Hashable, Sendable {
    case command, edit, read, web, subagent, other

    /// Claude Code's calls that start a subagent.
    static let spawnTools: Set<String> = ["Task", "Agent"]

    /// `nil` is a subagent's start.
    init(tool: String?) {
        switch tool {
        case nil: self = .subagent
        case let tool? where Self.spawnTools.contains(tool): self = .subagent
        case "Bash", "BashOutput", "KillShell", "shell", "exec_command", "local_shell", "shell_command": self = .command
        case "Edit", "MultiEdit", "Write", "NotebookEdit", "apply_patch": self = .edit
        case "Read", "Grep", "Glob", "LS": self = .read
        case "WebFetch", "WebSearch", "web_search": self = .web
        default: self = .other
        }
    }
}

/// One step of a turn: the hook's action summary, the edited files' names with their counts, or a subagent's name.
nonisolated struct FeedStep: Hashable, Sendable {
    let summary: String
    let kind: FeedStepKind
    let files: [String]
    let added: Int?
    let removed: Int?
    /// The `PreToolUse` or `SubagentStart` time; a deferred step keeps its `PreToolUse` time.
    let at: Date
}

nonisolated enum FeedSystemLine: Hashable, Sendable {
    case finished(duration: TimeInterval)
    case interrupted
    case failed
    case compacting
    case ended
    case limit(String)
    /// The chat is at its account's plan limit, in its own feed: what is true now, not what happened.
    case reached(ChatLimit)
}

/// One row of the feed. Items never hold the agent's words: the view looks them up by `TurnKey`.
nonisolated enum FeedItem: Identifiable, Equatable, Sendable {
    case you(FeedChat, at: Date)
    /// `since`: the group's first step, which names it while the turn adds steps; `at`: its latest, where it sorts.
    case steps(FeedChat, steps: [FeedStep], since: Date, at: Date)
    case words(FeedChat, key: TurnKey)
    case needsYou(FeedChat, request: String, key: TurnKey, call: String?, answered: Bool)
    case system(FeedChat?, FeedSystemLine, at: Date)
    case day(Date)
    /// A message sent from the field (part 3 spec §4), in the feed it was sent from. Its text is display-only: the
    /// message's description and mirror leave it out.
    case sent(SentMessage)

    var id: String {
        switch self {
        case let .you(chat, at): Self.youID(PromptKey(sessionID: chat.sessionID, at: at))
        case let .steps(chat, _, since, _): "steps-\(chat.sessionID)-\(since.timeIntervalSince1970)"
        case let .words(_, key): "words-\(key.sessionID)-\(key.end.timeIntervalSince1970)"
        case let .needsYou(_, _, key, _, _): "needs-\(key.sessionID)-\(key.end.timeIntervalSince1970)"
        // One a chat, however what it says is refined, so it does not come in again.
        case let .system(chat, .reached, _): "limit-\(chat?.sessionID ?? "all")"
        case let .system(chat, line, at): "system-\(chat?.sessionID ?? "all")-\(line)-\(at.timeIntervalSince1970)"
        case let .day(date): "day-\(date.timeIntervalSince1970)"
        case let .sent(message): "sent-\(message.id)"
        }
    }

    /// The id of the "You" of the turn `key` names.
    static func youID(_ key: PromptKey) -> String {
        "you-\(key.sessionID)-\(key.at.timeIntervalSince1970)"
    }
}

nonisolated struct FeedFilter: Equatable, Sendable {
    /// A session ID: only that chat's items.
    var chat: String?
    var needsYouOnly: Bool
}
