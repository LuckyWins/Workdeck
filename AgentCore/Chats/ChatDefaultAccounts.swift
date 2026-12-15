import Foundation

/// The account each project opens on without asking, as the Chats window stores it. Read-only here.
nonisolated enum ChatDefaultAccounts {
    static let key = "claudeChats.defaultAccounts"

    /// Project directory name → instance name.
    static func all(in defaults: UserDefaults) -> [String: String] {
        defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    /// The project's Default Account in `accounts` (`all(in:)`) while one of `instances` has its name; `nil` without
    /// one or when that instance is gone. The Chats window and the command both ask here.
    static func instance(forProject directoryName: String, in accounts: [String: String],
                         instances: [ClaudeInstance]) -> ClaudeInstance? {
        accounts[directoryName].flatMap { name in instances.first { $0.name == name } }
    }
}
