import Foundation
import Testing
@testable import Workdeck

/// The production folder candidates: chats' and live sessions' working directories, rescanned at most once a minute.
@MainActor
struct NotesFolderSourceTests {
    let home = makeTemporaryDirectory()

    final class Clock {
        var date = Date(timeIntervalSince1970: 1_793_000_000)
    }

    private func writeChat(_ id: String, cwd: String, title: String, in instance: ClaudeInstance) throws {
        let folder = instance.projectsDirectory.appending(path: "-project-\(id)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let user = String(data: try JSONSerialization.data(withJSONObject: ["type": "user", "cwd": cwd]), encoding: .utf8)!
        try (user + "\n" + #"{"type":"ai-title","aiTitle":"\#(title)"}"# + "\n").write(
            to: folder.appending(path: "\(id).jsonl"), atomically: true, encoding: .utf8
        )
    }

    @Test func chatsAndLiveSessionsAreCandidatesAndScansWaitAMinute() async throws {
        let main = ClaudeInstance.main(home: home)
        try writeChat("c1", cwd: "/Users/test/Development/orbit-app", title: "Secret plan", in: main)
        let clock = Clock()
        var scans = 0
        let source = NotesFolderSource(
            index: ChatIndex(),
            instances: { scans += 1; return [main] },
            liveCwds: { ["/Users/test/Development/api-server"] },
            now: { clock.date }
        )

        // Before the first scan ends, the live sessions only.
        let first = source.candidates()
        #expect(first.map(\.path) == ["/Users/test/Development/api-server"])
        await source.refresh()?.value
        let paths = Set(source.candidates().map(\.path))
        #expect(paths == ["/Users/test/Development/orbit-app", "/Users/test/Development/api-server"])
        #expect(scans == 1)

        // Within a minute nothing is scanned again; after it, once.
        clock.date.addTimeInterval(30)
        #expect(source.refresh() == nil)
        clock.date.addTimeInterval(31)
        await source.refresh()?.value
        #expect(scans == 2)
    }

    /// For Control Room's New chat card: the chats' folders once they are read, dated by the chats and without the live
    /// sessions, which it dates itself.
    @Test func chatFoldersWaitForTheScan() async throws {
        let main = ClaudeInstance.main(home: home)
        try writeChat("c1", cwd: "/p/orbit-app", title: "Secret plan", in: main)
        let source = NotesFolderSource(index: ChatIndex(), instances: { [main] }, liveCwds: { ["/p/api-server"] })
        #expect(await source.chatFolders().map(\.path) == ["/p/orbit-app"])
        #expect(await source.chatFolders().map(\.path) == ["/p/orbit-app"], "nothing to wait for")
    }

    /// Default Accounts are kept by the name of the folder Claude Code keeps a project's chats in: the newest chat's
    /// that ran there, through a symbolic link too, as `workdeck new` finds it; where none ran, the name Claude Code will
    /// give that folder.
    @Test func aFoldersProjectIsItsNewestChats() async throws {
        let main = ClaudeInstance.main(home: home)
        let project = home.appending(path: "orbit-app")
        let link = home.appending(path: "link")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: project)
        try writeChat("old", cwd: project.path, title: "a", in: main)
        try writeChat("new", cwd: link.path, title: "b", in: main)
        try writeChat("newest", cwd: "/p/other", title: "c", in: main)
        for (id, age) in [("old", 300.0), ("new", 200), ("newest", 100)] {
            let file = main.projectsDirectory.appending(path: "-project-\(id)/\(id).jsonl")
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: file.path)
        }
        let source = NotesFolderSource(index: ChatIndex(), instances: { [main] }, liveCwds: { [] })
        #expect(await source.projectDirectoryName(of: project) == "-project-new")
        #expect(await source.projectDirectoryName(of: link) == "-project-new")
        #expect(await source.projectDirectoryName(of: URL(filePath: "/p/Old app.v2")) == "-p-Old-app-v2")
        let unused = home.appending(path: "unused_1")
        let shortcut = home.appending(path: "shortcut")
        try FileManager.default.createDirectory(at: unused, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: shortcut, withDestinationURL: unused)
        let name = await source.projectDirectoryName(of: unused)
        #expect(name.hasSuffix("-unused-1") && name.hasPrefix("-") && !name.contains("/"))
        #expect(await source.projectDirectoryName(of: shortcut) == name)
    }

    /// A chat that began in the repository and is kept with a worktree's: that name holds the branch's.
    @Test func aWorktreesNameIsNoRepositorys() async throws {
        let main = ClaudeInstance.main(home: home)
        try writeChat("r--claude-worktrees-fix", cwd: "/p/r", title: "a", in: main)
        let source = NotesFolderSource(index: ChatIndex(), instances: { [main] }, liveCwds: { [] })
        #expect(await source.projectDirectoryName(of: URL(filePath: "/p/r")) == "-p-r")
    }
}
