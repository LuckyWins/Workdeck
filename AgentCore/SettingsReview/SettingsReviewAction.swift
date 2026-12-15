import Foundation

/// What a settings review writes, in the window and over the app link (`"action":"connect"|"disconnect"`).
nonisolated enum SettingsReviewAction: String, Codable, CaseIterable, Equatable, Sendable {
    case connect
    case disconnect
}
