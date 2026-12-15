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
        var seen = Set<String>()
        var kept = entries.enumerated()
            .filter { $0.element.time >= cutoff }
            .sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
            .map(\.element)
            // Items of one kind, chat and time are duplicates: ids stay unique.
            .filter { seen.insert($0.item.id).inserted }
        if filter.needsYouOnly {
            kept = kept.filter {
                if case .needsYou(_, _, _, _, false) = $0.item { return true }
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
        /// Each step's tool; `nil` for a subagent's start.
        var stepTools: [String?] = []
        var firstStepAt: Date?
        var lastStepAt: Date?
        /// The main agent's latest action in the turn, and each subagent's.
        var lastAction: String?
        var agentActions: [String: String] = [:]
        var turnStart: Date?
        /// Each agent's (`nil`: the main agent's) latest call that has no `PostToolUse` yet.
        var openCall: [String?: String] = [:]
        /// A waiting call taken out of its group: it becomes a step after the card if it runs (by tool-use ID).
        var deferred: [String: (step: FeedStep, tool: String?)] = [:]

        func flush() {
            if !steps.isEmpty, let at = lastStepAt {
                out.append(Entry(time: at, item: .steps(chat, steps: steps, since: firstStepAt ?? at, at: at)))
            }
            steps = []
            stepIndexByTool = [:]
            stepTools = []
            firstStepAt = nil
            lastStepAt = nil
        }

        func noteStep(at time: Date) {
            if firstStepAt == nil { firstStepAt = time }
            lastStepAt = time
        }

        for (index, event) in events.enumerated() {
            if turnStart == nil { turnStart = event.time }
            switch event.name {
            case .userPromptSubmit:
                flush()
                lastAction = nil
                agentActions = [:]
                turnStart = event.time
                out.append(Entry(time: event.time, item: .you(chat, at: event.time)))
            case .preToolUse:
                // A subagent's inner calls are not the parent's steps.
                if let id = event.toolUseID { openCall[event.agentID] = id }
                if let agentID = event.agentID {
                    agentActions[agentID] = event.action ?? event.tool ?? agentActions[agentID]
                    break
                }
                lastAction = event.action ?? event.tool ?? lastAction
                // The question's own card shows it: it is never a step.
                if let summary = event.action ?? event.tool, event.tool != "AskUserQuestion" {
                    if let id = event.toolUseID { stepIndexByTool[id] = steps.count }
                    steps.append(FeedStep(summary: summary, kind: FeedStepKind(tool: event.tool), files: [], added: nil, removed: nil))
                    stepTools.append(event.tool)
                    noteStep(at: event.time)
                }
            case .postToolUse:
                if let id = event.toolUseID, openCall[event.agentID] == id { openCall[event.agentID] = nil }
                guard event.agentID == nil else { break }
                if let id = event.toolUseID, let later = deferred.removeValue(forKey: id) {
                    stepIndexByTool[id] = steps.count
                    steps.append(later.step)
                    stepTools.append(later.tool)
                    noteStep(at: event.time)
                }
                addCounts(event, to: &steps, tools: stepTools, index: stepIndexByTool)
            case .subagentStart:
                let name = event.agentDescription ?? event.agentTaskName ?? event.agentType
                if let name {
                    steps.append(FeedStep(summary: name, kind: .subagent, files: [], added: nil, removed: nil))
                    stepTools.append(nil)
                    noteStep(at: event.time)
                }
            case .notification, .permissionRequest:
                if event.name == .permissionRequest || event.notificationType == "permission_prompt" {
                    let call = openCall[event.agentID]
                    // The waiting call is the card's, not a step before it; it becomes one if it runs.
                    if event.agentID == nil, let call, let at = stepIndexByTool[call] {
                        deferred[call] = (steps[at], stepTools[at])
                        steps.remove(at: at)
                        stepTools.remove(at: at)
                        stepIndexByTool[call] = nil
                        stepIndexByTool = stepIndexByTool.mapValues { $0 > at ? $0 - 1 : $0 }
                    }
                    flush()
                    // The request's own action, else the asking agent's latest: never another agent's.
                    let previous = if let agentID = event.agentID { agentActions[agentID] } else { lastAction }
                    let request = event.action ?? event.tool ?? previous ?? ""
                    let key = TurnKey(sessionID: chat.sessionID, end: event.time)
                    let answered = !isLive || events[(index + 1)...].contains { endsWait(event, $0) }
                    out.append(Entry(time: event.time, item: .needsYou(chat, request: request, key: key, call: call, answered: answered)))
                }
            case .preCompact:
                flush()
                out.append(Entry(time: event.time, item: .system(chat, .compacting, at: event.time)))
            case .stop:
                flush()
                out.append(Entry(time: event.time, item: .words(chat, key: TurnKey(sessionID: chat.sessionID, end: event.time))))
                out.append(Entry(time: event.time, item: .system(chat, .finished(duration: event.time.timeIntervalSince(turnStart ?? event.time)), at: event.time)))
                lastAction = nil
                agentActions = [:]
                turnStart = nil
            case .stopFailure:
                flush()
                out.append(Entry(time: event.time, item: .system(chat, .failed, at: event.time)))
                lastAction = nil
                agentActions = [:]
                turnStart = nil
            case .interrupt:
                flush()
                out.append(Entry(time: event.time, item: .system(chat, .interrupted, at: event.time)))
                lastAction = nil
                agentActions = [:]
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

    /// Whether `event`, after `request`, ends the wait it began, as the notch's reducer decides (`SessionReducer`): a
    /// new prompt, the turn's end, a compaction, the idle prompt or a new start always do. Claude Code's wait ends on a
    /// `PostToolUse` of the agent that asked (`nil` for the main agent), or its next request; the other agents work on
    /// meanwhile. Codex's (`PermissionRequest`) ends on that agent's next event.
    private static func endsWait(_ request: HookEvent, _ event: HookEvent) -> Bool {
        switch event.name {
        case .userPromptSubmit, .stop, .stopFailure, .interrupt, .preCompact, .sessionEnd:
            return true
        case .sessionStart:
            return event.source != "compact"
        case .notification where event.notificationType == "idle_prompt":
            return true
        default:
            guard event.agentID == request.agentID else { return false }
            if request.name == .permissionRequest {
                return true
            }
            return event.name == .postToolUse || ControlRoomHistory.isNeedsYou(event)
        }
    }

    /// A `PostToolUse` adds its counts and files to its call's step, never a step of its own: by the tool call's ID, or
    /// without one the latest counts-less step whose tool yields line counts (never a subagent's start).
    private static func addCounts(_ event: HookEvent, to steps: inout [FeedStep], tools: [String?], index: [String: Int]) {
        var files = event.editedFile.map { [$0] } ?? []
        files += event.editedFiles ?? []
        let counts = event.lineCounts
        guard counts != nil || !files.isEmpty else { return }
        let target: Int?
        if let id = event.toolUseID, let found = index[id] {
            target = found
        } else {
            target = steps.indices.last {
                steps[$0].added == nil && steps[$0].files.isEmpty && tools[$0].map(HookPayloadFilter.yieldsLineCounts(toolName:)) == true
            }
        }
        guard let target else { return }
        let old = steps[target]
        steps[target] = FeedStep(summary: old.summary, kind: old.kind, files: old.files + files, added: counts?.added ?? old.added, removed: counts?.removed ?? old.removed)
    }
}
