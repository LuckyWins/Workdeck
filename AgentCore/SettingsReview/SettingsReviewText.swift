import Foundation

/// What a settings review writes: Connect or Disconnect.
nonisolated enum SettingsReviewAction: Equatable, Sendable {
    case connect
    case disconnect
}

/// User-facing strings of the settings review (settings diff spec §3) that the command line shows too (CLI settings
/// spec §5.3); the ones that need the window's review are in `SettingsReviewText+App.swift`.
nonisolated enum SettingsReviewText {
    static let reformatted = "Workdeck also sorts the keys and re-indents this file."
    static let tooLarge = "File too large to preview"

    /// "settings.json changed since this preview. …"
    static func changedSinceShown(fileName: String) -> String {
        "\(fileName) changed since this preview. Review the new changes."
    }

    static func unchanged(_ count: Int) -> String {
        count == 1 ? "⋯ 1 unchanged line" : "⋯ \(count) unchanged lines"
    }

    static func prefix(_ kind: DiffLineKind) -> String {
        switch kind {
        case .context: "  "
        case .removed: "- "
        case .added: "+ "
        }
    }

    static func confirmTitle(_ action: SettingsReviewAction) -> String {
        action == .connect ? "Connect" : "Disconnect"
    }
}
