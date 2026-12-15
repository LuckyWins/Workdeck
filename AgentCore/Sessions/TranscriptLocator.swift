import Foundation

/// Finds a Claude Code session's transcript: `<projects>/<project folder>/<session ID>.jsonl`.
nonisolated enum TranscriptLocator {
    /// An ID that is one path component, so it cannot point outside the folder it is looked up in.
    static func isSafe(_ sessionID: String) -> Bool {
        !sessionID.isEmpty && sessionID.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "-" || $0 == "_") }
    }

    static func claudeTranscript(sessionID: String, projectsDirectory: URL) -> URL? {
        guard isSafe(sessionID) else { return nil }
        let folders = (try? FileManager.default.contentsOfDirectory(at: projectsDirectory, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            let candidate = folder.appending(path: "\(sessionID).jsonl")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}
