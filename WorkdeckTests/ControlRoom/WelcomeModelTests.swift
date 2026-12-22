import Foundation
import SwiftUI
import Testing
@testable import Workdeck

/// First run on made-up chats, settings, hooks and tmux: Control Room's own fixture with the setting and the session hooks
/// as the Settings window has them, over test defaults and a fake connector.
@MainActor
final class WelcomeFixture {
    let room = ControlRoomFixture()
    let defaults = makeTestDefaults()
    let hooks = FakeHooksConnector()
    /// What first run's card is made from; `nil` greets no one.
    var isOn = true
    private(set) lazy var settings = ClaudeCodeSettings(defaults: defaults)
    private(set) lazy var sessions = ClaudeSessionsController(
        settings: settings,
        store: ClaudeSessionStore(directory: room.root.appending(path: "none"), liveness: FakeLiveness()) { fixedNow },
        hooksConnector: hooks, activator: FakeActivator(), sleepPreventer: FakeSleepPreventer(), frontmostBundleID: { nil }, home: testTitleHome
    )

    /// The key, as `defaults delete` and `docs/testing.md` name it.
    var isSpent: Bool {
        defaults.bool(forKey: "controlRoom.welcomeShown")
    }

    func sources(for controller: ControlRoomController) -> WelcomeSources {
        WelcomeSources(controlRoom: controller, settings: settings, sessions: sessions, tmux: room.tmux)
    }

    /// Control Room as the app has it after its test guard: it greets.
    func make() -> (ControlRoomController, ControlRoomGridController) {
        let controller = room.makeController()
        let grid = room.makeGrid(for: controller, defaults: defaults)
        grid.welcomeSources = { [unowned self] in isOn ? sources(for: controller) : nil }
        return (controller, grid)
    }

    func connectHooks() {
        hooks.status = .connected
        // Nothing to write: the status alone is read again.
        sessions.reviewHooksConnect()
    }
}

extension WelcomeModel {
    /// For tests of what every card shares.
    convenience init() {
        let fixture = WelcomeFixture()
        self.init(sources: fixture.sources(for: fixture.room.makeController()), onSeen: {})
    }
}

/// Who sees first run's card, when, and what it says and does (dialogs spec §6). How it looks and its keys are
/// `ControlRoomWelcomeCardTests`'.
@MainActor
struct WelcomeModelTests {
    private typealias Text = ControlRoomText
    private let welcome = WelcomeFixture()

    private static func model(_ grid: ControlRoomGridController) -> WelcomeModel? {
        guard case let .welcome(model) = grid.dialogs.open else { return nil }
        return model
    }

    // MARK: When it shows

    @Test func itShowsOnceAndNeverAgain() throws {
        let (controller, grid) = welcome.make()
        #expect(grid.dialogs.open == nil)
        controller.isOpen = true
        let model = try #require(Self.model(grid))
        #expect(!welcome.isSpent, "it was only wanted")
        model.seen()
        #expect(welcome.isSpent)
        grid.dialogs.close()
        #expect(grid.dialogs.open == nil)
        controller.isOpen = false
        controller.isOpen = true
        #expect(grid.dialogs.open == nil)
        controller.isOpen = false

        // The next launch.
        let (next, nextGrid) = welcome.make()
        next.isOpen = true
        #expect(nextGrid.dialogs.open == nil)
        next.isOpen = false
    }

    /// Someone who used Control Room in an earlier build has its other keys.
    @Test func anEarlierBuildsUserSeesItToo() {
        let store = ControlRoomGridStore(defaults: welcome.defaults)
        store.save(ControlRoomGrid(layout: .threeByTwo, slots: ["review"], pinned: [0]))
        store.saveChatPanelHidden(true)
        let (controller, grid) = welcome.make()
        controller.isOpen = true
        #expect(Self.model(grid) != nil)
        controller.isOpen = false
    }

