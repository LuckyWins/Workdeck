import Foundation

/// The compact notch counter's color: the most urgent session wins.
nonisolated enum SessionsLevel: Equatable, Sendable {
    case none
    case idle
    case working
    case waiting
}

/// One line of the focused session's ticker (spec §3.2).
nonisolated struct StepRow: Equatable, Sendable, Identifiable {
    var id: String
    var action: String
    var lines: LineCounts?
    /// 0 for the current step, 1 for the one before, 2 for the oldest.
    var age: Int
}

/// The turn's edits, the last line of a session's block (spec §3.4).
nonisolated struct TurnRow: Equatable, Sendable {
    /// The session is idle: "last turn".
    var isFinished: Bool
    var fileCount: Int
    var lines: LineCounts
}

nonisolated struct AgentRow: Equatable, Sendable, Identifiable {
    var id: String
    var type: String
    var description: String?
    /// What the agent is doing now, shown instead of the description when known.
    var action: String?
    var startedAt: Date
    /// "Opus 5.5", or the alias ("Opus") until the transcript names the model.
    var model: String?
    var isBackground = false
    var steps = 0
    var actionLines: LineCounts?

    /// "Explore · Find NotchPresenter usages", or the type alone.
    var title: String {
        [type, description].compactMap { $0 }.joined(separator: " · ")
    }

    /// The first line: what the agent works on, or its type when it has no description.
    var name: String {
        description ?? type
    }

    /// A user-defined agent type, shown next to the name; built-in types only appear in the help text.
    var customType: String? {
        guard description != nil, !SessionsPresentation.builtInAgentTypes.contains(type) else { return nil }
        return type
    }

    /// The second line: what the agent is doing now.
    var detail: String {
        action ?? "starting…"
    }
}

nonisolated struct SessionRow: Equatable, Sendable, Identifiable, CustomStringConvertible, CustomReflectable {
    var id: String
    var projectName: String
    /// The extra account the session runs on, shown when several instances are connected.
    var account: String?
    var status: SessionStatus
    var since: Date
    /// What the main agent is doing now.
    var action: String?
    var agents: [AgentRow]
    var hiddenAgentCount: Int
    /// Counts of the current action, once its edit is applied.
    var actionLines: LineCounts?
    /// The first working session in display order: the one that most recently started working (spec §3.2).
    var isFocused = false
    /// The focused session's last steps, oldest first; empty for other sessions.
    var steps: [StepRow] = []
    /// `nil` when the turn has no edits.
    var turn: TurnRow?
    var agent: AgentKind = .claudeCode
    /// The chat's title, once read.
    var title: String?
    /// The other Mac it runs on.
    var mac: MacNames?

    /// The title and the Mac's name are display-only: the description and the mirror leave them out.
    var description: String { "SessionRow(\(id), \(agent.rawValue), \(status))" }

    var customMirror: Mirror {
        Mirror(self, children: [
            "id": id,
            "projectName": projectName,
            "account": account as Any,
            "status": status,
            "since": since,
            "action": action as Any,
            "agents": agents,
            "hiddenAgentCount": hiddenAgentCount,
            "actionLines": actionLines as Any,
            "isFocused": isFocused,
            "steps": steps,
            "turn": turn as Any,
            "agent": agent,
        ], displayStyle: .struct)
    }
}

/// The shown chats of one project, under one project line in the expanded notch.
/// Titles are display-only: the description and the mirror leave them out.
nonisolated struct SessionGroup: Equatable, Sendable, Identifiable, CustomStringConvertible, CustomReflectable {
    /// The project's name, on another Mac after that Mac's ID: one name on two Macs is two projects.
    var id: String
    var project: String
    var rows: [SessionRow]

    static func id(project: String, chat: String) -> String {
        MacChatID.split(chat).map { "\($0.mac.text)/\(project)" } ?? project
    }

    var description: String { "SessionGroup(\(id), \(rows.count) chats)" }

    var customMirror: Mirror {
        Mirror(self, children: ["id": id, "rows": rows.count], displayStyle: .struct)
    }
}

