import Foundation

/// A Mac's live chats, as its own notch has them, and its blank ones, for the Macs that see it (other Macs spec §4). It goes over
/// whole each time, so nothing missed leaves a stale chat. Read as a stranger's: a chat that is not in order is left out, the
/// rest stay.
nonisolated struct MacState: Codable, Equatable, Sendable {
    static let maxChats = 200

    /// `maxChats` at most, each ID once.
    var chats: [MacChat]
    var hasTmux: Bool
    var hasClaudeHooks: Bool
    var hasCodexHooks: Bool

    init(chats: [MacChat], hasTmux: Bool, hasClaudeHooks: Bool, hasCodexHooks: Bool) {
        var known = Set<String>()
        self.chats = Array(chats.filter { known.insert($0.session).inserted }.prefix(Self.maxChats))
        (self.hasTmux, self.hasClaudeHooks, self.hasCodexHooks) = (hasTmux, hasClaudeHooks, hasCodexHooks)
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            chats: try values.decode([ReadChat].self, forKey: .chats).compactMap(\.chat),
            hasTmux: try values.decode(Bool.self, forKey: .hasTmux),
            hasClaudeHooks: try values.decode(Bool.self, forKey: .hasClaudeHooks),
            hasCodexHooks: try values.decode(Bool.self, forKey: .hasCodexHooks))
    }

    /// `nil` in place of an error, which would lose the other chats too.
    private struct ReadChat: Decodable {
        let chat: MacChat?

        init(from decoder: any Decoder) { chat = try? MacChat(from: decoder) }
    }

    var withoutSteps: MacState {
        var state = self
        for index in chats.indices { state.chats[index].steps = [] }
        return state
    }

    var withoutAgents: MacState {
        var state = self
        for index in chats.indices { state.chats[index].agents = [] }
        return state
    }
}

/// A state as it goes out, made once for all links. A line over `LinkLine.maxBytes` would end them, so a state that long goes
/// without its steps, and without its subagents when that is not enough.
nonisolated struct MacStateLine: Sendable, DescribedByType {
    let line: Data
    var type: String { "state" }

    init(_ state: MacState) {
        var state = state
        var line = LinkMessage.state(state).line
        for shorter in [\MacState.withoutSteps, \.withoutAgents] where line.count > LinkLine.maxBytes {
            state = state[keyPath: shorter]
            line = LinkMessage.state(state).line
        }
        self.line = line
    }
}

