import Foundation

/// What the interactive view shows, read from the app's files and the stores; the loop replaces it as they change.
nonisolated struct InteractiveData: Equatable, Sendable {
    /// The Mac's name, in the box's title.
    var macName: String
    /// The home folder the accounts' folders are in (`CLIEnvironment.home`), for the texts that show them with `~`.
    var home: URL
    /// Main first; an account's color is its place here (spec §8).
    var instances: [ClaudeInstance]
    /// The names of the accounts that are off (`ClaudeInstanceStore.isOn`): they stay in `instances`, so colors keep their
    /// places, but pickers, Default Accounts and chats leave them out.
    var off: Set<String> = []
    /// Every instance's chats, newest first, as `ChatIndex.scan` returns them.
    var chats: [ChatSummary] = []
    /// Both agents' live sessions in the notch's order.
    var sessions: [ClaudeSession] = []
    /// Live sessions that wait for their first prompt, a resumed chat among them: not listed, but their chats are open.
    var blankSessions: [ClaudeSession] = []
    /// One block per account that is on, then Codex's (`CLILimits.blocks`).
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
    /// The sessions in Workdeck's tmux with their panes' processes (`TmuxSessions.panes`); empty when tmux is missing
    /// or no server runs.
    var tmuxSessions: [TmuxSession] = []
    /// Each live session's process → its parent (`CLIEnvironment.parentPID`), read with the sessions, for `tmuxName`.
    var parentPIDs: [Int32: Int32] = [:]
    /// What the app said about Closed-Lid Mode; `nil` until `/lid` has asked.
    var lid: LidView?
    /// What the app said about its settings and accounts; `nil` while `/settings` asks.
    var settings: SettingsLoad?
    /// What the app said about other Macs; `nil` until `/macs` has asked, and once it closed.
    var macs: MacsLoad?
    /// `CLIEnvironment.userName`.
    var userName = ""
    /// Whether the view runs over SSH (`CLIEnvironment.isSSH`).
    var isSSH = false
    /// The update the app remembers while it is newer than this command's app (settings spec §5.6).
    var availableUpdate: AvailableUpdate?

    /// The session that has the chat open, one without a prompt yet included.
    func openSession(ofChat id: String) -> ClaudeSession? {
        (sessions + blankSessions).first { $0.id == id }
    }

    /// The name of the session of Workdeck's tmux that `session` runs in, where ⏎ attaches; `nil` outside it. By
    /// process (`WorkdeckTmux.sessionName(runningProcess:parent:in:)`): after `/clear` the chat's ID is new, the tmux
    /// session's name is not.
    func tmuxName(for session: ClaudeSession) -> String? {
        WorkdeckTmux.sessionName(runningProcess: session.pid, parent: { parentPIDs[$0] }, in: tmuxSessions)
    }

    /// What ending the chat would do; `nil` when it does not run in Workdeck's tmux.
    func end(ofChat id: String) -> ChatEnd? {
        ChatEnd.of(id, live: sessions + blankSessions, panes: tmuxSessions, parentPID: { parentPIDs[$0] })
    }

    /// The accounts that are on, in the list's order.
    var enabledInstances: [ClaudeInstance] {
        instances.filter { !off.contains($0.name) }
    }

    /// The names of the accounts of `store` that are off.
    @MainActor static func off(in store: ClaudeInstanceStore) -> Set<String> {
        store.offNames
    }

    /// The project's Default Account while it names an account that is on (one that is off counts as unset, so the first
    /// account on is used); the view, `resume` and `new` all ask here.
    func defaultAccount(forProject directoryName: String) -> String? {
        ChatDefaultAccounts.instance(forProject: directoryName, in: defaultAccounts, instances: enabledInstances)?.name
    }
}
