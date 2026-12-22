import Foundation

/// What `workdeck-hook` reads from a payload besides the event. `transcriptPath` only locates a Claude Code agent's
/// description and is never stored; `model` names a new Codex agent's model (Claude's comes from the agent's
/// `meta.json`).
nonisolated struct HookPayload: Equatable, Sendable {
    var event: HookEvent
    var transcriptPath: String?
    var model: String?
}

/// Copies an allowlist of fields from Claude Code's and Codex's hook JSON. Everything else, including prompts, answers,
/// and tool input and output, is never stored: from tool input only the action summary (a Bash call's description or
/// a short target), an edit's file name and a Codex spawn's task name, from an applied edit or Codex patch only its
/// line counts and file names. Codex's tools are recognized by their names, which Claude Code never uses.
nonisolated enum HookPayloadFilter {
    static let maxFieldLength = 100
    static let maxActionLength = 30
    /// A Bash call's description as the step's name (polish batch spec §2); the notch cuts it to its width.
    static let maxDescriptionLength = 60
    static let maxEditedFiles = 20
    /// Codex's own tools, named as a person would.
    static let codexToolNames = ["webrun": "Web", "clockcurr_time": "Clock"]

    /// The tool and a short target (spec §10.1), or a Bash call's description as Claude Code's CLI shows it (polish
    /// batch spec §2); the rest of the tool input is never read.
    static func action(toolName: String, input: [String: Any]?) -> String {
        if toolName == "Bash", let description = firstLine(input?["description"]) {
            return truncated(maskingSecrets(description, isProse: true), limit: maxDescriptionLength)
        }
        // Codex's agent tools: a launch reads like Claude's ("Agent …"), so the ticker hides it behind the agent card.
        if toolName == "collaborationspawn_agent" {
            return truncated(firstLine(input?["task_name"]).map { "Agent " + $0 } ?? "Agent")
        }
        if toolName == "collaborationwait_agent" {
            return "Waiting for agent"
        }
        if toolName == "apply_patch" {
            return truncated(CodexPatchText.parse(input?["command"] as? String ?? "")?.action ?? toolName)
        }
        if let name = codexToolNames[toolName] {
            return name
        }
        if toolName.hasPrefix("mcp__") {
            let server = toolName.components(separatedBy: "__").dropFirst().first ?? ""
            return truncated(server.isEmpty ? "mcp" : "mcp:\(server)")
        }
        let target: String? = switch toolName {
        case "Read", "Edit", "MultiEdit", "Write": fileName(input?["file_path"])
        case "NotebookEdit": fileName(input?["notebook_path"])
        case "Bash": firstLine(input?["command"]).map { maskingSecrets($0) }
        case "WebFetch": (input?["url"] as? String).flatMap { URL(string: $0)?.host() }
        case "WebSearch": firstLine(input?["query"])
        case "Grep", "Glob": firstLine(input?["pattern"])
        case "Agent", "Task": firstLine(input?["subagent_type"])
        default: nil
        }
        return truncated([toolName, target].compactMap { $0 }.joined(separator: " "))
    }

    static let editTools: Set<String> = ["Edit", "MultiEdit", "Write"]

    /// Whether a tool's `PostToolUse` can carry line counts: Claude's edit tools and Codex's `apply_patch`.
    static func yieldsLineCounts(toolName: String) -> Bool {
        editTools.contains(toolName) || toolName == "apply_patch"
    }

    /// Lines an applied edit added and removed, from Claude Code's `tool_response` (spec §2.1): the `+` and `-` lines
    /// of its patch, or every line of a file `Write` created. The text is only counted, never kept.
    static func lineCounts(toolName: String, response: [String: Any]?) -> LineCounts? {
        guard editTools.contains(toolName), let response else { return nil }
        if let patch = response["structuredPatch"] as? [[String: Any]], !patch.isEmpty {
            var counts = LineCounts(added: 0, removed: 0)
            for hunk in patch {
                guard let lines = hunk["lines"] as? [String] else { return nil }
                for line in lines {
                    if line.hasPrefix("+") {
                        counts.added += 1
                    } else if line.hasPrefix("-") {
                        counts.removed += 1
                    }
                }
            }
            return counts
        }
        if toolName == "Write", response["type"] as? String == "create", let content = response["content"] as? String {
            return LineCounts(added: lineCount(content), removed: 0)
        }
        return nil
    }

    /// "a\nb\n" and "a\nb" are two lines, "" none. Bytes, not characters: "\r\n" is one character.
    static func lineCount(_ text: String) -> Int {
        let newline = UInt8(ascii: "\n")
        let breaks = text.utf8.reduce(0) { $0 + ($1 == newline ? 1 : 0) }
        guard let last = text.utf8.last else { return 0 }
        return last == newline ? breaks : breaks + 1
    }

    /// Tool call IDs such as `toolu_01AbC…`.
    static func isSafeToolUseID(_ value: String) -> Bool {
        (1...64).contains(value.count) && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private static func fileName(_ value: Any?) -> String? {
        guard let path = value as? String else { return nil }
        let name = URL(filePath: path).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// The first line with runs of whitespace collapsed.
    private static func firstLine(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let line = string.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let collapsed = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    /// Hides values that look like secrets in a shell command: `NAME=value`, `-pPASSWORD`, `Bearer TOKEN`. In prose (a
    /// Bash call's description) "basic" and "token" are ordinary words, so only a credential-like word after them (at
    /// least 12 characters with a digit) is hidden.
    static func maskingSecrets(_ command: String, isProse: Bool = false) -> String {
        let rules: [(pattern: String, template: String)] = [
            (#"\b([A-Za-z_][A-Za-z0-9_]*)=("[^"]*"|'[^']*'|[^\s'"]+)"#, "$1=…"),
            (#"(^|\s)-p[^\s'"]+"#, "$1-p…"),
            isProse
                ? (#"(?i)\b(bearer)\s+[^\s'"]+|\b(basic|token)\s+(?=[^\s'"]*[0-9])[^\s'"]{12,}"#, "$1$2 …")
                : (#"(?i)\b(bearer|basic|token)\s+[^\s'"]+"#, "$1 …"),
        ]
        var result = command
        for rule in rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { continue }
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: rule.template)
        }
        return result
    }

    private static func truncated(_ text: String, limit: Int = maxActionLength) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }

    static func parse(_ data: Data, environment: [String: String], now: Date) -> HookPayload? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = (root["hook_event_name"] as? String).flatMap(HookEventName.init(rawValue:)),
              let sessionID = root["session_id"] as? String,
              isSafeIdentifier(sessionID)
        else { return nil }
        let agentID = root["agent_id"] as? String
        if let agentID, !isSafeIdentifier(agentID) {
            return nil
        }
        var event = HookEvent(
            time: now,
            name: name,
            sessionID: sessionID,
            cwd: root["cwd"] as? String,
            projectDir: environment["CLAUDE_PROJECT_DIR"].flatMap { $0.isEmpty ? nil : $0 },
            pid: environment["CLAUDE_PID"].flatMap { Int32($0) },
            entrypoint: short(environment["CLAUDE_CODE_ENTRYPOINT"]),
            hostBundleID: short(environment["__CFBundleIdentifier"]),
            termProgram: short(environment["TERM_PROGRAM"]),
            source: short(root["source"]),
            reason: short(root["reason"]),
            notificationType: short(root["notification_type"]),
            agentID: agentID,
            agentType: short(root["agent_type"])
        )
        if name == .preToolUse, let tool = root["tool_name"] as? String {
            event.tool = String(tool.prefix(maxFieldLength))
            event.action = action(toolName: String(tool.prefix(maxFieldLength)), input: root["tool_input"] as? [String: Any])
        }
        if name == .preToolUse || name == .postToolUse, let id = root["tool_use_id"] as? String, isSafeToolUseID(id) {
            event.toolUseID = id
        }
        if name == .postToolUse, let tool = root["tool_name"] as? String,
           let counts = lineCounts(toolName: tool, response: root["tool_response"] as? [String: Any]) {
            event.linesAdded = counts.added
            event.linesRemoved = counts.removed
            event.editedFile = fileName((root["tool_input"] as? [String: Any])?["file_path"]).map { String($0.prefix(maxFieldLength)) }
        }
        // Codex's patches: counts and file names once applied; the text is never kept (Codex sessions spec §4).
        if name == .postToolUse, root["tool_name"] as? String == "apply_patch",
           let response = root["tool_response"] as? String,
           response.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isNewline).first == "Exit code: 0",
           let patch = CodexPatchText.parse((root["tool_input"] as? [String: Any])?["command"] as? String ?? "") {
            event.linesAdded = patch.added
            event.linesRemoved = patch.removed
            event.editedFiles = patch.files.prefix(maxEditedFiles).map { String($0.name.prefix(maxFieldLength)) }
        }
        // A spawn names the agent that starts next only once it started one: its response then holds the task's name.
        if name == .postToolUse, root["tool_name"] as? String == "collaborationspawn_agent",
           let response = (root["tool_response"] as? String).flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }),
           response["task_name"] is String,
           let task = firstLine((root["tool_input"] as? [String: Any])?["task_name"]) {
            event.agentTaskName = String(task.prefix(maxFieldLength))
        }
        // Of what a failed turn says, only that a plan limit cut it short: `error_details` and the last message are text.
        if name == .stopFailure, root["error"] as? String == HookEvent.rateLimit {
            event.errorKind = HookEvent.rateLimit
        }
        if name == .stop, agentID == nil, let tasks = root["background_tasks"] as? [[String: Any]] {
            event.backgroundAgentIDs = tasks
                .filter { $0["type"] as? String == "subagent" }
                .compactMap { $0["id"] as? String }
                .filter(isSafeIdentifier)
        }
        return HookPayload(event: event, transcriptPath: root["transcript_path"] as? String, model: short(root["model"]))
    }

    /// Session and agent IDs become file names, so only ASCII letters, digits and hyphens are accepted.
    static func isSafeIdentifier(_ value: String) -> Bool {
        (1...64).contains(value.count) && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    private static func short(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return String(string.prefix(maxFieldLength))
    }
}
