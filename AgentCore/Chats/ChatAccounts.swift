import Foundation

/// Which chats an account that is off hides, and where a chat opens when its owner is off (accounts turned off spec
/// §3). The Chats window and the command both ask here, so they list and open the same.
nonisolated enum ChatAccounts {
    /// A chat is listed when its owner is on or one of the accounts it is linked into is on.
    static func isListed(owner: String, linkedInto: [String], enabled: [ClaudeInstance]) -> Bool {
        enabled.contains { $0.name == owner || linkedInto.contains($0.name) }
    }

    /// Where a chat opens without asking: its owner while on, else the first account it is linked into that is on, in
    /// the order of `enabled`; `nil` when neither is on.
    static func openAccount(owner: String, linkedInto: [String], enabled: [ClaudeInstance]) -> ClaudeInstance? {
        enabled.first { $0.name == owner } ?? enabled.first { linkedInto.contains($0.name) }
    }
}
