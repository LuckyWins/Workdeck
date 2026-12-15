import Foundation

/// Builds the feed's items from hook events (control room spec §5, §7a). Pure.
nonisolated enum FeedBuilder {
    static let history: TimeInterval = 7 * 86_400

    private struct Entry {
        let time: Date
        let item: FeedItem
    }

    static func items(
        events: [String: [HookEvent]],
        chats: [String: FeedChat],
        live: Set<String>,
        limits: [(Date, String)],
        filter: FeedFilter,
        now: Date,
        calendar: Calendar
    ) -> [FeedItem] {
        var entries: [Entry] = []
        for sessionID in events.keys.sorted() {
            guard let chat = chats[sessionID], filter.chat == nil || filter.chat == sessionID else { continue }
            let sorted = events[sessionID, default: []].enumerated()
                .sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
                .map(\.element)
            entries += turnEntries(sorted, chat: chat, isLive: live.contains(sessionID))
        }
        if filter.chat == nil {
            for (time, label) in limits {
                entries.append(Entry(time: time, item: .system(nil, .limit(label), at: time)))
            }
        }
        // `sorted` is not stable; the index keeps the generation order for equal times.
        let cutoff = now.addingTimeInterval(-history)
        var kept = entries.enumerated()
            .filter { $0.element.time >= cutoff }
            .sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
            .map(\.element)
        if filter.needsYouOnly {
            kept = kept.filter {
                if case .needsYou(_, _, _, false) = $0.item { return true }
                return false
            }
        }
        var result: [FeedItem] = []
        var lastDay: Date?
        for entry in kept {
            let day = calendar.startOfDay(for: entry.time)
            if day != lastDay {
                result.append(.day(day))
                lastDay = day
            }
            result.append(entry.item)
        }
        return result
    }

    private static func turnEntries(_ events: [HookEvent], chat: FeedChat, isLive: Bool) -> [Entry] {
        var out: [Entry] = []
        var steps: [FeedStep] = []
        var stepIndexByTool: [String: Int] = [:]
        var lastStepAt: Date?
        var lastAction: String?
        var turnStart: Date?

        func flush() {
            if !steps.isEmpty, let at = lastStepAt {
                out.append(Entry(time: at, item: .steps(chat, steps: steps, at: at)))
            }
            steps = []
            stepIndexByTool = [:]
            lastStepAt = nil
        }

        for (index, event) in events.enumerated() {
            if turnStart == nil { turnStart = event.time }
            switch event.name {
            case .userPromptSubmit:
                flush()
                lastAction = nil
                turnStart = event.time
                out.append(Entry(time: event.time, item: .you(chat, at: event.time)))
            case .preToolUse, .postToolUse:
                if event.name == .preToolUse { lastAction = event.action ?? event.tool ?? lastAction }
                addStep(event, to: &steps, index: &stepIndexByTool)
                if event.name == .preToolUse || event.action != nil || event.tool != nil || event.lineCounts != nil || event.editedFile != nil {
                    lastStepAt = event.time
                }
            case .subagentStart:
                let name = event.agentDescription ?? event.agentTaskName ?? event.agentType
                if let name {
                    steps.append(FeedStep(summary: name, file: nil, added: nil, removed: nil))
                    lastStepAt = event.time
                }
            case .notification, .permissionRequest:
                if event.name == .permissionRequest || event.notificationType == "permission_prompt" {
                    flush()
                    let request = event.action ?? lastAction ?? ""
                    let key = TurnKey(sessionID: chat.sessionID, end: event.time)
                    out.append(Entry(time: event.time, item: .needsYou(chat, request: request, key: key, answered: index < events.count - 1)))
                }
            case .preCompact:
                flush()
                out.append(Entry(time: event.time, item: .system(chat, .compacting, at: event.time)))
            case .stop:
                flush()
                out.append(Entry(time: event.time, item: .words(chat, key: TurnKey(sessionID: chat.sessionID, end: event.time))))
                out.append(Entry(time: event.time, item: .system(chat, .finished(duration: event.time.timeIntervalSince(turnStart ?? event.time)), at: event.time)))
                lastAction = nil
                turnStart = nil
            case .stopFailure:
                flush()
                out.append(Entry(time: event.time, item: .system(chat, .failed, at: event.time)))
                lastAction = nil
                turnStart = nil
            case .interrupt:
                flush()
                out.append(Entry(time: event.time, item: .system(chat, .interrupted, at: event.time)))
                lastAction = nil
                turnStart = nil
            case .sessionStart, .sessionEnd, .subagentStop:
                break
            }
        }
        flush()
        if !isLive, let last = events.last {
            out.append(Entry(time: last.time, item: .system(chat, .ended, at: last.time)))
        }
        return out
    }

    /// A `PostToolUse` joins the `PreToolUse` of the same tool call, so one call is one step.
    private static func addStep(_ event: HookEvent, to steps: inout [FeedStep], index: inout [String: Int]) {
        let file = event.editedFile ?? (event.editedFiles.map { $0.count > 1 ? "\($0.count) files" : $0.first } ?? nil)
        let counts = event.lineCounts
        if event.name == .postToolUse, let id = event.toolUseID, let existing = index[id] {
            let old = steps[existing]
            steps[existing] = FeedStep(summary: old.summary, file: file ?? old.file, added: counts?.added ?? old.added, removed: counts?.removed ?? old.removed)
            return
        }
        guard let summary = event.action ?? event.tool ?? file else { return }
        if let id = event.toolUseID { index[id] = steps.count }
        steps.append(FeedStep(summary: summary, file: file, added: counts?.added, removed: counts?.removed))
    }
}
