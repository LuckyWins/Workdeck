import AppKit
import SwiftUI
import Testing
@testable import Workdeck

private struct NoServerStart: ProgramRunning {
    func run(_ arguments: [String], environment: [String: String]) -> Int32? { nil }
}

struct ChatsTextTests {
    var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    @Test func ages() {
        func age(_ seconds: TimeInterval) -> String {
            ChatsText.age(fixedNow.addingTimeInterval(-seconds), now: fixedNow, calendar: utc)
        }
        #expect(age(20) == "just now")
        #expect(age(5 * 60) == "5m ago")
        #expect(age(3 * 3600) == "3h ago")
        #expect(age(20 * 3600) == "yesterday")
        #expect(age(7 * 86_400) == "Sep 28")
        #expect(age(365 * 86_400) == "Oct 5, 2025")
    }

    @Test func sizes() {
        #expect(ChatsText.size(10) == "1 KB")
        #expect(ChatsText.size(512_000) == "512 KB")
        #expect(ChatsText.size(43_300_000) == "43 MB")
    }

    @Test func hostNames() {
        var session = ClaudeSession(id: "s", status: .idle, since: fixedNow, lastEventAt: fixedNow)
        #expect(ChatsText.hostName(of: session) == "another window")
        session.termProgram = "Apple_Terminal"
        #expect(ChatsText.hostName(of: session) == "Terminal")
        session.entrypoint = "claude-vscode"
        #expect(ChatsText.hostName(of: session) == "VS Code")
    }
}

@MainActor
struct ChatsControllerTests {
    let vscode = FakeVSCode()
    let home = makeTemporaryDirectory()
    let defaults = makeTestDefaults()
    var project: URL { home.appending(path: "project") }

