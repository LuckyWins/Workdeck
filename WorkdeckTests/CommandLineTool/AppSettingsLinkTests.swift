import Foundation
import ServiceManagement
import Testing
@testable import Workdeck

/// The app's side of the settings requests (CLI settings spec §6.2), over the Settings window's own controllers with
/// their fakes, in a temporary home folder.
@MainActor
struct AppSettingsLinkTests {
    let home = makeTemporaryDirectory()
    /// Session stores and snapshots, apart from the home folder the account tests list.
    let work = makeTemporaryDirectory()
    let defaults = makeTestDefaults()
    let loginItem = FakeLoginItem()
    let power = FakePowerSourceMonitor()
    let installer = FakeHelperInstaller()
    let mainConnector = FakeConnector()
    let extraConnector = FakeConnector()
    let poller = FakePoller()
    let mainHooks = FakeHooksConnector()
    let extraHooks = FakeHooksConnector()
    let codexHooks = FakeHooksConnector()
    let codexWatcher = FakeSessionsWatcher()
    let terminal = FakeTerminalLauncher()
    let tmux = FakeWorkdeckTmux()
    /// The refresh a noticed move to another account starts, as `AppDelegate` wires it.
    let followOn = Box<Task<Void, Never>?>(nil)

    struct Parts {
        let link: AppSettingsLink
        let settings: AppSettings
        let lid: LidSleepController
        let claudeCode: ClaudeCodeController
        let instances: ClaudeInstancesController
        let codex: CodexController
        let chats: ChatsController
    }

    /// The controllers wired and started as `AppDelegate` does, over the fakes as the test set them.
    private func makeLink() -> Parts {
        let settings = AppSettings(defaults: defaults, loginItem: loginItem)
        let lid = LidSleepController(
            helper: FakeHelperClient(), installer: installer, powerMonitor: power, thermalMonitor: FakeThermalMonitor(),
            settings: settings, appVersion: "1.0 (1)", takeoverRetryDelay: .zero, registerRetryDelay: .zero,
            helperRestartDelays: Array(repeating: .zero, count: LidSleepController.helperRestartDelays.count),
            reconnectDelays: Array(repeating: .zero, count: LidSleepController.reconnectDelays.count))
        let claudeSettings = ClaudeCodeSettings(defaults: defaults)
        let mainSettingsURL = home.appending(path: ".claude/settings.json")
        let limits = ClaudeLimitsController(
            settings: claudeSettings,
            store: ClaudeUsageStore(fileURL: work.appending(path: "claude-usage.json"), accountFile: home.appending(path: ".claude.json")) { fixedNow },
            connector: mainConnector,
            poller: poller,
            activity: FakeActivity(),
            makeAccount: { [work, extraConnector] instance in
                AccountLimits(
                    name: instance.name,
                    directory: instance.directory,
                    store: ClaudeUsageStore(fileURL: work.appending(path: "claude-usage-\(instance.name).json")) { fixedNow },
                    connector: extraConnector,
                    poller: FakePoller(),
                    mainSettingsURL: mainSettingsURL
                )
            }
        )
        let sessions = ClaudeSessionsController(
            settings: claudeSettings,
            store: ClaudeSessionStore(directory: work.appending(path: "sessions"), liveness: FakeLiveness()) { fixedNow },
            hooksConnector: mainHooks,
            activator: FakeActivator(),
            sleepPreventer: FakeSleepPreventer(),
            frontmostBundleID: { nil },
            makeHooksConnector: { [extraHooks] _ in extraHooks },
            mainSettingsURL: mainSettingsURL,
            home: testTitleHome
        )
        let claudeCode = ClaudeCodeController(
            settings: claudeSettings, limits: limits, sessions: sessions, presenter: FakePresenter(),
            cameraHousings: { [true] }, clock: { fixedNow })
        let instances = ClaudeInstancesController(
            store: ClaudeInstanceStore(defaults: defaults, home: home),
            aliasFile: ShellAliasFile(url: home.appending(path: ".zshrc")),
            launcher: terminal
        )
        let notch = NotchSettings(defaults: defaults)
        let codex = CodexController(
            settings: CodexSettings(defaults: defaults),
            limits: CodexLimitsSource(root: work.appending(path: "codex-sessions"), watcher: codexWatcher, fetcher: FakeFetcher(.failed), clock: { fixedNow }),
            sessions: CodexSessionsController(
                store: ClaudeSessionStore(directory: work.appending(path: "sessions-codex"), liveness: FakeLiveness(), agent: .codex, oneSessionPerProcess: false) { fixedNow },
                hooksConnector: codexHooks, activator: FakeActivator(), sleepPreventer: FakeSleepPreventer(),
                notch: notch, frontmostBundleID: { nil },
                home: testTitleHome
            ),
            composer: NotchComposer(settings: notch, presenter: FakePresenter(), cameraHousings: { [true] }, clock: { fixedNow }),
            clock: { fixedNow }
        )
        let chats = ChatsController(
            instances: instances, index: ChatIndex(), launcher: terminal, liveSessions: { [] }, vscode: FakeVSCode(),
            vscodeWorkspaces: work.appending(path: "vscode"), tmux: tmux, defaults: defaults, now: { fixedNow })
        instances.onAdded = { claudeCode.instanceAdded($0) }
        instances.onAccountsRefreshed = { skipped in
            claudeCode.limits.checkAccounts(skipping: skipped)
            claudeCode.refresh()
        }
        // Weak, as `AppDelegate`'s `unowned self`: `instances` already holds the Claude Code tool through `onAdded`,
        // and a cycle would keep every test's watchers open.
        claudeCode.limits.onAccountChanged = { [followOn, weak instances] skipped in
            followOn.value = Task { await instances?.refreshAccounts(skipping: skipped) }
        }
        instances.onRemoving = { claudeCode.instanceRemoving($0) }
        claudeCode.setInstances(instances.instances)
        claudeCode.start()
        codex.sessions.start()
        let link = AppSettingsLink(
            settings: settings, lid: lid, claudeCode: claudeCode, instances: instances, codex: codex, chats: chats,
            tmux: tmux, version: "1.8.0", build: 142)
        return Parts(link: link, settings: settings, lid: lid, claudeCode: claudeCode, instances: instances, codex: codex, chats: chats)
    }

