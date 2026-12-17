import Foundation
import Synchronization

/// Makes a chat's title one line of plain text. Titles are display-only: never logged or stored.
nonisolated enum SessionTitleText {
    /// Control characters and line or paragraph separators (every newline among them) become spaces; format
    /// characters (bidi overrides and isolates, direction marks, soft hyphens, zero-width spaces) are dropped, except
    /// the joiner inside an emoji, which neither breaks a line nor reorders text. Runs of spaces become one.
    static func clean(_ title: String?) -> String? {
        guard let title else { return nil }
        var scalars = String.UnicodeScalarView()
        for scalar in title.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: scalars.append(" ")
            case .format where scalar != "\u{200D}": continue
            default: scalars.append(scalar)
            }
        }
        let spaced = String(scalars)
        let words = spaced.split(separator: " ", omittingEmptySubsequences: true)
        let result = words.joined(separator: " ")
        return result.isEmpty ? nil : result
    }
}

/// A Claude Code chat's title, read from its transcript with bounded reads (`TranscriptPeek.title`).
nonisolated enum ClaudeSessionTitle {
    static func read(sessionID: String, projectsDirectory: URL) -> String? {
        TranscriptLocator.claudeTranscript(sessionID: sessionID, projectsDirectory: projectsDirectory).flatMap(read(transcript:))
    }

    static func read(transcript: URL) -> String? {
        SessionTitleText.clean(TranscriptPeek.title(transcript))
    }
}

/// Reads the titles of Claude Code chats for `SessionTitles`, off the main actor. A session's account label opens its
/// account's folder only when it names a known instance (spec §5: never the label as a path), and each transcript's
/// place is kept once found and looked for again only when its file is gone, so the projects folders are not listed
/// on every read.
nonisolated final class ClaudeSessionTitleReader: Sendable {
    private struct State {
        var instances: Set<String> = []
        /// Each chat's transcript and the `projects` folder it was found in.
        var transcripts: [String: (projects: URL, file: URL)] = [:]
    }

    private let home: URL
    private let locate: @Sendable (_ sessionID: String, _ projectsDirectory: URL) -> URL?
    private let state = Mutex(State())

    init(
        home: URL,
        locate: @escaping @Sendable (_ sessionID: String, _ projectsDirectory: URL) -> URL? = {
            TranscriptLocator.claudeTranscript(sessionID: $0, projectsDirectory: $1)
        }
    ) {
        self.home = home
        self.locate = locate
    }

    /// The extra instances Workdeck knows; a session of any other account label is not read.
    func setInstances(_ names: some Sequence<String>) {
        let names = Set(names)
        state.withLock { $0.instances = names }
    }

    /// Forgets the transcripts of chats not in `ids`.
    func keep(_ ids: Set<String>) {
        state.withLock { $0.transcripts = $0.transcripts.filter { ids.contains($0.key) } }
    }

    func title(of session: ClaudeSession) -> String? {
        transcript(of: session).flatMap(ClaudeSessionTitle.read(transcript:))
    }

    /// The main account's `projects` folder, or a known instance's.
    func projectsDirectory(of session: ClaudeSession) -> URL? {
        if let name = session.instance, !state.withLock({ $0.instances.contains(name) }) {
            return nil
        }
        return TranscriptInterruptReader.projectsDirectory(ofInstance: session.instance, home: home)
    }

    private func transcript(of session: ClaudeSession) -> URL? {
        guard let projects = projectsDirectory(of: session) else { return nil }
        if let known = state.withLock({ $0.transcripts[session.id] }), known.projects == projects,
           FileManager.default.fileExists(atPath: known.file.path) {
            return known.file
        }
        let found = locate(session.id, projects)
        state.withLock { $0.transcripts[session.id] = found.map { (projects, $0) } }
        return found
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
