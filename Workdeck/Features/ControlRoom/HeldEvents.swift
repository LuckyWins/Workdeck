import Foundation

/// The hook events Control Room holds while its window is open, by session (control room spec §5): each line once,
/// none older than the kept days, with what the list needs of them. Pure; the controller owns one.
nonisolated struct HeldEvents {
    /// What the list needs of a session's events without walking them.
    struct Summary: Equatable {
        var first: Date
        var last: Date
        /// Something happened besides starting and ending.
        var hasActivity = false
        /// The newest `Stop`: the chat's title is read again after each.
        var newestStop: Date?
        /// The newest `Stop` or "needs you": the turn whose words preview the chat.
        var newestWords: Date?
        /// The newest "needs you": a chat without one never asks anything in its row.
        var newestNeedsYou: Date?
    }

    private(set) var events: [String: [HookEvent]] = [:]
    private(set) var summaries: [String: Summary] = [:]
    private(set) var agents: [String: AgentKind] = [:]
    /// The oldest event held, across sessions: `prune` has nothing to do before it.
    private(set) var oldest: Date?
    /// Tells a line read twice from two events: the tap re-delivers a file read again from the start, and the
    /// history load may read lines the tap delivers next. Async hooks write out of order, so an earlier time alone
    /// does not mean "seen".
    private var seen: [String: Set<HookEventKey>] = [:]

    /// Events held, across sessions.
    var count: Int {
        events.values.reduce(0) { $0 + $1.count }
    }

    /// Adds the events not held yet and not older than `cutoff`; returns them.
    mutating func take(_ batch: [HookEvent], from agent: AgentKind, cutoff: Date) -> [HookEvent] {
        var taken: [HookEvent] = []
        for event in batch where event.time >= cutoff {
            let id = event.sessionID
            guard seen[id, default: []].insert(HookEventKey(event)).inserted else { continue }
            events[id, default: []].append(event)
            summaries[id] = Self.summary(summaries[id], adding: event)
            oldest = min(oldest ?? event.time, event.time)
            if agents[id] == nil {
                agents[id] = agent
            }
            taken.append(event)
        }
        return taken
    }

    /// Drops events older than `cutoff` with their keys, and the sessions left with nothing; a live session keeps its
    /// agent. Returns whether anything was dropped. Touches nothing while the oldest event held is not past `cutoff`,
    /// and then only the sessions whose first event is.
    mutating func prune(before cutoff: Date, live: Set<String>) -> Bool {
        guard let oldest, oldest < cutoff else { return false }
        var dropped = false
        defer { self.oldest = summaries.values.map(\.first).min() }
        for (id, summary) in summaries where summary.first < cutoff {
            dropped = true
            let kept = (events[id] ?? []).filter { $0.time >= cutoff }
            if kept.isEmpty {
                events[id] = nil
                seen[id] = nil
                summaries[id] = nil
                if !live.contains(id) {
                    agents[id] = nil
                }
            } else {
                events[id] = kept
                seen[id] = Set(kept.map(HookEventKey.init))
                summaries[id] = kept.reduce(nil, Self.summary)
            }
        }
        return dropped
    }

    private static func summary(_ current: Summary?, adding event: HookEvent) -> Summary {
        var summary = current ?? Summary(first: event.time, last: event.time)
        summary.first = min(summary.first, event.time)
        summary.last = max(summary.last, event.time)
        summary.hasActivity = summary.hasActivity || ControlRoomHistory.isActivity(event)
        if event.name == .stop {
            summary.newestStop = max(summary.newestStop ?? event.time, event.time)
        }
        if ControlRoomHistory.hasWords(event) {
            summary.newestWords = max(summary.newestWords ?? event.time, event.time)
        }
        if ControlRoomHistory.isNeedsYou(event) {
            summary.newestNeedsYou = max(summary.newestNeedsYou ?? event.time, event.time)
        }
        return summary
    }
}

/// What tells two events apart; the same line read twice has the same key.
nonisolated struct HookEventKey: Hashable, Sendable {
    let time: Date
    let name: HookEventName
    let toolUseID: String?
    let agentID: String?
    let notificationType: String?
    let action: String?

    init(_ event: HookEvent) {
        time = event.time
        name = event.name
        toolUseID = event.toolUseID
        agentID = event.agentID
        notificationType = event.notificationType
        action = event.action
    }
}