    private func write(_ text: String, to path: String) throws {
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func link(_ path: String, to destination: String) throws {
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
    }

    private var zshrc: String? {
        try? String(contentsOf: home.appending(path: ".zshrc"), encoding: .utf8)
    }

    private func protected(_ path: String, _ folder: String) -> String {
        "\(path) links into \(folder), which macOS protects. Change it in Settings on this Mac."
    }

    private func changed(_ path: String) -> String {
        "\(path) changed while Workdeck read it. Try again."
    }

    /// A change planned from a file in the home folder that still holds the bytes it was planned from.
    private func plannedChange(_ account: String = "main", at path: String = ".claude/settings.json", after: String = "{\n  \"x\" : 1\n}") throws -> SettingsChange {
        try write("{}", to: path)
        return SettingsChange(account: account, url: home.appending(path: path), original: Data("{}".utf8), before: "{\n}", after: after, isReformatted: false)
    }

    // MARK: settings

    @Test func reportReadsEveryRow() async throws {
        defaults.set(["work"], forKey: ClaudeInstanceStore.key)
        try write(#"{"oauthAccount":{"emailAddress":"me@example.com"}}"#, to: ".claude.json")
        try write(#"{"oauthAccount":{"emailAddress":"dev@example.com"}}"#, to: ".claude-work/.claude.json")
        loginItem.status = .enabled
        installer.status = .requiresApproval
        mainConnector.status = .connected
        extraConnector.status = .connected
        mainHooks.status = .connected
        extraHooks.status = .connected
        tmux.isAvailable = false
        let parts = makeLink()
        parts.settings.batteryThreshold = 35
        parts.claudeCode.limits.setFetchFromAPI(true)
        parts.claudeCode.settings.runsTerminalChatsInTmux = true
        parts.codex.limits.start(asks: false)
        // The emails are read for the report, as the Instances section reads them when it appears.
        #expect(parts.instances.accounts.isEmpty)

        let report = await parts.link.report()
        #expect(report == SettingsReport(
            launchAtLogin: true, batteryFloor: 35,
            helper: HelperReport(state: .needsApproval, message: nil),
            statusLine: ConnectionReport(connected: true, error: nil),
            claudeHooks: ConnectionReport(connected: true, error: nil),
            fetchUsage: true, tmuxChats: true, tmuxInstalled: false,
            accounts: [
                AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
                AccountReport(name: "work", email: "dev@example.com", summary: "Limits ✓ · Sessions ✓", note: nil),
            ],
            codexFound: true, codexHooks: ConnectionReport(connected: false, error: nil),
            version: "1.8.0", build: 142))
    }

    /// An account file that links into a protected folder is not read for the command: the account shows as not
    /// signed in, and what the window read before stays the window's.
    @Test func reportLeavesOutTheEmailOfALinkedAccountFile() async throws {
        defaults.set(["work"], forKey: ClaudeInstanceStore.key)
        try write(#"{"oauthAccount":{"emailAddress":"secret@example.com"}}"#, to: "Documents/claude.json")
        try link(".claude.json", to: home.appending(path: "Documents/claude.json").path)
        try link(".claude-work/.claude.json", to: home.appending(path: "Documents/claude.json").path)
        let parts = makeLink()
        let report = await parts.link.report()
        #expect(report.accounts.map(\.email) == [nil, nil])
        #expect(parts.instances.accounts.isEmpty)

        // Read by the window, which follows links: kept for the window, still left out of the report.
        await parts.instances.refreshAccounts()
        #expect(parts.instances.accounts["work"] == "secret@example.com")
        #expect(await parts.link.report().accounts.map(\.email) == [nil, nil])
        #expect(parts.instances.accounts["work"] == "secret@example.com")
    }

    /// Reading the accounts may notice a move to another account, which starts a refresh of its own: that one skips
    /// the refused account file too.
    @Test func aFollowOnRefreshSkipsTheRefusedAccountFile() async throws {
        defaults.set(["work"], forKey: ClaudeInstanceStore.key)
        let mainFile = home.appending(path: ".claude.json")
        writeAccountFile("A", to: mainFile)
        try write(#"{"oauthAccount":{"emailAddress":"secret@example.com"}}"#, to: "Documents/claude.json")
        try link(".claude-work/.claude.json", to: home.appending(path: "Documents/claude.json").path)
        let parts = makeLink()
        writeAccountFile("B", to: mainFile)

        _ = await parts.link.report()
        let refresh = try #require(followOn.value)
        await refresh.value
        #expect(parts.instances.accounts["main"] == "x@example.com")
        #expect(parts.instances.accounts["work"] == nil)
    }

    /// The refresh's emails may be stale by the time the answer is built (another process may retarget a link): each
    /// email is read again when the report answers.
    @Test func reportAnswersTheEmailTheFileHoldsWhenItAnswers() async throws {
        defaults.set(["work"], forKey: ClaudeInstanceStore.key)
        try write(#"{"oauthAccount":{"emailAddress":"me@example.com"}}"#, to: ".claude.json")
        try write(#"{"oauthAccount":{"emailAddress":"dev@example.com"}}"#, to: ".claude-work/.claude.json")
        let parts = makeLink()
        let wired = parts.instances.onAccountsRefreshed
        parts.instances.onAccountsRefreshed = { [home] skipped in
            wired?(skipped)
            try? Data(#"{"oauthAccount":{"emailAddress":"new@example.com"}}"#.utf8).write(to: home.appending(path: ".claude-work/.claude.json"))
        }

        let report = await parts.link.report()
        #expect(report.accounts.map(\.email) == ["me@example.com", "new@example.com"])
        // What the refresh read stays the window's.
        #expect(parts.instances.accounts["work"] == "dev@example.com")
    }

    /// An account file that became a link into `~/Documents` after the check is not read for the answer.
    @Test func reportLeavesOutAnAccountFileThatBecameALinkIntoDocuments() async throws {
        defaults.set(["work"], forKey: ClaudeInstanceStore.key)
        try write(#"{"oauthAccount":{"emailAddress":"dev@example.com"}}"#, to: ".claude-work/.claude.json")
        try write(#"{"oauthAccount":{"emailAddress":"secret@example.com"}}"#, to: "Documents/claude.json")
        let parts = makeLink()
        let wired = parts.instances.onAccountsRefreshed
        parts.instances.onAccountsRefreshed = { [home] skipped in
            wired?(skipped)
            let accountFile = home.appending(path: ".claude-work/.claude.json")
            try? FileManager.default.removeItem(at: accountFile)
            try? FileManager.default.createSymbolicLink(at: accountFile, withDestinationURL: home.appending(path: "Documents/claude.json"))
        }

        let report = await parts.link.report()
        #expect(report.accounts.map(\.email) == [nil, nil])
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: home.appending(path: ".claude-work/.claude.json").path)) != nil)
    }

    @Test func reportNamesTheHelpersOtherStatesAndTheErrors() async {
        installer.status = .unavailable("Helper is missing")
        codexHooks.planError = ClaudeConnectorError.invalidSettings
        let parts = makeLink()
        _ = parts.link.review(.codexHooks, .connect)
        let report = await parts.link.report()
        #expect(report.helper == HelperReport(state: .unavailable, message: "Helper is missing"))
        #expect(report.codexHooks == ConnectionReport(connected: false, error: ClaudeConnectorError.invalidSettings.localizedDescription))
        #expect(!report.codexFound)

        installer.status = .notRegistered
        await parts.lid.refresh()
        #expect(await parts.link.report().helper == HelperReport(state: .notRegistered, message: nil))
        installer.status = .enabled
        await parts.lid.refresh()
        #expect(await parts.link.report().helper == HelperReport(state: .approved, message: nil))
    }

    @Test func batteryFloorOutsideTheOptionsIsRefused() async {
        let parts = makeLink()
        for value in [0, 5, 12, 55, -10] {
            #expect(await parts.link.set(.batteryFloor, to: .int(value)) == AppSettingsLink.batteryFloorRefusal)
        }
        #expect(await parts.link.set(.batteryFloor, to: .bool(true)) == AppLinkHandler.badRequest)
        #expect(parts.settings.batteryThreshold == 20)
        #expect(parts.lid.safeguardTask == nil)
    }

    @Test func batteryFloorSchedulesTheSafeguardCheck() async {
        power.current = PowerSnapshot(isOnBattery: true, batteryPercent: 30)
        let parts = makeLink()
        await parts.lid.enable()
        #expect(parts.lid.isActive)

        #expect(await parts.link.set(.batteryFloor, to: .int(40)) == nil)
        #expect(parts.settings.batteryThreshold == 40)
        await parts.lid.safeguardTask?.value
        #expect(!parts.lid.isActive)
        #expect(parts.lid.notice == .cutoff(.lowBattery(threshold: 40)))
    }

    @Test func tmuxChatsWithoutTmuxIsRefused() async {
        tmux.isAvailable = false
        let parts = makeLink()
        #expect(await parts.link.set(.tmuxChats, to: .bool(true)) == "Needs tmux: brew install tmux")
        #expect(!parts.claudeCode.settings.runsTerminalChatsInTmux)
        // Turning it off never needs tmux.
        parts.claudeCode.settings.runsTerminalChatsInTmux = true
        #expect(await parts.link.set(.tmuxChats, to: .bool(false)) == nil)
        #expect(!parts.claudeCode.settings.runsTerminalChatsInTmux)
    }

    @Test func switchesDoWhatTheWindowsControlsDo() async {
        let parts = makeLink()
        #expect(await parts.link.set(.tmuxChats, to: .bool(true)) == nil)
        #expect(parts.claudeCode.settings.runsTerminalChatsInTmux)
        #expect(await parts.link.set(.fetchUsage, to: .bool(true)) == nil)
        #expect(parts.claudeCode.settings.fetchFromAPI)
        #expect(poller.startCount == 1)
        #expect(await parts.link.set(.fetchUsage, to: .bool(false)) == nil)
        #expect(poller.stopCount == 1)
        #expect(await parts.link.set(.fetchUsage, to: .int(1)) == AppLinkHandler.badRequest)
        #expect(!parts.claudeCode.settings.fetchFromAPI)
    }

    @Test func launchAtLoginTurnsOnAndOff() async {
        let parts = makeLink()
        #expect(await parts.link.set(.launchAtLogin, to: .bool(true)) == nil)
        #expect(parts.settings.launchAtLogin)
        #expect(await parts.link.set(.launchAtLogin, to: .bool(false)) == nil)
        #expect(!parts.settings.launchAtLogin)
        #expect(loginItem.registers == 1)
        #expect(loginItem.unregisters == 1)
    }

    @Test func launchAtLoginNeedingApprovalSaysSo() async {
        loginItem.statusAfterRegister = .requiresApproval
        loginItem.error = NSError(domain: "SMAppServiceErrorDomain", code: 1)
        let parts = makeLink()
        #expect(await parts.link.set(.launchAtLogin, to: .bool(true))
            == "Approve Workdeck in System Settings › General › Login Items on this Mac.")
        #expect(!parts.settings.launchAtLogin)
    }

    @Test func launchAtLoginThrowingSaysWhy() async {
        loginItem.statusAfterRegister = .notRegistered
        loginItem.error = NSError(domain: "SMAppServiceErrorDomain", code: 1, userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"])
        let parts = makeLink()
        #expect(await parts.link.set(.launchAtLogin, to: .bool(true)) == "macOS didn't allow it: Operation not permitted.")
        #expect(!parts.settings.launchAtLogin)
    }

    // MARK: reviews

    @Test func aReviewShowsTheWindowsDiffAndItsDigest() throws {
        let change = try plannedChange()
        mainConnector.plan = change
        let parts = makeLink()
        #expect(parts.link.review(.statusLine, .connect) == .review(LinkReview(
            kind: .statusLine, action: .connect,
            files: [LinkReviewFile(account: "main", path: "~/.claude/settings.json", blocks: change.blocks, reformatted: false)],
            explanation: "A backup is saved next to each file.",
            digest: SettingsReviewDigest.digest([change]),
            changedSinceShown: false)))
        // Planning writes nothing and leaves the window's review alone.
        #expect(mainConnector.reviewedConnects.isEmpty)
        #expect(parts.claudeCode.limits.review == nil)
    }

    /// Only the masked diff leaves the app: never the file's text, before or after, or its bytes.
    @Test func aReviewNeverCarriesTheFilesText() throws {
        try write(#"{"env":{"API_KEY":"sk-original"}}"#, to: ".claude/settings.json")
        mainHooks.plan = SettingsChange(
            account: "main",
            url: home.appending(path: ".claude/settings.json"),
            original: Data(#"{"env":{"API_KEY":"sk-original"}}"#.utf8),
            before: "{\n  \"env\" : {\n    \"API_KEY\" : \"sk-before\"\n  }\n}",
            after: "{\n  \"env\" : {\n    \"API_KEY\" : \"sk-after\"\n  },\n  \"hooks\" : {\n  }\n}",
            isReformatted: true)
        let parts = makeLink()
        guard case let .review(review) = parts.link.review(.claudeHooks, .connect) else {
            Issue.record("Expected a review")
            return
        }
        #expect(review.files.map(\.path) == ["~/.claude/settings.json"])
        #expect(review.files.map(\.reformatted) == [true])
        #expect(review.explanation == "A backup is saved next to each file. Your own hooks stay as they are.")
        let json = String(decoding: try JSONEncoder().encode(AppLinkResponse(review: review)), as: UTF8.self)
        for secret in ["sk-original", "sk-before", "sk-after"] {
            #expect(!json.contains(secret))
        }
    }

    @Test func reviewRefusesALinkIntoDocumentsBeforeReading() throws {
        try write("{}", to: "Documents/settings.json")
        try link(".claude/settings.json", to: home.appending(path: "Documents/settings.json").path)
        let settingsURL = home.appending(path: ".claude/settings.json")
        mainConnector.reviewFiles = [settingsURL]
        mainHooks.reviewFiles = [settingsURL]
        codexHooks.reviewFiles = [settingsURL]
        // Planning would record this error where the window shows it.
        mainConnector.planError = ClaudeConnectorError.invalidSettings
        mainHooks.planError = ClaudeConnectorError.invalidSettings
        codexHooks.planError = ClaudeConnectorError.invalidSettings
        let parts = makeLink()
        let refusal = protected("~/.claude/settings.json", "~/Documents")

        for kind in LinkReviewKind.allCases {
            #expect(parts.link.review(kind, .connect) == .failed(refusal))
            #expect(parts.link.apply(kind, .connect, digest: "00") == .failed(refusal))
        }
        #expect(parts.claudeCode.limits.connectError == nil)
        #expect(parts.claudeCode.sessions.hooksError == nil)
        #expect(parts.codex.sessions.hooksError == nil)
        #expect(mainConnector.reviewedConnects.isEmpty)
        #expect(mainHooks.reviewedConnects.isEmpty)
        #expect(codexHooks.reviewedConnects.isEmpty)
    }

    @Test func applyWithAnOldDigestWritesNothing() throws {
        mainConnector.plan = try plannedChange()
        let parts = makeLink()
        guard case let .review(shown) = parts.link.review(.statusLine, .connect) else {
            Issue.record("Expected a review")
            return
        }
        // The file changed after its diff was shown.
        let changed = try plannedChange(after: "{\n  \"y\" : 2\n}")
        mainConnector.plan = changed
        guard case let .review(fresh) = parts.link.apply(.statusLine, .connect, digest: shown.digest) else {
            Issue.record("Expected the new review")
            return
        }
        #expect(fresh.changedSinceShown)
        #expect(fresh.digest == SettingsReviewDigest.digest([changed]))
        #expect(fresh.files.map(\.blocks) == [changed.blocks])
        #expect(mainConnector.reviewedConnects.isEmpty)
        #expect(!parts.claudeCode.limits.isConnected)
    }

    @Test func applyWithTheShownDigestWrites() throws {
        let change = try plannedChange()
        mainConnector.plan = change
        let parts = makeLink()
        guard case let .review(shown) = parts.link.review(.statusLine, .connect) else {
            Issue.record("Expected a review")
            return
        }
        #expect(parts.link.apply(.statusLine, .connect, digest: shown.digest) == .done)
        #expect(mainConnector.reviewedConnects == [change])
        #expect(parts.claudeCode.limits.isConnected)
        #expect(parts.claudeCode.settings.isEnabled)
    }

    @Test func theHooksApplyThroughTheirOwnControllers() throws {
        mainHooks.plan = sampleChange("main")
        codexHooks.status = .connected
        let codexChange = try plannedChange("codex", at: ".codex/hooks.json")
        codexHooks.plan = codexChange
        let parts = makeLink()
        let hooksDigest = SettingsReviewDigest.digest([sampleChange("main")])
        #expect(parts.link.apply(.claudeHooks, .connect, digest: hooksDigest) == .done)
        #expect(mainHooks.reviewedConnects == [sampleChange("main")])
        #expect(parts.claudeCode.sessions.isHooksConnected)

        guard case let .review(review) = parts.link.review(.codexHooks, .disconnect) else {
            Issue.record("Expected a review")
            return
        }
        #expect(review.explanation == "Only Workdeck's hooks are removed.")
        #expect(parts.link.apply(.codexHooks, .disconnect, digest: review.digest) == .done)
        #expect(codexHooks.reviewedDisconnects == [codexChange])
        #expect(!parts.codex.sessions.isHooksConnected)
    }

    @Test func nothingToWriteSettlesAsTheWindowDoes() {
        let parts = makeLink()
        // The file got Workdeck's hooks outside Workdeck.
        mainHooks.status = .connected
        #expect(parts.link.review(.claudeHooks, .connect) == .done)
        #expect(parts.claudeCode.sessions.isHooksConnected)
        #expect(parts.link.apply(.claudeHooks, .connect, digest: "00") == .done)
        #expect(mainHooks.reviewedConnects.isEmpty)
    }

    @Test func aFailedPlanAnswersTheWindowsText() {
        codexHooks.planError = ClaudeConnectorError.invalidSettings
        let parts = makeLink()
        #expect(parts.link.review(.codexHooks, .connect) == .failed(ClaudeConnectorError.invalidSettings.localizedDescription))
        #expect(parts.link.apply(.codexHooks, .connect, digest: "00") == .failed(ClaudeConnectorError.invalidSettings.localizedDescription))
        #expect(codexHooks.reviewedConnects.isEmpty)
    }

    /// The diff goes back only when the file, read again without following links, still holds the bytes the plan was
    /// made from: otherwise it may be another file's text.
    @Test func aReviewOfAFileThatChangedSincePlanningAnswersNoDiff() throws {
        let settingsURL = home.appending(path: ".claude/settings.json")
        mainHooks.plan = SettingsChange(
            account: "main", url: settingsURL, original: Data("{}".utf8), before: "{\n}", after: "{\n  \"x\" : 1\n}", isReformatted: false)
        let parts = makeLink()

        // Gone since.
        #expect(parts.link.review(.claudeHooks, .connect) == .failed(changed("~/.claude/settings.json")))
        // Other bytes since.
        try write(#"{"a":1}"#, to: ".claude/settings.json")
        #expect(parts.link.review(.claudeHooks, .connect) == .failed(changed("~/.claude/settings.json")))
        // There since, when the plan found nothing.
        mainHooks.plan = SettingsChange(account: "main", url: settingsURL, original: nil, before: "", after: "{\n  \"x\" : 1\n}", isReformatted: false)
        #expect(parts.link.review(.claudeHooks, .connect) == .failed(changed("~/.claude/settings.json")))
        #expect(mainHooks.reviewedConnects.isEmpty)
        #expect(parts.claudeCode.sessions.hooksReview == nil)
    }

    /// A file the plan found missing still missing is the plan's: its diff is shown.
    @Test func aReviewOfAFileStillMissingShowsTheDiff() {
        let change = SettingsChange(
            account: "main", url: home.appending(path: ".claude/settings.json"), original: nil, before: "", after: "{\n  \"x\" : 1\n}",
            isReformatted: false)
        mainHooks.plan = change
        let parts = makeLink()
        guard case let .review(review) = parts.link.review(.claudeHooks, .connect) else {
            Issue.record("Expected a review")
            return
        }
        #expect(review.files.map(\.blocks) == [change.blocks])
    }

    /// The check before planning saw a plain file; a link into `~/Documents` put there meanwhile is refused when the
    /// file is read again, even with the very bytes planned from.
    @Test func aReviewOfAFileThatBecameALinkIntoDocumentsIsRefused() throws {
        try write("{}", to: ".claude/settings.json")
        try write("{}", to: "Documents/settings.json")
        let settingsURL = home.appending(path: ".claude/settings.json")
        mainHooks.reviewFiles = [settingsURL]
        mainHooks.plan = try plannedChange()
        mainHooks.whilePlanning = { [home] in
            try? FileManager.default.removeItem(at: settingsURL)
            try? FileManager.default.createSymbolicLink(at: settingsURL, withDestinationURL: home.appending(path: "Documents/settings.json"))
        }
        let parts = makeLink()
        #expect(parts.link.review(.claudeHooks, .connect) == .failed(protected("~/.claude/settings.json", "~/Documents")))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: settingsURL.path)) != nil)
        #expect(mainHooks.reviewedConnects.isEmpty)
    }

    /// `apply` with an old digest answers the new diff: it is read again as well.
    @Test func applyAnswersTheNewDiffOnlyWhenTheFileIsReadAgain() throws {
        mainHooks.plan = try plannedChange()
        let parts = makeLink()
        try write(#"{"a":1}"#, to: ".claude/settings.json")
        #expect(parts.link.apply(.claudeHooks, .connect, digest: "00") == .failed(changed("~/.claude/settings.json")))
        #expect(mainHooks.reviewedConnects.isEmpty)
        #expect(!parts.claudeCode.sessions.isHooksConnected)
    }

    // MARK: accounts

    @Test(arguments: ["../x", "Work", "wörk"])
    func accountAddRefusesABadNameWithoutTouchingDisk(name: String) async throws {
        let parts = makeLink()
        let before = try FileManager.default.contentsOfDirectory(atPath: home.path)
        #expect(await parts.link.addAccount(named: name) == .failure(SettingsRefusal(text: InstanceNameError.invalidCharacters.message)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path) == before)
        #expect(parts.instances.instances.map(\.name) == ["main"])
        #expect(terminal.commands.isEmpty)
    }

    @Test func accountAddRefusesTheWindowsOtherNames() async {
        defaults.set(["work"], forKey: ClaudeInstanceStore.key)
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "") == .failure(SettingsRefusal(text: InstanceNameError.empty.message)))
        #expect(await parts.link.addAccount(named: "main") == .failure(SettingsRefusal(text: InstanceNameError.reserved.message)))
        #expect(await parts.link.addAccount(named: "work") == .failure(SettingsRefusal(text: InstanceNameError.taken.message)))
        #expect(await parts.link.addAccount(named: String(repeating: "a", count: 21)) == .failure(SettingsRefusal(text: InstanceNameError.tooLong.message)))
    }

    @Test func accountAddNeverOpensTerminal() async throws {
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "work") == .success(nil))
        #expect(terminal.commands.isEmpty)
        #expect(parts.instances.instances.map(\.name) == ["main", "work"])
        #expect(FileManager.default.fileExists(atPath: home.appending(path: ".claude-work").path))
        #expect(zshrc?.contains("alias claude-work=") == true)
        // The Claude Code tool took the account in, as after the window's Add.
        #expect(parts.claudeCode.limits.account(named: "work") != nil)
    }

    @Test func accountAddAnswersTheAliasNote() async throws {
        try write("alias claude-work='other'\n", to: ".zshrc")
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "work") == .success("Uses your existing claude-work alias."))
        #expect(await parts.link.report().accounts.last?.note == "Uses your existing claude-work alias.")
    }

