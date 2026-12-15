import Foundation

/// Reads what an agent said at the end of each turn from its transcript, for display. Only the timestamp, the line's
/// kind and its text are decoded; nothing is kept, and a line that does not decode is skipped.
nonisolated enum AgentWordsReader {
    private static let chunkBytes = 256 << 10

    // MARK: Finding the file

    static func claudeTranscript(sessionID: String, configDirectory: URL) -> URL? {
        TranscriptLocator.claudeTranscript(sessionID: sessionID, projectsDirectory: configDirectory.appending(path: "projects"))
    }

    /// The newest day folders searched; a miss walks at most the 30 newest day folders; callers cache misses.
    static let codexDayFolderLimit = 30

    /// `<sessions>/YYYY/MM/DD/rollout-<YYYY-MM-DDTHH-MM-SS>-<sessionID>.jsonl`, newest day first, at most
    /// `codexDayFolderLimit` day folders. Callers cache a miss rather than searching again at once.
    static func codexSessionFile(sessionID: String, sessionsDirectory: URL) -> URL? {
        guard TranscriptLocator.isSafe(sessionID) else { return nil }
        var visited = 0
        for year in children(of: sessionsDirectory, digits: 4) {
            for month in children(of: year, digits: 2) {
                for day in children(of: month, digits: 2) {
                    guard visited < codexDayFolderLimit else { return nil }
                    visited += 1
                    let files = (try? FileManager.default.contentsOfDirectory(at: day, includingPropertiesForKeys: nil)) ?? []
                    if let match = files.first(where: { isRollout($0.lastPathComponent, sessionID: sessionID) }) {
                        return match
                    }
                }
            }
        }
        return nil
    }

    /// `rollout-`, a 19-character timestamp shaped `YYYY-MM-DDTHH-MM-SS` (ASCII digits where digits go), a dash, and
    /// then exactly `<sessionID>.jsonl`.
    static func isRollout(_ name: String, sessionID: String) -> Bool {
        guard name.hasPrefix("rollout-") else { return false }
        let rest = Array(name.dropFirst("rollout-".count))
        guard rest.count > 20, rest[19] == "-" else { return false }
        let shape: [Character] = Array("dddd-dd-ddTdd-dd-dd")
        for (character, expected) in zip(rest[..<19], shape) {
            if expected == "d" ? !(character.isASCII && character.isNumber) : character != expected { return false }
        }
        return String(rest[20...]) == "\(sessionID).jsonl"
    }

    /// A raw-byte check before any decoding, so user lines are never parsed. It may keep a line that is not an assistant
    /// line; it never drops one that is.
    static func mightBeClaudeAssistant(_ line: Data) -> Bool {
        line.range(of: Data(#""type":"assistant""#.utf8)) != nil || line.range(of: Data(#""type": "assistant""#.utf8)) != nil
    }

    /// The line's own `type` is one the parser reads (`response_item`, `event_msg`), so a `compacted` line, whose
    /// nested history holds whole assistant messages, is not parsed; and it names the JSON keys the parser needs:
    /// quotes inside a string value are escaped, so a user's text cannot match.
    static func mightBeCodexAnswer(_ line: Data) -> Bool {
        guard let kind = topLevelType(of: line),
              kind.elementsEqual("response_item".utf8) || kind.elementsEqual("event_msg".utf8) else { return false }
        return [#""role":"assistant""#, #""role": "assistant""#, #""type":"task_complete""#, #""type": "task_complete""#]
            .contains { line.range(of: Data($0.utf8)) != nil }
    }

    /// The string value of a JSON object line's own `"type"` key, found by walking its bytes without decoding: keys
    /// nested in other objects or arrays and text inside strings do not count, whatever the order of the keys (Codex
    /// writes `timestamp`, `ordinal`, `type`, `payload`, so the walk usually ends within the first hundred bytes).
    /// `nil` when the line has no such key or its value is not a plain string.
    static func topLevelType(of line: Data) -> Data? {
        let quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\")
        var depth = 0
        var index = line.startIndex
        /// The end of the string that starts at `start` (its opening quote), or `nil` when the line cuts it.
        func stringEnd(from start: Data.Index) -> Data.Index? {
            var cursor = line.index(after: start)
            var escaped = false
            while cursor < line.endIndex {
                let byte = line[cursor]
                if escaped {
                    escaped = false
                } else if byte == backslash {
                    escaped = true
                } else if byte == quote {
                    return cursor
                }
                cursor = line.index(after: cursor)
            }
            return nil
        }
        func skipSpaces(from start: Data.Index) -> Data.Index {
            var cursor = start
            while cursor < line.endIndex, [0x20, 0x09, 0x0A, 0x0D].contains(line[cursor]) {
                cursor = line.index(after: cursor)
            }
            return cursor
        }
        while index < line.endIndex {
            switch line[index] {
            case quote:
                guard let end = stringEnd(from: index) else { return nil }
                let afterString = skipSpaces(from: line.index(after: end))
                // A key of the line's own object, followed by its value.
                if depth == 1, afterString < line.endIndex, line[afterString] == UInt8(ascii: ":"),
                   line[line.index(after: index)..<end].elementsEqual("type".utf8) {
                    let valueStart = skipSpaces(from: line.index(after: afterString))
                    guard valueStart < line.endIndex, line[valueStart] == quote, let valueEnd = stringEnd(from: valueStart) else { return nil }
                    return Data(line[line.index(after: valueStart)..<valueEnd])
                }
                index = line.index(after: end)
                continue
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
            default:
                break
            }
            index = line.index(after: index)
        }
        return nil
    }

    /// Subfolders named by exactly `digits` digits, newest (largest name) first.
    private static func children(of url: URL, digits: Int) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { child in
                let name = child.lastPathComponent
                return name.count == digits && name.allSatisfy { $0.isASCII && $0.isNumber }
                    && (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    // MARK: Reading

    /// How long after a turn's end its last line may be stamped: Codex may write its closing line after the `Stop`
    /// hook ran.
    static let lateGrace: TimeInterval = 2

    /// For each turn end, the text of the last assistant line after the previous turn end and at or before this one;
    /// a turn with none takes a line stamped up to `lateGrace` after its end and before the next one.
    static func claudeWords(in transcript: URL, turnEnds: [Date], maxBytes: Int = 8 << 20) -> [Date: AgentWords] {
        words(in: transcript, turnEnds: turnEnds, maxBytes: maxBytes, parse: claudeEntry)
    }

    /// The same for a Codex rollout: an assistant `message`, or the `last_agent_message` of a `task_complete`, which wins
    /// when the turn has one.
    static func codexWords(in file: URL, turnEnds: [Date], maxBytes: Int = 8 << 20) -> [Date: AgentWords] {
        words(in: file, turnEnds: turnEnds, maxBytes: maxBytes, parse: codexEntry)
    }

    private struct Entry {
        let time: Date
        let text: String
        let isFinal: Bool
    }

    private static func words(in url: URL, turnEnds: [Date], maxBytes: Int, parse: (Data, Formatters) -> Entry?) -> [Date: AgentWords] {
        let ends = Array(Set(turnEnds)).sorted()
        guard let earliest = ends.first, let handle = try? FileHandle(forReadingFrom: url) else { return [:] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let formatters = Formatters()
        var entries: [Entry] = []
        var carry = Data()
        var offset = size
        var read = 0
        var reachedStart = false
        while offset > 0, read < maxBytes, !reachedStart {
            let length = min(UInt64(min(chunkBytes, maxBytes - read)), offset)
            offset -= length
            read += Int(length)
            guard (try? handle.seek(toOffset: offset)) != nil, let chunk = try? handle.read(upToCount: Int(length)) else { break }
            var buffer = chunk
            buffer.append(carry)
            var lines = buffer.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            // The first piece may be cut by the chunk; keep it for the next, earlier chunk unless this is the file's start.
            if offset > 0, let head = lines.first {
                carry = Data(head)
                lines.removeFirst()
            } else {
                carry = Data()
            }
            // The last piece of the file may still be being written: a half line fails to decode and is skipped.
            for line in lines.reversed() where !line.isEmpty {
                if let entry = parse(Data(line), formatters) {
                    entries.append(entry)
                    if entry.time <= earliest { reachedStart = true }
                }
            }
        }
        // `entries` runs newest first.
        var result: [Date: AgentWords] = [:]
        for (index, end) in ends.enumerated() {
            let previous = index > 0 ? ends[index - 1] : nil
            let next = index + 1 < ends.count ? ends[index + 1] : nil
            let turn = entries.filter { entry in entry.time <= end && (previous.map { $0 < entry.time } ?? true) }
            // Only a turn with no line of its own looks past its end, and never at or past the next bound.
            let late = turn.isEmpty
                ? entries.filter { entry in
                    entry.time > end && entry.time <= end.addingTimeInterval(lateGrace) && (next.map { entry.time < $0 } ?? true)
                }
                : []
            if let pick = turn.first(where: { $0.isFinal }) ?? turn.first ?? late.first(where: { $0.isFinal }) ?? late.first {
                result[end] = AgentWords(text: pick.text)
            }
        }
        return result
    }

    private static func claudeEntry(_ line: Data, _ formatters: Formatters) -> Entry? {
        guard mightBeClaudeAssistant(line),
              let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              root["type"] as? String == "assistant",
              let time = (root["timestamp"] as? String).flatMap(formatters.date),
              let message = root["message"] as? [String: Any],
              let blocks = message["content"] as? [[String: Any]]
        else { return nil }
        let texts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.filter { !$0.isEmpty }
        guard !texts.isEmpty else { return nil }
        return Entry(time: time, text: texts.joined(separator: "\n\n"), isFinal: false)
    }

    private static func codexEntry(_ line: Data, _ formatters: Formatters) -> Entry? {
        guard mightBeCodexAnswer(line),
              let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let kind = root["type"] as? String,
              let time = (root["timestamp"] as? String).flatMap(formatters.date),
              let payload = root["payload"] as? [String: Any]
        else { return nil }
        switch (kind, payload["type"] as? String) {
        case ("event_msg", "task_complete"):
            guard let text = payload["last_agent_message"] as? String, !text.isEmpty else { return nil }
            return Entry(time: time, text: text, isFinal: true)
        case ("response_item", "message"):
            guard payload["role"] as? String == "assistant", let blocks = payload["content"] as? [[String: Any]] else { return nil }
            let texts = blocks.compactMap { block -> String? in
                guard let type = block["type"] as? String, type == "output_text" || type == "text" else { return nil }
                return block["text"] as? String
            }.filter { !$0.isEmpty }
            guard !texts.isEmpty else { return nil }
            return Entry(time: time, text: texts.joined(separator: "\n\n"), isFinal: false)
        default:
            return nil
        }
    }

    private struct Formatters {
        let fractional: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()
        let plain = ISO8601DateFormatter()

        func date(_ text: String) -> Date? {
            fractional.date(from: text) ?? plain.date(from: text)
        }
    }
}
