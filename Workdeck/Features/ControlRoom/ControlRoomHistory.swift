import Foundation

/// The feed's history (control room spec §5): the events of the kept days in the live event files and the archive,
/// read once when the window opens, and the pure rules the controller applies to them. Nothing here writes.
nonisolated enum ControlRoomHistory {
    /// Every event at or after `since` in each `<session>.jsonl` of `directories`, by file name; a session with a
    /// file in a live folder and in its archive gets both files' events. Files last modified before `since` are
    /// skipped unread.
    static func load(directories: [URL], since: Date) -> [String: [HookEvent]] {
        var result: [String: [HookEvent]] = [:]
        for directory in directories {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files where file.pathExtension == "jsonl" {
                let id = file.deletingPathExtension().lastPathComponent
                // The window closed meanwhile: what was read is dropped anyway.
                if Task.isCancelled { return result }
                guard HookPayloadFilter.isSafeIdentifier(id) else { continue }
                if let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, modified < since {
                    continue
                }
                guard let read = try? HookEventFile.read(from: file, offset: 0) else { continue }
                let recent = read.events.filter { $0.time >= since }
                if !recent.isEmpty {
                    result[id, default: []] += recent
                }
            }
        }
        return result
    }

    /// A permission prompt or Codex's request: what the feed shows as "needs you" (spec §5, as `FeedBuilder` reads it).
    static func isNeedsYou(_ event: HookEvent) -> Bool {
        event.name == .permissionRequest || (event.name == .notification && event.notificationType == "permission_prompt")
    }

    /// An event whose turn has words to look up: a `Stop` or a "needs you".
    static func hasWords(_ event: HookEvent) -> Bool {
        event.name == .stop || isNeedsYou(event)
    }

    /// Something happened besides starting and ending: a chat with such an event gets a row and a place in the feed.
    static func isActivity(_ event: HookEvent) -> Bool {
        event.name != .sessionStart && event.name != .sessionEnd
    }

    private static let boundaryNames: Set<HookEventName> = [.userPromptSubmit, .stop, .stopFailure, .interrupt]

    /// The turn ends to read for `keys`: each key's time, the boundary just before it (a prompt, a turn's end or a
    /// "needs you"), else the chat's first event, so text written before the turn is never taken for it, and the
    /// boundary just after it, so a line stamped late (`AgentWordsReader.lateGrace`) is never taken from the next turn.
    static func turnEnds(for keys: [TurnKey], in events: [HookEvent]) -> [Date] {
        let boundaries = events
            .filter { boundaryNames.contains($0.name) || isNeedsYou($0) }
            .map(\.time)
            .sorted()
        let first = events.map(\.time).min()
        var ends = Set<Date>()
        for key in keys {
            ends.insert(key.end)
            if let bound = boundaries.last(where: { $0 < key.end }) ?? first.flatMap({ $0 < key.end ? $0 : nil }) {
                ends.insert(bound)
            }
            if let bound = boundaries.first(where: { $0 > key.end }) {
                ends.insert(bound)
            }
        }
        return ends.sorted()
    }

    /// The turn starts to read for `keys`: each key's time and every other prompt of the chat close enough to compete
    /// for its line (`PromptReader` takes a line from `earlyGrace` before a start to `lateGrace` after it, the nearer
    /// start winning), so a prompt read alone never takes its neighbor's line.
    static func promptStarts(for keys: [PromptKey], in events: [HookEvent]) -> [Date] {
        let reach = PromptReader.earlyGrace + AgentWordsReader.lateGrace
        let prompts = events.filter { $0.name == .userPromptSubmit }.map(\.time)
        var starts = Set(keys.map(\.at))
        for key in keys {
            starts.formUnion(prompts.filter { abs($0.timeIntervalSince(key.at)) <= reach })
        }
        return starts.sorted()
    }

    /// The start of the oldest of `days` shown days, today included.
    static func rangeStart(days: Int, now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -(max(days, 1) - 1), to: today) ?? today
    }

    /// Whether `items` hold a message (anything but a day header and the limit a chat is at now) at or after `start`.
    static func hasMessage(_ items: [FeedItem], since start: Date) -> Bool {
        items.contains { $0.isMessage && $0.time >= start }
    }

    /// The items of the shown days, today included; when those hold no message, the range reaches back to the newest
    /// message's day, so the feed never looks empty while the kept days are not.
    static func inRange(_ items: [FeedItem], days: Int, now: Date, calendar: Calendar) -> [FeedItem] {
        var start = rangeStart(days: days, now: now, calendar: calendar)
        if !hasMessage(items, since: start), let newest = items.last(where: \.isMessage) {
            start = min(start, calendar.startOfDay(for: newest.time))
        }
        return items.filter { $0.time >= start }
    }

    /// A limit alert as Everyone shows it (the account named, Codex marked); `nil` for every other alert.
    static func limitLabel(_ alert: LimitsAlert) -> String? {
        switch alert {
        case .threshold, .reset:
            let title = LimitsText.alertTitle(alert, showsAccount: true)
            return alert.agent == .codex ? "\(title) · \(AgentKind.codex.name)" : title
        case .sessionFinished, .sessionNeedsYou, .updateAvailable:
            return nil
        }
    }

    /// The project as Control Room names it: the folder's name, the repository's for one of its worktrees, else the
    /// agent's.
    static func project(cwd: String?, agent: AgentKind) -> String {
        guard let cwd, !cwd.isEmpty else { return agent.name }
        return URL(filePath: GitCheckout.repositoryPath(of: cwd)).lastPathComponent
    }

    /// A chat as the feed knows it, from the session the store keeps.
    static func chat(_ session: ClaudeSession) -> FeedChat {
        FeedChat(sessionID: session.id, agent: session.agent, project: project(cwd: session.cwd, agent: session.agent), account: session.instance)
    }

    /// A chat no store lists any more, from its events as the store's reducer reads them.
    static func chat(_ sessionID: String, agent: AgentKind, events: [HookEvent]) -> FeedChat {
        let session = SessionReducer.reduce(events)
        return FeedChat(sessionID: sessionID, agent: agent, project: project(cwd: session?.cwd, agent: agent), account: session?.instance)
    }
}

nonisolated extension FeedItem {
    /// When the item happened; a day header's is the day's start.
    var time: Date {
        switch self {
        case let .you(_, at), let .steps(_, _, _, at), let .system(_, _, at): at
        case let .words(_, key), let .needsYou(_, _, key, _, _): key.end
        case let .day(date): date
        case let .sent(message): message.at
        }
    }

    /// Something that happened: the limit a chat is at stands under its last message, however long ago that was.
    fileprivate var isMessage: Bool {
        switch self {
        case .day, .system(_, .reached, _): false
        default: true
        }
    }
}
