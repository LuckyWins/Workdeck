import Foundation
import Testing
@testable import Workdeck

/// The app link's rule for symbolic links (CLI settings spec §6.3), in a temporary home folder. The temporary folder
/// is under `/var`, itself a link to `/private/var`, so every check also walks a system link above the home folder.
struct LinkedFileRuleTests {
    let home = makeTemporaryDirectory()

    @discardableResult
    private func file(_ path: String) throws -> URL {
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: url)
        return url
    }

    @discardableResult
    private func link(_ path: String, to destination: String) throws -> URL {
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
        return url
    }

    private func refusal(_ path: String) -> String? {
        LinkedFileRule.refusal(for: home.appending(path: path), home: home)
    }

    private func protected(_ path: String, _ folder: String) -> String {
        "\(path) links into \(folder), which macOS protects. Change it in Settings on this Mac."
    }

    @Test func aPlainFileIsFine() throws {
        try file(".claude/settings.json")
        #expect(refusal(".claude/settings.json") == nil)
    }

    /// Connecting may create the file.
    @Test func aMissingFileIsFine() {
        #expect(refusal(".claude-new/settings.json") == nil)
    }

    @Test func aLinkToAFileInHomeIsFollowed() throws {
        let target = try file("dotfiles/claude/settings.json")
        try link(".claude/settings.json", to: target.path)
        try link(".claude-work/settings.json", to: "../dotfiles/claude/settings.json")
        #expect(refusal(".claude/settings.json") == nil)
        #expect(refusal(".claude-work/settings.json") == nil)
    }

    @Test(arguments: [
        ("Documents/x.json", "~/Documents"),
        ("Library/CloudStorage/a/x.json", "~/Library/CloudStorage"),
        ("Library/Mobile Documents/com~apple~CloudDocs/x.json", "~/Library/Mobile Documents"),
        ("Desktop/x.json", "~/Desktop"),
        ("Downloads/x.json", "~/Downloads"),
    ])
    func aLinkIntoAProtectedFolderIsRefused(target: String, folder: String) throws {
        try link(".claude/settings.json", to: try file(target).path)
        #expect(refusal(".claude/settings.json") == protected("~/.claude/settings.json", folder))
    }

    @Test func aLinkOutOfHomeIsRefused() throws {
        try link(".claude/settings.json", to: "/tmp/x.json")
        #expect(refusal(".claude/settings.json") == protected("~/.claude/settings.json", "/tmp"))
    }

    @Test func aLinkToALinkIntoDocumentsIsRefused() throws {
        let target = try file("Documents/x.json")
        let middle = try link("dotfiles/settings.json", to: target.path)
        try link(".claude/settings.json", to: middle.path)
        #expect(refusal(".claude/settings.json") == protected("~/.claude/settings.json", "~/Documents"))
    }

    /// Writing through a link to nothing would create the file there.
    @Test func aLinkToNothingInDocumentsIsRefused() throws {
        try FileManager.default.createDirectory(at: home.appending(path: "Documents"), withIntermediateDirectories: true)
        try link(".claude/settings.json", to: home.appending(path: "Documents/new.json").path)
        #expect(refusal(".claude/settings.json") == protected("~/.claude/settings.json", "~/Documents"))
    }

    /// The folders macOS protects are found whatever case the link spells them in.
    @Test func caseDoesNotHideAProtectedFolder() throws {
        try file("Documents/x.json")
        try link(".claude/settings.json", to: home.appending(path: "DOCUMENTS/x.json").path)
        #expect(refusal(".claude/settings.json") == protected("~/.claude/settings.json", "~/Documents"))
    }

    @Test func climbingOutOfHomeIsRefused() throws {
        try link(".claude/settings.json", to: "../../x.json")
        let text = try #require(refusal(".claude/settings.json"))
        #expect(text.hasPrefix("~/.claude/settings.json links into /"))
    }

    /// Every part of the path is resolved, not only the file: here the account's folder is the link.
    @Test func aFolderLinkIntoDocumentsIsRefused() throws {
        try file("Documents/claude-x/settings.json")
        try link(".claude-x", to: home.appending(path: "Documents/claude-x").path)
        #expect(refusal(".claude-x/settings.json") == protected("~/.claude-x", "~/Documents"))
    }

    @Test func aFolderLinkInHomeIsFollowed() throws {
        try file("dotfiles/claude-x/settings.json")
        try link(".claude-x", to: "dotfiles/claude-x")
        #expect(refusal(".claude-x/settings.json") == nil)
    }

    /// Through a folder link that is fine, the file's own link still counts.
    @Test func aFileLinkBehindAFolderLinkIsNamedByItsPath() throws {
        try file("Documents/x.json")
        try FileManager.default.createDirectory(at: home.appending(path: "dotfiles/claude-x"), withIntermediateDirectories: true)
        try link(".claude-x", to: "dotfiles/claude-x")
        try link("dotfiles/claude-x/settings.json", to: home.appending(path: "Documents/x.json").path)
        #expect(refusal(".claude-x/settings.json") == protected("~/.claude-x/settings.json", "~/Documents"))
    }

    /// macOS gives up on a loop itself, so nothing can be read through one.
    @Test func aLoopIsLeftToTheSystem() throws {
        try link(".claude/a.json", to: "b.json")
        try link(".claude/b.json", to: "a.json")
        #expect(refusal(".claude/a.json") == nil)
        #expect(FileManager.default.contents(atPath: home.appending(path: ".claude/a.json").path) == nil)
    }

    /// `account-add` refuses an existing account folder that is a link, wherever it points.
    @Test func aNewAccountsFolderLinkIsRefused() throws {
        let instance = ClaudeInstance.extra(named: "x", home: home)
        #expect(LinkedFileRule.accountFolderRefusal(instance, home: home) == nil)
        try FileManager.default.createDirectory(at: home.appending(path: "dotfiles/claude-x"), withIntermediateDirectories: true)
        try link(".claude-x", to: "dotfiles/claude-x")
        #expect(LinkedFileRule.accountFolderRefusal(instance, home: home)
            == "~/.claude-x is a link; add this account in Settings on this Mac.")
    }

    @Test func aPlainAccountFolderIsFine() throws {
        try FileManager.default.createDirectory(at: home.appending(path: ".claude-x"), withIntermediateDirectories: true)
        #expect(LinkedFileRule.accountFolderRefusal(.extra(named: "x", home: home), home: home) == nil)
    }

    @Test func pathsUnderHomeAreShownWithATilde() {
        #expect(LinkedFileRule.displayPath(home.appending(path: ".claude/settings.json").path, home: home) == "~/.claude/settings.json")
        #expect(LinkedFileRule.displayPath("/tmp/main/settings.json", home: home) == "/tmp/main/settings.json")
        #expect(LinkedFileRule.displayPath(home.path + "x/settings.json", home: home) == home.path + "x/settings.json")
    }
}
