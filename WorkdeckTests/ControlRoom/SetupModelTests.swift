import Foundation
import ServiceManagement
import SwiftUI
import Synchronization
import Testing
@testable import Workdeck

/// The setup check on made-up chats, settings, hooks, tmux and Macs: Control Room's own fixture with everything the check
/// reads beside it, over test defaults and fakes. It opens no Terminal, no page and no System Settings.
@MainActor
final class SetupFixture {
    /// What the test says of this Mac.
    final class Facts: SetupFactsReading {
        struct State {
            /// Once Remote Login is on.
            var access = RemoteLoginAccess.allowed
            var brew: String? = "/opt/homebrew/bin/brew"
            var hasCodex = false
            /// How often Remote Login was asked about.
            var asked = 0
        }

        private let state = Mutex(State())
        subscript<Value: Sendable>(key: WritableKeyPath<State, Value> & Sendable) -> Value {
            get { state.withLock { $0[keyPath: key] } }
            set { state.withLock { $0[keyPath: key] = newValue } }
        }

        func remoteLogin(isOn: Bool?) async -> RemoteLoginAccess {
            state.withLock { state in
                state.asked += 1
                guard let isOn else { return .unknown }
                return isOn ? state.access : .off
            }
        }

        func brew() -> String? { self[\.brew] }
        func hasCodex() -> Bool { self[\.hasCodex] }
    }

    let room = ControlRoomFixture()
    let defaults = makeTestDefaults()
    let hooks = FakeHooksConnector()
    let codexHooks = FakeHooksConnector()
    /// The extra accounts' hooks, by name.
    private(set) var extraHooks: [String: FakeHooksConnector] = [:]
    let facts = Facts()
    let macs: FakeMacs
    let login = FakeLoginItem()
    var launcher = FakeTerminalLauncher()
    /// The accounts that are on.
    var accounts = ["main"]
    var now = fixedNow
    private(set) var pages: [URL] = []
    private(set) var terminalShown = 0
    /// Whether first run's card may come up by itself.
    var mayGreet = true
    private(set) lazy var settings = ClaudeCodeSettings(defaults: defaults)
    private(set) lazy var app = AppSettings(defaults: defaults, loginItem: login)
    private(set) lazy var store = ControlRoomGridStore(defaults: defaults)
    private(set) lazy var sessions = ClaudeSessionsController(
        settings: settings,
        store: ClaudeSessionStore(directory: room.root.appending(path: "none"), liveness: FakeLiveness()) { fixedNow },
        hooksConnector: hooks, activator: FakeActivator(), sleepPreventer: FakeSleepPreventer(), frontmostBundleID: { nil },
        makeHooksConnector: { [unowned self] in extraHooks[$0.name] ?? FakeHooksConnector() }, home: testTitleHome
    )
    private(set) lazy var codex = CodexSessionsController(
        store: ClaudeSessionStore(directory: room.root.appending(path: "none-codex"), liveness: FakeLiveness(), agent: .codex) { fixedNow },
        hooksConnector: codexHooks, activator: FakeActivator(), sleepPreventer: FakeSleepPreventer(), notch: NotchSettings(defaults: defaults),
        frontmostBundleID: { nil }, home: testTitleHome
    )

    init(isRemoteLoginOn: Bool = true, hostKeys: ChangingHostKeys? = nil) {
        macs = FakeMacs(isRemoteLoginOn: isRemoteLoginOn, hostKeys: hostKeys)
    }

    /// The key, as `defaults delete` and `docs/testing.md` name it.
    var isSpent: Bool {
        defaults.bool(forKey: "controlRoom.welcomeShown")
    }

    func sources(for controller: ControlRoomController) -> SetupSources {
        SetupSources(
            controlRoom: controller, settings: settings, sessions: sessions, codex: codex, tmux: room.tmux, app: app, visitors: macs.visitors,
            accounts: { [unowned self] in accounts }, userName: "sam.rivers", facts: facts, launcher: launcher,
            openURL: { [unowned self] in pages.append($0) }, showTerminal: { [unowned self] in terminalShown += 1 }, now: { [unowned self] in now }
        )
    }