/// One of them. It has what a list, the notch and its alerts show, and no path, process or app of that Mac.
nonisolated struct MacChat: Codable, Equatable, Sendable {
    static let maxTitle = 200
    static let maxAgents = 100
    /// A folder's name is no longer.
    static let maxProject = 255

    struct Lines: Codable, Equatable, Sendable {
        var added: Int
        var removed: Int
    }

    struct Step: Codable, Equatable, Sendable {
        var id: String?
        var action: String
        var lines: Lines?
        var at: Date
        var tool: String?
    }

    struct Turn: Codable, Equatable, Sendable {
        var startedAt: Date
        var edits: Int
        var lines: Lines
        /// How many; their names stay there.
        var files: Int
    }

    struct Agent: Codable, Equatable, Sendable {
        var id: String
        var kind: String
        /// What it was started for.
        var task: String?
        var action: String?
        var lines: Lines?
        var startedAt: Date
        var model: String?
        var isBackground: Bool
        var steps: Int
    }

    var session: String
    var agent: AgentKind
    var title: String?
    /// In Workdeck's tmux there; `nil` when it runs elsewhere, or in a session with a name of the user's that is no safe one.
    var tmuxSession: String?
    /// Its name, as that Mac calls it.
    var project: String
    var status: SessionStatus
    var since: Date
    var instance: String?
    var isBlank: Bool
    var lastEventAt: Date
    var waitingAgentID: String?
    var action: String?
    var steps: [Step]
    var turn: Turn
    var workStartedAt: Date?
    var quietSince: Date?
    var lastStopAt: Date?
    var statusBeforeCompact: SessionStatus?
    var agents: [Agent]

    init(_ session: ClaudeSession, title: String?, tmuxSession: String?) {
        let title = session.isBlank ? nil : title
        let session = session.isBlank ? Self.bare(session) : session
        self.session = session.id
        agent = session.agent
        self.title = title.map { MacName.clean($0, limit: Self.maxTitle) }
        self.tmuxSession = tmuxSession.flatMap(WorkdeckTmux.sessionName(forChat:))
        project = session.projectName
        status = session.status
        since = session.since
        instance = session.instance
        isBlank = session.isBlank
        lastEventAt = session.lastEventAt
        waitingAgentID = session.waitingAgentID
        action = session.action
        steps = session.steps.suffix(ClaudeSession.maxSteps).map {
            Step(id: $0.toolUseID, action: $0.action, lines: $0.lines.map(Lines.init), at: $0.at, tool: $0.tool)
        }
        let turn = session.turn
        self.turn = Turn(startedAt: turn.startedAt, edits: turn.edits, lines: Lines(added: turn.added, removed: turn.removed),
                         files: turn.files.count)
        workStartedAt = session.workStartedAt
        quietSince = session.quietSince
        lastStopAt = session.lastStopAt
        statusBeforeCompact = session.statusBeforeCompact
        agents = session.agents.prefix(Self.maxAgents).map {
            Agent(id: $0.id, kind: $0.type, task: $0.description, action: $0.action, lines: $0.actionLines.map(Lines.init),
                  startedAt: $0.startedAt, model: $0.modelID ?? $0.model, isBackground: $0.isBackground, steps: $0.steps)
        }
    }

    /// A blank chat goes over for its pane's sake and as the list's "new chat": that it is there, and nothing of what it did before.
    private static func bare(_ session: ClaudeSession) -> ClaudeSession {
        var bare = ClaudeSession(id: session.id, cwd: session.cwd, status: .idle, since: session.since, lastEventAt: session.lastEventAt)
        (bare.agent, bare.instance, bare.isBlank) = (session.agent, session.instance, true)
        return bare
    }

    /// As a session of this Mac's lists. Its ID is `MacChatID.make`'s. Its `cwd` only names the project, and its `instance` an
    /// account there: a project called "tmp" gives a folder that exists here too, so nothing may be looked up by either. `nil` for
    /// an ID that is no safe name.
    func chat(on mac: MacID) -> ClaudeSession? {
        guard let id = MacChatID.make(mac, session) else { return nil }
        var chat = ClaudeSession(id: id, cwd: "/" + project, status: status, since: since, lastEventAt: lastEventAt)
        chat.agent = agent
        chat.instance = instance
        chat.isBlank = isBlank
        chat.waitingAgentID = waitingAgentID
        chat.action = action
        chat.steps = steps.map {
            SessionStep(toolUseID: $0.id, action: $0.action, lines: $0.lines.map(LineCounts.init), at: $0.at, tool: $0.tool)
        }
        // Only counted, so numbers stand in for the names.
        chat.turn = TurnEdits(startedAt: turn.startedAt, edits: turn.edits, added: turn.lines.added, removed: turn.lines.removed,
                              files: Set((0..<turn.files).map(String.init)))
        chat.workStartedAt = workStartedAt
        chat.quietSince = quietSince
        chat.lastStopAt = lastStopAt
        chat.statusBeforeCompact = statusBeforeCompact
        chat.agents = agents.map {
            RunningAgent(id: $0.id, type: $0.kind, description: $0.task, startedAt: $0.startedAt, action: $0.action, model: $0.model,
                         isBackground: $0.isBackground, steps: $0.steps, actionLines: $0.lines.map(LineCounts.init))
        }
        return chat
    }
}

// MARK: A stranger's

