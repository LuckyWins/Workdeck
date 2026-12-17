import Foundation
import Synchronization

/// Makes a chat's title one line of plain text. Titles are display-only: never logged or stored.
nonisolated enum SessionTitleText {
    static func clean(_ title: String?) -> String? {
        guard let title else { return nil }
        let spaced = String(String.UnicodeScalarView(title.unicodeScalars.map {
            $0.properties.generalCategory == .control ? " " : $0
        }))
        let words = spaced.split(separator: " ", omittingEmptySubsequences: true)
        let result = words.joined(separator: " ")
        return result.isEmpty ? nil : result
    }
}

/// A Claude Code chat's title, read from its transcript with bounded reads (`TranscriptPeek.title`).
nonisolated enum ClaudeSessionTitle {
    static func read(sessionID: String, projectsDirectory: URL) -> String? {
        guard let url = TranscriptLocator.claudeTranscript(sessionID: sessionID, projectsDirectory: projectsDirectory) else { return nil }
        return SessionTitleText.clean(TranscriptPeek.title(url))
    }
}

/// Codex's thread names, from `session_index.jsonl`: only `id` and `thread_name` are read, and the file again only
/// when its modification date changes.
nonisolated final class CodexThreadNames: Sendable {
    private struct State {
        var modified: Date?
        var names: [String: String] = [:]
    }

    private let indexFile: URL
    private let readFile: @Sendable (URL) -> Data?
    private let state = Mutex(State())

    init(indexFile: URL, readFile: @escaping @Sendable (URL) -> Data? = { try? Data(contentsOf: $0) }) {
        self.indexFile = indexFile
        self.readFile = readFile
    }

    static let standardIndex: @Sendable (URL) -> URL = { home in
        home.appending(path: ".codex/session_index.jsonl")
    }

    func name(of sessionID: String) -> String? {
        let modified = (try? FileManager.default.attributesOfItem(atPath: indexFile.path))?[.modificationDate] as? Date
        return state.withLock { state in
            if modified != state.modified {
                if modified == nil {
                    state = State()
                } else if let data = readFile(indexFile) {
                    // A failed read keeps the names and the old date, so the next lookup tries again.
                    state = State(modified: modified, names: Self.names(in: data))
                }
            }
            return state.names[sessionID]
        }
    }

    private static func names(in data: Data) -> [String: String] {
        var names: [String: String] = [:]
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let id = object["id"] as? String else { continue }
            if let name = SessionTitleText.clean(object["thread_name"] as? String) {
                names[id] = name
            } else {
                names[id] = nil
            }
        }
        return names
    }
}