    func model() -> SetupModel {
        SetupModel(sources: sources(for: room.makeController()), store: store)
    }

    /// Control Room as the app has it after its test guard: it greets.
    func make() -> (ControlRoomController, ControlRoomGridController) {
        let controller = room.makeController()
        let grid = room.makeGrid(for: controller, defaults: defaults)
        grid.setupSources = { [unowned self] in sources(for: controller) }
        grid.mayGreet = { [unowned self] in mayGreet }
        return (controller, grid)
    }

    func addAccount(_ name: String, hooks status: ClaudeConnectionStatus) {
        let connector = FakeHooksConnector()
        connector.status = status
        extraHooks[name] = connector
        try? FileManager.default.createDirectory(at: room.root.appending(path: ".claude-\(name)"), withIntermediateDirectories: true)
        accounts.append(name)
        sessions.setInstances([.extra(named: name, home: room.root)])
    }

    func connectHooks() {
        hooks.status = .connected
        // Nothing to write: the status alone is read again.
        sessions.reviewHooksConnect()
    }

    /// Everything for this Mac's chats is there.
    func setUpChats() {
        connectHooks()
        settings.runsTerminalChatsInTmux = true
    }

    func letAMacIn() async throws {
        try await macs.letIn(try #require(MacID("5a1c2e3f-0b4d-4e6f-8a7b-9c0d1e2f3a4b")), "studio")
    }
}

extension SetupModel {
    /// For tests of what every card shares: seen before, on a fixture kept as long as the model is.
    convenience init() {
        let fixture = SetupFixture()
        self.init(sources: fixture.sources(for: fixture.room.makeController()), store: fixture.store)
        SetupFixture.kept.append(fixture)
    }
}

extension SetupFixture {
    /// Those `SetupModel()` made: a model's sources do not hold them.
    fileprivate static var kept: [SetupFixture] = []
}

/// What the setup check finds and does, when first run's card shows, and what the line under the list names (other Macs
/// clarity spec §6, dialogs spec §6). How the card looks and its keys are `ControlRoomSetupCardTests`'.
@MainActor
struct SetupModelTests {
    private typealias Text = ControlRoomText
    private let setup = SetupFixture()

    private static func model(_ grid: ControlRoomGridController) -> SetupModel? {
        guard case let .setup(model) = grid.dialogs.open else { return nil }
        return model
    }

    // MARK: When it shows

    @Test func itShowsOnceAndNeverAgain() throws {
        let (controller, grid) = setup.make()
        #expect(grid.dialogs.open == nil)
        controller.isOpen = true
        let model = try #require(Self.model(grid))
        #expect(!setup.isSpent, "it was only wanted")
        model.seen()
        #expect(setup.isSpent)
        grid.dialogs.close()
        #expect(grid.dialogs.open == nil)
        controller.isOpen = false
        controller.isOpen = true
        #expect(grid.dialogs.open == nil)
        controller.isOpen = false

        // The next launch.
        let (next, nextGrid) = setup.make()
        next.isOpen = true
        #expect(nextGrid.dialogs.open == nil)
        next.isOpen = false
    }

    /// Someone who used Control Room in an earlier build has its other keys.
    @Test func anEarlierBuildsUserSeesItToo() {
        let store = ControlRoomGridStore(defaults: setup.defaults)
        store.save(ControlRoomGrid(layout: .threeByTwo, slots: ["review"], pinned: [0]))
        store.saveChatPanelHidden(true)
        let (controller, grid) = setup.make()
        controller.isOpen = true
        #expect(Self.model(grid) != nil)
        controller.isOpen = false
    }

