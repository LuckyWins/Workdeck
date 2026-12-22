import Foundation
import Testing
@testable import Workdeck

@MainActor
struct ClaudeInstancesControllerTests {
    let home = makeTemporaryDirectory()
    let defaults = makeTestDefaults()

    private func makeController(launcher: FakeTerminalLauncher) -> ClaudeInstancesController {
        ClaudeInstancesController(
            store: ClaudeInstanceStore(defaults: defaults, home: home),
            aliasFile: ShellAliasFile(url: home.appending(path: ".zshrc")),
            launcher: launcher
        )
    }

    private var zshrc: String {
        (try? String(contentsOf: home.appending(path: ".zshrc"), encoding: .utf8)) ?? ""
    }

    @Test func addCreatesTheFolderAndAliasAndOpensSignIn() async throws {
        let launcher = FakeTerminalLauncher()
        let controller = makeController(launcher: launcher)
        #expect(await controller.add(named: "work"))
        let directory = home.appending(path: ".claude-work")
        #expect(try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int == 0o700)
        #expect(zshrc.contains("alias claude-work="))
        #expect(controller.instances.map(\.name) == ["main", "work"])
        #expect(launcher.commands == ["cd \(ShellCommand.quoted(home.path)) && CLAUDE_CONFIG_DIR=\(ShellCommand.quoted(directory.path)) claude"])
    }

