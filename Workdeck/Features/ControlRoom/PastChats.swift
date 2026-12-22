import Foundation
import Observation

/// A chat that ended, as the pane picker lists it (past chats spec §3). `title` is display-only; the descriptions and the
/// mirror leave it out.
nonisolated struct PastChatRow: Identifiable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// `ChatSummary.rowID`: transcripts copied by hand give two accounts a chat of the same session ID each.
    let id: String
    let sessionID: String
    /// The repository's, for a chat in one of its worktrees too.
    let project: String
    let title: String
    /// The account it goes on on.
    let account: String
    let isAtLimit: Bool
    let lastChange: Date

    var description: String { "PastChatRow(\(id))" }

    var customMirror: Mirror {
        Mirror(self, children: [
            "id": id, "project": project, "account": account, "isAtLimit": isAtLimit, "lastChange": lastChange,
        ], displayStyle: .struct)
    }
}

/// Which of the chats on disk the picker offers to continue (past chats spec §3), pure.
nonisolated enum PastChatList {
    /// How many show while nothing is searched for.
    static let latest = 5
    static let mostMatches = 30

    /// The chats that can go on: their folder exists, an account that is on has them, they are not `busy` (they run or start),
    /// and no account `withoutHooks` has them: they may run there, and Workdeck would not know. `chats` come newest first, as
    /// the index lists them, and stay so. `more`: how many are left out past the first `latest`, or past `mostMatches` while
    /// `query` searches their repositories and titles.
    static func rows(
        _ chats: [ChatSummary], busy: Set<String>, lastAccounts: [String: String], accounts: [AccountChoice], withoutHooks: Set<String>,
        query: String
    ) -> (rows: [PastChatRow], more: Int) {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = accounts.map(\.name)
        let limit = needle.isEmpty ? latest : mostMatches
        // Worked out once for each folder: thousands of chats share a few, and all are looked through at each letter.
        var projects: [String: (name: String, isMatch: Bool)] = [:]
        var rows: [PastChatRow] = []
        var more = 0
        for chat in chats {
            guard chat.projectExists, let cwd = chat.cwd, !busy.contains(chat.id), !withoutHooks.contains(where: chat.isOn),
                  let account = account(of: chat, last: lastAccounts[chat.id], on: names) else { continue }
            let project = projects[cwd] ?? {
                let name = ControlRoomHistory.project(cwd: cwd, agent: .claudeCode)
                return (name, needle.isEmpty || name.localizedCaseInsensitiveContains(needle))
            }()
            projects[cwd] = project
            guard project.isMatch || (chat.title ?? ControlRoomText.pastChatUntitled).localizedCaseInsensitiveContains(needle) else { continue }
            guard rows.count < limit else {
                more += 1
                continue
            }
            let title = ControlRoomText.oneLine(chat.title ?? "")
            rows.append(PastChatRow(
                id: chat.rowID, sessionID: chat.id, project: project.name, title: title.isEmpty ? ControlRoomText.pastChatUntitled : title,
                account: account, isAtLimit: accounts.contains { $0.name == account && $0.level == .full }, lastChange: chat.modifiedAt
            ))
        }
        return (rows, more)
    }

    /// The account a chat goes on on, of those that are `on` and have it: the `last` it ran on, else its owner, else the
    /// first one it is linked into. After a move at a limit the owner is the account that ran out. `nil`: none has it.
    static func account(of chat: ChatSummary, last: String?, on: [String]) -> String? {
        let having = on.filter(chat.isOn)
        return [last, chat.owner].compactMap(\.self).first(where: having.contains) ?? having.first
    }
}