    @Test func aLoginLaunchDoesNotSpendIt() {
        let (controller, grid) = setup.make()
        let presence = ControlRoomPresence(policy: FakeActivationPolicy(), openWindow: { controller.isOpen = true })
        presence.launched(.login)
        #expect(!controller.isOpen && grid.dialogs.open == nil && !setup.isSpent)
        presence.reopened()
        #expect(Self.model(grid) != nil)
        controller.isOpen = false
    }

    /// Closed again before it was on screen: the next opening greets.
    @Test func aWindowNoOneSawDoesNotSpendIt() {
        let (controller, grid) = setup.make()
        for _ in 0..<2 {
            controller.isOpen = true
            #expect(Self.model(grid) != nil)
            controller.isOpen = false
            #expect(grid.dialogs.open == nil && !setup.isSpent)
        }
    }

    @Test func itWaitsForAnotherCard() async throws {
        let chat = NewChatFixture()
        let (controller, grid) = setup.make()
        grid.newChatSources = { chat.sources }
        setup.mayGreet = false
        controller.isOpen = true
        try #require(grid.openNewChat())
        setup.mayGreet = true
        grid.greet()
        guard case .newChat = grid.dialogs.open else {
            Issue.record("the card in use gave way")
            return
        }
        #expect(!setup.isSpent)
        grid.dialogs.close()
        try #require(Self.model(grid)).seen()
        grid.dialogs.close()
        #expect(grid.dialogs.open == nil && setup.isSpent)
        controller.isOpen = false
    }

    /// The close card is a card too; and what waited goes with the window, for its next opening.
    @Test func itWaitsForTheCloseCardAndGoesWithTheWindow() async throws {
        await setup.room.fill()
        setup.room.tmux.names = ["review": "review"]
        setup.mayGreet = false
        let (controller, grid) = setup.make()
        controller.isOpen = true
        await controller.settle()
        let slot = try #require(grid.grid.slot(of: "review"))
        await grid.close(slot, session: "review")
        try #require(grid.showsCloseCard)
        setup.mayGreet = true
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
        #expect(grid.dialogs.open == nil && !setup.isSpent)
        controller.isOpen = true
        #expect(Self.model(grid) != nil)
        controller.isOpen = false
    }

    /// The check is the app's to turn on: a test, a screenshot and a window without it see no card and spend nothing. Nor
    /// does the demo while it plays.
    @Test func hostedTestsNeverSeeIt() {
        let controller = setup.room.makeController()
        let grid = setup.room.makeGrid(for: controller, defaults: setup.defaults)
        #expect(grid.setupSources == nil && !grid.openSetup())
        controller.isOpen = true
        #expect(grid.dialogs.open == nil && grid.setup == nil && !setup.isSpent)
        controller.isOpen = false

        let (demo, demoGrid) = setup.make()
        setup.mayGreet = false
        demo.isOpen = true
        #expect(demoGrid.dialogs.open == nil && !setup.isSpent)
        demo.isOpen = false
        setup.mayGreet = true
        demo.isOpen = true
        #expect(Self.model(demoGrid) != nil)
        demo.isOpen = false
    }

    // MARK: What it says

