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

    /// The odd-spelling tests need a volume that folds the spelling to the folder's name (`ſ` U+017F to `s`, the
    /// Kelvin sign to `k`, any case); without it they fail here, with the reason.
    private func requireFoldingVolume(_ spelling: String = "Document\u{17F}") throws {
        try #require(FileManager.default.fileExists(atPath: home.appending(path: spelling).path),
                     "This test needs a volume that folds this spelling to the folder's name.")
    }

    private func protected(_ path: String, _ folder: String) -> String {
        "\(path) links into \(folder), which macOS protects. Change it in Settings on this Mac."
    }

    private func outside(_ path: String) -> String {
        "\(path) links outside your home folder. Change it in Settings on this Mac."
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
        ("Desktop/x.json", "~/Desktop"),
        ("Downloads/x.json", "~/Downloads"),
        ("Pictures/x.json", "~/Pictures"),
        ("Movies/x.json", "~/Movies"),
        ("Music/x.json", "~/Music"),
        ("Library/CloudStorage/a/x.json", "~/Library"),
        ("Library/Mobile Documents/com~apple~CloudDocs/x.json", "~/Library"),
        ("Library/Containers/com.example/Data/x.json", "~/Library"),
        ("Library/Application Support/Workdeck/x.json", "~/Library"),
    ])
    func aLinkIntoAProtectedFolderIsRefused(target: String, folder: String) throws {
        try link(".claude/settings.json", to: try file(target).path)
        #expect(refusal(".claude/settings.json") == protected("~/.claude/settings.json", folder))
    }

    @Test func aLinkOutOfHomeIsRefused() throws {
        try link(".claude/settings.json", to: "/tmp/x.json")
        #expect(refusal(".claude/settings.json") == outside("~/.claude/settings.json"))
    }

    /// A target on the way down to the home folder is still outside it.
    @Test func aLinkToAFolderAboveHomeIsRefused() throws {
        try link(".claude-x", to: "/")
        try link(".claude-y", to: home.deletingLastPathComponent().path)
        #expect(refusal(".claude-x/settings.json") == outside("~/.claude-x"))
        #expect(refusal(".claude-y/settings.json") == outside("~/.claude-y"))
    }

    /// The app's own files are in `~/Library`: only where a link leads is checked, not the path the app built.
    @Test func aPlainPathInLibraryIsFine() throws {
        try file("Library/Application Support/Workdeck/statusline.json")
        #expect(refusal("Library/Application Support/Workdeck/statusline.json") == nil)
        #expect(refusal("Library/Application Support/Workdeck/statusline-work.json") == nil)
    }

    @Test func aLinkToTheHomeFolderItselfIsFollowed() throws {
        try link(".claude-x", to: home.path)
        #expect(refusal(".claude-x/settings.json") == nil)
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

    /// The volume folds a long s (`ſ`) into `s`, which `lowercased()` does not: `~/Documentſ` is `~/Documents`. Which
    /// folder a link reaches is found by what it is on disk, not by its spelling.
    @Test func aLongSDoesNotHideAProtectedFolder() throws {
        try file("Documents/x.json")
        try link(".claude/settings.json", to: home.appending(path: "Document\u{17F}/x.json").path)
        try link(".claude-x", to: home.appending(path: "Document\u{17F}").path)
        try requireFoldingVolume()
        #expect(refusal(".claude/settings.json") == protected("~/.claude/settings.json", "~/Documents"))
        #expect(refusal(".claude-x/settings.json") == protected("~/.claude-x", "~/Documents"))
    }

    /// `~/Documents` may itself be a link (to a folder of the home folder): another spelling of it is still refused.
    @Test func aProtectedFolderThatIsALinkIsRefusedByAnotherSpelling() throws {
        try file("real/settings.json")
        try link("Documents", to: home.appending(path: "real").path)
        try link(".claude/settings.json", to: home.appending(path: "Document\u{17F}/settings.json").path)
        try requireFoldingVolume()
        #expect(refusal(".claude/settings.json") == protected("~/.claude/settings.json", "~/Documents"))
    }

    /// A relative target is resolved from the link's folder; another spelling of a protected folder is still refused.
    @Test func aRelativeTargetByAnotherSpellingIsRefused() throws {
        try file("Documents/settings.json")
        try link(".claude/settings.json", to: "../Document\u{17F}/settings.json")
        try requireFoldingVolume()
        #expect(refusal(".claude/settings.json") == protected("~/.claude/settings.json", "~/Documents"))
    }

    @Test(arguments: [
        ("DOCUMENT\u{17F}", "Documents"),
        ("dOcUmEnT\u{17F}", "Documents"),
        ("De\u{17F}ktop", "Desktop"),
        ("Des\u{212A}top", "Desktop"),
        ("Download\u{17F}", "Downloads"),
        ("Picture\u{17F}", "Pictures"),
        ("Movie\u{17F}", "Movies"),
        ("Mu\u{17F}ic", "Music"),
        ("lIBRARY", "Library"),
    ])
    func anOddSpellingDoesNotHideAProtectedFolder(spelling: String, folder: String) throws {
        try file(folder + "/x.json")
        try link(".claude/settings.json", to: home.appending(path: spelling + "/x.json").path)
        try requireFoldingVolume(spelling + "/x.json")
        #expect(refusal(".claude/settings.json") == protected("~/.claude/settings.json", "~/" + folder))
    }

    /// A folder of the home folder that only looks like a protected one is followed.
    @Test func aFolderNamedLikeAProtectedOneIsFollowed() throws {
        try file("Documents/x.json")
        try file("Document\u{17F}-notes/x.json")
        try link(".claude/settings.json", to: home.appending(path: "Document\u{17F}-notes/x.json").path)
        #expect(refusal(".claude/settings.json") == nil)
    }

    @Test func climbingOutOfHomeIsRefused() throws {
        try link(".claude/settings.json", to: "../../x.json")
        #expect(refusal(".claude/settings.json") == outside("~/.claude/settings.json"))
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

    /// A loop, or more links than macOS follows, never shows where it ends: it is not shown to stay in the home folder.
    @Test func aLoopIsRefused() throws {
        try link(".claude/a.json", to: "b.json")
        try link(".claude/b.json", to: "a.json")
        #expect(refusal(".claude/a.json") == outside("~/.claude/a.json"))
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

    /// Where an allowed path really leads, every link replaced by its target (the system's above the home folder as
    /// well); a part that does not exist yet is kept as it is.
    @Test func resolveGivesTheRealPathOrTheRefusal() throws {
        try file("dotfiles/claude-x/settings.json")
        try link(".claude-x", to: "dotfiles/claude-x")
        try link(".claude/settings.json", to: try file("Documents/x.json").path)
        let real = try #require(realpath(home.path, nil))
        defer { free(real) }
        let realHome = String(cString: real)
        #expect(LinkedFileRule.resolve(home.appending(path: ".claude-x/settings.json"), home: home)
            == .allowed(realPath: realHome + "/dotfiles/claude-x/settings.json"))
        #expect(LinkedFileRule.resolve(home.appending(path: ".claude-new/settings.json"), home: home)
            == .allowed(realPath: realHome + "/.claude-new/settings.json"))
        #expect(LinkedFileRule.resolve(home.appending(path: ".claude/settings.json"), home: home)
            == .refused(protected("~/.claude/settings.json", "~/Documents")))
    }

    @Test func pathsUnderHomeAreShownWithATilde() {
        #expect(LinkedFileRule.displayPath(home.appending(path: ".claude/settings.json").path, home: home) == "~/.claude/settings.json")
        #expect(LinkedFileRule.displayPath("/tmp/main/settings.json", home: home) == "/tmp/main/settings.json")
        #expect(LinkedFileRule.displayPath(home.path + "x/settings.json", home: home) == home.path + "x/settings.json")
    }
}
