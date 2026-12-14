import Foundation

/// A newer Workdeck found in the appcast (in-app updates spec §2). The app remembers the last one it found in its
/// defaults, where `workdeck` reads it for Home's line (settings spec §5.6).
nonisolated struct AvailableUpdate: Codable, Equatable, Sendable {
    /// Where the app keeps the update it found, JSON-encoded.
    static let defaultsKey = "updates.available"

    /// The display version, "1.3.0".
    var version: String
    /// The update's build number (`CFBundleVersion`); Sparkle compares these.
    var build: Int
    /// "2026-11-10", when the appcast says.
    var date: String?
    /// The appcast item's description as received; shown only through `ReleaseNotesHTML`.
    var notesHTML: String

    /// The update remembered in `defaults`; `nil` without one or when it cannot be read.
    static func remembered(in defaults: UserDefaults) -> AvailableUpdate? {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(AvailableUpdate.self, from: $0) }
    }
}