    @Test func aLoginLaunchDoesNotSpendIt() {
        let (controller, grid) = welcome.make()
        let presence = ControlRoomPresence(policy: FakeActivationPolicy(), openWindow: { controller.isOpen = true })
        presence.launched(.login)
        #expect(!controller.isOpen && grid.dialogs.open == nil && !welcome.isSpent)
        presence.reopened()
        #expect(Self.model(grid) != nil)
        controller.isOpen = false
    }

    /// Closed again before it was on screen: the next opening greets.
    @Test func aWindowNoOneSawDoesNotSpendIt() {
        let (controller, grid) = welcome.make()
        for _ in 0..<2 {
            controller.isOpen = true
            #expect(Self.model(grid) != nil)
            controller.isOpen = false
            #expect(grid.dialogs.open == nil && !welcome.isSpent)
        }
    }

    @Test func itWaitsForAnotherCard() async throws {
        let chat = NewChatFixture()
        let (controller, grid) = welcome.make()
        grid.newChatSources = { chat.sources }
        welcome.isOn = false
        controller.isOpen = true
        try #require(grid.openNewChat())
        welcome.isOn = true
        grid.greet()
        guard case .newChat = grid.dialogs.open else {
            Issue.record("the card in use gave way")
            return
        }
        #expect(!welcome.isSpent)
        grid.dialogs.close()
        try #require(Self.model(grid)).seen()
        grid.dialogs.close()
        #expect(grid.dialogs.open == nil && welcome.isSpent)
        controller.isOpen = false
    }

    /// The close card is a card too; and what waited goes with the window, for its next opening.
    @Test func itWaitsForTheCloseCardAndGoesWithTheWindow() async throws {
        await welcome.room.fill()
        welcome.room.tmux.names = ["review": "review"]
        welcome.isOn = false
        let (controller, grid) = welcome.make()
        controller.isOpen = true
        await controller.settle()
        let slot = try #require(grid.grid.slot(of: "review"))
        await grid.close(slot, session: "review")
        try #require(grid.showsCloseCard)
        welcome.isOn = true
        grid.greet()
        #expect(grid.showsCloseCard && grid.dialogs.open == nil)
        // ⌘N answers first run's card only.
        let chat = NewChatFixture()
        grid.newChatSources = { chat.sources }
        grid.newChatByKey()
        #expect(grid.showsCloseCard && grid.dialogs.open == nil)
        grid.cancelClose()
        #expect(Self.model(grid) != nil)
        grid.dialogs.discard()

        await grid.close(slot, session: "review")
        try #require(grid.showsCloseCard)
        grid.greet()
        controller.isOpen = false
        #expect(grid.dialogs.open == nil && !welcome.isSpent)
        controller.isOpen = true
        #expect(Self.model(grid) != nil)
        controller.isOpen = false
    }

    /// Greeting is the app's to turn on: a test, a screenshot and a window without it see no card and spend nothing. Nor
    /// does the demo, whose sources are none while it plays.
    @Test func hostedTestsNeverSeeIt() {
        let controller = welcome.room.makeController()
        let grid = welcome.room.makeGrid(for: controller, defaults: welcome.defaults)
        #expect(grid.welcomeSources == nil)
        controller.isOpen = true
        #expect(grid.dialogs.open == nil && !welcome.isSpent)
        controller.isOpen = false

        let (demo, demoGrid) = welcome.make()
        welcome.isOn = false
        demo.isOpen = true
        #expect(demoGrid.dialogs.open == nil && !welcome.isSpent)
        demo.isOpen = false
        welcome.isOn = true
        demo.isOpen = true
        #expect(Self.model(demoGrid) != nil)
        demo.isOpen = false
    }

    // MARK: What it says

