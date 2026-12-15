import Foundation
import Testing
@testable import Workdeck

/// Reading a file for the app link without following a link the rule did not see (CLI settings spec §6.3, "Check,
/// then use"), in a temporary home folder under `/var`, itself a link to `/private/var`.
struct LinkSafeReadTests {
    let home = makeTemporaryDirectory()

    @discardableResult
    private func file(_ path: String, _ text: String = "{}") throws -> URL {
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    @discardableResult
    private func link(_ path: String, to destination: String) throws -> URL {
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
        return url
    }

    private func read(_ path: String) -> LinkSafeRead.Outcome {
        LinkSafeRead.data(at: home.appending(path: path), home: home)
    }

    /// The home folder with every link replaced by its target, as the rule resolves a path.
    private func realHome() throws -> String {
        let real = try #require(realpath(home.path, nil))
        defer { free(real) }
        return String(cString: real)
    }

    private func changed(_ path: String) -> String {
        "\(path) changed while Workdeck read it. Try again."
    }

    @Test func aPlainFileIsRead() throws {
        try file(".claude/settings.json", #"{"a":1}"#)
        #expect(read(".claude/settings.json") == .bytes(Data(#"{"a":1}"#.utf8)))
    }

    @Test func aMissingFileIsMissing() {
        #expect(read(".claude/settings.json") == .missing)
        #expect(read(".claude-new/.claude.json") == .missing)
    }

    @Test func aLinkInHomeReadsItsTarget() throws {
        let target = try file("dotfiles/claude/settings.json", #"{"b":2}"#)
        try link(".claude/settings.json", to: target.path)
        try link(".claude-work", to: "dotfiles/claude")
        #expect(read(".claude/settings.json") == .bytes(Data(#"{"b":2}"#.utf8)))
        #expect(read(".claude-work/settings.json") == .bytes(Data(#"{"b":2}"#.utf8)))
    }

    @Test func aLinkIntoDocumentsIsRefusedWithTheRulesText() throws {
        let target = try file("Documents/settings.json", #"{"secret":1}"#)
        try link(".claude/settings.json", to: target.path)
        #expect(read(".claude/settings.json")
            == .refused("~/.claude/settings.json links into ~/Documents, which macOS protects. Change it in Settings on this Mac."))
    }

    /// A race leaves a link where the rule saw none: the open refuses it instead of reading the target.
    @Test func theOpenRefusesALinkOnThePath() throws {
        try file("real/settings.json", #"{"secret":1}"#)
        try link("dir", to: home.appending(path: "real").path)
        try link("real/linked.json", to: "settings.json")
        let realHome = try realHome()
        #expect(LinkSafeRead.read(realPath: realHome + "/dir/settings.json", shownAs: home.appending(path: "dir/settings.json"), home: home)
            == .refused(changed("~/dir/settings.json")))
        #expect(LinkSafeRead.read(realPath: realHome + "/real/linked.json", shownAs: home.appending(path: "real/linked.json"), home: home)
            == .refused(changed("~/real/linked.json")))
        // The system's own link above the home folder counts too: only the path the rule resolved is opened.
        #expect(LinkSafeRead.read(realPath: home.path + "/real/settings.json", shownAs: home.appending(path: "real/settings.json"), home: home)
            == .refused(changed("~/real/settings.json")))
        #expect(LinkSafeRead.read(realPath: realHome + "/real/settings.json", shownAs: home.appending(path: "real/settings.json"), home: home)
            == .bytes(Data(#"{"secret":1}"#.utf8)))
    }

    /// The caller compares the bytes with ones of a known size: a file of another size is not read.
    @Test func aFileOfAnotherSizeIsNotRead() throws {
        // The large file below is not left in the temporary folder.
        defer { try? FileManager.default.removeItem(at: home) }
        let url = try file(".claude/settings.json", #"{"a":1}"#)
        #expect(LinkSafeRead.data(at: url, home: home, size: 7) == .bytes(Data(#"{"a":1}"#.utf8)))
        #expect(LinkSafeRead.data(at: url, home: home, size: 2) == .refused(changed("~/.claude/settings.json")))
        #expect(LinkSafeRead.data(at: url, home: home, size: 0) == .refused(changed("~/.claude/settings.json")))
        // A file smaller than planned is turned away by the size check too, not only a larger one.
        #expect(LinkSafeRead.data(at: url, home: home, size: 10) == .refused(changed("~/.claude/settings.json")))
        // A file just above the reservation is turned away by its size, and read whole when its size matches.
        let big = Data(repeating: 0x61, count: LinkSafeRead.reservedBytes + 1)
        try big.write(to: url)
        #expect(LinkSafeRead.data(at: url, home: home, size: 2) == .refused(changed("~/.claude/settings.json")))
        #expect(LinkSafeRead.data(at: url, home: home, size: big.count) == .bytes(big))
        #expect(LinkSafeRead.data(at: home.appending(path: ".claude/none.json"), home: home, size: 0) == .missing)
    }

    @Test func aFolderIsNotRead() throws {
        try FileManager.default.createDirectory(at: home.appending(path: ".claude/settings.json"), withIntermediateDirectories: true)
        #expect(read(".claude/settings.json") == .refused(changed("~/.claude/settings.json")))
    }

    /// A named pipe would block the read until something writes to it.
    @Test func aPipeIsNotWaitedFor() throws {
        try FileManager.default.createDirectory(at: home.appending(path: ".claude"), withIntermediateDirectories: true)
        try #require(mkfifo(home.appending(path: ".claude/settings.json").path, 0o600) == 0)
        #expect(read(".claude/settings.json") == .refused(changed("~/.claude/settings.json")))
    }
}