    /// The live and the ended chats of the list, in the repositories it groups them by, once the kept days are read.
    @Test func theCountsAreThisMacs() async throws {
        await setup.room.fill()
        // In a worktree of the first repository.
        setup.room.lists.claude.append(ClaudeSession(
            id: "fix", cwd: "/p/Workdeck/.claude/worktrees/fix-login", status: .idle, since: setup.room.now, lastEventAt: setup.room.now
        ))
        // No prompt yet: the list has no row for it.
        var blank = ClaudeSession(id: "blank", cwd: "/p/elsewhere", status: .idle, since: setup.room.now, lastEventAt: setup.room.now)
        blank.isBlank = true
        setup.room.lists.claude.append(blank)
        let (controller, grid) = setup.make()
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

    // MARK: The rows

    private func step(of item: SetupItem, in model: SetupModel) -> SetupStep? {
        model.rows.first { $0.item == item }?.step
    }

    @Test func theRowsAreThisMacsAccountsAndNeeds() async {
        setup.addAccount("work", hooks: .notConnected)
        let model = setup.model()
        await model.refresh()
        #expect(model.rows.map(\.item) == [.hooks(account: "main"), .hooks(account: "work"), .tmux, .remoteLogin, .launchAtLogin])
        // Codex was used here; an account was turned off.
        setup.facts[\.hasCodex] = true
        setup.accounts = ["work"]
        await model.refresh()
        #expect(model.rows.map(\.item) == [.hooks(account: "work"), .codexHooks, .tmux, .remoteLogin, .launchAtLogin])
    }

    /// As the settings files have them now, whatever Workdeck did last.
    @Test func hooksAreReadAsTheyAre() async {
        setup.facts[\.hasCodex] = true
        setup.addAccount("work", hooks: .connected)
        let model = setup.model()
        #expect(step(of: .hooks(account: "main"), in: model) == .unknown && model.firstMissing == nil, "nothing was read yet")
        await model.refresh()
        #expect(step(of: .hooks(account: "main"), in: model) == .connect && step(of: .codexHooks, in: model) == .connect)
        #expect(step(of: .hooks(account: "work"), in: model) == .connect, "without main's no chat of it is listed")
        setup.connectHooks()
        setup.codexHooks.status = .connected
        setup.codex.reviewHooksConnect()
        await model.refresh()
        #expect(step(of: .hooks(account: "main"), in: model) == .done && step(of: .codexHooks, in: model) == .done)
        #expect(step(of: .hooks(account: "work"), in: model) == .done)
        // Taken out of the files by hand.
        setup.hooks.status = .notConnected
        setup.codexHooks.status = .notConnected
        await model.refresh()
        #expect(step(of: .hooks(account: "main"), in: model) == .connect && step(of: .codexHooks, in: model) == .connect)
        #expect(step(of: .hooks(account: "work"), in: model) == .done)
    }

    @Test func tmuxStepByStep() async {
        setup.room.tmux.isAvailable = false
        setup.facts[\.brew] = nil
        // On from before tmux was removed: no chat runs in it.
        setup.settings.runsTerminalChatsInTmux = true
        let model = setup.model()
        await model.refresh()
        #expect(step(of: .tmux, in: model) == .needsBrew)
        setup.facts[\.brew] = "/usr/local/bin/brew"
        await model.refresh()
        #expect(step(of: .tmux, in: model) == .installTmux)
        setup.settings.runsTerminalChatsInTmux = false
        setup.room.tmux.isAvailable = true
        await model.refresh()
        #expect(step(of: .tmux, in: model) == .turnOn)
        setup.settings.runsTerminalChatsInTmux = true
        #expect(step(of: .tmux, in: model) == .done)
    }

    @Test func remoteLoginSaysOnlyWhatIsKnown() async {
        let model = setup.model()
        #expect(step(of: .remoteLogin, in: model) == .unknown)
        for (access, expected) in [(RemoteLoginAccess.allowed, SetupStep.done), (.notAllowed, .openSharing(notAllowed: true)), (.unknown, .unknown)] {
            setup.facts[\.access] = access
            await model.refresh()
            #expect(step(of: .remoteLogin, in: model) == expected)
        }
        let off = SetupFixture(isRemoteLoginOn: false), other = off.model()
        await other.refresh()
        #expect(step(of: .remoteLogin, in: other) == .openSharing(notAllowed: false))
    }

    /// A look within the minute sees what changed; one that failed says neither on nor off.
    @Test func remoteLoginIsLookedAtAnew() async {
        let keys = ChangingHostKeys(), setup = SetupFixture(hostKeys: keys), model = setup.model()
        await model.refresh()
        #expect(step(of: .remoteLogin, in: model) == .done)
        keys.set(.success(nil))
        await model.refresh()
        #expect(step(of: .remoteLogin, in: model) == .openSharing(notAllowed: false))
        keys.set(.failure(HostKeysUnread()))
        await model.refresh()
        let row = model.rows.first { $0.item == .remoteLogin }
        #expect(row?.step == .unknown)
        #expect(row.map { Text.setupNote($0, isRemoteLoginOn: model.isRemoteLoginOn) } == "Not known yet")
    }

    /// Asking macOS for the login item stops the app for a moment: only where it shows.
    @Test func theLineAsksForTheLoginItemOnlyWhereItCounts() async throws {
        let model = setup.model()
        setup.login.status = .enabled
        await model.refresh(all: false)
        #expect(!setup.app.launchAtLogin)
        try await setup.letAMacIn()
        await model.refresh(all: false)
        #expect(setup.app.launchAtLogin)
    }

    /// System Settings changes it too.
    @Test func launchAtLoginIsTheLoginItems() async {
        let model = setup.model()
        await model.refresh()
        #expect(step(of: .launchAtLogin, in: model) == .turnOn)
        setup.login.status = .enabled
        await model.refresh()
        #expect(step(of: .launchAtLogin, in: model) == .done && setup.app.launchAtLogin)
    }

    @Test func whatIsLeftLeavesOutWhatIsNotKnown() async {
        setup.facts[\.hasCodex] = true
        setup.facts[\.access] = .unknown
        setup.connectHooks()
        setup.login.status = .enabled
        let model = setup.model()
        await model.refresh()
        #expect(model.left == 2 && model.rows.count == 5)
        #expect(Text.setupLeft(model.left, of: model.rows.count, isAllSet: model.isAllSet) == "2 of 5 left. It checks again as you come back to this window.")
        #expect(!model.isAllSet)
        // What is not known is not set.
        setup.settings.runsTerminalChatsInTmux = true
        setup.codexHooks.status = .connected
        setup.codex.reviewHooksConnect()
        await model.refresh()
        #expect(model.left == 0 && !model.isAllSet)
        setup.facts[\.access] = .allowed
        await model.refresh()
        #expect(model.isAllSet)
        #expect(Text.setupLeft(0, of: 5, isAllSet: true) == "All set. It checks again as you come back to this window.")
    }

    // MARK: What the buttons do

    /// Connecting is Settings': the card asks for its review, and nothing is written before that is confirmed.
    @Test func connectAsksForTheReviewInSettings() async {
        setup.facts[\.hasCodex] = true
        setup.hooks.plan = sampleChange()
        setup.codexHooks.plan = sampleChange("codex")
        let model = setup.model()
        await model.refresh()
        model.act(on: .hooks(account: "main"))
        #expect(setup.sessions.hooksReview?.action == .connect && setup.sessions.asksForHooksInSettings)
        #expect(setup.codex.hooksReview == nil)
        model.act(on: .codexHooks)
        #expect(setup.codex.hooksReview?.action == .connect && setup.codex.asksForHooksInSettings)
        await model.refresh()
        #expect(setup.hooks.reviewedConnects.isEmpty && setup.codexHooks.reviewedConnects.isEmpty)
        #expect(step(of: .hooks(account: "main"), in: model) == .connect && step(of: .codexHooks, in: model) == .connect)
        setup.sessions.confirmHooksReview()
        setup.codex.confirmHooksReview()
        await model.refresh()
        #expect(step(of: .hooks(account: "main"), in: model) == .done && step(of: .codexHooks, in: model) == .done)
        #expect(setup.launcher.commands.isEmpty && setup.pages.isEmpty)
    }

    /// No review comes of settings that cannot be read, or of a folder that is gone: the row says why, until it is so no more.
    @Test func aRowSaysWhyThereIsNoReview() async throws {
        setup.connectHooks()
        setup.addAccount("work", hooks: .notConnected)
        let work = SetupItem.hooks(account: "work"), hooks = try #require(setup.extraHooks["work"])
        hooks.planError = ClaudeConnectorError.invalidSettings
        let model = setup.model()
        await model.refresh()
        #expect(model.connectProblem(of: work) == nil)
        #expect(!model.act(on: work))
        #expect(model.connectProblem(of: work)?.contains("settings.json") == true && model.connectProblem(of: .hooks(account: "main")) == nil)
        #expect(!setup.sessions.asksForHooksInSettings, "Settings would scroll to it the next time")
        await model.refresh()
        #expect(model.connectProblem(of: work) != nil, "still so")
        hooks.planError = nil
        hooks.plan = sampleChange("work")
        await model.refresh()
        #expect(model.connectProblem(of: work) == nil)
        #expect(model.act(on: work) && setup.sessions.hooksReview != nil)
        setup.sessions.cancelHooksReview()
        try FileManager.default.removeItem(at: setup.room.root.appending(path: ".claude-work"))
        #expect(!model.act(on: work))
        #expect(model.connectProblem(of: work) == "Folder missing")
    }

    /// Main's file comes first: with it broken there is no review for any account. Codex's is its own.
    @Test func aBrokenMainFileIsSaidOnTheRowPressed() async {
        setup.facts[\.hasCodex] = true
        setup.hooks.planError = ClaudeConnectorError.invalidSettings
        setup.codexHooks.planError = ClaudeConnectorError.invalidSettings
        let model = setup.model()
        await model.refresh()
        for item in [SetupItem.hooks(account: "main"), .codexHooks] {
            #expect(!model.act(on: item))
            #expect(model.connectProblem(of: item) == ClaudeConnectorError.invalidSettings.localizedDescription)
        }
        #expect(!setup.codex.asksForHooksInSettings)
    }

    /// Terminal runs it with the `brew` that was found; "Show" brings Terminal forward and starts nothing.
    @Test func installOpensTerminalAndWaits() async {
        setup.room.tmux.isAvailable = false
        let model = setup.model()
        await model.refresh()
        model.act(on: .tmux)
        #expect(step(of: .tmux, in: model) == .installing && model.isInstalling)
        await ControlRoomGridViewsTests.expectSoon { !setup.launcher.commands.isEmpty }
        #expect(setup.launcher.commands == ["'/opt/homebrew/bin/brew' install tmux"])
        model.act(on: .tmux)
        #expect(setup.terminalShown == 1 && setup.launcher.commands.count == 1)
        setup.now += 59
        model.lookForTmux()
        #expect(step(of: .tmux, in: model) == .installing)
        setup.now += 14 * 60
        await model.refresh()
        #expect(step(of: .tmux, in: model) == .stillInstalling)
        setup.now += 1
        model.lookForTmux()
        #expect(step(of: .tmux, in: model) == .installTmux && !model.isInstalling, "15 minutes are over")
        model.act(on: .tmux)
        setup.room.tmux.isAvailable = true
        model.lookForTmux()
        #expect(step(of: .tmux, in: model) == .turnOn && !model.isInstalling)
    }

    /// After a minute the installation may have failed, or its window be closed: the same again, in a window of its own.
    @Test func afterAMinuteItCanBeTriedAgain() async {
        setup.room.tmux.isAvailable = false
        let model = setup.model()
        await model.refresh()
        model.act(on: .tmux)
        await ControlRoomGridViewsTests.expectSoon { setup.launcher.commands.count == 1 }
        setup.now += 60
        model.lookForTmux()
        #expect(step(of: .tmux, in: model) == .stillInstalling && model.isInstalling)
        #expect(Text.setupButton(.stillInstalling) == "Try Again")
        #expect(Text.setupNote(SetupRow(item: .tmux, step: .stillInstalling)) == "Installing in Terminal: brew install tmux")
        model.act(on: .tmux)
        await ControlRoomGridViewsTests.expectSoon { setup.launcher.commands.count == 2 }
        #expect(setup.launcher.commands == Array(repeating: "'/opt/homebrew/bin/brew' install tmux", count: 2) && setup.terminalShown == 0)
        // A minute of its own.
        #expect(step(of: .tmux, in: model) == .installing)
    }

    @Test func aTerminalThatDoesNotOpenInstallsNothing() async {
        setup.room.tmux.isAvailable = false
        setup.launcher = FakeTerminalLauncher(fails: true)
        let model = setup.model()
        await model.refresh()
        model.act(on: .tmux)
        await ControlRoomGridViewsTests.expectSoon { model.terminalFailed }
        #expect(step(of: .tmux, in: model) == .installTmux)
    }

    @Test func withoutBrewItsPageOpens() async {
        setup.room.tmux.isAvailable = false
        setup.facts[\.brew] = nil
        let model = setup.model()
        await model.refresh()
        model.act(on: .tmux)
        #expect(setup.pages.map(\.absoluteString) == ["https://brew.sh"] && setup.launcher.commands.isEmpty && !model.isInstalling)
    }

    /// The setting itself, as Settings and `workdeck /settings` have it; not without tmux.
    @Test func turnOnTurnsTheSettingOn() async {
        let model = setup.model()
        await model.refresh()
        setup.room.tmux.isAvailable = false
        model.act(on: .tmux)
        #expect(!setup.settings.runsTerminalChatsInTmux && step(of: .tmux, in: model) == .installTmux, "tmux was removed meanwhile")
        setup.room.tmux.isAvailable = true
        await model.refresh()
        model.act(on: .tmux)
        #expect(step(of: .tmux, in: model) == .done)
        #expect(ClaudeCodeSettings(defaults: setup.defaults).runsTerminalChatsInTmux, "the setting was not kept")
    }

    @Test func remoteLoginOpensSharingAndLaunchAtLoginTurnsOn() async {
        setup.facts[\.access] = .notAllowed
        let model = setup.model()
        await model.refresh()
        model.act(on: .remoteLogin)
        #expect(setup.pages == [MacsSettingsSection.sharing])
        setup.login.statusAfterRegister = .requiresApproval
        model.act(on: .launchAtLogin)
        #expect(step(of: .launchAtLogin, in: model) == .turnOn && model.launchProblem == LoginItemText.needsApproval)
        // Approved in System Settings.
        setup.login.status = .enabled
        await model.refresh()
        #expect(step(of: .launchAtLogin, in: model) == .done && model.launchProblem == nil)
    }

    // MARK: The line under the list

    @Test func theLineNamesTheFirstThingMissing() async throws {
        setup.room.tmux.isAvailable = false
        let model = setup.model()
        await model.refresh(all: false)
        #expect(setup.facts[\.asked] == 0, "Remote Login was looked at for a line that does not count it")
        func line() -> String? { model.firstMissing.map { Text.setupLine(SetupRow(item: $0, step: model.step(of: $0))) } }
        #expect(model.firstMissing == .hooks(account: "main") && line() == "Session hooks are off")
        setup.connectHooks()
        await model.refresh(all: false)
        #expect(model.firstMissing == .tmux && line() == "tmux is not installed")
        setup.room.tmux.isAvailable = true
        await model.refresh(all: false)
        #expect(model.firstMissing == .tmux && line() == "Chats do not run in tmux")
        setup.settings.runsTerminalChatsInTmux = true
        #expect(model.firstMissing == nil, "nobody sees this Mac")
        setup.facts[\.access] = .notAllowed
        try await setup.letAMacIn()
        await model.refresh(all: false)
        #expect(setup.facts[\.asked] == 1 && model.firstMissing == .remoteLogin && line() == "Remote Login does not let you in")
        setup.facts[\.access] = .allowed
        await model.refresh(all: false)
        #expect(model.firstMissing == .launchAtLogin && line() == "Launch at login is off")
        setup.login.status = .enabled
        await model.refresh(all: false)
        #expect(model.firstMissing == nil)
    }

    @Test func hiddenItComesBackForSomethingElse() async throws {
        setup.settings.runsTerminalChatsInTmux = true
        setup.addAccount("secret-client", hooks: .notConnected)
        var model = setup.model()
        await model.refresh()
        model.hideLine()
        #expect(model.firstMissing == nil && setup.defaults.stringArray(forKey: "controlRoom.setup.hidden") == ["hooks", "hooks.extra"])
        // The next launch.
        model = setup.model()
        await model.refresh()
        #expect(model.firstMissing == nil)
        setup.room.tmux.isAvailable = false
        await model.refresh()
        #expect(model.firstMissing == .tmux, "something else went missing")
        setup.room.tmux.isAvailable = true
        await model.refresh()
        #expect(model.firstMissing == nil)
    }

    /// Main's hooks hide all chats, another account's only its own: hiding the one is not hiding the other, either way.
    @Test func mainsHooksAreApartFromAnothers() async {
        setup.setUpChats()
        setup.addAccount("secret-client", hooks: .notConnected)
        let model = setup.model()
        await model.refresh()
        #expect(model.firstMissing == .hooks(account: "secret-client"))
        model.hideLine()
        #expect(model.firstMissing == nil && setup.store.loadSetupHidden() == ["hooks.extra"])
        setup.hooks.status = .notConnected
        await model.refresh()
        #expect(model.firstMissing == .hooks(account: "main"))
        model.hideLine()
        setup.hooks.status = .connected
        await model.refresh()
        #expect(model.firstMissing == nil && setup.store.loadSetupHidden() == ["hooks.extra"], "main's was fixed, the other's was not")
    }

    /// Not installed, and installed with the chats not in it, are two things.
    @Test func tmuxMissingIsApartFromNotRunIn() async {
        setup.connectHooks()
        setup.room.tmux.isAvailable = false
        let model = setup.model()
        await model.refresh()
        model.hideLine()
        #expect(model.firstMissing == nil)
        setup.room.tmux.isAvailable = true
        await model.refresh()
        #expect(model.firstMissing == .tmux && setup.store.loadSetupHidden().isEmpty)
        model.hideLine()
        #expect(model.firstMissing == nil && setup.store.loadSetupHidden() == ["tmux.off"])
        setup.room.tmux.isAvailable = false
        await model.refresh()
        #expect(model.firstMissing == .tmux)
    }

    /// Hidden with all that was missing then; what was fixed and breaks anew is news.
    @Test func whatBreaksAnewShowsAgain() async {
        let model = setup.model()
        await model.refresh()
        model.hideLine()
        #expect(model.firstMissing == nil, "tmux was missing as well")
        setup.setUpChats()
        await model.refresh()
        #expect(setup.store.loadSetupHidden().isEmpty)
        setup.hooks.status = .notConnected
        await model.refresh()
        #expect(model.firstMissing == .hooks(account: "main"))
    }

    // MARK: Opened again

    /// From Settings, with the window closed: it opens and the card shows, with its introduction only for someone who has not
    /// seen it, and not twice.
    @Test func settingsOpensTheCard() throws {
        let (controller, grid) = setup.make()
        #expect(grid.openSetup() && grid.dialogs.open == nil)
        controller.isOpen = true
        let model = try #require(Self.model(grid))
        #expect(model.isFirstRun)
        model.seen()
        grid.dialogs.close()
        #expect(grid.dialogs.open == nil, "first run's card came after it")
        #expect(grid.openSetup())
        #expect(Self.model(grid) === model && !model.isFirstRun)
        #expect(!grid.openSetup(), "a card shows")
        controller.isOpen = false
    }
}
