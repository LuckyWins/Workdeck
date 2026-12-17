import Foundation

/// `workdeck chats`: the chats of every Claude Code account. Titles are read only to be shown on a terminal;
/// they are never stored, and never printed when the output is piped.
enum CLIChats {
    static func run(all: Bool, account: String?, environment: CLIEnvironment) async -> CLIResult {
        let store = ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home)
        let instances = store.instances
        if let account, let unknown = CLIResult.unknownAccount(account, in: instances) { return unknown }
        if let account, let off = CLIResult.accountOff(account, in: store) { return off }
        let links = ChatLinkStore(defaults: environment.appDefaults).links
        // Every account is scanned (a chat linked from one that is off may be in one that is on); the list is what the
        // Chats window lists.
        let enabled = store.enabledInstances
        let scanned = await ChatIndex().scan(instances, links: links).filter {
            ChatAccounts.isListed(owner: $0.owner, linkedInto: $0.linkedInto, enabled: enabled)
        }
        let now = environment.now()
        let chats = filtered(scanned, all: all, account: account.map(CLIResult.accountName), now: now)
        guard !chats.isEmpty else {
            let text = all ? "No chats.\n" : "No chats in the last 30 days.\n"
            return CLIResult(out: text, err: "", code: 0)
        }
        let live = Set(CLISessions.live(in: environment).map(\.id))
        let rows = lines(chats, live: live, now: now, showTitles: environment.isTerminal)
        return CLIResult(out: rows.joined(separator: "\n") + "\n", err: "", code: 0)
    }

    /// The last 30 days unless `all`; with an account, the chats it owns and those linked into it.
    nonisolated static func filtered(_ chats: [ChatSummary], all: Bool, account: String?, now: Date) -> [ChatSummary] {
        chats.filter { chat in
            if !all && now.timeIntervalSince(chat.modifiedAt) > ChatIndex.recentPeriod { return false }
            if let account { return chat.owner == account || chat.linkedInto.contains(account) }
            return true
        }
    }

    nonisolated static func lines(_ chats: [ChatSummary], live: Set<String>, now: Date, showTitles: Bool) -> [String] {
        chats.map { chat in
            let account = ([chat.owner] + chat.linkedInto.map { "+" + $0 }).joined()
            let age = CLIText.age(now.timeIntervalSince(chat.modifiedAt))
            let project = CLIText.sanitized(chat.projectName)
            let tagText = tags(chat, isOpen: live.contains(chat.id)).joined(separator: " · ")
            guard showTitles else {
                return [chat.id, project, CLIText.sanitized(account), age, tagText].joined(separator: "\t")
            }
            let title = displayTitle(chat)
            let columns = [
                CLIText.padded(CLIText.truncated(title, to: 40), to: 40),
                CLIText.padded(CLIText.truncated(project, to: 16), to: 16),
                CLIText.padded(CLIText.truncated(CLIText.sanitized(account), to: 10), to: 10),
                CLIText.padded(age, to: 4),
                tagText,
            ]
            return String(columns.joined(separator: "  ").reversed().drop { $0 == " " }.reversed())
        }
    }

    /// The title as a row shows it: sanitized, `Untitled chat` when there is none.
    nonisolated static func displayTitle(_ chat: ChatSummary) -> String {
        chat.title.map(CLIText.sanitized).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? "Untitled chat"
    }

    /// `open` while a live session has the chat's ID, `split`, and `no folder` when its project folder is gone.
    nonisolated static func tags(_ chat: ChatSummary, isOpen: Bool) -> [String] {
        var tags: [String] = []
        if isOpen { tags.append("open") }
        if chat.isSplit { tags.append("split") }
        if !chat.projectExists { tags.append("no folder") }
        return tags
    }
}
