import Foundation

/// Finds the call a chat waits on in its transcript by the tool call's ID, for display. Only the matching line is
/// decoded; nothing is kept, and a line that does not decode is skipped.
nonisolated enum PendingCallReader {
    /// The `assistant` line whose `tool_use` block has this ID.
    static func claudeCall(in transcript: URL, id: String, maxBytes: Int = 8 << 20) -> PendingCall? {
        var found: PendingCall?
        TranscriptTail.scan(transcript, maxBytes: maxBytes) { line in
            guard mentions(line, key: "id", value: id),
                  let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  root["type"] as? String == "assistant",
                  let message = root["message"] as? [String: Any],
                  let blocks = message["content"] as? [[String: Any]],
                  let block = blocks.first(where: { $0["type"] as? String == "tool_use" && $0["id"] as? String == id })
            else { return true }
            found = call(tool: block["name"] as? String ?? "", input: block["input"] as? [String: Any] ?? [:])
            return false
        }
        return found
    }

    /// A `function_call` or `local_shell_call` with this `call_id`: the shell command it runs.
    static func codexCall(in file: URL, id: String, maxBytes: Int = 8 << 20) -> PendingCall? {
        var found: PendingCall?
        TranscriptTail.scan(file, maxBytes: maxBytes) { line in
            guard mentions(line, key: "call_id", value: id),
                  let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  root["type"] as? String == "response_item",
                  let payload = root["payload"] as? [String: Any],
                  payload["call_id"] as? String == id
            else { return true }
            switch payload["type"] as? String {
            case "function_call":
                guard let text = payload["arguments"] as? String,
                      let arguments = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
                else { return true }
                found = (arguments["cmd"] as? String).flatMap(command) ?? shellText(arguments["command"])
            case "local_shell_call":
                found = shellText((payload["action"] as? [String: Any])?["command"])
            default:
                return true
            }
            return false
        }
        return found
    }

    /// What a call shows: an `AskUserQuestion`'s questions or a `Bash` command; any other tool gives nothing.
    static func call(tool: String, input: [String: Any]) -> PendingCall? {
        switch tool {
        case "AskUserQuestion":
            let questions = (input["questions"] as? [[String: Any]] ?? []).compactMap { entry -> AskedQuestion? in
                guard let question = entry["question"] as? String, !question.isEmpty else { return nil }
                let options = (entry["options"] as? [[String: Any]] ?? []).compactMap { option -> AskedOption? in
                    guard let label = option["label"] as? String, !label.isEmpty else { return nil }
                    return AskedOption(label: label, detail: (option["description"] as? String).flatMap { $0.isEmpty ? nil : $0 })
                }
                return AskedQuestion(header: (entry["header"] as? String).flatMap { $0.isEmpty ? nil : $0 }, question: question,
                                     options: options, allowsSeveral: entry["multiSelect"] as? Bool == true)
            }
            return questions.isEmpty ? nil : .questions(questions)
        case "Bash":
            return (input["command"] as? String).flatMap(command)
        default:
            return nil
        }
    }

    private static func command(_ text: String) -> PendingCall? {
        text.isEmpty ? nil : .command(text)
    }

    /// A command given as a string, or as an argument array: `[shell, "-lc", script]` shows the script, any other
    /// array its words joined by spaces.
    private static func shellText(_ value: Any?) -> PendingCall? {
        if let text = value as? String { return command(text) }
        guard let words = value as? [String], !words.isEmpty else { return nil }
        if words.count == 3, words[1] == "-lc" { return command(words[2]) }
        return command(words.joined(separator: " "))
    }

    /// A raw-byte check before any decoding: the line holds `"<key>":"<value>"`. Quotes inside string values are
    /// escaped, so text cannot match it by accident, and it never drops a line that has the key.
    private static func mentions(_ line: Data, key: String, value: String) -> Bool {
        line.range(of: Data(#""\#(key)":"\#(value)""#.utf8)) != nil || line.range(of: Data(#""\#(key)": "\#(value)""#.utf8)) != nil
    }
}
