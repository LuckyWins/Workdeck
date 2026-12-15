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

/// One step of a turn: the hook's action summary, the edited files' names with their counts, or a subagent's name.
nonisolated struct FeedStep: Hashable, Sendable {
    let summary: String
    let files: [String]
    let added: Int?
    let removed: Int?
}

nonisolated enum FeedSystemLine: Hashable, Sendable {
    case finished(duration: TimeInterval)
    case interrupted
    case failed
    case compacting
    case ended
    case limit(String)
}

/// One row of the feed. Items never hold the agent's words: the view looks them up by `TurnKey`.
nonisolated enum FeedItem: Identifiable, Equatable, Sendable {
    case you(FeedChat, at: Date)
    /// `since`: the group's first step, which names it while the turn adds steps; `at`: its latest, where it sorts.
    case steps(FeedChat, steps: [FeedStep], since: Date, at: Date)
    case words(FeedChat, key: TurnKey)
    case needsYou(FeedChat, request: String, key: TurnKey, answered: Bool)
    case system(FeedChat?, FeedSystemLine, at: Date)
    case day(Date)

    var id: String {
        switch self {
        case let .you(chat, at): "you-\(chat.sessionID)-\(at.timeIntervalSince1970)"
        case let .steps(chat, _, since, _): "steps-\(chat.sessionID)-\(since.timeIntervalSince1970)"
        case let .words(_, key): "words-\(key.sessionID)-\(key.end.timeIntervalSince1970)"
        case let .needsYou(_, _, key, _): "needs-\(key.sessionID)-\(key.end.timeIntervalSince1970)"
        case let .system(chat, line, at): "system-\(chat?.sessionID ?? "all")-\(line)-\(at.timeIntervalSince1970)"
        case let .day(date): "day-\(date.timeIntervalSince1970)"
        }
    }
}

nonisolated struct FeedFilter: Equatable, Sendable {
    /// A session ID: only that chat's items.
    var chat: String?
    var needsYouOnly: Bool
}