    private func makeChat(_ id: String = "c1", title: String = "Fix login", modified: Date = fixedNow, in projectName: String = "project", configFolder: String = ".claude") throws {
        let project = home.appending(path: projectName)
        let projectName = projectName.replacingOccurrences(of: "/", with: "-")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let folder = home.appending(path: "\(configFolder)/projects/-\(projectName)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "\(id).jsonl")
        let user = String(data: try JSONSerialization.data(withJSONObject: ["type": "user", "cwd": project.path]), encoding: .utf8)!
        try (user + "\n" + #"{"type":"ai-title","aiTitle":"\#(title)"}"# + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    private func makeController(launcher: FakeTerminalLauncher, live: [ClaudeSession] = [], liveSessions: (() -> [ClaudeSession])? = nil, codexSessions: [ClaudeSession] = [], tmux: (any WorkdeckTmuxing)? = nil, settings: ClaudeCodeSettings? = nil, now: @escaping () -> Date = { fixedNow }, more: [String] = [], off: [String] = []) async throws -> ChatsController {
        let instances = ClaudeInstancesController(
            store: ClaudeInstanceStore(defaults: defaults, home: home),
            aliasFile: ShellAliasFile(url: home.appending(path: ".zshrc")),
            launcher: FakeTerminalLauncher()
        )
        await instances.add(named: "work")
        for name in more { await instances.add(named: name) }
        for name in off { try instances.setOn(try #require(instances.instances.first { $0.name == name }), false) }
        // As the app wires it: the setting, and tmux installed.
        let runsInTmux = { (settings?.runsTerminalChatsInTmux ?? false) && (tmux?.isAvailable ?? false) }
        let controller = ChatsController(instances: instances, index: ChatIndex(), launcher: launcher, liveSessions: liveSessions ?? { live }, codexSessions: { codexSessions }, vscode: vscode, vscodeWorkspaces: home.appending(path: "vscode"), tmux: tmux, runsInTmux: runsInTmux, parentPID: { $0 == 4242 ? 1 : nil }, defaults: defaults, now: now)
        await controller.reload()
        return controller
    }

    /// The Claude Code settings with Run Terminal chats in tmux on or off.
    private func tmuxSetting(_ isOn: Bool) -> ClaudeCodeSettings {
        let settings = ClaudeCodeSettings(defaults: defaults)
        settings.runsTerminalChatsInTmux = isOn
        return settings
    }

    private func liveSession(_ id: String = "c1", pid: Int32 = 4242) -> ClaudeSession {
        var session = ClaudeSession(id: id, status: .idle, since: fixedNow, lastEventAt: fixedNow)
        session.pid = pid
        return session
    }

    /// The app link's check (CLI settings spec §6.2): chats of any age, only in the named accounts, from the window's
    /// list or a scan; the window's list stays as it was.
    @Test func knowsProjectLooksOnlyInTheNamedAccounts() async throws {
        try makeChat("c1", modified: fixedNow.addingTimeInterval(-90 * 86_400), in: "api", configFolder: ".claude-work")
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        #expect(await controller.knowsProject("-api", in: ["main", "work"]))
        #expect(!(await controller.knowsProject("-api", in: ["main"])))
        #expect(!(await controller.knowsProject("-other", in: ["main", "work"])))
        // Not in the window's list yet: found by a scan.
        try makeChat("c2", in: "web")
        #expect(await controller.knowsProject("-web", in: ["main"]))
        #expect(controller.chats.map(\.id) == ["c1"])
    }

    @Test func continueLinksThenOpensTerminal() async throws {
        try makeChat()
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher)
        let chat = try #require(controller.chats.first)
        let work = try #require(controller.instances.instances.last)
        #expect(controller.targets(for: chat) == [work])
        await controller.continueChat(chat, in: work)
        #expect(FileManager.default.fileExists(atPath: work.projectsDirectory.appending(path: "-project/c1.jsonl").path))
        #expect(launcher.commands == [try #require(ShellCommand.claude(work, in: project, resuming: "c1"))])
        #expect(controller.chats.first?.linkedInto == ["work"])
        #expect(controller.linkedInstances(of: try #require(controller.chats.first)) == [work])
    }

    @Test func aLiveChatAsksFirst() async throws {
        try makeChat()
        var session = ClaudeSession(id: "c1", status: .working, since: fixedNow, lastEventAt: fixedNow)
        session.entrypoint = "claude-vscode"
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, live: [session])
        let chat = try #require(controller.chats.first)
        await controller.continueChat(chat, in: try #require(controller.instances.instances.last))
        #expect(controller.pendingContinue?.hostName == "VS Code")
        #expect(launcher.commands.isEmpty)
        // Tapping an alert button dismisses the alert, which clears the pending value before the action runs.
        let pending = try #require(controller.pendingContinue)
        controller.pendingContinue = nil
        await controller.confirm(pending)
        #expect(launcher.commands.count == 1)
    }

    @Test func resumingALiveChatAlsoAsks() async throws {
        try makeChat()
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, live: [ClaudeSession(id: "c1", status: .idle, since: fixedNow, lastEventAt: fixedNow)])
        let chat = try #require(controller.chats.first)
        await controller.continueChat(chat, in: try #require(controller.owner(of: chat)))
        #expect(controller.pendingContinue != nil)
        #expect(launcher.commands.isEmpty)
    }

    @Test func resumeInTheOwnerDoesNotLink() async throws {
        try makeChat()
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher)
        let chat = try #require(controller.chats.first)
        let main = try #require(controller.owner(of: chat))
        await controller.continueChat(chat, in: main)
        #expect(launcher.commands == [try #require(ShellCommand.claude(main, in: project, resuming: "c1"))])
        #expect(controller.chats.first?.linkedInto == [])
    }

    @Test func aLinkConflictIsReported() async throws {
        try makeChat()
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher)
        let work = try #require(controller.instances.instances.last)
        let folder = work.projectsDirectory.appending(path: "-project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("own\n".utf8).write(to: folder.appending(path: "c1.jsonl"))
        let chat = try #require(controller.chats.first { $0.owner == "main" })
        await controller.continueChat(chat, in: work)
        #expect(controller.actionError == "work already has its own chat with this ID.")
        #expect(launcher.commands.isEmpty)
    }

    @Test func terminalFailureOffersTheCommand() async throws {
        try makeChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher(fails: true))
        let chat = try #require(controller.chats.first)
        await controller.continueChat(chat, in: try #require(controller.instances.instances.last))
        #expect(controller.failedCommand?.hasSuffix("--resume c1") == true)
    }

    @Test func linkWithoutOpeningAnything() async throws {
        try makeChat()
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher)
        let chat = try #require(controller.chats.first)
        let work = try #require(controller.instances.instances.last)
        #expect(controller.linkTargets(for: chat) == [work])
        await controller.link(chat, into: work)
        #expect(controller.chats.first?.linkedInto == ["work"])
        #expect(controller.linkTargets(for: try #require(controller.chats.first)).isEmpty)
        #expect(launcher.commands.isEmpty)
        #expect(vscode.opened.isEmpty)
    }

    @Test func reloadTurnsOldSymbolicLinksIntoHardLinks() async throws {
        try makeChat()
        let work = ClaudeInstance.extra(named: "work", home: home)
        let folder = work.projectsDirectory.appending(path: "-project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = home.appending(path: ".claude/projects/-project/c1.jsonl")
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "c1.jsonl"), withDestinationURL: original)
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        #expect(controller.chats.first?.linkedInto == ["work"])
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: folder.appending(path: "c1.jsonl").path)) == nil)
        #expect(ChatLinker.fileIdentity(folder.appending(path: "c1.jsonl")) == ChatLinker.fileIdentity(original))
        await controller.reload()
        #expect(controller.chats.map(\.id) == ["c1"])
        #expect(controller.chats.first?.owner == "main")
    }

    @Test func unlinkRemovesTheLink() async throws {
        try makeChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        let work = try #require(controller.instances.instances.last)
        await controller.continueChat(try #require(controller.chats.first), in: work)
        await controller.unlink(try #require(controller.chats.first), from: work)
        #expect(controller.chats.first?.linkedInto == [])
    }

    @Test func filtersByPeriodAndSearchAndGroupsByProject() async throws {
        try makeChat("c1", title: "Fix login", modified: fixedNow)
        try makeChat("c2", title: "Old work", modified: fixedNow.addingTimeInterval(-40 * 86_400))
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        #expect(controller.groups.map { $0.chats.map(\.id) } == [["c1"]])
        controller.period = .all
        #expect(controller.groups.map(\.id) == ["-project"])
        #expect(controller.groups.map(\.title) == ["project"])
        #expect(controller.groups.first?.chats.map(\.id) == ["c1", "c2"])
        controller.search = "login"
        #expect(controller.groups.first?.chats.map(\.id) == ["c1"])
        controller.search = "PROJ"
        #expect(controller.groups.first?.chats.count == 2)
    }

    @Test func projectChipsAreNewestFirstWithCounts() async throws {
        try makeChat("a1", modified: fixedNow.addingTimeInterval(-300), in: "alpha")
        try makeChat("b1", modified: fixedNow, in: "beta")
        try makeChat("b2", modified: fixedNow.addingTimeInterval(-600), in: "beta")
        try makeChat("old", modified: fixedNow.addingTimeInterval(-40 * 86_400), in: "gamma")
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        #expect(controller.projectChips == [.init(id: "-beta", title: "beta", count: 2), .init(id: "-alpha", title: "alpha", count: 1)])
        controller.period = .all
        #expect(controller.projectChips.map(\.title) == ["beta", "alpha", "gamma"])
    }

    @Test func selectingAProjectShowsOnlyItsChatsAndIsRemembered() async throws {
        try makeChat("a1", in: "alpha")
        try makeChat("b1", in: "beta")
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        #expect(controller.groups.map(\.id).sorted() == ["-alpha", "-beta"])
        controller.selectedProject = "-alpha"
        #expect(controller.groups.map(\.id) == ["-alpha"])
        let reopened = try await makeController(launcher: FakeTerminalLauncher())
        #expect(reopened.selectedProject == "-alpha")
        #expect(reopened.groups.map(\.id) == ["-alpha"])
    }

    @Test func aSelectedProjectOutsideThePeriodShowsAll() async throws {
        try makeChat("a1", in: "alpha")
        try makeChat("old", modified: fixedNow.addingTimeInterval(-40 * 86_400), in: "gamma")
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        controller.selectedProject = "-gamma"
        #expect(controller.visibleProject == nil)
        #expect(controller.groups.map(\.id) == ["-alpha"])
        controller.period = .all
        #expect(controller.visibleProject == "-gamma")
        #expect(controller.groups.map(\.id) == ["-gamma"])
    }

    @Test func projectsWithTheSameFolderNameStaySeparate() async throws {
        try makeChat("a1", in: "a/app")
        try makeChat("b1", modified: fixedNow.addingTimeInterval(-60), in: "b/app")
        try makeChat("w1", modified: fixedNow.addingTimeInterval(-120), in: "web")
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        #expect(controller.projectChips.map(\.title) == ["a/app", "b/app", "web"])
        #expect(controller.groups.map(\.title) == ["a/app", "b/app", "web"])
        controller.selectedProject = "-b-app"
        #expect(controller.groups.flatMap(\.chats).map(\.id) == ["b1"])
        controller.search = "a/app"
        #expect(controller.groups.isEmpty)
    }

    @Test func focusSelectsTheChatsProject() async throws {
        try makeChat("a1", in: "alpha")
        try makeChat("b1", in: "beta")
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        await controller.focus(onChat: "b1")
        #expect(controller.selectedProject == "-beta")
        await controller.focus(onChat: nil)
        #expect(controller.selectedProject == nil)
    }

    @Test func openInVSCodeLinksAndOpensTheInstancesProfile() async throws {
        try makeChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        let chat = try #require(controller.chats.first)
        let work = try #require(controller.instances.instances.last)
        await controller.openInVSCode(chat, in: work)
        #expect(FileManager.default.fileExists(atPath: work.projectsDirectory.appending(path: "-project/c1.jsonl").path))
        let opened = try #require(vscode.opened.first)
        #expect(opened.hasSuffix("/project (work).code-workspace|Claude work"))
    }

    @Test func openInVSCodeInTheMainInstanceUsesNoProfile() async throws {
        try makeChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        let chat = try #require(controller.chats.first)
        await controller.openInVSCode(chat, in: try #require(controller.owner(of: chat)))
        #expect(vscode.opened == ["\(project.path)|-"])
        #expect(controller.chats.first?.linkedInto == [])
    }

    @Test func aLiveChatAsksBeforeVSCodeToo() async throws {
        try makeChat()
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, live: [ClaudeSession(id: "c1", status: .idle, since: fixedNow, lastEventAt: fixedNow)])
        let chat = try #require(controller.chats.first)
        await controller.openInVSCode(chat, in: try #require(controller.instances.instances.last))
        let pending = try #require(controller.pendingContinue)
        #expect(pending.destination == .vscode)
        #expect(vscode.opened.isEmpty)
        controller.pendingContinue = nil
        await controller.confirm(pending)
        #expect(vscode.opened.count == 1)
        #expect(launcher.commands.isEmpty)
    }

    @Test func aVSCodeFailureIsReported() async throws {
        try makeChat()
        let failing = FakeVSCode(fails: true)
        let instances = ClaudeInstancesController(
            store: ClaudeInstanceStore(defaults: defaults, home: home),
            aliasFile: ShellAliasFile(url: home.appending(path: ".zshrc")),
            launcher: FakeTerminalLauncher()
        )
        let controller = ChatsController(instances: instances, index: ChatIndex(), launcher: FakeTerminalLauncher(), liveSessions: { [] }, vscode: failing, defaults: defaults, now: { fixedNow })
        await controller.reload()
        await controller.openInVSCode(try #require(controller.chats.first), in: try #require(controller.instances.instances.first))
        #expect(controller.actionError == "Couldn’t open VS Code.")
    }

    @Test func accountFilterShowsOwnAndLinkedChats() async throws {
        try makeChat("m1", in: "alpha")
        try makeChat("m2", modified: fixedNow.addingTimeInterval(-60), in: "beta")
        try makeChat("w1", modified: fixedNow.addingTimeInterval(-120), in: "alpha", configFolder: ".claude-work")
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        #expect(controller.showsAccountFilter)
        let work = try #require(controller.instances.instances.last)
        await controller.link(try #require(controller.chats.first { $0.id == "m2" }), into: work)
        controller.toggleAccount("work")
        #expect(controller.selectedAccount == "work")
        #expect(controller.groups.flatMap(\.chats).map(\.id) == ["m2", "w1"])
        #expect(controller.projectChips.map(\.title) == ["beta", "alpha"])
        controller.toggleAccount("main")
        #expect(controller.groups.flatMap(\.chats).map(\.id).sorted() == ["m1", "m2"])
        let reopened = try await makeController(launcher: FakeTerminalLauncher())
        #expect(reopened.selectedAccount == "main")
        reopened.toggleAccount("main")
        #expect(reopened.selectedAccount == nil)
        #expect(reopened.groups.flatMap(\.chats).count == 3)
    }

    // MARK: Accounts that are off

    @Test func aChatOnlyInAccountsThatAreOffIsNotListed() async throws {
        try makeChat("m1")
        try makeChat("w1", in: "other", configFolder: ".claude-work")
        let controller = try await makeController(launcher: FakeTerminalLauncher(), off: ["work"])
        #expect(controller.groups.flatMap(\.chats).map(\.id) == ["m1"])
        #expect(controller.projectChips.count == 1)
    }

    @Test func aLinkedChatStaysAndOpensInTheAccountOn() async throws {
        try makeChat("w1", configFolder: ".claude-work")
        let controller = try await makeController(launcher: FakeTerminalLauncher(), more: ["dev"])
        let chat = try #require(controller.chats.first)
        for name in ["dev", "main"] {
            await controller.link(chat, into: try #require(controller.instances.instances.first { $0.name == name }))
        }
        try controller.instances.setOn(try #require(controller.instances.instances.first { $0.name == "work" }), false)
        try controller.instances.setOn(try #require(controller.instances.instances.first { $0.name == "dev" }), false)
        let shown = controller.groups.flatMap(\.chats)
        #expect(shown.map(\.id) == ["w1"])
        #expect(shown.first?.owner == "work")
        #expect(Set(shown.first?.linkedInto ?? []) == ["dev", "main"])
        #expect(controller.openAccount(for: shown[0])?.name == "main")
        #expect(controller.accountToOpen(for: shown[0])?.name == "main")
    }

    @Test func aChatOwnedByAnAccountOnKeepsItsTagToOneOff() async throws {
        try makeChat("m1")
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        await controller.link(try #require(controller.chats.first), into: try #require(controller.instances.instances.first { $0.name == "work" }))
        try controller.instances.setOn(try #require(controller.instances.instances.first { $0.name == "work" }), false)
        let chat = try #require(controller.groups.flatMap(\.chats).first)
        #expect(chat.owner == "main")
        #expect(chat.linkedInto == ["work"])
        #expect(controller.openAccount(for: chat)?.name == "main")
    }

    @Test func choosersOfferOnlyAccountsOn() async throws {
        try makeChat("m1")
        let controller = try await makeController(launcher: FakeTerminalLauncher(), more: ["personal"], off: ["personal"])
        let chat = try #require(controller.chats.first)
        #expect(controller.enabledInstances.map(\.name) == ["main", "work"])
        #expect(controller.targets(for: chat).map(\.name) == ["work"])
        #expect(controller.linkTargets(for: chat).map(\.name) == ["work"])
        #expect(controller.showsAccountFilter)
        controller.toggleAccount("personal")
        #expect(controller.groups.flatMap(\.chats).count == 1)
        try controller.instances.setOn(try #require(controller.instances.instances.first { $0.name == "work" }), false)
        #expect(!controller.showsAccountFilter)
        #expect(!controller.showsDefaultAccountMenu)
        #expect(controller.accountToOpen(for: chat) == nil)
    }

    @Test func aDefaultAccountThatIsOffCountsAsUnset() async throws {
        try makeChat("m1")
        let controller = try await makeController(launcher: FakeTerminalLauncher(), more: ["personal"], off: ["personal"])
        let chat = try #require(controller.chats.first)
        controller.setDefaultAccount("personal", forProject: chat.projectDirectoryName)
        #expect(controller.defaultAccount(for: chat) == nil)
        controller.setDefaultAccount("work", forProject: chat.projectDirectoryName)
        #expect(controller.defaultAccount(for: chat)?.name == "work")
    }

    @Test func aDefaultThatIsOffMakesTheWindowAskUntilItIsOnAgain() async throws {
        try makeChat("m1")
        let controller = try await makeController(launcher: FakeTerminalLauncher(), more: ["personal"])
        let chat = try #require(controller.chats.first)
        let personal = try #require(controller.instances.instances.first { $0.name == "personal" })
        controller.setDefaultAccount("personal", forProject: chat.projectDirectoryName)
        #expect(controller.accountToOpen(for: chat)?.name == "personal")
        try controller.instances.setOn(personal, false)
        #expect(controller.accountToOpen(for: chat) == nil)
        try controller.instances.setOn(personal, true)
        #expect(controller.accountToOpen(for: chat)?.name == "personal")
    }

    @Test func theWindowAsksWhenTheOwnerIsOnAndSeveralAccountsAre() async throws {
        try makeChat("m1")
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        let chat = try #require(controller.chats.first)
        #expect(controller.accountToOpen(for: chat) == nil)
        #expect(controller.openAccount(for: chat)?.name == "main")
    }

    @Test func theDefaultComesBeforeTheOwnerOffRule() async throws {
        try makeChat("w1", configFolder: ".claude-work")
        let controller = try await makeController(launcher: FakeTerminalLauncher(), more: ["dev"])
        let chat = try #require(controller.chats.first)
        await controller.link(chat, into: try #require(controller.instances.instances.first { $0.name == "main" }))
        await controller.link(chat, into: try #require(controller.instances.instances.first { $0.name == "dev" }))
        try controller.instances.setOn(try #require(controller.instances.instances.first { $0.name == "work" }), false)
        let linked = try #require(controller.groups.flatMap(\.chats).first)
        controller.setDefaultAccount("dev", forProject: linked.projectDirectoryName)
        #expect(controller.accountToOpen(for: linked)?.name == "dev")
    }

    @Test func theNoteUnderTheListSaysWhyThereIsNoOtherAccount() async throws {
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        try controller.instances.setOn(try #require(controller.instances.instances.first { $0.name == "work" }), false)
        #expect(controller.noOtherAccountNotice == ChatsText.otherAccountsOff)
    }

    @Test func theChatRuleIsPure() {
        let main = ClaudeInstance.main(home: home), work = ClaudeInstance.extra(named: "work", home: home)
        #expect(!ChatAccounts.isListed(owner: "personal", linkedInto: [], enabled: [main, work]))
        #expect(ChatAccounts.isListed(owner: "personal", linkedInto: ["work"], enabled: [main, work]))
        #expect(ChatAccounts.openAccount(owner: "personal", linkedInto: ["work", "main"], enabled: [main, work]) == main)
        #expect(ChatAccounts.openAccount(owner: "work", linkedInto: ["main"], enabled: [main, work]) == work)
        #expect(ChatAccounts.openAccount(owner: "personal", linkedInto: [], enabled: [main]) == nil)
    }

    @Test func anUnknownAccountFiltersNothing() async throws {
        try makeChat("m1")
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        controller.toggleAccount("gone")
        #expect(controller.groups.flatMap(\.chats).map(\.id) == ["m1"])
    }

    @Test func theDefaultBelongsToTheProject() async throws {
        try makeChat("a1", in: "alpha")
        try makeChat("a2", modified: fixedNow.addingTimeInterval(-60), in: "alpha")
        try makeChat("b1", modified: fixedNow.addingTimeInterval(-120), in: "beta")
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        let work = try #require(controller.instances.instances.last)
        let a1 = try #require(controller.chats.first { $0.id == "a1" })
        #expect(controller.defaultAccount(for: a1) == nil)
        controller.setDefaultAccount("work", forProject: a1.projectDirectoryName)
        #expect(controller.defaultAccount(for: try #require(controller.chats.first { $0.id == "a2" })) == work)
        #expect(controller.defaultAccount(for: try #require(controller.chats.first { $0.id == "b1" })) == nil)
        let reopened = try await makeController(launcher: FakeTerminalLauncher())
        #expect(reopened.defaultAccount(for: a1)?.name == "work")
        reopened.setDefaultAccount(nil, forProject: a1.projectDirectoryName)
        #expect(reopened.defaultAccount(for: a1) == nil)
        #expect(defaults.dictionary(forKey: ChatsController.defaultAccountsKey)?.isEmpty ?? true)
    }

    // MARK: Control Room's move to another account (dialogs spec §5)

    /// The chat as the account that runs it has it: its own, or linked there, whatever the window lists.
    @Test func aChatToMoveIsFoundWhereItRuns() async throws {
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        try makeChat(modified: fixedNow.addingTimeInterval(-90 * 86_400))
        let work = try #require(controller.instances.instances.last)
        let chat = try #require(await controller.chat("c1", on: "main"))
        #expect(chat.owner == "main" && chat.cwd == project.path)
        #expect(await controller.chat("c1", on: "work") == nil)
        #expect(await controller.chat("c2", on: "main") == nil)
        #expect(controller.prepare(chat, toContinueOn: work) == nil)
        let linked = try #require(await controller.chat("c1", on: "work"))
        #expect(linked.owner == "main" && linked.linkedInto == ["work"])
        #expect(controller.chats.isEmpty, "the window's list is its own")
    }

    @Test func anAlreadyLinkedChatIsNotLinkedAgain() async throws {
        try makeChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        let (main, work) = try (#require(controller.instances.instances.first), #require(controller.instances.instances.last))
        let chat = try #require(await controller.chat("c1", on: "main"))
        #expect(controller.prepare(chat, toContinueOn: work) == nil)
        let transcripts = [main, work].map { $0.projectsDirectory.appending(path: "-project/c1.jsonl") }
        let files = transcripts.map(ChatLinker.fileIdentity)
        #expect(files[0] != nil && files[0] == files[1])
        let links = ChatLinkStore(defaults: defaults).links
        #expect(links == ["work/c1"])

        // Continued there and back: the same file, the same link.
        let again = try #require(await controller.chat("c1", on: "work"))
        #expect(controller.prepare(again, toContinueOn: work) == nil)
        #expect(controller.prepare(again, toContinueOn: main) == nil)
        #expect(transcripts.map(ChatLinker.fileIdentity) == files)
        #expect(ChatLinkStore(defaults: defaults).links == links)
        #expect(await controller.chat("c1", on: "main")?.owner == "main")
    }

    @Test func aChatThatCannotGoOnThereSaysWhy() async throws {
        try makeChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        let work = try #require(controller.instances.instances.last)
        let chat = try #require(await controller.chat("c1", on: "main"))
        // work has its own transcript with this ID.
        try makeChat(title: "Another", configFolder: ".claude-work")
        #expect(controller.prepare(chat, toContinueOn: work) == .conflict(target: "work"))
        try FileManager.default.removeItem(at: home.appending(path: ".claude-work/projects/-project/c1.jsonl"))
        try FileManager.default.removeItem(at: project)
        #expect(controller.prepare(chat, toContinueOn: work) == .chatFolderMissing)
        #expect(ChatLinkStore(defaults: defaults).links.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: ".claude-work/projects/-project/c1.jsonl").path))
    }

    /// Between its old terminal's end and its new one's start the chat reads as not open: a click in the window would be
    /// a second writer.
    @Test func theWindowLeavesAChatThatMovesAlone() async throws {
        try makeChat("c1")
        try makeChat("c2", modified: fixedNow.addingTimeInterval(-60))
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher)
        let work = try #require(controller.instances.instances.last)
        let (c1, c2) = (controller.chats[0], controller.chats[1])
        #expect(controller.beginMoving("c1"))
        await controller.continueChat(c1, in: work)
        #expect(controller.actionError == "Control Room is opening this chat.")
        // Asked before the move began, answered during it.
        await controller.confirm(ChatsController.PendingContinue(chat: c1, target: work, hostName: "Terminal"))
        await controller.attachOrContinue(ChatsController.PendingContinue(chat: c1, target: work, hostName: "Terminal", inTmux: true))
        #expect(launcher.commands.isEmpty && ChatLinkStore(defaults: defaults).links.isEmpty)
        await controller.continueChat(c2, in: work)
        #expect(launcher.commands.count == 1 && controller.actionError == nil)
        controller.finishMoving("c1")
        await controller.continueChat(c1, in: work)
        #expect(launcher.commands.count == 2)
    }

    /// Its `claude` still starting, in tmux or in plain Terminal: Control Room would start it beside itself. It may once the
    /// chat reported, or half a minute later when it never did.
    @Test(arguments: [true, false]) func aChatTheWindowIsOpeningIsNotMoved(inTmux: Bool) async throws {
        try makeChat()
        let tmux = FakeWorkdeckTmux()
        var live: [ClaudeSession] = [], now = fixedNow
        let controller = try await makeController(
            launcher: FakeTerminalLauncher(), liveSessions: { live }, tmux: tmux, settings: tmuxSetting(inTmux), now: { now }
        )
        let work = try #require(controller.instances.instances.last)
        var began: [Bool] = []
        tmux.runGate = { began.append(controller.beginMoving("c1")) }
        await controller.continueChat(controller.chats[0], in: work)
        #expect(began == (inTmux ? [false] : []))
        #expect(!controller.beginMoving("c1"), "it has not reported")
        #expect(controller.beginMoving("c2"))
        // Resumed, with no prompt yet.
        var resumed = liveSession()
        resumed.isBlank = true
        live = [resumed]
        #expect(controller.beginMoving("c1"))
        controller.finishMoving("c1")

        live = []
        now += 60
        await controller.continueChat(controller.chats[0], in: work)
        now += 29
        #expect(!controller.beginMoving("c1"))
        now += 1
        #expect(controller.beginMoving("c1"))
    }

    /// VS Code opens the folder only, and Terminal did not open: no `claude` starts there.
    @Test(arguments: [true, false]) func aChatNoTerminalOpenedMayBeMoved(inVSCode: Bool) async throws {
        try makeChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher(fails: true))
        let work = try #require(controller.instances.instances.last)
        await controller.continueChat(controller.chats[0], in: work, destination: inVSCode ? .vscode : .terminal)
        #expect(vscode.opened.count == (inVSCode ? 1 : 0))
        #expect(controller.beginMoving("c1"))
    }

    /// Resumed, with no prompt yet: the session store lists no such chat, so neither does the window, and it is open all
    /// the same. A click asks.
    @Test(arguments: [true, false]) func aResumedChatWithoutAPromptIsOpen(inTmux: Bool) async throws {
        try makeChat()
        var resumed = liveSession()
        resumed.isBlank = true
        let tmux = FakeWorkdeckTmux()
        if inTmux { tmux.names = ["c1": "c1"] }
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, live: [resumed], tmux: tmux, settings: tmuxSetting(true))
        let work = try #require(controller.instances.instances.last)
        let chat = controller.chats[0]
        #expect(controller.liveSession(of: chat) == nil && controller.tmuxName(of: chat) == nil && !controller.canContinueWithAnotherAccount(chat))
        #expect(controller.livePIDs == [4242])
        await controller.continueChat(chat, in: work)
        let pending = try #require(controller.pendingContinue)
        #expect(pending.inTmux == inTmux)
        #expect(tmux.runs.isEmpty && launcher.commands.isEmpty)
        if inTmux {
            await controller.attachOrContinue(pending)
            #expect(tmux.attached == ["c1"] && tmux.runs.isEmpty && launcher.commands.isEmpty)
        }
    }

    /// A new chat opens in the repository, so its Default Account is what counts, not the worktree's.
    @Test func aMovedChatSetsItsProjectsDefault() async throws {
        try makeChat("c1")
        try makeChat("w1", in: "project/.claude/worktrees/fix")
        try makeChat("w2", in: "other/.claude/worktrees/fix")
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        await controller.setDefaultAccount("work", forProjectOfChat: "c1", on: "main")
        #expect(controller.defaultAccounts == ["-project": "work"])
        await controller.setDefaultAccount("main", forProjectOfChat: "w1", on: "main")
        #expect(controller.defaultAccounts == ["-project": "main"])
        // No chat ran in the repository itself: it is kept by the name Claude Code will give it, where the New chat card
        // looks, and never by the worktree's, which is a branch's.
        await controller.setDefaultAccount("work", forProjectOfChat: "w2", on: "main")
        let repository = home.appending(path: "other")
        let key = ChatDefaultAccounts.projectDirectoryName(of: repository, in: controller.chats)
        #expect(key.hasSuffix("-other"))
        #expect(controller.defaultAccounts == ["-project": "main", key: "work"])
        #expect(!controller.defaultAccounts.keys.contains { $0.contains("fix") })
        let folders = NotesFolderSource(index: ChatIndex(), instances: { controller.instances.instances }, liveCwds: { [] })
        #expect(await folders.projectDirectoryName(of: repository) == key)
        await controller.setDefaultAccount("work", forProjectOfChat: "gone", on: "main")
        #expect(controller.defaultAccounts.count == 2)
    }

    @Test func aDefaultForAMissingInstanceIsIgnored() async throws {
        try makeChat()
        defaults.set(["-project": "gone"], forKey: ChatsController.defaultAccountsKey)
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        let chat = try #require(controller.chats.first)
        #expect(chat.projectDirectoryName == "-project")
        #expect(controller.defaultAccount(for: chat) == nil)
        #expect(controller.defaultAccounts == ["-project": "gone"])
    }

    @Test func aDefaultStillWarnsForALiveChat() async throws {
        try makeChat()
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, live: [ClaudeSession(id: "c1", status: .idle, since: fixedNow, lastEventAt: fixedNow)])
        let chat = try #require(controller.chats.first)
        controller.setDefaultAccount("work", forProject: chat.projectDirectoryName)
        await controller.continueChat(chat, in: try #require(controller.defaultAccount(for: chat)))
        #expect(controller.pendingContinue?.target.name == "work")
        #expect(launcher.commands.isEmpty)
    }

    @Test func oneInstanceHasNoDefaultMenu() async throws {
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        #expect(controller.showsDefaultAccountMenu)
        controller.instances.remove(try #require(controller.instances.instances.last))
        #expect(!controller.showsDefaultAccountMenu)
    }

    @Test func focusingAChatHiddenByTheAccountFilterClearsIt() async throws {
        try makeChat("m1", in: "alpha")
        try makeChat("w1", modified: fixedNow.addingTimeInterval(-60), in: "beta", configFolder: ".claude-work")
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        controller.toggleAccount("work")
        await controller.focus(onChat: "w1")
        #expect(controller.selectedAccount == "work")
        await controller.focus(onChat: "m1")
        #expect(controller.selectedAccount == nil)
        #expect(controller.visibleProject == "-alpha")
    }

    @Test func aRepeatedOpenRightAfterTheFirstIsIgnored() async throws {
        try makeChat()
        var clock = fixedNow
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, now: { clock })
        let chat = try #require(controller.chats.first)
        let work = try #require(controller.instances.instances.last)
        await controller.continueChat(chat, in: work)
        await controller.continueChat(try #require(controller.chats.first), in: work)
        #expect(launcher.commands.count == 1 && controller.actionError == nil)
        clock = fixedNow.addingTimeInterval(ChatsController.reportWait)
        await controller.continueChat(try #require(controller.chats.first), in: work)
        #expect(launcher.commands.count == 2)
    }

    /// A slow `claude` tells of itself only later, and the chat reads as not open until then: another would write it too. From
    /// the open-chat alert as well, which may be older than that start.
    @Test(arguments: [true, false]) func aChatThatHasNotReportedIsNotOpenedAgain(inTmux: Bool) async throws {
        try makeChat()
        var clock = fixedNow, live = [liveSession()]
        let (launcher, tmux) = (FakeTerminalLauncher(), FakeWorkdeckTmux())
        let controller = try await makeController(
            launcher: launcher, liveSessions: { live }, tmux: tmux, settings: tmuxSetting(inTmux), now: { clock }
        )
        let work = try #require(controller.instances.instances.last)
        await controller.continueChat(controller.chats[0], in: work)
        let pending = try #require(controller.pendingContinue)
        live = []
        await controller.continueChat(controller.chats[0], in: work)
        #expect(launcher.commands.count + tmux.runs.count == 1)

        clock += ChatsController.reportWait - 1
        await controller.continueChat(controller.chats[0], in: work)
        #expect(launcher.commands.count + tmux.runs.count == 1)
        #expect(controller.actionError == "This chat was opened a moment ago. If it did not start, try again in half a minute.")
        controller.actionError = nil
        await controller.confirm(pending)
        #expect(launcher.commands.count + tmux.runs.count == 1 && controller.actionError != nil)

        clock += 1
        await controller.confirm(pending)
        #expect(launcher.commands.count + tmux.runs.count == 2 && controller.actionError == nil)
    }

    /// It reported and was quit again at once: it is not being opened any more, here or for Control Room. The end of its last
    /// process, told late, is no report of the new one.
    @Test func aChatThatReportedAndEndedOpensAgain() async throws {
        try makeChat()
        var clock = fixedNow
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, now: { clock })
        let work = try #require(controller.instances.instances.last)
        await controller.continueChat(controller.chats[0], in: work)
        clock += ChatsController.repeatOpenInterval
        controller.noteReports([hookEvent(.sessionEnd, at: 0, session: "c1"), hookEvent(.sessionStart, at: 1, session: "c2")])
        #expect(!controller.beginMoving("c1"))
        controller.noteReports([hookEvent(.sessionStart, at: 1, session: "c1")])
        #expect(controller.beginMoving("c1"))
        controller.finishMoving("c1")
        await controller.continueChat(controller.chats[0], in: work)
        #expect(launcher.commands.count == 2 && controller.actionError == nil)
    }

    /// A worktree's folder is named after its branch, and Copy Diagnostics hands the log on.
    @Test func theLogHoldsNoFolder() async throws {
        try makeChat("5ec7e700", in: "secret-branch")
        let started = Date()
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        let work = try #require(controller.instances.instances.last)
        await controller.link(controller.chats[0], into: work)
        await controller.unlink(controller.chats[0], from: work)
        await controller.continueChat(controller.chats[0], in: work)
        await controller.newChat(in: try #require(controller.groups.first), on: work)
        let lines = await Task.detached { DiagnosticsReport.recentLogLines(since: started) }.value.filter { $0.contains("[chats] ") }
        let told = lines.compactMap { $0.split(separator: "[chats] ").last.map(String.init) }
        for line in ["Linked chat 5ec7e700 into work", "Unlinked chat 5ec7e700 from work", "Opened Terminal for new chat in work"] {
            #expect(told.contains(line))
        }
        #expect(!lines.contains { $0.contains("secret-branch") })
    }

    @Test func aNewChatInAProjectOpensTerminalWithoutResume() async throws {
        try makeChat()
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher)
        let group = try #require(controller.groups.first)
        let work = try #require(controller.instances.instances.last)
        #expect(controller.projectFolder(of: group) == project)
        await controller.newChat(in: group, on: work)
        #expect(launcher.commands == [try #require(ShellCommand.claude(work, in: project))])
        #expect(controller.chats.first?.linkedInto == [])
    }

    @Test func aNewChatInVSCodeUsesTheAccountsWindow() async throws {
        try makeChat()
        var clock = fixedNow
        let controller = try await makeController(launcher: FakeTerminalLauncher(), now: { clock })
        let group = try #require(controller.groups.first)
        await controller.newChat(in: group, on: try #require(controller.instances.instances.first), destination: .vscode)
        #expect(vscode.opened == ["\(project.path)|-"])
        clock = fixedNow.addingTimeInterval(ChatsController.repeatOpenInterval)
        await controller.newChat(in: group, on: try #require(controller.instances.instances.last), destination: .vscode)
        #expect(vscode.opened.last?.hasSuffix("/project (work).code-workspace|Claude work") == true)
    }

    @Test func aNewChatNeedsTheProjectFolder() async throws {
        try makeChat()
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher)
        try FileManager.default.removeItem(at: project)
        await controller.reload()
        let group = try #require(controller.groups.first)
        #expect(controller.projectFolder(of: group) == nil)
        await controller.newChat(in: group, on: try #require(controller.instances.instances.last))
        #expect(launcher.commands.isEmpty)
    }

    @Test func aRepeatedNewChatRightAfterTheFirstIsIgnored() async throws {
        try makeChat()
        var clock = fixedNow
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, now: { clock })
        let group = try #require(controller.groups.first)
        let work = try #require(controller.instances.instances.last)
        await controller.newChat(in: group, on: work)
        await controller.newChat(in: group, on: work)
        #expect(launcher.commands.count == 1)
        // A chat of the same project is a different open.
        await controller.continueChat(try #require(controller.chats.first), in: work)
        #expect(launcher.commands.count == 2)
        clock = fixedNow.addingTimeInterval(ChatsController.repeatOpenInterval)
        await controller.newChat(in: group, on: work)
        #expect(launcher.commands.count == 3)
    }

    @Test func aMissingProjectFolderCannotBeOpened() async throws {
        try makeChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher())
        let chat = try #require(controller.chats.first)
        #expect(controller.projectExists(chat))
        try FileManager.default.removeItem(at: project)
        await controller.reload()
        #expect(!controller.projectExists(try #require(controller.chats.first)))
    }

    // MARK: Workdeck's tmux (CLI spec §6.1, §6.2)

    @Test func aChatInTmuxIsTaggedAndAttaches() async throws {
        try makeChat("c1")
        try makeChat("c2", modified: fixedNow.addingTimeInterval(-60))
        var clock = fixedNow
        let tmux = FakeWorkdeckTmux()
        tmux.names = ["c1": "c1"]
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, live: [liveSession("c1"), liveSession("c2", pid: 4343)], tmux: tmux, now: { clock })
        #expect(controller.livePIDs == [4242, 4343])
        await controller.refreshTmux()
        #expect(tmux.refreshes == 1)
        let inTmux = try #require(controller.chats.first { $0.id == "c1" })
        let elsewhere = try #require(controller.chats.first { $0.id == "c2" })
        #expect(controller.tmuxName(of: inTmux) == "c1")
        #expect(controller.tmuxName(of: elsewhere) == nil)
        await controller.attach(inTmux)
        #expect(tmux.attached == ["c1"])
        // A double click attaches once; a chat open elsewhere has nothing to attach to.
        await controller.attach(inTmux)
        await controller.attach(elsewhere)
        #expect(tmux.attached == ["c1"])
        // A session that has just ended: the panes are listed again, so the row offers Terminal; nothing else opens.
        clock = fixedNow.addingTimeInterval(ChatsController.repeatOpenInterval)
        tmux.attachResult = false
        #expect(await controller.attach(inTmux) == false)
        #expect(tmux.attached == ["c1", "c1"])
        #expect(tmux.refreshes == 2)
        // The row's next click right away is a new request, not the second half of a double click.
        await controller.attach(inTmux)
        #expect(tmux.attached == ["c1", "c1", "c1"])
        tmux.names = [:]
        await controller.continueChat(inTmux, in: try #require(controller.instances.instances.last))
        #expect(controller.pendingContinue?.inTmux == false)
        #expect(launcher.commands.isEmpty)
        #expect(tmux.runs.isEmpty)
    }

    @Test func withoutTmuxNoPanesAreListed() async throws {
        try makeChat()
        let tmux = FakeWorkdeckTmux()
        tmux.isAvailable = false
        let controller = try await makeController(launcher: FakeTerminalLauncher(), live: [liveSession()], tmux: tmux)
        await controller.refreshTmux()
        #expect(tmux.refreshes == 0)
        let without = try await makeController(launcher: FakeTerminalLauncher(), live: [liveSession()])
        await without.refreshTmux()
        #expect(without.tmuxName(of: try #require(without.chats.first)) == nil)
    }

    @Test func continuingAChatInTmuxWithAnotherAccountAsks() async throws {
        try makeChat(title: "Secret plans")
        let tmux = FakeWorkdeckTmux()
        tmux.names = ["c1": "c1"]
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, live: [liveSession()], tmux: tmux, settings: tmuxSetting(true))
        let chat = try #require(controller.chats.first)
        let work = try #require(controller.instances.instances.last)
        await controller.continueChat(chat, in: work)
        let pending = try #require(controller.pendingContinue)
        #expect(pending.inTmux)
        #expect(tmux.runs.isEmpty)
        #expect(tmux.attached.isEmpty)
        #expect(launcher.commands.isEmpty)
        // Attach to It. Tapping a button dismisses the alert, which clears the pending value before the action runs.
        controller.pendingContinue = nil
        await controller.attach(pending.chat)
        #expect(tmux.attached == ["c1"])
        // Continue Anyway: linked first, exactly as in plain Terminal, then a separate session next to the open one.
        let link = work.projectsDirectory.appending(path: "-project/c1.jsonl")
        var linkedWhenRun = false
        tmux.runGate = { linkedWhenRun = FileManager.default.fileExists(atPath: link.path) }
        await controller.confirm(pending)
        #expect(linkedWhenRun)
        let command = try #require(ShellCommand.claude(work, in: project, resuming: "c1", trueColorInTmux: true))
        #expect(tmux.runs == [.init(command: command, baseName: "c1", directory: project)])
        #expect(tmux.started == ["c1-2"])
        #expect(controller.chats.first?.linkedInto == ["work"])
        #expect(launcher.commands.isEmpty)
        #expect(!tmux.runs.contains { "\($0)".contains("Secret") })
    }

    @Test func aChatInTmuxContinuesWithAnotherAccountFromItsMenu() async throws {
        try makeChat("c1")
        try makeChat("c2", modified: fixedNow.addingTimeInterval(-60))
        let tmux = FakeWorkdeckTmux()
        tmux.names = ["c1": "c1"]
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, live: [liveSession("c1"), liveSession("c2", pid: 4343)], tmux: tmux, settings: tmuxSetting(false))
        let chat = try #require(controller.chats.first { $0.id == "c1" })
        let work = try #require(controller.instances.instances.last)
        // Attach takes Terminal's place, so the menu offers the accounts.
        #expect(controller.canContinueWithAnotherAccount(chat))
        #expect(!controller.canContinueWithAnotherAccount(try #require(controller.chats.first { $0.id == "c2" })))
        await controller.continueChat(chat, in: work)
        #expect(controller.pendingContinue?.inTmux == true)
        // Cancel.
        controller.pendingContinue = nil
        #expect(launcher.commands.isEmpty)
        #expect(tmux.attached.isEmpty)
        // Continue Anyway, with the switch off: plain Terminal, linked first.
        await controller.continueChat(chat, in: work)
        let pending = try #require(controller.pendingContinue)
        controller.pendingContinue = nil
        await controller.confirm(pending)
        #expect(launcher.commands == [try #require(ShellCommand.claude(work, in: project, resuming: "c1"))])
        #expect(controller.chats.first { $0.id == "c1" }?.linkedInto == ["work"])
        #expect(tmux.runs.isEmpty)
        // With one account there is no other to continue with.
        controller.instances.remove(work)
        #expect(!controller.canContinueWithAnotherAccount(chat))
    }

    @Test func attachToItContinuesAChatWhoseSessionHasEnded() async throws {
        try makeChat()
        var clock = fixedNow
        let tmux = FakeWorkdeckTmux()
        tmux.names = ["c1": "c1"]
        let launcher = FakeTerminalLauncher()
        var live = [liveSession()]
        let controller = try await makeController(launcher: launcher, liveSessions: { live }, tmux: tmux, settings: tmuxSetting(true), now: { clock })
        let work = try #require(controller.instances.instances.last)
        await controller.continueChat(try #require(controller.chats.first), in: work)
        let pending = try #require(controller.pendingContinue)
        #expect(pending.inTmux)
        // Still running: Attach to It attaches, after listing the panes again.
        await controller.attachOrContinue(pending)
        #expect(controller.pendingContinue == nil)
        #expect(tmux.refreshes == 1)
        #expect(tmux.attached == ["c1"])
        // Still running, but Terminal did not open: nothing is continued beside it.
        clock = fixedNow.addingTimeInterval(ChatsController.repeatOpenInterval)
        tmux.attachResult = false
        await controller.attachOrContinue(pending)
        #expect(tmux.attached == ["c1", "c1"])
        #expect(tmux.runs.isEmpty)
        #expect(launcher.commands.isEmpty)
        // Not listed, and its session is open: a listing can leave a running chat out (the socket's file is gone, or another
        // server has its place). It is asked about again, as one open elsewhere.
        tmux.names = [:]
        await controller.attachOrContinue(pending)
        #expect(tmux.runs.isEmpty && launcher.commands.isEmpty, "a second writer")
        #expect(controller.pendingContinue?.chat.id == "c1" && controller.pendingContinue?.inTmux == false)
        #expect(controller.pendingContinue?.target == work && controller.chats.first?.linkedInto == [])
        // Ended since the alert opened: the chat is no longer open, so it continues.
        live = []
        await controller.attachOrContinue(pending)
        #expect(controller.pendingContinue == nil)
        #expect(tmux.attached == ["c1", "c1"])
        #expect(tmux.runs == [.init(command: try #require(ShellCommand.claude(work, in: project, resuming: "c1", trueColorInTmux: true)), baseName: "c1", directory: project)])
        #expect(tmux.started == ["c1"])
        #expect(controller.chats.first?.linkedInto == ["work"])
        #expect(launcher.commands.isEmpty)
    }

    /// Workdeck's tmux hangs, so long that its socket refuses a connection: the chat runs there all the same, and nothing is
    /// started beside it, which would be a second writer of its transcript. Once its session is gone it continues.
    @Test func attachToItStartsNothingBesideAHungTmux() async throws {
        try makeChat()
        let (fake, server) = (try FakeTmux(), try PrivateSocket())
        fake.sessions = ["c1"]
        fake.panePIDs = ["c1": 4242]
        let running = LockedValue(true)
        let (launcher, attaching) = (FakeTerminalLauncher(), FakeTerminalLauncher())
        let tmux = WorkdeckTmuxController(
            tmux: { fake.binary },
            starter: TmuxServerStarter(supportDirectory: home.appending(path: "Support"), runner: NoServerStart(), environment: [:], isExecutable: { _ in false }, call: { _ in nil }),
            workdeck: URL(filePath: "/Applications/Workdeck.app/Contents/Helpers/workdeck"),
            launcher: attaching, scripts: FakeScriptRunner(), scriptFolder: home.appending(path: "Scripts"),
            call: fake.call, parentPID: { _ in nil }, isRunning: { $0 == fake.serverPID && running.value }, workspace: FakeWorkspace(), socket: server.url
        )
        var clock = fixedNow
        var live = [liveSession()]
        let controller = try await makeController(launcher: launcher, liveSessions: { live }, tmux: tmux, now: { clock })
        await controller.refreshTmux()
        let work = try #require(controller.instances.instances.last)
        await controller.continueChat(try #require(controller.chats.first), in: work)
        let pending = try #require(controller.pendingContinue)
        #expect(pending.inTmux)

        fake.sessions = nil
        try server.fill()
        await controller.attachOrContinue(pending)
        #expect(launcher.commands.isEmpty, "a second writer")
        #expect(attaching.commands.isEmpty && controller.chats.first?.linkedInto == [])

        running.value = false
        live = []
        clock = fixedNow.addingTimeInterval(ChatsController.repeatOpenInterval)
        await controller.attachOrContinue(pending)
        #expect(launcher.commands.count == 1)
    }

    @Test func aChatOpenElsewhereKeepsTheTwoButtonAlert() async throws {
        try makeChat()
        let tmux = FakeWorkdeckTmux()
        let controller = try await makeController(launcher: FakeTerminalLauncher(), live: [liveSession()], tmux: tmux, settings: tmuxSetting(true))
        await controller.continueChat(try #require(controller.chats.first), in: try #require(controller.instances.instances.last))
        let pending = try #require(controller.pendingContinue)
        #expect(!pending.inTmux)
    }

    @Test func withTheSwitchOnChatsRunInTmux() async throws {
        try makeChat(title: "Secret plans")
        var clock = fixedNow
        let tmux = FakeWorkdeckTmux()
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, tmux: tmux, settings: tmuxSetting(true), now: { clock })
        let chat = try #require(controller.chats.first)
        let work = try #require(controller.instances.instances.last)
        await controller.continueChat(chat, in: work)
        let resumed = try #require(tmux.runs.first)
        #expect(resumed == .init(command: try #require(ShellCommand.claude(work, in: project, resuming: "c1", trueColorInTmux: true)), baseName: "c1", directory: project))
        #expect(resumed.command.contains("CLAUDE_CODE_TMUX_TRUECOLOR=1"))
        #expect(controller.chats.first?.linkedInto == ["work"])
        await controller.newChat(in: try #require(controller.groups.first), on: work)
        #expect(tmux.runs.count == 2)
        let new = try #require(tmux.runs.last)
        #expect(UUID(uuidString: new.baseName) != nil)
        #expect(new.baseName == new.baseName.lowercased())
        #expect(new.command == ShellCommand.claude(work, in: project, sessionID: new.baseName, trueColorInTmux: true))
        #expect(new.command.contains("--session-id \(new.baseName)"))
        #expect(new.command.contains("CLAUDE_CODE_TMUX_TRUECOLOR=1"))
        #expect(new.directory == project)
        #expect(tmux.started == ["c1", new.baseName])
        #expect(launcher.commands.isEmpty)
        #expect(!tmux.runs.contains { "\($0)".contains("Secret") })
        // VS Code is no Terminal chat: it opens as before.
        clock = fixedNow.addingTimeInterval(ChatsController.reportWait)
        await controller.openInVSCode(try #require(controller.chats.first), in: work)
        #expect(vscode.opened.count == 1)
        #expect(tmux.runs.count == 2)
    }

    @Test func aClickWhileAChatStartsInTmuxIsIgnored() async throws {
        try makeChat()
        var clock = fixedNow
        let tmux = FakeWorkdeckTmux()
        let entered = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        // Only the first run waits: a second one would fail the test, never hang it.
        var held = false
        tmux.runGate = {
            guard !held else { return }
            held = true
            entered.continuation.yield()
            for await _ in gate.stream { break }
        }
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, tmux: tmux, settings: tmuxSetting(true), now: { clock })
        let chat = try #require(controller.chats.first)
        let work = try #require(controller.instances.instances.last)
        let first = Task { await controller.continueChat(chat, in: work) }
        for await _ in entered.stream { break }
        // Starting Workdeck's tmux can outlast the double-click interval.
        clock = fixedNow.addingTimeInterval(ChatsController.repeatOpenInterval + 5)
        await controller.continueChat(chat, in: work)
        #expect(tmux.runs.count == 1)
        gate.continuation.yield()
        await first.value
        #expect(tmux.started == ["c1"])
        #expect(launcher.commands.isEmpty)
    }

    @Test func withoutTmuxTheSwitchFallsBackToTerminal() async throws {
        try makeChat()
        let tmux = FakeWorkdeckTmux()
        tmux.isAvailable = false
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, tmux: tmux, settings: tmuxSetting(true))
        let work = try #require(controller.instances.instances.last)
        await controller.continueChat(try #require(controller.chats.first), in: work)
        await controller.newChat(in: try #require(controller.groups.first), on: work)
        #expect(tmux.runs.isEmpty)
        #expect(launcher.commands == [
            try #require(ShellCommand.claude(work, in: project, resuming: "c1")),
            try #require(ShellCommand.claude(work, in: project)),
        ])
    }

    @Test func aChatThatDoesNotStartInTmuxOpensInTerminal() async throws {
        try makeChat()
        let tmux = FakeWorkdeckTmux()
        tmux.runSucceeds = false
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, tmux: tmux, settings: tmuxSetting(true))
        let work = try #require(controller.instances.instances.last)
        await controller.continueChat(try #require(controller.chats.first), in: work)
        await controller.newChat(in: try #require(controller.groups.first), on: work)
        #expect(tmux.runs.count == 2)
        #expect(launcher.commands == [
            try #require(ShellCommand.claude(work, in: project, resuming: "c1")),
            try #require(ShellCommand.claude(work, in: project)),
        ])
        #expect(controller.chats.first?.linkedInto == ["work"])
    }

    @Test func withTheSwitchOffNothingChanges() async throws {
        try makeChat()
        let tmux = FakeWorkdeckTmux()
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, tmux: tmux, settings: tmuxSetting(false))
        let work = try #require(controller.instances.instances.last)
        await controller.continueChat(try #require(controller.chats.first), in: work)
        await controller.newChat(in: try #require(controller.groups.first), on: work)
        #expect(tmux.runs.isEmpty)
        #expect(launcher.commands == [
            try #require(ShellCommand.claude(work, in: project, resuming: "c1")),
            try #require(ShellCommand.claude(work, in: project)),
        ])
    }

    // MARK: Ending a chat (end chat spec)

    /// The chat c1 in the session c1, by its process.
    private func tmuxWithChat() -> FakeWorkdeckTmux {
        let tmux = FakeWorkdeckTmux()
        tmux.names = ["c1": "c1"]
        tmux.panePIDs = ["c1": 4242]
        return tmux
    }

    private let endText = "Text typed in it and not sent is lost. The chat stays in Chats, and you can continue it."

    @Test func onlyAChatInTmuxCanBeEnded() async throws {
        try makeChat("c1")
        try makeChat("c2", modified: fixedNow.addingTimeInterval(-60))
        try makeChat("c3", modified: fixedNow.addingTimeInterval(-120))
        let tmux = tmuxWithChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher(), live: [liveSession("c1"), liveSession("c2", pid: 4343)], tmux: tmux)
        await controller.refreshTmux()
        #expect(controller.chats.map(controller.canEnd) == [true, false, false])
        for chat in controller.chats.dropFirst() {
            await controller.askToEnd(chat)
            #expect(controller.pendingEnd == nil)
        }
        // Open, but not in tmux; and not open at all.
        #expect(controller.endError == "The chat is no longer in that terminal.")
        #expect(tmux.endRequests.isEmpty)
    }

    /// Resumed and not written to since: no row shows it as live, and its agent runs.
    @Test func aResumedChatInTmuxCanBeEnded() async throws {
        try makeChat()
        var resumed = liveSession()
        resumed.isBlank = true
        let tmux = tmuxWithChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher(), live: [resumed], tmux: tmux)
        #expect(controller.canEnd(controller.chats[0]))
        await controller.askToEnd(controller.chats[0])
        await controller.confirmEnd(try #require(controller.pendingEnd))
        #expect(tmux.endRequests == ["c1"])
    }

    @Test func endingEndsItsSessionOnce() async throws {
        try makeChat(title: "Secret plans")
        let tmux = tmuxWithChat()
        tmux.names["other"] = "other"
        let controller = try await makeController(launcher: FakeTerminalLauncher(), live: [liveSession()], tmux: tmux)
        let chat = controller.chats[0]
        await controller.askToEnd(chat)
        #expect(tmux.refreshes == 1 && tmux.endRequests.isEmpty)
        let question = try #require(controller.pendingEnd)
        #expect(question.end == ChatEnd(chat: "c1", session: "c1", process: 4242, state: .idle, isShared: false))
        #expect(ChatsText.endMessage(question) == "Secret plans\n\n" + endText)
        #expect(!"\(question)".contains("Secret") && !String(reflecting: question).contains("Secret"))
        // While tmux ends it, a second answer, a click and a move of Control Room's do nothing.
        tmux.endGate = {
            await controller.confirmEnd(question)
            await controller.askToEnd(chat)
            await controller.attach(chat)
            #expect(!controller.beginMoving("c1"))
        }
        await controller.confirmEnd(question)
        #expect(tmux.endRequests == ["c1"] && tmux.refreshes == 2 && tmux.attached.isEmpty)
        #expect(controller.pendingEnd == nil && controller.endError == nil)
        #expect(tmux.names == ["other": "other"] && !controller.canEnd(chat))
        #expect(controller.beginMoving("c1"))
    }

    /// What the question said is looked at again as it is answered.
    @Test func itIsAskedAnew() async throws {
        try makeChat()
        var live = [liveSession()]
        let tmux = tmuxWithChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher(), liveSessions: { live }, tmux: tmux)
        await controller.askToEnd(controller.chats[0])
        let first = try #require(controller.pendingEnd)
        // A pane was split beside it: the question comes back saying so.
        tmux.morePanes = ["c1": 1]
        await controller.confirmEnd(first)
        let second = try #require(controller.pendingEnd)
        #expect(second.end.isShared && tmux.endRequests.isEmpty)
        #expect(ChatsText.endMessage(second) == "Fix login\n\nAnother pane or chat runs in the same terminal and ends too. " + endText)
        // `/clear` meanwhile: its process runs another chat now.
        live = [liveSession("c9")]
        await controller.confirmEnd(second)
        #expect(tmux.endRequests.isEmpty && controller.pendingEnd == nil)
        #expect(controller.endError == "The chat is no longer in that terminal.")
        // It ended meanwhile: nothing is said.
        controller.endError = nil
        live = []
        await controller.confirmEnd(second)
        #expect(tmux.endRequests.isEmpty && controller.endError == nil && controller.pendingEnd == nil)
    }

    /// A slow tmux: one question at a time, and each answer ends the chat it was asked about.
    @Test func aSecondQuestionDoesNotReplaceTheFirst() async throws {
        try makeChat("c1")
        try makeChat("c2", modified: fixedNow.addingTimeInterval(-60))
        let tmux = tmuxWithChat()
        (tmux.names["c2"], tmux.panePIDs["c2"]) = ("c2", 4343)
        let controller = try await makeController(launcher: FakeTerminalLauncher(), live: [liveSession("c1"), liveSession("c2", pid: 4343)], tmux: tmux)
        let (first, second) = (controller.chats[0], controller.chats[1])
        tmux.refreshGate = {
            tmux.refreshGate = nil
            await controller.askToEnd(second)
            await controller.askToEnd(first)
        }
        await controller.askToEnd(first)
        #expect(controller.pendingEnd?.end.chat == "c1" && tmux.refreshes == 1)
        // Split since. While the answer is looked at, no other question comes up.
        let question = try #require(controller.pendingEnd)
        tmux.morePanes = ["c1": 1]
        tmux.refreshGate = {
            tmux.refreshGate = nil
            await controller.askToEnd(second)
        }
        await controller.confirmEnd(question)
        #expect(controller.pendingEnd?.end.chat == "c1" && controller.pendingEnd?.end.isShared == true)
        await controller.confirmEnd(try #require(controller.pendingEnd))
        #expect(tmux.endRequests == ["c1"])
        // An answer leaves another chat's question alone.
        await controller.askToEnd(second)
        await controller.confirmEnd(question)
        #expect(controller.pendingEnd?.end.chat == "c2" && tmux.endRequests == ["c1"])
    }

    /// Nothing is raised while an alert still closes, nor after the window went away.
    @Test func whatIsAskedWaitsForTheAlertBefore() async throws {
        try makeChat()
        let tmux = tmuxWithChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher(), live: [liveSession()], tmux: tmux)
        let chat = controller.chats[0]
        var waits = 0
        controller.untilAlertsClose = {
            waits += 1
            #expect(controller.pendingEnd == nil && controller.endError == nil)
        }
        await controller.askToEnd(chat)
        let question = try #require(controller.pendingEnd)
        tmux.morePanes = ["c1": 1]
        await controller.confirmEnd(question)
        #expect(controller.pendingEnd?.end.isShared == true && waits == 2)
        controller.pendingEnd = nil
        tmux.refreshSucceeds = false
        await controller.confirmEnd(question)
        #expect(controller.endError != nil && waits == 3)

        controller.windowClosed()
        #expect(controller.endError == nil)
        tmux.refreshGate = { controller.windowClosed() }
        await controller.askToEnd(chat)
        #expect(controller.endError == nil, "the window closed while tmux was asked")
        tmux.refreshSucceeds = true
        await controller.askToEnd(chat)
        #expect(controller.pendingEnd == nil)
        tmux.refreshGate = nil
        await controller.askToEnd(chat)
        #expect(controller.pendingEnd != nil)
        controller.windowClosed()
        #expect(controller.pendingEnd == nil && tmux.endRequests.isEmpty)
    }

    @Test func aCodexInItsTerminalIsSaid() async throws {
        try makeChat()
        var codex = liveSession("codex")
        codex.agent = .codex
        let controller = try await makeController(launcher: FakeTerminalLauncher(), live: [liveSession()], codexSessions: [codex], tmux: tmuxWithChat())
        await controller.askToEnd(controller.chats[0])
        #expect(controller.pendingEnd?.end.isShared == true)
    }

    @Test func aStartingChatIsLeftAlone() async throws {
        try makeChat()
        let tmux = tmuxWithChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher(), live: [liveSession()], tmux: tmux)
        let chat = controller.chats[0]
        await controller.askToEnd(chat)
        let question = try #require(controller.pendingEnd)
        // Control Room moves it since the question.
        #expect(controller.beginMoving("c1"))
        await controller.confirmEnd(question)
        #expect(controller.endError == "It is just starting. Try again in a moment." && controller.pendingEnd == nil)
        controller.endError = nil
        await controller.askToEnd(chat)
        #expect(controller.endError == "It is just starting. Try again in a moment." && controller.pendingEnd == nil)
        #expect(tmux.endRequests.isEmpty)
        controller.finishMoving("c1")
        controller.endError = nil
        // It begins to move while tmux is asked.
        tmux.refreshGate = { #expect(controller.beginMoving("c1")) }
        await controller.askToEnd(chat)
        #expect(controller.endError == "It is just starting. Try again in a moment." && controller.pendingEnd == nil)
        tmux.refreshGate = nil
        controller.finishMoving("c1")
        controller.endError = nil
        await controller.confirmEnd(question)
        #expect(tmux.endRequests == ["c1"] && controller.endError == nil)
    }

    /// Being attached, or opened in Terminal and not heard of yet.
    @Test func aChatBeingOpenedIsLeftAlone() async throws {
        try makeChat()
        let tmux = tmuxWithChat()
        var live = [liveSession()], clock = fixedNow
        let controller = try await makeController(launcher: FakeTerminalLauncher(), liveSessions: { live }, tmux: tmux, now: { clock })
        let chat = controller.chats[0]
        await controller.askToEnd(chat)
        let question = try #require(controller.pendingEnd)
        controller.pendingEnd = nil
        let starting = "It is just starting. Try again in a moment."
        tmux.attachGate = {
            for ask in [{ await controller.askToEnd(chat) }, { await controller.confirmEnd(question) }] {
                await ask()
                #expect(controller.endError == starting && controller.pendingEnd == nil)
                controller.endError = nil
            }
        }
        #expect(await controller.attach(chat))
        #expect(tmux.attached == ["c1"] && tmux.endRequests.isEmpty)

        (live, tmux.names) = ([], [:])
        clock += ChatsController.repeatOpenInterval
        await controller.refreshTmux()
        await controller.continueChat(chat, in: controller.instances.instances[1])
        for ask in [{ await controller.askToEnd(chat) }, { await controller.confirmEnd(question) }] {
            await ask()
            #expect(controller.endError == starting && controller.pendingEnd == nil)
            controller.endError = nil
        }
        #expect(tmux.endRequests.isEmpty)
    }

    @Test func aFailureIsSaid() async throws {
        try makeChat()
        let tmux = tmuxWithChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher(), live: [liveSession()], tmux: tmux)
        let chat = controller.chats[0]
        await controller.askToEnd(chat)
        let question = try #require(controller.pendingEnd)
        // tmux hangs: what runs there is not known, though the last listing still has the chat.
        tmux.refreshSucceeds = false
        await controller.confirmEnd(question)
        #expect(controller.endError == "tmux could not end the chat." && tmux.endRequests.isEmpty)
        controller.endError = nil
        await controller.askToEnd(chat)
        #expect(controller.endError == "tmux could not end the chat." && controller.pendingEnd == nil)
        // It answers, and does not end it.
        controller.endError = nil
        (tmux.refreshSucceeds, tmux.endSucceeds) = (true, false)
        await controller.confirmEnd(question)
        #expect(controller.endError == "tmux could not end the chat." && tmux.endRequests == ["c1"])
        #expect(controller.canEnd(chat) && controller.liveSession(of: chat) != nil)
        #expect(controller.beginMoving("c1"), "nothing holds it any more")
    }

    @Test func anEndedChatCanBeContinuedAtOnce() async throws {
        try makeChat()
        var live = [liveSession()]
        let tmux = tmuxWithChat()
        let launcher = FakeTerminalLauncher()
        let controller = try await makeController(launcher: launcher, liveSessions: { live }, tmux: tmux)
        let chat = controller.chats[0]
        await controller.attach(chat)
        await controller.askToEnd(chat)
        tmux.endGate = { live = [] }
        await controller.confirmEnd(try #require(controller.pendingEnd))
        await controller.continueChat(chat, in: controller.instances.instances[0])
        #expect(launcher.commands.count == 1 && controller.pendingContinue == nil && controller.actionError == nil)
    }

    /// The alert as macOS gets it, kept from showing.
    @Test(.hangGuard) func returnCancels() async throws {
        try makeChat()
        let tmux = tmuxWithChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher(), live: [liveSession()], tmux: tmux)
        let window = SheetCatchingWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChatsWindow(controller: controller))
        window.orderFrontRegardless()
        defer { window.close() }
        await controller.askToEnd(controller.chats[0])
        #expect(await yields { window.caught != nil })
        let sheet = try #require(window.caught)
        var views = [try #require(sheet.contentView)]
        var buttons: [NSButton] = []
        while let view = views.popLast() {
            if let button = view as? NSButton { buttons.append(button) }
            views += view.subviews
        }
        let keys = Dictionary(buttons.map { ($0.title, $0.keyEquivalent) }, uniquingKeysWith: { first, _ in first })
        #expect(keys["Cancel"] == "\r")
        #expect(keys["End Chat"] == "")
        #expect(buttons.first { $0.title == "End Chat" }?.hasDestructiveAction == true)
        // Escape cancels too, which no button of the alert has for its key: on its sheet only, not in another window's.
        let (own, other) = (SheetWindow(of: window), SheetWindow(of: nil))
        defer { [own, other].forEach { $0.close() } }
        let question = controller.pendingEnd
        NSApp.sendEvent(try escape(in: other))
        #expect(controller.pendingEnd != nil)
        NSApp.sendEvent(try escape(in: own))
        #expect(controller.pendingEnd == nil && tmux.endRequests.isEmpty)
        // What becomes of the key, asked of the handler: AppKit calls monitors in no fixed order, so one of the test's own
        // cannot tell whether the window's took it.
        var inside = [try #require(window.contentView)]
        var handler: ChatEndSheets.SheetsView?
        while handler == nil, let view = inside.popLast() {
            handler = view as? ChatEndSheets.SheetsView
            inside += view.subviews
        }
        let sheets = try #require(handler)
        #expect(sheets.take(try escape(in: own)) != nil, "with no question the key is the window's")
        controller.pendingEnd = question
        #expect(sheets.take(try escape(in: other)) != nil && controller.pendingEnd != nil, "it goes on to that window")
        #expect(sheets.take(try escape(in: own)) == nil && controller.pendingEnd == nil)
    }

    private func escape(in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
        ))
    }

    /// The window as it closes and shows again: what is raised waits for its sheet, and a question goes with it.
    @Test(.hangGuard) func theWindowHoldsAndDropsTheQuestion() async throws {
        try makeChat()
        let controller = try await makeController(launcher: FakeTerminalLauncher(), live: [liveSession()], tmux: tmuxWithChat())
        let window = SheetCatchingWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChatsWindow(controller: controller))
        window.orderFrontRegardless()
        defer { window.close() }
        window.closing = SheetWindow(of: window)
        let asking = Task { await controller.askToEnd(controller.chats[0]) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(controller.pendingEnd == nil && window.caught == nil)
        window.closing = nil
        await asking.value
        #expect(controller.pendingEnd != nil)
        #expect(await yields { window.caught != nil })
        window.contentView = nil
        #expect(await yields { controller.pendingEnd == nil })
    }
}

/// Takes the sheet a view asks for and shows none.
private final class SheetCatchingWindow: OffscreenWindow {
    private(set) var caught: NSWindow?
    /// A sheet that is still there.
    var closing: NSWindow?

    override var attachedSheet: NSWindow? { closing }

    override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        caught = sheetWindow
    }
}

/// Says it is the sheet of another window.
private final class SheetWindow: OffscreenWindow {
    private weak var ownerWindow: NSWindow?

    convenience init(of parent: NSWindow?) {
        self.init(contentRect: NSRect(x: -20_000, y: -20_000, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        ownerWindow = parent
        orderFrontRegardless()
    }

    override var isSheet: Bool { true }
    override var sheetParent: NSWindow? { ownerWindow }
}
