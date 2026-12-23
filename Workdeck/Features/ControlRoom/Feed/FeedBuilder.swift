import Foundation

/// Builds the feed's items from hook events (control room spec §5, §7a), with the messages sent from the field in the
/// feed each was sent from (part 3 spec §4). Pure.
nonisolated enum FeedBuilder {
    static let history: TimeInterval = 7 * 86_400

    private struct Entry {
        let time: Date
        let item: FeedItem
    }

    /// `reached`: the plan limit the filter's chat is at now, and since when.
    static func items(
        events: [String: [HookEvent]],
        chats: [String: FeedChat],
        live: Set<String>,
        limits: [(Date, String)],
        reached: (limit: ChatLimit, at: Date)? = nil,
        sent: [SentMessage] = [],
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
        // One bubble per message, in the feed it was sent from only: Everyone's, or that chat's own.
        let feed = ComposerFeed(filter)
        for message in sent where message.feed == feed {
            entries.append(Entry(time: message.at, item: .sent(message)))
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
        if filter.chat == nil {
            // Everyone shows messages: steps, compactions and ended lines belong to one chat's view.
            kept = kept.filter {
                switch $0.item {
                case .steps, .system(_, .compacting, _), .system(_, .ended, _): false
                default: true
                }
            }
        }
        if filter.needsYouOnly {
            kept = kept.filter {
                switch $0.item {
                case .needsYou(_, _, _, _, false): true
                // The field writes from this view too ("instead" answers among them): what it sent shows here.
                case .sent: true
                default: false
                }
            }
        }
        // What the chat waits at, so the last of its own feed, under anything it said meanwhile; no request, and Everyone
        // has the limits' own rows.
        if let reached, !filter.needsYouOnly, let chat = filter.chat.flatMap({ chats[$0] }) {
            let time = max(reached.at, kept.last?.time ?? reached.at)
            kept.append(Entry(time: time, item: .system(chat, .reached(reached.limit), at: time)))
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
        var openCall: [String?: (id: String, tool: String?)] = [:]
        /// A waiting call taken out of its group: it becomes a step after the card if it runs (by tool-use ID).
        var deferred: [String: (step: FeedStep, tool: String?)] = [:]
        /// The subagents started in this turn that have not stopped, by agent ID.
        var runningSubagents: Set<String> = []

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

        func addStep(_ step: FeedStep, tool: String?, id: String?, at time: Date) {
            if let id { stepIndexByTool[id] = steps.count }
            steps.append(step)
            stepTools.append(tool)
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
                openCall = [:]
                runningSubagents = []
                turnStart = event.time
                out.append(Entry(time: event.time, item: .you(chat, at: event.time)))
            case .preToolUse:
                // A subagent's inner calls are not the parent's steps.
                if let id = event.toolUseID { openCall[event.agentID] = (id, event.tool) }
                if let agentID = event.agentID {
                    agentActions[agentID] = event.action ?? event.tool ?? agentActions[agentID]
                    break
                }
                lastAction = event.action ?? event.tool ?? lastAction
                // The question's own card shows it: it is never a step.
                if let summary = event.action ?? event.tool, event.tool != "AskUserQuestion" {
                    let kind = event.tool.map { FeedStepKind(tool: $0) } ?? .other
                    addStep(FeedStep(summary: summary, kind: kind, files: [], added: nil, removed: nil, at: event.time), tool: event.tool, id: event.toolUseID, at: event.time)
                }
            case .postToolUse:
                if let id = event.toolUseID, openCall[event.agentID]?.id == id { openCall[event.agentID] = nil }
                guard event.agentID == nil else { break }
                if let id = event.toolUseID, let later = deferred.removeValue(forKey: id) {
                    addStep(later.step, tool: later.tool, id: id, at: event.time)
                }
                addCounts(event, to: &steps, tools: stepTools, index: stepIndexByTool)
            case .subagentStart:
                if let agentID = event.agentID { runningSubagents.insert(agentID) }
                let name = event.agentDescription ?? event.agentTaskName ?? event.agentType
                if let name {
                    addStep(FeedStep(summary: name, kind: .subagent, files: [], added: nil, removed: nil, at: event.time), tool: nil, id: nil, at: event.time)
                }
            case .notification, .permissionRequest:
                if event.name == .permissionRequest || event.notificationType == "permission_prompt" {
                    // A prompt without an agent ID may be a subagent's (Claude Code's `permission_prompt` never names
                    // one): the main agent's open spawn call is not it, and while a subagent runs no main call is sure.
                    let open = openCall[event.agentID]
                    let call = open.flatMap { open in
                        let unsure = event.agentID == nil && (open.tool.map(FeedStepKind.spawnTools.contains) == true || !runningSubagents.isEmpty)
                        return unsure ? nil : open.id
                    }
                    // The waiting call is the card's, not a step before it; it becomes one if it runs. The group
                    // keeps its `since` and `at` on purpose: its id and place in the feed stay stable.
                    if event.agentID == nil, let call, let at = stepIndexByTool[call] {
                        deferred[call] = (steps[at], stepTools[at])
                        steps.remove(at: at)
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
                openCall = [:]
                // One whose `SubagentStop` never came, as the notch's reducer drops it.
                if let alive = event.backgroundAgentIDs { runningSubagents.formIntersection(alive) }
                turnStart = nil
            case .stopFailure:
                flush()
                out.append(Entry(time: event.time, item: .system(chat, .failed, at: event.time)))
                lastAction = nil
                agentActions = [:]
                openCall = [:]
                turnStart = nil
            case .interrupt:
                flush()
                out.append(Entry(time: event.time, item: .system(chat, .interrupted, at: event.time)))
                lastAction = nil
                agentActions = [:]
                openCall = [:]
                turnStart = nil
            case .subagentStop:
                if let agentID = event.agentID { runningSubagents.remove(agentID) }
            case .sessionStart, .sessionEnd:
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
    /// meanwhile. Codex's (`PermissionRequest`) ends on that agent's next call too.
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
            return event.name == .postToolUse || ControlRoomHistory.isNeedsYou(event)
                || request.name == .permissionRequest && event.name == .preToolUse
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
        steps[target] = FeedStep(summary: old.summary, kind: old.kind, files: old.files + files, added: counts?.added ?? old.added, removed: counts?.removed ?? old.removed, at: old.at)
    }
}