/// The Claude Code chats that ended (past chats spec §3), read from disk as the pane picker opens. Their titles are in memory
/// while Control Room's window is open, for display only (`forget`).
@MainActor @Observable
final class PastChats {
    /// Lists every account's chats, newest first, off the main actor.
    @ObservationIgnored private let scan: () async -> [ChatSummary]
    /// The chats that run, those without a prompt yet included, and those that are being started.
    @ObservationIgnored private let liveIDs: () -> Set<String>
    @ObservationIgnored private let startingIDs: () -> Set<String>
    /// The account each chat that ended last ran on, by session ID, as far as it is known.
    @ObservationIgnored private let lastAccounts: () -> [String: String]
    /// The accounts that are on.
    @ObservationIgnored private let accounts: () -> [AccountChoice]
    @ObservationIgnored private let isTmuxAvailable: () -> Bool
    /// Without main's session hooks Workdeck cannot tell that a chat still runs: none is offered.
    @ObservationIgnored private let hasHooks: () -> Bool
    /// The accounts, on or off, whose session hooks are not connected, read now off the main actor.
    @ObservationIgnored private let accountsWithoutHooks: () async -> Set<String>

    /// Every chat on disk as last read; `nil` until the first read since the window opened is done.
    private var chats: [ChatSummary]?
    /// The accounts without session hooks as read with `chats`.
    private var withoutHooks: Set<String> = []
    private var reading: Task<Void, Never>?

    init(
        scan: @escaping () async -> [ChatSummary],
        liveIDs: @escaping () -> Set<String>,
        startingIDs: @escaping () -> Set<String>,
        lastAccounts: @escaping () -> [String: String],
        accounts: @escaping () -> [AccountChoice],
        isTmuxAvailable: @escaping () -> Bool,
        hasHooks: @escaping () -> Bool,
        accountsWithoutHooks: @escaping () async -> Set<String>
    ) {
        self.scan = scan
        self.liveIDs = liveIDs
        self.startingIDs = startingIDs
        self.lastAccounts = lastAccounts
        self.accounts = accounts
        self.isTmuxAvailable = isTmuxAvailable
        self.hasHooks = hasHooks
        self.accountsWithoutHooks = accountsWithoutHooks
    }

    private var isOffered: Bool { hasHooks() && isTmuxAvailable() }

    /// The first read is under way: there is nothing to show yet.
    var isReading: Bool { chats == nil && reading != nil && isOffered }

    /// Whether a row says its account: with one on, all go on there.
    var namesAccounts: Bool { accounts().count > 1 }

    /// Reads the chats again, unless a read is under way; what was read before shows meanwhile.
    @discardableResult
    func refresh() -> Task<Void, Never>? {
        guard isOffered, reading == nil else { return reading }
        let read = Task {
            let found = await scan()
            let missing = await accountsWithoutHooks()
            // Forgotten meanwhile: the window it was read for is closed.
            guard !Task.isCancelled else { return }
            (chats, withoutHooks) = (found, missing)
            reading = nil
        }
        reading = read
        return read
    }

    /// The window closed: no title is kept, and a read under way lands nowhere.
    func forget() {
        reading?.cancel()
        reading = nil
        chats = nil
    }

    /// What the picker lists for `query` now (`PastChatList.rows`).
    func rows(query: String) -> (rows: [PastChatRow], more: Int) {
        guard isOffered, let chats, !withoutHooks.contains(ClaudeInstance.mainName) else { return ([], 0) }
        return PastChatList.rows(
            chats, busy: liveIDs().union(startingIDs()), lastAccounts: lastAccounts(), accounts: accounts(), withoutHooks: withoutHooks,
            query: query
        )
    }

    /// The chat of the row `id`, on the account it goes on on now.
    func chat(ofRow id: String) -> ChatToContinue? {
        guard isOffered, let chat = chats?.first(where: { $0.rowID == id }),
              let account = PastChatList.account(of: chat, last: lastAccounts()[chat.id], on: accounts().map(\.name)) else { return nil }
        return ChatToContinue(sessionID: chat.id, account: account)
    }

    /// The account a chat of the Ended list goes on on; `nil` before the first read, and when no account that is on has it.
    func account(ofEnded chat: ControlRoomChat) -> String? {
        guard isOffered, let chats else { return nil }
        let last = chat.chat.account ?? ClaudeInstance.mainName
        let on = accounts().map(\.name)
        let found = chats.filter { $0.id == chat.id }.compactMap { PastChatList.account(of: $0, last: last, on: on) }
        return found.contains(last) ? last : found.first
    }
}
