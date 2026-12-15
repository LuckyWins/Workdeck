import Foundation

/// Reads what the user typed at the start of each turn from the transcript, for display. A line is decoded only when a
/// raw-byte check says it may be a prompt; nothing is kept, and a line that does not decode is skipped.
nonisolated enum PromptReader {
    /// How long before a turn's start its prompt may be stamped: Claude Code writes it 15 to 30 ms before the hook.
    static let earlyGrace: TimeInterval = 10

    /// For each turn start, the user line stamped nearest to it, within `earlyGrace` before and
    /// `AgentWordsReader.lateGrace` after. A line serves one start only; the nearer start wins it.
    static func claudePrompts(in transcript: URL, starts: [Date], maxBytes: Int = 8 << 20) -> [Date: AgentWords] {
        prompts(in: transcript, starts: starts, maxBytes: maxBytes) { line, formatters in
            guard mightBeClaudePrompt(line),
                  let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let time = (root["timestamp"] as? String).flatMap(formatters.date)
            else { return nil }
            // A user line that is not a prompt still stamps the time, so the scan can tell it is past the window.
            return (time, claudePromptText(root))
        }
    }

    /// The same for a Codex rollout: the `user_message` events.
    static func codexPrompts(in file: URL, starts: [Date], maxBytes: Int = 8 << 20) -> [Date: AgentWords] {
        prompts(in: file, starts: starts, maxBytes: maxBytes) { line, formatters in
            guard line.range(of: Data(#""user_message""#.utf8)) != nil,
                  let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  root["type"] as? String == "event_msg",
                  let payload = root["payload"] as? [String: Any],
                  payload["type"] as? String == "user_message",
                  let time = (root["timestamp"] as? String).flatMap(formatters.date)
            else { return nil }
            var parts: [String] = []
            if let message = payload["message"] as? String, !message.isEmpty { parts.append(message) }
            parts += (payload["images"] as? [Any] ?? []).map { _ in "[image]" }
            return (time, parts.isEmpty ? nil : parts.joined(separator: "\n\n"))
        }
    }

    /// The text a Claude Code user line shows as the prompt; `nil` when it is not one.
    static func claudePromptText(_ line: [String: Any]) -> String? {
        guard line["type"] as? String == "user", line["isMeta"] as? Bool != true,
              line["isCompactSummary"] as? Bool != true, line["isVisibleInTranscriptOnly"] as? Bool != true,
              let message = line["message"] as? [String: Any]
        else { return nil }
        if let text = message["content"] as? String { return promptString(text) }
        guard let blocks = message["content"] as? [[String: Any]] else { return nil }
        var parts: [String] = []
        for block in blocks {
            switch block["type"] as? String {
            case "tool_result": return nil
            case "text": if let text = block["text"] as? String, !text.isEmpty { parts.append(text) }
            case "image": parts.append("[image]")
            default: break
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    private static func promptString(_ text: String) -> String? {
        if text.hasPrefix("<command-name>") {
            guard let name = tag("command-name", in: text), !name.isEmpty else { return nil }
            let args = tag("command-args", in: text) ?? ""
            return args.isEmpty ? name : "\(name) \(args)"
        }
        let notPrompts = ["<local-command-stdout>", "<local-command-stderr>", "<bash-stdout>", "<bash-stderr>", "[Request interrupted by user"]
        if text.isEmpty || notPrompts.contains(where: { text.hasPrefix($0) }) { return nil }
        return text
    }

    private static func tag(_ name: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(name)>"), let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex)
        else { return nil }
        return text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Raw bytes: a user line that is not a tool result.
    private static func mightBeClaudePrompt(_ line: Data) -> Bool {
        let isUser = line.range(of: Data(#""type":"user""#.utf8)) != nil || line.range(of: Data(#""type": "user""#.utf8)) != nil
        let isResult = line.range(of: Data(#""type":"tool_result""#.utf8)) != nil || line.range(of: Data(#""type": "tool_result""#.utf8)) != nil
        return isUser && !isResult
    }

    private struct Candidate {
        let time: Date
        let text: String
    }

    private static func prompts(in url: URL, starts: [Date], maxBytes: Int,
                                parse: (Data, AgentWordsReader.Formatters) -> (Date, String?)?) -> [Date: AgentWords] {
        let starts = Array(Set(starts)).sorted()
        guard let earliest = starts.first else { return [:] }
        let formatters = AgentWordsReader.Formatters()
        var candidates: [Candidate] = []
        TranscriptTail.scan(url, maxBytes: maxBytes) { line in
            guard let (time, text) = parse(line, formatters) else { return true }
            if let text { candidates.append(Candidate(time: time, text: text)) }
            return time >= earliest.addingTimeInterval(-earlyGrace)
        }
        // Every start and line within reach of each other, nearest pairs first; each takes one partner.
        var pairs: [(distance: TimeInterval, start: Int, candidate: Int)] = []
        for (startIndex, start) in starts.enumerated() {
            for (index, candidate) in candidates.enumerated()
            where candidate.time >= start.addingTimeInterval(-earlyGrace) && candidate.time <= start.addingTimeInterval(AgentWordsReader.lateGrace) {
                pairs.append((abs(candidate.time.timeIntervalSince(start)), startIndex, index))
            }
        }
        pairs.sort { $0.distance < $1.distance }
        var usedStarts = Set<Int>(), usedCandidates = Set<Int>()
        var result: [Date: AgentWords] = [:]
        for pair in pairs where !usedStarts.contains(pair.start) && !usedCandidates.contains(pair.candidate) {
            usedStarts.insert(pair.start)
            usedCandidates.insert(pair.candidate)
            result[starts[pair.start]] = AgentWords(text: candidates[pair.candidate].text)
        }
        return result
    }
}
