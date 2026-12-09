import Foundation

/// The account each project opens on without asking, as the Chats window stores it. Read-only here.
nonisolated enum ChatDefaultAccounts {
    static let key = "claudeChats.defaultAccounts"

    /// Project directory name → instance name.
    static func all(in defaults: UserDefaults) -> [String: String] {
        defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }
}