/// One Mac's shown chats in the expanded notch. Its names are for the screen only.
nonisolated struct SessionMacPart: Equatable, Sendable, Identifiable, CustomStringConvertible, CustomReflectable {
    /// `nil` for this Mac.
    var id: MacID?
    var mac: String?
    /// The computer's own name.
    var macFullName: String?
    var macIcon = MacIcon.display
    /// All of that Mac's chats, also those not shown.
    var count: Int
    var groups: [SessionGroup]

    /// A group per project in the order of its first chat; the chats keep their order.
    fileprivate mutating func add(_ row: SessionRow) {
        let id = SessionGroup.id(project: row.projectName, chat: row.id)
        if let index = groups.firstIndex(where: { $0.id == id }) {
            groups[index].rows.append(row)
        } else {
            groups.append(SessionGroup(id: id, project: row.projectName, rows: [row]))
        }
    }

    var description: String { "SessionMacPart(\(count) chats)" }

    var customMirror: Mirror {
        Mirror(self, children: ["count": count, "groups": groups], displayStyle: .struct)
    }
}

/// Everything the notch needs to draw the sessions part.
nonisolated struct SessionsViewState: Equatable, Sendable {
    var rows: [SessionRow] = []
    var hiddenSessionCount = 0
    var totalCount = 0
    /// Of `totalCount`, each other Mac's.
    var macCounts: [MacID: Int] = [:]
    /// Sessions that are working, compacting or waiting for you: what the compact counter shows.
    var activeCount = 0
    var waitingCount = 0
    /// Subagents running in all sessions, including ones not listed.
    var agentCount = 0
    var level = SessionsLevel.none
    var now = Date.distantPast
    /// More than one agent is on: each row's dot becomes its agent's mark (Codex spec §3.1).
    var showsAgentMarks = false

    static let none = SessionsViewState()

    /// This Mac's chats, then the other Macs' in the order of their first chat; one without chats shown has no part.
    var parts: [SessionMacPart] {
        var result: [SessionMacPart] = []
        for row in rows {
            let mac = MacChatID.split(row.id)?.mac
            let index = result.firstIndex { $0.id == mac } ?? {
                let part = SessionMacPart(
                    id: mac, mac: row.mac?.name, macFullName: row.mac?.fullName, macIcon: row.mac?.icon ?? .display,
                    count: mac.map { macCounts[$0, default: 0] } ?? totalCount - macCounts.values.reduce(0, +), groups: [])
                let place = mac == nil ? 0 : result.count
                result.insert(part, at: place)
                return place
            }()
            result[index].add(row)
        }
        return result
    }

    /// Of all Macs, in the order of `parts`.
    var groups: [SessionGroup] { parts.flatMap(\.groups) }
}