    /// The live and the ended chats of the list, in the repositories it groups them by, once the kept days are read.
    @Test func theCountsAreThisMacs() async throws {
        await welcome.room.fill()
        // In a worktree of the first repository.
        welcome.room.lists.claude.append(ClaudeSession(
            id: "fix", cwd: "/p/Workdeck/.claude/worktrees/fix-login", status: .idle, since: welcome.room.now, lastEventAt: welcome.room.now
        ))
        // No prompt yet: the list has no row for it.
        var blank = ClaudeSession(id: "blank", cwd: "/p/elsewhere", status: .idle, since: welcome.room.now, lastEventAt: welcome.room.now)
        blank.isBlank = true
        welcome.room.lists.claude.append(blank)
        let (controller, grid) = welcome.make()
        controller.isOpen = true
        let model = try #require(Self.model(grid))
        #expect(model.found == nil && Text.welcomeFound(model.found) == "Looking for chats…")
        await controller.settle()
        #expect(controller.live.count == 4 && controller.ended.count == 1)
        #expect(model.found == FoundChats(chats: 5, repositories: 2))
        #expect(Text.welcomeFound(model.found) == "5 chats found in 2 repositories")
        controller.isOpen = false
    }

    @Test func theCountsReadRight() {
        #expect(Text.welcomeFound(nil) == "Looking for chats…")
        #expect(Text.welcomeFound(FoundChats(chats: 0, repositories: 0)) == "No chats yet. Start one with ⌘N.")
        #expect(Text.welcomeFound(FoundChats(chats: 1, repositories: 1)) == "1 chat found in 1 repository")
        #expect(Text.welcomeFound(FoundChats(chats: 3, repositories: 1)) == "3 chats found in 1 repository")
        #expect(Text.welcomeFound(FoundChats(chats: 9, repositories: 5)) == "9 chats found in 5 repositories")
    }

    // MARK: What it does

    /// The setting itself, as Settings and `workdeck /settings` have it.
    @Test func turnOnTurnsTheSettingOnAndChecksTheRow() {
        let model = WelcomeModel(sources: welcome.sources(for: welcome.room.makeController()), onSeen: {})
        #expect(!model.runsInTmux && model.canTurnOnTmux && !welcome.settings.runsTerminalChatsInTmux)
        model.turnOnTmux()
        #expect(model.runsInTmux && !model.canTurnOnTmux && welcome.settings.runsTerminalChatsInTmux)
        #expect(ClaudeCodeSettings(defaults: welcome.defaults).runsTerminalChatsInTmux, "the setting was not kept")
        #expect(model.tmuxNote == Text.welcomeTmuxNote)
    }

    @Test func withoutTmuxItSaysHowToInstall() {
        welcome.room.tmux.isAvailable = false
        let model = WelcomeModel(sources: welcome.sources(for: welcome.room.makeController()), onSeen: {})
        #expect(model.tmuxNote == "Needs tmux: brew install tmux")
        #expect(!model.runsInTmux && !model.canTurnOnTmux)
        model.turnOnTmux()
        #expect(!welcome.settings.runsTerminalChatsInTmux, "Settings has the switch off without tmux")
        // On from before tmux was removed: no chat runs in it.
        welcome.settings.runsTerminalChatsInTmux = true
        #expect(!model.runsInTmux && !model.canTurnOnTmux && model.tmuxNote == "Needs tmux: brew install tmux")
        welcome.room.tmux.isAvailable = true
        #expect(model.runsInTmux && model.tmuxNote == Text.welcomeTmuxNote)
    }

    /// Connecting is Settings': the card asks for its review, and nothing is written before that is confirmed.
    @Test func hooksShowOnlyWhenNotConnected() {
        let model = WelcomeModel(sources: welcome.sources(for: welcome.room.makeController()), onSeen: {})
        #expect(model.needsHooks)
        welcome.hooks.plan = sampleChange()
        model.reviewHooks()
        #expect(welcome.sessions.hooksReview?.action == .connect)
        #expect(model.needsHooks && welcome.hooks.reviewedConnects.isEmpty && !welcome.settings.isEnabled)
        #expect(welcome.sessions.asksForHooksInSettings, "Settings opens where it was left")
        welcome.sessions.confirmHooksReview()
        #expect(!model.needsHooks)
    }
}
