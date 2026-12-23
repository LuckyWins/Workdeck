import Foundation

/// A chat of another Mac, or its tmux session, by one text: "<mac>/<name>" (other Macs spec §6). Two Macs with one home folder's
/// copies may both have a chat of the same ID, and they stay two.
nonisolated enum MacChatID {
    /// `nil` when `name` is no safe name. A safe one has no slash, so every lookup on this Mac refuses what this gives.
    static func make(_ mac: MacID, _ name: String) -> String? {
        TranscriptLocator.isSafe(name) ? "\(mac.text)/\(name)" : nil
    }

    /// `nil` for one of this Mac's.
    static func split(_ id: String) -> (mac: MacID, name: String)? {
        let parts = id.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, let mac = MacID(parts[0]), TranscriptLocator.isSafe(parts[1]) else { return nil }
        return (mac, parts[1])
    }
}
