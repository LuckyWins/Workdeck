import Foundation

/// Finds the call a chat waits on in its transcript by the tool call's ID, for display. Only the matching line is
/// decoded; nothing is kept, and a line that does not decode is skipped.
nonisolated enum PendingCallReader {
    /// The `assistant` line whose `tool_use` block has this ID.
    static func claudeCall(in transcript: URL, id: String, maxBytes: Int = 8 << 20) -> PendingCall? {
        claudeCalls(in: transcript, ids: [id], maxBytes: maxBytes)[id]
    }

    /// For each ID, the newest `assistant` line with a `tool_use` block of that ID; one scan, which stops once every
    /// ID is found. An ID whose call shows nothing (another tool) is left out. An `AskUserQuestion` answered since
    /// carries the answers its result line holds (newer, so met first).
    static func claudeCalls(in transcript: URL, ids: [String], maxBytes: Int = 8 << 20) -> [String: PendingCall] {
        var remaining = Set(ids)
        var found: [String: PendingCall] = [:]
        var results: [String: [String: Any]] = [:]
        guard !remaining.isEmpty else { return found }
        TranscriptTail.scan(transcript, maxBytes: maxBytes) { line in
            let candidates = remaining.filter { TranscriptTail.hasString(line, key: "id", value: $0) }
            if candidates.isEmpty {
                // Only a question's result holds answers. Another result is decoded only when its line holds the bytes
                // `"answers"` (a command's output may), and is then left unused: `answered` changes only questions.
                if line.range(of: Data(#""answers""#.utf8)) != nil,
                   let id = remaining.first(where: { results[$0] == nil && TranscriptTail.hasString(line, key: "tool_use_id", value: $0) }),
                   let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   root["type"] as? String == "user",
                   let result = root["toolUseResult"] as? [String: Any] {
                    results[id] = result
                }
                return true
            }
            guard let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  root["type"] as? String == "assistant",
                  let message = root["message"] as? [String: Any],
                  let blocks = message["content"] as? [[String: Any]]
            else { return true }
            for block in blocks where block["type"] as? String == "tool_use" {
                guard let id = block["id"] as? String, candidates.contains(id) else { continue }
                remaining.remove(id)
                found[id] = call(tool: block["name"] as? String ?? "", input: block["input"] as? [String: Any] ?? [:])
                    .map { answered($0, by: results[id]) }
            }
            return !remaining.isEmpty
        }
        return found
    }

    /// The questions with the answers of their result: `answers` by question text, `annotations`' notes.
    static func answered(_ call: PendingCall, by result: [String: Any]?) -> PendingCall {
        guard case let .questions(questions) = call, let answers = result?["answers"] as? [String: Any] else { return call }
        let annotations = result?["annotations"] as? [String: Any] ?? [:]
        return .questions(questions.map { question in
            var question = question
            let note = (annotations[question.question] as? [String: Any])?["notes"] as? String
            if let text = answers[question.question] as? String {
                question.answer = AskedAnswer.from(text: text, note: note, options: question.options, allowsSeveral: question.allowsSeveral)
            }
            return question
        })
    }

    /// Codex's shell tools, as a `function_call` names them; other calls (`send_message`, `spawn_agent`…) show nothing.
    static let codexShellTools: Set<String> = ["shell", "exec_command", "local_shell", "shell_command"]

    /// A shell `function_call`, a `local_shell_call` or an `exec` `custom_tool_call` with this `call_id`: the command
    /// it runs.
    static func codexCall(in file: URL, id: String, maxBytes: Int = 8 << 20) -> PendingCall? {
        codexCalls(in: file, ids: [id], maxBytes: maxBytes)[id]
    }

    /// For each ID, the command of the newest call with that `call_id`; one scan, which stops once every ID is found.
    static func codexCalls(in file: URL, ids: [String], maxBytes: Int = 8 << 20) -> [String: PendingCall] {
        var remaining = Set(ids)
        var found: [String: PendingCall] = [:]
        guard !remaining.isEmpty else { return found }
        TranscriptTail.scan(file, maxBytes: maxBytes) { line in
            guard remaining.contains(where: { TranscriptTail.hasString(line, key: "call_id", value: $0) }),
                  let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  root["type"] as? String == "response_item",
                  let payload = root["payload"] as? [String: Any],
                  let id = payload["call_id"] as? String, remaining.contains(id)
            else { return true }
            let command: PendingCall?
            switch payload["type"] as? String {
            case "function_call":
                if let name = payload["name"] as? String, codexShellTools.contains(name) {
                    guard let text = payload["arguments"] as? String,
                          let arguments = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
                    else { return true }
                    command = (arguments["cmd"] as? String).flatMap(Self.command) ?? shellText(arguments["command"])
                } else {
                    command = nil
                }
            case "local_shell_call":
                command = shellText((payload["action"] as? [String: Any])?["command"])
            case "custom_tool_call":
                // The VS Code extension's `exec` takes the command as its input; another tool's input is not one.
                command = payload["name"] as? String == "exec" ? (payload["input"] as? String).flatMap(Self.command) : nil
            default:
                return true
            }
            remaining.remove(id)
            found[id] = command
            return !remaining.isEmpty
        }
        return found
    }

    /// What a call shows: an `AskUserQuestion`'s questions, a `Bash` command, or the base name of the file an `Edit` or
    /// a `Write` changes (part 3 C21: its permission menu is matched with it); any other tool gives nothing.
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
        case "Edit", "Write":
            guard let name = (input["file_path"] as? String)?.split(separator: "/").last else { return nil }
            return .file(String(name))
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
}
