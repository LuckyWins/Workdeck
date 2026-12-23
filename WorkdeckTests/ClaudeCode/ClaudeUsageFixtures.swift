import Foundation
import Synchronization
@testable import Workdeck

/// A fixed point in time for deterministic tests: 2026-10-05 12:00:00 UTC.
let fixedNow = Date(timeIntervalSince1970: 1_791_201_600)

func window(_ kind: UsageWindowKind, _ percent: Double, resetsIn seconds: TimeInterval = 3600) -> UsageWindow {
    UsageWindow(kind: kind, usedPercent: percent, resetsAt: fixedNow.addingTimeInterval(seconds))
}

/// Those of this process, by their whole names: never a pattern over the folder they are in.
private nonisolated let madeDirectories = Mutex<[URL]>([])

/// Has the folder removed when the test run ends, unless it crashes.
nonisolated func removeAtExit(_ url: URL) {
    madeDirectories.withLock { made in
        if made.isEmpty { atexit { madeDirectories.withLock { $0 }.forEach { try? FileManager.default.removeItem(at: $0) } } }
        made.append(url)
    }
}

/// Gone when the test run ends.
func makeTemporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "WorkdeckTests-\(UUID().uuidString)")
    removeAtExit(url)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// How many descriptors this process has open on `url`.
func openDescriptors(on url: URL) -> Int {
    guard let path = realpath(url.path, nil) else { return 0 }
    defer { free(path) }
    return (0..<getdtablesize()).count { descriptor in
        var open = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        return fcntl(descriptor, F_GETPATH, &open) == 0 && strcmp(open, path) == 0
    }
}

/// Claude Code status line stdin with the given `rate_limits` windows.
func statusLineInput(fiveHour: (Double, TimeInterval)? = nil, sevenDay: (Double, TimeInterval)? = nil) -> Data {
    var limits: [String: Any] = [:]
    if let fiveHour {
        limits["five_hour"] = ["used_percentage": fiveHour.0, "resets_at": fiveHour.1]
    }
    if let sevenDay {
        limits["seven_day"] = ["used_percentage": sevenDay.0, "resets_at": sevenDay.1]
    }
    var root: [String: Any] = ["model": ["display_name": "Opus"], "session_id": "abc"]
    if !limits.isEmpty {
        root["rate_limits"] = limits
    }
    return try! JSONSerialization.data(withJSONObject: root)
}

/// A Claude Code `.claude.json` with an account ID and an email that must never be copied anywhere.
func writeAccountFile(_ accountID: String, to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let root: [String: Any] = ["oauthAccount": ["accountUuid": accountID, "emailAddress": "x@example.com"]]
    try! JSONSerialization.data(withJSONObject: root).write(to: url)
}