    @Test func addSkipsSignInForAFolderThatIsSignedIn() async throws {
        let directory = home.appending(path: ".claude-work")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"oauthAccount":{"emailAddress":"work@example.com"}}"#.utf8).write(to: directory.appending(path: ".claude.json"))
        let launcher = FakeTerminalLauncher()
        let controller = makeController(launcher: launcher)
        #expect(await controller.add(named: "work"))
        #expect(launcher.commands.isEmpty)
        #expect(controller.accounts["work"] == "work@example.com")
    }

    /// The command line signs in itself (CLI settings spec §5.4), and reads the accounts through its own checks.
    @Test func addWithoutSignInOpensNoTerminalAndReadsNoAccount() throws {
        let directory = home.appending(path: ".claude-work")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"oauthAccount":{"emailAddress":"work@example.com"}}"#.utf8).write(to: directory.appending(path: ".claude.json"))
        let launcher = FakeTerminalLauncher()
        let controller = makeController(launcher: launcher)
        #expect(controller.addWithoutSignIn(named: "work") == nil)
        #expect(controller.instances.map(\.name) == ["main", "work"])
        #expect(zshrc.contains("alias claude-work="))
        #expect(launcher.commands.isEmpty)
        #expect(controller.accounts.isEmpty)
    }

    /// Why not comes back to the caller; the window's own message stays.
    @Test func addWithoutSignInAnswersWhyNot() {
        let controller = makeController(launcher: FakeTerminalLauncher())
        controller.error = "The window's message."
        #expect(controller.addWithoutSignIn(named: "Work") == InstanceNameError.invalidCharacters.message)
        #expect(controller.error == "The window's message.")
        #expect(controller.instances.map(\.name) == ["main"])
    }

    /// Only what was read says that no one is signed in: an instance not read yet, skipped, or whose file cannot be read now
    /// is not known to be signed out.
    @Test func aSignInThatIsNotKnownIsNotSignedOut() async throws {
        let controller = makeController(launcher: FakeTerminalLauncher())
        #expect(controller.addWithoutSignIn(named: "work") == nil)
        #expect(controller.signedOut.isEmpty)
        let accountFile = home.appending(path: ".claude-work/.claude.json")
        await controller.refreshAccounts(skipping: ["work"])
        #expect(controller.signedOut == ["main"], "no file")
        try Data(#"{"projects":{}}"#.utf8).write(to: accountFile)
        await controller.refreshAccounts()
        #expect(controller.signedOut == ["main", "work"])
        try Data(#"{"oauthAccount":{"emailAddress":"work@exa"#.utf8).write(to: accountFile)
        await controller.refreshAccounts()
        #expect(controller.signedOut == ["main"], "being written")
        try Data(#"{"oauthAccount":{}}"#.utf8).write(to: accountFile)
        try FileManager.default.createDirectory(at: home.appending(path: ".claude.json"), withIntermediateDirectories: true)
        await controller.refreshAccounts()
        #expect(controller.signedOut.isEmpty)
        try FileManager.default.removeItem(at: accountFile)
        await controller.refreshAccounts()
        #expect(controller.signedOut == ["work"])
        controller.remove(.extra(named: "work", home: home))
        #expect(controller.signedOut.isEmpty)
    }

    /// Skipped instances are not read; what was read before stays.
    @Test func refreshingCanSkipInstances() async throws {
        let controller = makeController(launcher: FakeTerminalLauncher())
        await controller.add(named: "work")
        let accountFile = home.appending(path: ".claude-work/.claude.json")
        try Data(#"{"oauthAccount":{"emailAddress":"work@example.com","organizationType":"claude_pro"}}"#.utf8).write(to: accountFile)
        try Data(#"{"oauthAccount":{"emailAddress":"me@example.com"}}"#.utf8).write(to: home.appending(path: ".claude.json"))
        await controller.refreshAccounts(skipping: ["work"])
        #expect(controller.accounts == ["main": "me@example.com"])
        await controller.refreshAccounts()
        try Data(#"{"oauthAccount":{"emailAddress":"new@example.com"}}"#.utf8).write(to: accountFile)
        await controller.refreshAccounts(skipping: ["work"])
        #expect(controller.accounts["work"] == "work@example.com")
        #expect(controller.plans["work"] == "Pro")
    }

    @Test func addRejectsAnInvalidName() async {
        let launcher = FakeTerminalLauncher()
        let controller = makeController(launcher: launcher)
        #expect(await controller.add(named: "Work") == false)
        #expect(controller.error == InstanceNameError.invalidCharacters.message)
        #expect(controller.instances.map(\.name) == ["main"])
        #expect(launcher.commands.isEmpty)
    }

    @Test func existingFolderAndForeignAliasAreKept() async throws {
        let directory = home.appending(path: ".claude-work")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: directory.appending(path: "keep.txt"))
        try "alias claude-work='other'\n".write(to: home.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
        let controller = makeController(launcher: FakeTerminalLauncher())
        #expect(await controller.add(named: "work"))
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "keep.txt").path))
        #expect(controller.aliasNotes["work"] == "Uses your existing claude-work alias.")
        #expect(zshrc == "alias claude-work='other'\n")
    }

    @Test func removeDropsTheAliasAndKeepsTheFolder() async throws {
        let controller = makeController(launcher: FakeTerminalLauncher())
        await controller.add(named: "work")
        let work = try #require(controller.instances.last)
        controller.remove(work)
        #expect(controller.instances.map(\.name) == ["main"])
        #expect(!zshrc.contains("claude-work"))
        #expect(FileManager.default.fileExists(atPath: work.directory.path))
    }

    @Test func aFailedAliasRemovalOffersTheLine() async throws {
        let controller = makeController(launcher: FakeTerminalLauncher())
        await controller.add(named: "work")
        let work = try #require(controller.instances.last)
        let zshrcURL = home.appending(path: ".zshrc")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: zshrcURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: zshrcURL.path) }
        controller.remove(work)
        #expect(controller.aliasLeftBehind == ShellAliasFile.line(for: work))
        #expect(controller.instances.map(\.name) == ["main"])
    }

    @Test func terminalFailureOffersTheCommand() async {
        let controller = makeController(launcher: FakeTerminalLauncher(fails: true))
        #expect(await controller.add(named: "work"))
        #expect(controller.failedCommand?.hasSuffix("claude") == true)
    }

    @Test func readsAccounts() async throws {
        let controller = makeController(launcher: FakeTerminalLauncher())
        await controller.add(named: "work")
        try Data(#"{"oauthAccount":{"emailAddress":"work@example.com","organizationType":"claude_pro"}}"#.utf8).write(to: home.appending(path: ".claude-work/.claude.json"))
        await controller.refreshAccounts()
        #expect(controller.accounts["work"] == "work@example.com")
        #expect(controller.plans["work"] == "Pro")
        #expect(controller.accounts["main"] == nil)
    }

    @Test func theControllerAnnouncesAChange() throws {
        defaults.set(["personal"], forKey: ClaudeInstanceStore.key)
        let controller = makeController(launcher: FakeTerminalLauncher())
        var calls: [(String, Bool)] = []
        controller.onPowerChanged = { calls.append(($0.name, $1)) }
        let personal = try #require(controller.instances.first { $0.name == "personal" })
        try controller.setOn(personal, false)
        #expect(calls.count == 1)
        #expect(calls.first?.0 == "personal")
        #expect(calls.first?.1 == false)
        #expect(!controller.isOn(personal))
        #expect(controller.enabledInstances.map(\.name) == ["main"])
    }

    /// The store turns main back on when the last account on goes; the app hears of it as of the switch.
    @Test func removingTheLastAccountOnAnnouncesMainOn() throws {
        defaults.set(["personal", "work"], forKey: ClaudeInstanceStore.key)
        let controller = makeController(launcher: FakeTerminalLauncher())
        let main = try #require(controller.instances.first { $0.name == "main" })
        let personal = try #require(controller.instances.first { $0.name == "personal" })
        let work = try #require(controller.instances.first { $0.name == "work" })
        try controller.setOn(main, false)
        try controller.setOn(personal, false)
        var calls: [(String, Bool)] = []
        controller.onPowerChanged = { calls.append(($0.name, $1)) }
        controller.remove(work)
        #expect(calls.map(\.0) == ["main"])
        #expect(calls.map(\.1) == [true])
        #expect(controller.isOn(main))
        #expect(!controller.isOn(personal))
        #expect(controller.enabledInstances.map(\.name) == ["main"])
    }

    @Test func removingAnAccountThatChangesNoOtherAnnouncesNothing() async throws {
        defaults.set(["personal", "work"], forKey: ClaudeInstanceStore.key)
        let controller = makeController(launcher: FakeTerminalLauncher())
        try controller.setOn(try #require(controller.instances.first { $0.name == "personal" }), false)
        var calls: [(String, Bool)] = []
        controller.onPowerChanged = { calls.append(($0.name, $1)) }
        controller.remove(try #require(controller.instances.first { $0.name == "work" }))
        #expect(await controller.add(named: "work"))
        #expect(calls.isEmpty)
    }

    /// A hand-edited set naming main while it is the only account keeps main on, until an Add makes the set apply.
    @Test func addingAnnouncesAnAccountWhoseStateItChanged() throws {
        defaults.set(["main"], forKey: ClaudeInstanceStore.offKey)
        let controller = makeController(launcher: FakeTerminalLauncher())
        let main = try #require(controller.instances.first)
        #expect(controller.isOn(main))
        var calls: [(String, Bool)] = []
        controller.onPowerChanged = { calls.append(($0.name, $1)) }
        #expect(controller.addWithoutSignIn(named: "work") == nil)
        #expect(calls.map(\.0) == ["main"])
        #expect(calls.map(\.1) == [false])
        #expect(!controller.isOn(main))
    }

    @Test func isOnByName() throws {
        defaults.set(["personal"], forKey: ClaudeInstanceStore.key)
        let controller = makeController(launcher: FakeTerminalLauncher())
        try controller.setOn(try #require(controller.instances.first { $0.name == "personal" }), false)
        #expect(controller.isOn(named: "main"))
        #expect(!controller.isOn(named: "personal"))
    }

    @Test func turningOnAnnouncesAndALastOnRefusalDoesNot() throws {
        defaults.set(["personal"], forKey: ClaudeInstanceStore.key)
        let controller = makeController(launcher: FakeTerminalLauncher())
        let main = try #require(controller.instances.first { $0.name == "main" })
        let personal = try #require(controller.instances.first { $0.name == "personal" })
        var calls: [(String, Bool)] = []
        controller.onPowerChanged = { calls.append(($0.name, $1)) }
        try controller.setOn(main, false)
        try controller.setOn(personal, true)
        #expect(calls.map(\.1) == [false])
        calls = []
        #expect(throws: AccountPowerError.lastOn) { try controller.setOn(personal, false) }
        #expect(calls.isEmpty)
        #expect(controller.isOn(personal))
        try controller.setOn(main, true)
        #expect(calls.count == 1 && calls[0].1 == true)
    }
}
