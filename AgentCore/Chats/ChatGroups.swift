import Foundation

/// One project's chats in the Chats list.
nonisolated struct ChatGroup: Identifiable, Equatable, Sendable {
    /// The project directory name.
    var id: String
    var title: String
    var chats: [ChatSummary]
}

/// Grouping of chats by project, shared by the Chats window and the command.
nonisolated enum ChatGroups {
    /// Each project's label: its folder name, or "parent/folder" when two projects share a folder name.
    static func titles(_ chats: [ChatSummary]) -> [String: String] {
        var paths: [String: String?] = [:]
        for chat in chats where paths[chat.projectDirectoryName] == nil {
            paths[chat.projectDirectoryName] = chat.cwd
        }
        let short = paths.mapValues { $0.map { URL(filePath: $0).lastPathComponent } }
        var uses: [String: Int] = [:]
        for (directory, name) in short {
            uses[name ?? directory, default: 0] += 1
        }
        var titles: [String: String] = [:]
        for (directory, path) in paths {
            let name = short[directory].flatMap { $0 } ?? directory
            if let path, uses[name, default: 0] > 1 {
                let url = URL(filePath: path)
                titles[directory] = url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent
            } else {
                titles[directory] = name
            }
        }
        return titles
    }

    /// Chats matching the search, grouped by project; groups and chats in the order given. The titles are of
    /// `chats`, so pass every chat when a filter must not change them.
    static func grouped(_ chats: [ChatSummary], query: String, titles: [String: String]? = nil) -> [ChatGroup] {
        let titles = titles ?? Self.titles(chats)
        var order: [String] = []
        var grouped: [String: [ChatSummary]] = [:]
        for chat in chats {
            guard matches(chat, query: query, titles: titles) else { continue }
            if grouped[chat.projectDirectoryName] == nil {
                order.append(chat.projectDirectoryName)
            }
            grouped[chat.projectDirectoryName, default: []].append(chat)
        }
        return order.map { ChatGroup(id: $0, title: titles[$0] ?? $0, chats: grouped[$0] ?? []) }
    }

    /// Whether the search finds the chat: its title or its project's label contains the query, case ignored.
    static func matches(_ chat: ChatSummary, query: String, titles: [String: String]) -> Bool {
        guard !query.isEmpty else { return true }
        let projectTitle = titles[chat.projectDirectoryName] ?? chat.projectName
        return projectTitle.localizedCaseInsensitiveContains(query)
            || (chat.title?.localizedCaseInsensitiveContains(query) ?? false)
    }

    /// Where a new chat in the project starts: the working directory of its newest chat with one, while it exists.
    static func folder(of group: ChatGroup) -> URL? {
        guard let chat = group.chats.first(where: { $0.cwd != nil }), chat.projectExists, let cwd = chat.cwd else { return nil }
        return URL(filePath: cwd)
    }
}