nonisolated extension MacChat {
    private static let maxText = HookPayloadFilter.maxFieldLength
    /// Each is a name in a set here, for each of `maxChats`.
    private static let maxFiles = 100

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func date(_ key: CodingKeys) throws -> Date? { try values.decodeIfPresent(Date.self, forKey: key).map(Self.checked) }
        session = try Self.checked(id: values.decode(String.self, forKey: .session))
        agent = try values.decode(AgentKind.self, forKey: .agent)
        title = Self.clean(try values.decodeIfPresent(String.self, forKey: .title), limit: Self.maxTitle)
        tmuxSession = try values.decodeIfPresent(String.self, forKey: .tmuxSession)
        if let tmuxSession, WorkdeckTmux.sessionName(forChat: tmuxSession) == nil { throw Self.notInOrder }
        // A name and no path: with its slash it could read as a worktree's folder.
        project = MacName.clean(try values.decode(String.self, forKey: .project), limit: Self.maxProject).replacing("/", with: "")
        status = try values.decode(SessionStatus.self, forKey: .status)
        since = try Self.checked(values.decode(Date.self, forKey: .since))
        instance = Self.clean(try values.decodeIfPresent(String.self, forKey: .instance))
        isBlank = try values.decode(Bool.self, forKey: .isBlank)
        lastEventAt = try Self.checked(values.decode(Date.self, forKey: .lastEventAt))
        waitingAgentID = try values.decodeIfPresent(String.self, forKey: .waitingAgentID).map(Self.checked(id:))
        action = Self.clean(try values.decodeIfPresent(String.self, forKey: .action))
        steps = try values.decode([Step].self, forKey: .steps).suffix(ClaudeSession.maxSteps).map(Self.checked)
        turn = try values.decode(Turn.self, forKey: .turn)
        turn = Turn(startedAt: try Self.checked(turn.startedAt), edits: Self.count(turn.edits), lines: Self.checked(turn.lines),
                    files: Self.count(turn.files, limit: Self.maxFiles))
        workStartedAt = try date(.workStartedAt)
        quietSince = try date(.quietSince)
        lastStopAt = try date(.lastStopAt)
        statusBeforeCompact = try values.decodeIfPresent(SessionStatus.self, forKey: .statusBeforeCompact)
        agents = try values.decode([Agent].self, forKey: .agents).prefix(Self.maxAgents).map(Self.checked)
    }

    private static var notInOrder: DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: "Not a chat"))
    }

    private static func checked(id: String) throws -> String {
        guard HookPayloadFilter.isSafeIdentifier(id) else { throw notInOrder }
        return id
    }

    /// Durations are counted in whole numbers, which a date far enough away, finite or not, does not fit.
    private static func checked(_ date: Date) throws -> Date {
        guard (Date.distantPast ... .distantFuture).contains(date) else { throw notInOrder }
        return date
    }

    private static func checked(_ step: Step) throws -> Step {
        Step(id: clean(step.id), action: clean(step.action) ?? "", lines: step.lines.map(checked), at: try checked(step.at), tool: clean(step.tool))
    }

    private static func checked(_ agent: Agent) throws -> Agent {
        Agent(id: try checked(id: agent.id), kind: clean(agent.kind) ?? "", task: clean(agent.task), action: clean(agent.action),
              lines: agent.lines.map(checked), startedAt: try checked(agent.startedAt), model: clean(agent.model),
              isBackground: agent.isBackground, steps: count(agent.steps))
    }

    private static func checked(_ lines: Lines) -> Lines { Lines(added: count(lines.added), removed: count(lines.removed)) }

    private static func count(_ count: Int, limit: Int = LineCounts.maxCount) -> Int { min(max(count, 0), limit) }

    /// `nil` when nothing is left to read.
    private static func clean(_ text: String?, limit: Int = maxText) -> String? {
        let text = text.map { MacName.clean($0, limit: limit) }
        return text?.allSatisfy(\.isWhitespace) == true ? nil : text
    }
}

private nonisolated extension MacChat.Lines {
    init(_ lines: LineCounts) { self.init(added: lines.added, removed: lines.removed) }
}

private nonisolated extension LineCounts {
    init(_ lines: MacChat.Lines) { self.init(added: lines.added, removed: lines.removed) }
}

nonisolated extension MacState: DescribedByType {
    var type: String { "state" }
}

nonisolated extension MacChat: DescribedByType {
    var type: String { "chat" }
}

nonisolated extension MacChat.Step: DescribedByType {
    var type: String { "step" }
}

nonisolated extension MacChat.Turn: DescribedByType {
    var type: String { "turn" }
}

nonisolated extension MacChat.Agent: DescribedByType {
    var type: String { "agent" }
}
