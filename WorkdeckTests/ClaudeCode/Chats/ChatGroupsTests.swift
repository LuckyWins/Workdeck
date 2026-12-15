import Foundation
import Testing
@testable import Workdeck

struct ChatGroupsTests {
    private func chat(_ id: String, project: String, cwd: String?, title: String? = nil, age: TimeInterval, exists: Bool = false) -> ChatSummary {
        ChatSummary(
            id: id, owner: "main", projectDirectoryName: project, cwd: cwd, title: title,
            modifiedAt: Date(timeIntervalSince1970: 1_000_000 - age), size: 1, projectExists: exists
        )
    }

    @Test func groupsKeepTheOrderGivenNewestFirst() {
        let chats = [
            chat("a", project: "-p1", cwd: "/x/one", age: 10),
            chat("b", project: "-p2", cwd: "/x/two", age: 20),
            chat("c", project: "-p1", cwd: "/x/one", age: 30),
        ]
        let groups = ChatGroups.grouped(chats, query: "")
        #expect(groups.map(\.id) == ["-p1", "-p2"])
        #expect(groups[0].chats.map(\.id) == ["a", "c"])
        #expect(groups[0].title == "one")
    }

    @Test func queryMatchesTitleOrProjectTitleCaseInsensitively() {
        let chats = [
            chat("a", project: "-p1", cwd: "/x/Alpha", title: "Fix login", age: 10),
            chat("b", project: "-p2", cwd: "/x/beta", title: "Other", age: 20),
        ]
        #expect(ChatGroups.grouped(chats, query: "LOGIN").map(\.id) == ["-p1"])
        #expect(ChatGroups.grouped(chats, query: "BETA").map(\.id) == ["-p2"])
        #expect(ChatGroups.grouped(chats, query: "zzz").isEmpty)
    }

    @Test func sharedFolderNamesGetTheParent() {
        let chats = [
            chat("a", project: "-p1", cwd: "/work/app", age: 10),
            chat("b", project: "-p2", cwd: "/play/app", age: 20),
            chat("c", project: "-p3", cwd: "/play/other", age: 30),
        ]
        let titles = ChatGroups.titles(chats)
        #expect(titles["-p1"] == "work/app")
        #expect(titles["-p2"] == "play/app")
        #expect(titles["-p3"] == "other")
    }

    /// Titles from every chat: a filter that leaves one of two `app` folders keeps `work/app`, not `app`.
    @Test func filteredSubsetKeepsTheTitlesOfAllChats() {
        let chats = [
            chat("a", project: "-p1", cwd: "/work/app", title: "Fix login", age: 10),
            chat("b", project: "-p2", cwd: "/play/app", title: "Other", age: 20),
        ]
        let titles = ChatGroups.titles(chats)
        let subset = chats.filter { $0.id == "a" }
        #expect(ChatGroups.grouped(subset, query: "", titles: titles).map(\.title) == ["work/app"])
        #expect(ChatGroups.grouped(subset, query: "").map(\.title) == ["app"])
        // The search sees the same titles: `play` finds the second project only through its parent folder.
        #expect(ChatGroups.grouped(chats, query: "play", titles: titles).map(\.id) == ["-p2"])
    }

    @Test func folderIsTheNewestChatsCwdWhileItExists() {
        let existing = ChatGroup(id: "-p", title: "p", chats: [
            chat("a", project: "-p", cwd: nil, age: 1),
            chat("b", project: "-p", cwd: "/x/p", age: 2, exists: true),
        ])
        #expect(ChatGroups.folder(of: existing) == URL(filePath: "/x/p"))
        let gone = ChatGroup(id: "-p", title: "p", chats: [chat("b", project: "-p", cwd: "/x/p", age: 2, exists: false)])
        #expect(ChatGroups.folder(of: gone) == nil)
        #expect(ChatGroups.folder(of: ChatGroup(id: "-p", title: "p", chats: [])) == nil)
    }
}
