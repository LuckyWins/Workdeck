import Foundation

/// The texts and enabled state of "Run Terminal chats in tmux" (CLI spec §6.2), shared by the Settings window and
/// `/settings`.
nonisolated enum TmuxSettingText {
    static func isEnabled(tmuxAvailable: Bool) -> Bool { tmuxAvailable }

    static func caption(tmuxAvailable: Bool) -> String {
        tmuxAvailable
            ? "Chats Workdeck opens in Terminal keep running when the window closes, and you can attach to them over SSH with workdeck."
            : "Needs tmux: brew install tmux"
    }
}