    @Test func accountAddRefusesALinkedFolder() async throws {
        try FileManager.default.createDirectory(at: home.appending(path: "dotfiles/claude-work"), withIntermediateDirectories: true)
        try link(".claude-work", to: "dotfiles/claude-work")
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "work")
            == .failure(SettingsRefusal(text: "~/.claude-work is a link; add this account in Settings on this Mac.")))
        #expect(parts.instances.instances.map(\.name) == ["main"])
        #expect(zshrc == nil)
    }

    /// The account's folder is made without following a link, and is a real folder.
    @Test func accountAddMakesARealFolder() async throws {
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "work") == .success(nil))
        var info = stat()
        #expect(lstat(home.appending(path: ".claude-work").path, &info) == 0)
        #expect(info.st_mode & S_IFMT == S_IFDIR)
        #expect(info.st_mode & 0o777 == 0o700)
    }

    @Test func accountAddUsesAnExistingFolder() async throws {
        try write("{}", to: ".claude-work/settings.json")
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "work") == .success(nil))
        #expect(parts.instances.instances.map(\.name) == ["main", "work"])
        #expect(FileManager.default.fileExists(atPath: home.appending(path: ".claude-work/settings.json").path))
    }

    @Test func accountAddRefusesAFileInPlaceOfTheFolder() async throws {
        try write("x", to: ".claude-work")
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "work")
            == .failure(SettingsRefusal(text: "~/.claude-work is a file, not a folder. Remove it or choose another name.")))
        #expect(parts.instances.instances.map(\.name) == ["main"])
        #expect(zshrc == nil)
    }

    /// A link put in place of the folder after `accountFolderRefusal` looked, as a race would leave it, is refused
    /// with the link's text, and nothing is made through it.
    @Test func theFolderCheckRefusesALinkPutThereSinceTheCheck() throws {
        try FileManager.default.createDirectory(at: home.appending(path: "dotfiles/claude-work"), withIntermediateDirectories: true)
        try link(".claude-work", to: home.appending(path: "dotfiles/claude-work").path)
        let work = ClaudeInstance.extra(named: "work", home: home)
        #expect(AppSettingsLink.realFolderProblem(work, home: home)
            == "~/.claude-work is a link; add this account in Settings on this Mac.")
        try link(".claude-gone", to: home.appending(path: "nowhere").path)
        #expect(AppSettingsLink.realFolderProblem(.extra(named: "gone", home: home), home: home)
            == "~/.claude-gone is a link; add this account in Settings on this Mac.")
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: "nowhere").path))
    }

    /// A folder `mkdir` cannot make is not made another way.
    @Test func accountAddSaysWhyTheFolderCannotBeMade() async throws {
        let parts = makeLink()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: home.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.path) }
        #expect(await parts.link.addAccount(named: "work")
            == .failure(SettingsRefusal(text: "Could not create ~/.claude-work: Permission denied.")))
        #expect(parts.instances.instances.map(\.name) == ["main"])
    }

    @Test func accountAddRefusesASettingsLinkIntoDocuments() async throws {
        try write("{}", to: "Documents/settings.json")
        try link(".claude-work/settings.json", to: home.appending(path: "Documents/settings.json").path)
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "work")
            == .failure(SettingsRefusal(text: protected("~/.claude-work/settings.json", "~/Documents"))))
        #expect(parts.instances.instances.map(\.name) == ["main"])
        #expect(zshrc == nil)
    }

    /// An existing folder's account file is read once the account is in the list.
    @Test func accountAddRefusesAnAccountFileLinkIntoDocuments() async throws {
        try write(#"{"oauthAccount":{"emailAddress":"secret@example.com"}}"#, to: "Documents/claude.json")
        try link(".claude-work/.claude.json", to: home.appending(path: "Documents/claude.json").path)
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "work")
            == .failure(SettingsRefusal(text: protected("~/.claude-work/.claude.json", "~/Documents"))))
        #expect(parts.instances.instances.map(\.name) == ["main"])
        #expect(parts.instances.accounts.isEmpty)
    }

    /// The window's Add sheet keeps its own message.
    @Test func accountAddLeavesTheWindowsErrorAlone() async {
        let parts = makeLink()
        parts.instances.error = "The window's message."
        #expect(await parts.link.addAccount(named: "Work") == .failure(SettingsRefusal(text: InstanceNameError.invalidCharacters.message)))
        #expect(await parts.link.addAccount(named: "work") == .success(nil))
        #expect(parts.instances.error == "The window's message.")
    }

    /// The alias goes into `~/.zshrc`, and its backup next to it: a link into a protected folder is refused too.
    @Test func accountAddRefusesAZshrcLinkIntoDocuments() async throws {
        try write("# mine\n", to: "Documents/zshrc")
        try link(".zshrc", to: home.appending(path: "Documents/zshrc").path)
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "work") == .failure(SettingsRefusal(text: protected("~/.zshrc", "~/Documents"))))
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: ".claude-work").path))
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: ".zshrc.workdeck-backup").path))
    }

    @Test func removingMainIsRefused() async {
        let parts = makeLink()
        #expect(parts.link.removeAccount(named: "main") == .failure(SettingsRefusal(text: AppSettingsLink.mainIsKept)))
        #expect(parts.link.removeAccount(named: "nobody") == .failure(SettingsRefusal(text: AppSettingsLink.unknownAccount)))
        #expect(parts.instances.instances.map(\.name) == ["main"])
    }

    @Test func removingAnAccountDropsItsAliasAndKeepsItsFolder() async {
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "work") == .success(nil))
        #expect(parts.link.removeAccount(named: "work") == .success(nil))
        #expect(parts.instances.instances.map(\.name) == ["main"])
        #expect(zshrc?.contains("claude-work") == false)
        #expect(FileManager.default.fileExists(atPath: home.appending(path: ".claude-work").path))
        #expect(parts.claudeCode.limits.account(named: "work") == nil)
    }

    /// The command shows the line to delete; the window's alert is left to the window.
    @Test func removingAnswersTheAliasLeftBehind() async throws {
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "work") == .success(nil))
        let zshrcURL = home.appending(path: ".zshrc")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: zshrcURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: zshrcURL.path) }
        let work = ClaudeInstance.extra(named: "work", home: home)
        #expect(parts.link.removeAccount(named: "work") == .success(ShellAliasFile.line(for: work)))
        #expect(parts.instances.aliasLeftBehind == nil)
        #expect(parts.instances.instances.map(\.name) == ["main"])
    }

    @Test func removingRefusesASettingsLinkIntoDocuments() async throws {
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "work") == .success(nil))
        try write("{}", to: "Documents/settings.json")
        try link(".claude-work/settings.json", to: home.appending(path: "Documents/settings.json").path)
        #expect(parts.link.removeAccount(named: "work") == .failure(SettingsRefusal(text: protected("~/.claude-work/settings.json", "~/Documents"))))
        #expect(parts.instances.instances.map(\.name) == ["main", "work"])
    }

    // MARK: account power

    @Test func theAppTurnsAnAccountOffAndReports() async {
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "personal") == .success(nil))
        var changes: [(String, Bool)] = []
        parts.instances.onPowerChanged = { instance, on in changes.append((instance.name, on)) }
        #expect(parts.link.setAccountPower(name: "personal", on: false) == nil)
        let report = await parts.link.report()
        #expect(report.accounts.first { $0.name == "personal" }?.isOn == false)
        #expect(report.accounts.first { $0.name == "main" }?.isOn == true)
        #expect(changes.map(\.0) == ["personal"] && changes.map(\.1) == [false])
        #expect(parts.link.setAccountPower(name: "personal", on: true) == nil)
        #expect(await parts.link.report().accounts.first { $0.name == "personal" }?.isOn == true)
    }

    @Test func theAppRefusesTheLastAccountOn() async {
        let parts = makeLink()
        #expect(parts.link.setAccountPower(name: "main", on: false) == SettingsRefusal(text: "At least one account stays on."))
        #expect(await parts.link.report().accounts.map(\.isOn) == [true])
    }

    /// `account-remove` of the last account on: main comes back on, and the app hears of it as of the switch.
    @Test func removingTheLastAccountOnTurnsMainOnAndSaysSo() async {
        let parts = makeLink()
        #expect(await parts.link.addAccount(named: "work") == .success(nil))
        #expect(parts.link.setAccountPower(name: "main", on: false) == nil)
        var changes: [(String, Bool)] = []
        parts.instances.onPowerChanged = { instance, on in changes.append((instance.name, on)) }
        #expect(parts.link.removeAccount(named: "work") == .success(nil))
        #expect(changes.map(\.0) == ["main"] && changes.map(\.1) == [true])
        #expect(await parts.link.report().accounts.map(\.isOn) == [true])
    }

    @Test func theAppRefusesAnUnknownAccount() {
        let parts = makeLink()
        #expect(parts.link.setAccountPower(name: "nobody", on: false) == SettingsRefusal(text: "No account named nobody."))
    }

    // MARK: default account

    private func makeChat(in project: String, configFolder: String = ".claude") throws {
        try write(#"{"type":"user","cwd":"/Users/me/api"}"# + "\n", to: "\(configFolder)/projects/\(project)/c1.jsonl")
    }

    @Test func defaultAccountForAnUnknownProjectIsRefused() async throws {
        try makeChat(in: "-Users-me-api")
        let parts = makeLink()
        #expect(await parts.link.setDefaultAccount("main", forProject: "-Users-me-other") == SettingsRefusal(text: AppSettingsLink.unknownProject))
        #expect(parts.chats.defaultAccounts.isEmpty)
        #expect(ChatDefaultAccounts.all(in: defaults).isEmpty)
    }

    /// An account whose `projects` folder links into a protected folder is not listed for the command.
    @Test func defaultAccountSkipsAnAccountWhoseProjectsLinkAway() async throws {
        defaults.set(["work"], forKey: ClaudeInstanceStore.key)
        try write(#"{"type":"user","cwd":"/Users/me/api"}"# + "\n", to: "Documents/projects/-Users-me-api/c1.jsonl")
        try link(".claude-work/projects", to: home.appending(path: "Documents/projects").path)
        let parts = makeLink()
        #expect(await parts.link.setDefaultAccount("work", forProject: "-Users-me-api") == SettingsRefusal(text: AppSettingsLink.unknownProject))
        #expect(ChatDefaultAccounts.all(in: defaults).isEmpty)
    }

    @Test func defaultAccountIsSetAndClearedAsThePickerDoes() async throws {
        defaults.set(["work"], forKey: ClaudeInstanceStore.key)
        // Any account's chats count, of any age.
        try makeChat(in: "-Users-me-api", configFolder: ".claude-work")
        let parts = makeLink()
        #expect(await parts.link.setDefaultAccount("work", forProject: "-Users-me-api") == nil)
        #expect(ChatDefaultAccounts.all(in: defaults) == ["-Users-me-api": "work"])
        #expect(parts.chats.defaultAccount(forProject: "-Users-me-api")?.name == "work")
        #expect(await parts.link.setDefaultAccount("nobody", forProject: "-Users-me-api") == SettingsRefusal(text: AppSettingsLink.unknownAccount))
        #expect(await parts.link.setDefaultAccount(nil, forProject: "-Users-me-api") == nil)
        #expect(ChatDefaultAccounts.all(in: defaults).isEmpty)
    }

    /// The window's picker and `/settings` never offer an account that is off.
    @Test func defaultAccountRefusesAnAccountThatIsOff() async throws {
        defaults.set(["work"], forKey: ClaudeInstanceStore.key)
        try makeChat(in: "-Users-me-api", configFolder: ".claude-work")
        let parts = makeLink()
        #expect(parts.link.setAccountPower(name: "work", on: false) == nil)
        #expect(await parts.link.setDefaultAccount("work", forProject: "-Users-me-api") == SettingsRefusal(text: InstanceText.turnedOff("work")))
        #expect(ChatDefaultAccounts.all(in: defaults).isEmpty)
        #expect(await parts.link.setDefaultAccount("main", forProject: "-Users-me-api") == nil)
        #expect(ChatDefaultAccounts.all(in: defaults) == ["-Users-me-api": "main"])
    }
}
