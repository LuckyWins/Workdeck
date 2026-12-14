import Foundation

/// What a Connect or Disconnect would write, planned without the window's review (CLI settings spec §6.2).
nonisolated enum ReviewPlan: Equatable, Sendable {
    /// The files to write, main first, then the other accounts by name.
    case changes([SettingsChange])
    /// The files already say so.
    case nothingToWrite
    /// Main's file, or Codex's, could not be planned for Connect: the text the window shows for it.
    case failed(String)
}
