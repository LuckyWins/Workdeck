import Foundation

/// What a turn's start reads as: the user's prompt, or a turn the user did not start. `notYours` holds dates only.
nonisolated struct ReadPrompts: Equatable, Sendable {
    var typed: [Date: AgentWords] = [:]
    /// A line at the start with an `origin.kind` other than "human": a subagent's hand-back or a task notification.
    var notYours: Set<Date> = []
}

/// Reads what the user typed at the start of each turn from the transcript, for display. A line is decoded only when a
/// raw-byte check says it may be a prompt; nothing is kept, and a line that does not decode is skipped.
nonisolated enum PromptReader {
    /// How long before a turn's start its prompt may be stamped: Claude Code writes it 15 to 30 ms before the hook.
    static let earlyGrace: TimeInterval = 10

    /// For each turn start, the user line stamped nearest to it, within `earlyGrace` before and
    /// `AgentWordsReader.lateGrace` after. A line serves one start only; the nearer start wins it.
    static func claudePrompts(in transcript: URL, starts: [Date], maxBytes: Int = 8 << 20) -> [Date: AgentWords] {
        claudeRead(in: transcript, starts: starts, maxBytes: maxBytes).typed
    }

    /// `claudePrompts`, and the starts whose line is not the user's.
    static func claudeRead(in transcript: URL, starts: [Date], maxBytes: Int = 8 << 20) -> ReadPrompts {
        prompts(in: transcript, starts: starts, maxBytes: maxBytes) { line, formatters in
            guard mightBeClaudePrompt(line),
                  let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let time = (root["timestamp"] as? String).flatMap(formatters.date)
            else { return nil }
            // A user line that is not a prompt still stamps the time, so the scan can tell it is past the window.
            // A queued prompt is written after newer lines but stamped when it was queued: it never ends the scan.
            if root["type"] as? String == "attachment" { return (time, queuedPromptText(root), false, notYours(root)) }
            return (time, claudePromptText(root), true, notYours(root))
        }
    }

    /// The same for a Codex rollout: a `user_message` event, or a `response_item` user `message` (what the VS Code
    /// extension writes). One prompt may be in both; they stamp within a moment of each other and serve one start.
    static func codexPrompts(in file: URL, starts: [Date], maxBytes: Int = 8 << 20) -> [Date: AgentWords] {
        let read = prompts(in: file, starts: starts, maxBytes: maxBytes) { line, formatters in
            guard line.range(of: Data(#""user_message""#.utf8)) != nil || TranscriptTail.hasString(line, key: "role", value: "user"),
                  let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = root["payload"] as? [String: Any],
                  let time = (root["timestamp"] as? String).flatMap(formatters.date)
            else { return nil }
            switch (root["type"] as? String, payload["type"] as? String) {
            case ("event_msg", "user_message"):
                var parts: [String] = []
                if let message = payload["message"] as? String, !message.isEmpty { parts.append(message) }
                parts += (payload["images"] as? [Any] ?? []).map { _ in "[image]" }
                return (time, parts.isEmpty ? nil : parts.joined(separator: "\n\n"), true, false)
            case ("response_item", "message"):
                guard payload["role"] as? String == "user", let blocks = payload["content"] as? [[String: Any]] else { return nil }
                var parts: [String] = []
                for block in blocks {
                    switch block["type"] as? String {
                    case "input_text":
                        guard let text = block["text"] as? String, !text.isEmpty else { continue }
                        if parts.isEmpty, startsWithTag(text) { return (time, nil, true, false) }
                        parts.append(text)
                    case "input_image": parts.append("[image]")
                    default: break
                    }
                }
                return (time, parts.isEmpty ? nil : parts.joined(separator: "\n\n"), true, false)
            default:
                return nil
            }
        }
        return read.typed
    }

    /// `<name>` at the start: a tag name of letters, digits, `_` and `-`. Codex's context blocks start so.
    private static func startsWithTag(_ text: String) -> Bool {
        guard text.hasPrefix("<"), let close = text.firstIndex(of: ">") else { return false }
        let name = text[text.index(after: text.startIndex)..<close]
        return !name.isEmpty && name.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "_" || $0 == "-" }
    }

    /// The `origin.kind` Claude Code gives a prompt typed in its prompt box (2026-12-16 survey). Other kinds, such as
    /// `task-notification` (a background task that finished) or a peer's message, are not the user's; a slash command
    /// or an SDK prompt has no `origin` at all, so a line without one is judged by its text.
    static let typedOrigin = "human"

    /// Whether a user line, or a queued prompt's attachment, carries an `origin.kind` other than the user's own.
    static func notYours(_ line: [String: Any]) -> Bool {
        let carrier = line["type"] as? String == "attachment" ? line["attachment"] as? [String: Any] : line
        guard carrier?["type"] as? String == "queued_command" || line["type"] as? String == "user",
              let kind = (carrier?["origin"] as? [String: Any])?["kind"] as? String else { return false }
        return kind != typedOrigin
    }

    /// The text a Claude Code user line shows as the prompt; `nil` when it is not one.
    static func claudePromptText(_ line: [String: Any]) -> String? {
        guard line["type"] as? String == "user", line["isMeta"] as? Bool != true,
              line["isCompactSummary"] as? Bool != true, line["isVisibleInTranscriptOnly"] as? Bool != true,
              let message = line["message"] as? [String: Any]
        else { return nil }
        if let kind = (line["origin"] as? [String: Any])?["kind"] as? String, kind != typedOrigin { return nil }
        return promptText(content: message["content"])
    }

    /// The text of a queued prompt: a `queued_command` attachment, which Claude Code writes for a prompt sent while the
    /// agent works. Only the user's own (`origin.kind` absent or `human`) count.
    static func queuedPromptText(_ line: [String: Any]) -> String? {
        guard line["type"] as? String == "attachment", let attachment = line["attachment"] as? [String: Any],
              attachment["type"] as? String == "queued_command" else { return nil }
        if let kind = (attachment["origin"] as? [String: Any])?["kind"] as? String, kind != typedOrigin { return nil }
        return promptText(content: attachment["prompt"])
    }

    /// A prompt's content, a string or blocks, as the prompt text.
    private static func promptText(content: Any?) -> String? {
        if let text = content as? String { return promptString(text) }
        guard let blocks = content as? [[String: Any]] else { return nil }
        /// Each text, and `nil` for an image, in order.
        var parts: [String?] = []
        for block in blocks {
            switch block["type"] as? String {
            case "tool_result": return nil
            case "text":
                guard var text = block["text"] as? String else { continue }
                if !parts.contains(where: { $0 != nil }) {
                    // The editor's context comes before what the user typed: it is not part of the prompt.
                    text = withoutLeadingContext(text)
                    if !text.isEmpty, isNotPrompt(text) { return nil }
                }
                if !text.isEmpty { parts.append(text) }
            case "image": parts.append(nil)
            default: break
            }
        }
        // Claude Code names a pasted image in the text, "[Image #1]": it is not noted twice.
        let namesImages = parts.contains { $0?.contains("[Image #") == true }
        let shown = parts.compactMap { $0 ?? (namesImages ? nil : "[image]") }
        return shown.isEmpty ? nil : shown.joined(separator: "\n\n")
    }

    private static func promptString(_ text: String) -> String? {
        if text.hasPrefix("<command-name>") {
            guard let name = tag("command-name", in: text), !name.isEmpty else { return nil }
            let args = tag("command-args", in: text) ?? ""
            return args.isEmpty ? name : "\(name) \(args)"
        }
        let text = withoutLeadingContext(text)
        return text.isEmpty || isNotPrompt(text) ? nil : text
    }

    /// Lines Claude Code writes as the user's but the user did not type: command output, a bash input echo, the
    /// local-command caveat, an interrupt and a finished background task's notification.
    private static func isNotPrompt(_ text: String) -> Bool {
        let marks = ["<local-command-stdout>", "<local-command-stderr>", "<local-command-caveat>", "<bash-input>", "<bash-stdout>",
                     "<bash-stderr>", "<task-notification>", TranscriptInterrupts.marker]
        return marks.contains { text.hasPrefix($0) }
    }

    /// Context an editor or Claude Code puts before the prompt (VS Code's open file, selection and diagnostics, a
    /// system reminder).
    private static let contextTags = ["ide_opened_file", "ide_selection", "ide_diagnostics", "system-reminder"]

    /// `text` without the context elements at its start; empty when it holds nothing else.
    private static func withoutLeadingContext(_ text: String) -> String {
        var rest = Substring(text)
        while let name = contextTags.first(where: { rest.hasPrefix("<\($0)>") }) {
            guard let close = rest.range(of: "</\(name)>") else { return "" }
            rest = rest[close.upperBound...].drop { $0.isWhitespace }
        }
        return rest.startIndex == text.startIndex ? text : String(rest)
    }

    private static func tag(_ name: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(name)>"), let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex)
        else { return nil }
        return text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Raw bytes: a user line that is not a tool result, or a queued prompt.
    private static func mightBeClaudePrompt(_ line: Data) -> Bool {
        (TranscriptTail.hasString(line, key: "type", value: "user") && !TranscriptTail.hasString(line, key: "type", value: "tool_result"))
            || line.range(of: Data(#""queued_command""#.utf8)) != nil
    }

    private struct Candidate {
        let time: Date
        /// `nil` for a line that is not the user's.
        let text: String?
        var isNotYours: Bool { text == nil }
    }

    /// How near a start a line that is not the user's must be stamped: such a turn's line is written as the turn starts.
    static let notYoursReach: TimeInterval = 1

    private static func prompts(in url: URL, starts: [Date], maxBytes: Int,
                                parse: (Data, AgentWordsReader.Formatters) -> (Date, String?, endsScan: Bool, notYours: Bool)?) -> ReadPrompts {
        let starts = Array(Set(starts)).sorted()
        guard let earliest = starts.first else { return ReadPrompts() }
        let formatters = AgentWordsReader.Formatters()
        var candidates: [Candidate] = []
        TranscriptTail.scan(url, maxBytes: maxBytes) { line in
            guard let (time, text, endsScan, notYours) = parse(line, formatters) else { return true }
            if let text, !notYours { candidates.append(Candidate(time: time, text: text)) }
            if notYours { candidates.append(Candidate(time: time, text: nil)) }
            return !endsScan || time >= earliest.addingTimeInterval(-earlyGrace)
        }
        // Every start and line within reach of each other, nearest pairs first; each takes one partner.
        var pairs: [(distance: TimeInterval, start: Int, candidate: Int)] = []
        for (startIndex, start) in starts.enumerated() {
            for (index, candidate) in candidates.enumerated()
            where candidate.isNotYours
                ? abs(candidate.time.timeIntervalSince(start)) <= notYoursReach
                : candidate.time >= start.addingTimeInterval(-earlyGrace) && candidate.time <= start.addingTimeInterval(AgentWordsReader.lateGrace) {
                pairs.append((abs(candidate.time.timeIntervalSince(start)), startIndex, index))
            }
        }
        // The user's own lines first: where both reach a start, its prompt wins; then the nearest.
        pairs.sort {
            let (first, second) = (candidates[$0.candidate].isNotYours, candidates[$1.candidate].isNotYours)
            return first != second ? !first : $0.distance < $1.distance
        }
        var usedStarts = Set<Int>(), usedCandidates = Set<Int>()
        var result = ReadPrompts()
        for pair in pairs where !usedStarts.contains(pair.start) && !usedCandidates.contains(pair.candidate) {
            usedStarts.insert(pair.start)
            usedCandidates.insert(pair.candidate)
            if let text = candidates[pair.candidate].text {
                result.typed[starts[pair.start]] = AgentWords(text: text)
            } else {
                result.notYours.insert(starts[pair.start])
            }
        }
        return result
    }
}
