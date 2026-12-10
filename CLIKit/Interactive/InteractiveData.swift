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
    /// `false` until the first scan of the transcripts is done: the lists say they are reading, not that there is
    /// nothing.
    var chatsScanned = true
    /// The tmux binary (`CLIEnvironment.tmux`); `nil` when tmux is not installed.
    var tmux: URL?
    /// The names (chat IDs) of the sessions in Workdeck's tmux (`TmuxRunner.sessions`); empty when tmux is missing or
    /// no server runs.
    var tmuxSessions: Set<String> = []
    /// What the app said about Closed-Lid Mode; `nil` until `/lid` has asked.
    var lid: LidView?
    /// Whether the view runs over SSH (`CLIEnvironment.isSSH`).
    var isSSH = false

    /// Whether `session` runs in Workdeck's tmux, where ⏎ attaches to it.
    func isInWorkdecksTmux(_ session: ClaudeSession) -> Bool {
        tmuxSessions.contains(session.id)
    }

    /// The project's Default Account while it names an instance; the view, `resume` and `new` all ask here.
    func defaultAccount(forProject directoryName: String) -> String? {
        ChatDefaultAccounts.instance(forProject: directoryName, in: defaultAccounts, instances: instances)?.name
    }
}
