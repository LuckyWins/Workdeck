import Foundation
import Observation

/// How many chats Control Room lists, and of how many repositories.
nonisolated struct FoundChats: Equatable, Sendable {
    var chats: Int
    var repositories: Int
}

/// What first run's card reads and changes: the app's own, or a test's.
@MainActor
struct WelcomeSources {
    let controlRoom: ControlRoomController
    let settings: ClaudeCodeSettings
    let sessions: ClaudeSessionsController
    let tmux: any WorkdeckTmuxing
}

/// First run's card (dialogs spec §6): what it says about this Mac, always as it is now, and the two things it offers. It
/// keeps nothing of its own but whether someone has seen it.
@MainActor @Observable
final class WelcomeModel {
    @ObservationIgnored private let sources: WelcomeSources
    /// Told once, as the card is first seen.
    @ObservationIgnored private var onSeen: (() -> Void)?

    init(sources: WelcomeSources, onSeen: @escaping () -> Void) {
        self.sources = sources
        self.onSeen = onSeen
    }

    /// The list's live and ended chats, a worktree's under its repository; `nil` while the kept days are still read.
    var found: FoundChats? {
        let room = sources.controlRoom
        guard !room.isLoading else { return nil }
        let chats = room.live + room.ended
        return FoundChats(chats: chats.count, repositories: Set(chats.map(\.chat.project)).count)
    }

    /// The setting is on and has a tmux to work with.
    var runsInTmux: Bool {
        sources.settings.runsTerminalChatsInTmux && isTmuxAvailable
    }

    var canTurnOnTmux: Bool {
        !runsInTmux && TmuxSettingText.isEnabled(tmuxAvailable: isTmuxAvailable)
    }

    /// What it is for, or how to install tmux.
    var tmuxNote: String {
        isTmuxAvailable ? ControlRoomText.welcomeTmuxNote : TmuxSettingText.caption(tmuxAvailable: false)
    }

    private var isTmuxAvailable: Bool {
        sources.tmux.isAvailable
    }

    /// Run Terminal chats in tmux, as its switch in Settings turns it on.
    func turnOnTmux() {
        guard canTurnOnTmux else { return }
        sources.settings.runsTerminalChatsInTmux = true
    }

    /// Claude Code's session hooks are not connected.
    var needsHooks: Bool {
        !sources.sessions.isHooksConnected
    }

    /// Settings' own Connect…: it shows there what would change in `settings.json`, or why it cannot be read, and writes once
    /// that is confirmed.
    func reviewHooks() {
        sources.sessions.reviewHooksInSettings()
    }

    /// The card is on screen, or was answered.
    func seen() {
        onSeen?()
        onSeen = nil
    }
}
