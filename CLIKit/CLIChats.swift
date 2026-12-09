import Foundation

/// `workdeck chats`: the chats of every Claude Code account. Titles are read only to be shown on a terminal;
/// they are never stored, and never printed when the output is piped.
enum CLIChats {
    static func run(all: Bool, account: String?, environment: CLIEnvironment) async -> CLIResult {
        let instances = ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home).instances
        if let account, !instances.contains(where: { $0.name == account }) {
            let known = instances.map(\.name).joined(separator: ", ")
            return CLIResult(out: "", err: "No account named \"\(account)\". Accounts: \(known).\n", code: 1)
        }
        let links = ChatLinkStore(defaults: environment.appDefaults).links
        let scanned = await ChatIndex().scan(instances, links: links)
        let now = environment.now()
        let chats = filtered(scanned, all: all, account: account, now: now)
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
            var tags: [String] = []
            if live.contains(chat.id) { tags.append("open") }
            if chat.isSplit { tags.append("split") }
            if !chat.projectExists { tags.append("no folder") }
            let tagText = tags.joined(separator: " · ")
            guard showTitles else {
                return [chat.id, project, CLIText.sanitized(account), age, tagText].joined(separator: "\t")
            }
            let title = chat.title.map(CLIText.sanitized).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? "Untitled chat"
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
}