nonisolated enum SessionsPresentation {
    static let maxSessions = 3
    static let maxAgentsPerSession = 2
    /// Claude Code's own agent types say little about the task, so the description stands in for them.
    static let builtInAgentTypes: Set<String> = ["general-purpose", "Explore", "Plan", "Agent"]
    /// Codex's type for every agent it spawns; its rows show the task's name instead.
    static let codexDefaultAgentType = "default"

    /// `swift_file_inventory` → `Swift file inventory`; a name of only underscores stays as it is.
    static func readableTaskName(_ name: String) -> String {
        let spaced = name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        guard let first = spaced.first else { return name }
        return first.uppercased() + spaced.dropFirst()
    }

    /// The other Macs' chats in their order: who needs you, then the latest.
    static func ordered(_ others: [ClaudeSession]) -> [ClaudeSession] {
        others.sorted { one, two in
            let waits = (one.status == .waiting, two.status == .waiting)
            if waits.0 != waits.1 { return waits.0 }
            return (one.lastEventAt, one.id) > (two.lastEventAt, two.id)
        }
    }

    /// `sessions` arrive in display order from `ClaudeSessionStore`. The other Macs' chats follow them, up to as many again.
    static func viewState(sessions: [ClaudeSession], now: Date, showsAccounts: Bool = false, titles: [String: String] = [:], others: OtherMacsPart = .none) -> SessionsViewState {
        let shown = sessions.prefix(maxSessions) + ordered(others.sessions).prefix(maxSessions)
        let titles = others.titles.isEmpty ? titles : titles.merging(others.titles) { here, _ in here }
        let focusedID = shown.first { $0.status == .working || $0.status == .compacting }?.id
        let rows = shown.map { session in
            let mac = others.macNames(ofChat: session.id)
            let agents = session.agents.sorted { $0.startedAt < $1.startedAt }
            return SessionRow(
                id: session.id,
                projectName: session.projectName,
                account: showsAccounts || mac != nil ? session.instance : nil,
                status: session.status,
                since: session.since,
                action: session.action,
                agents: agents.prefix(maxAgentsPerSession).map { agent in
                    AgentRow(
                        id: agent.id,
                        type: session.agent == .codex && agent.type == codexDefaultAgentType ? "Agent" : agent.type,
                        description: session.agent == .codex ? agent.description.map(readableTaskName) : agent.description,
                        action: agent.action,
                        startedAt: agent.startedAt,
                        model: (agent.modelID ?? agent.model).map(ModelName.display),
                        isBackground: agent.isBackground,
                        steps: agent.steps,
                        actionLines: agent.actionLines
                    )
                },
                hiddenAgentCount: max(0, agents.count - maxAgentsPerSession),
                actionLines: session.action == nil ? nil : session.steps.last?.lines,
                isFocused: session.id == focusedID,
                steps: session.id == focusedID ? stepRows(session.steps) : [],
                turn: turnRow(session),
                agent: session.agent,
                title: titles[session.id],
                mac: mac
            )
        }
        let sessions = sessions + others.sessions
        return SessionsViewState(
            rows: Array(rows),
            hiddenSessionCount: sessions.count - shown.count,
            totalCount: sessions.count,
            macCounts: others.sessions.reduce(into: [:]) { counts, chat in
                if let mac = MacChatID.split(chat.id)?.mac { counts[mac, default: 0] += 1 }
            },
            activeCount: sessions.filter { $0.status != .idle }.count,
            waitingCount: sessions.filter { $0.status == .waiting }.count,
            agentCount: sessions.reduce(0) { $0 + $1.agents.count },
            level: level(of: sessions),
            now: now
        )
    }

    /// The ticker without agent launches, which the agent cards show. While the latest step launched an agent, no step
    /// is current: the agent is what runs now.
    static func stepRows(_ steps: [SessionStep]) -> [StepRow] {
        let recent = Array(steps.suffix(ClaudeSession.maxSteps))
        let shown = recent.filter { !launchesAgent($0) }
        let waitsForAgent = recent.last.map { launchesAgent($0) } ?? false
        return shown.enumerated().map { index, step in
            let age = shown.count - 1 - index + (waitsForAgent ? 1 : 0)
            return StepRow(
                id: step.toolUseID ?? "\(step.at.timeIntervalSince1970) \(step.action)",
                action: step.action,
                lines: step.lines,
                age: age
            )
        }
    }

    /// "Agent Explore", "Task": the actions `HookPayloadFilter` gives the Agent and Task tools. A command's action is
    /// Claude's description, which may begin with either word.
    static func launchesAgent(_ step: SessionStep) -> Bool {
        guard step.tool != "Bash" else { return false }
        return ["Agent", "Task"].contains { step.action == $0 || step.action.hasPrefix($0 + " ") }
    }

    static func turnRow(_ session: ClaudeSession) -> TurnRow? {
        guard session.turn.edits > 0 else { return nil }
        return TurnRow(
            isFinished: session.status == .idle,
            fileCount: session.turn.files.count,
            lines: LineCounts(added: session.turn.added, removed: session.turn.removed)
        )
    }

    private static func level(of sessions: [ClaudeSession]) -> SessionsLevel {
        if sessions.contains(where: { $0.status == .waiting }) {
            return .waiting
        }
        if sessions.contains(where: { $0.status == .working || $0.status == .compacting }) {
            return .working
        }
        return sessions.isEmpty ? .none : .idle
    }
}
