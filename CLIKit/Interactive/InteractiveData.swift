import Foundation

/// What the interactive view shows, read from the app's files and the stores; the loop replaces it as they change.
nonisolated struct InteractiveData: Equatable, Sendable {
    /// The Mac's name, in the box's title.
    var macName: String
    /// Main first; an account's color is its place here (spec §8).
    var instances: [ClaudeInstance]
    /// Every instance's chats, newest first, as `ChatIndex.scan` returns them.
    var chats: [ChatSummary] = []
    /// Both agents' live sessions in the notch's order.
    var sessions: [ClaudeSession] = []
    /// One block per instance, then Codex's (`CLILimits.blocks`).
    var limits: [CLILimitsBlock] = []
    /// Project directory name → instance name (`ChatDefaultAccounts`), read only.
    var defaultAccounts: [String: String] = [:]
    /// The warning and critical percentages (`LimitsThresholds.read`).
    var thresholds: [Int] = [80, 95]
}
