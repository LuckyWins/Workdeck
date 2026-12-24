import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// The Settings window's own view, one long form, over fakes, test defaults and temporary folders. One test at a time: each
/// reads what a window draws.
@MainActor
@Suite(.serialized)
struct SettingsViewTests {
    private typealias Views = ControlRoomGridViewsTests
    private let fixture = SettingsFixture()

    /// Session hooks asked for from outside Settings (Control Room's first run): their review shows, whether Settings was
    /// open or opens with it.
    @Test func theHooksReviewIsScrolledTo() async throws {
        fixture.hooks.plan = sampleChange()
        for isOpenFirst in [true, false] {
            fixture.sessions.cancelHooksReview()
            if !isOpenFirst { fixture.sessions.reviewHooksInSettings() }
            try await show { window, offset in
                if isOpenFirst {
                    #expect(offset() < 1)
                    fixture.sessions.reviewHooksInSettings()
                }
                await Views.expectSoon("the review is under the fold") { offset() > 400 }
                // The change it is about, and its buttons.
                try await expectShown("\"x\" : 1", "Cancel", in: window)
            }
        }
    }

    /// Settings was open, was closed, and opens again with the review: the window may be the one from before.
    @Test func aSettingsWindowOpenedAgainScrollsToTheReview() async throws {
        fixture.hooks.plan = sampleChange()
        try await show { window, offset in
            window.orderOut(nil)
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            fixture.sessions.reviewHooksInSettings()
            window.orderFrontRegardless()
            await Views.expectSoon("the review is under the fold") { offset() > 400 }
            try await expectShown("\"x\" : 1", "Cancel", in: window)
        }
    }

    /// No review can be made of a `settings.json` that cannot be read: the reason, in the section's footer, shows instead.
    @Test func theReasonThereIsNoReviewIsScrolledTo() async throws {
        fixture.hooks.planError = ClaudeConnectorError.invalidSettings
        for isOpenFirst in [true, false] {
            if !isOpenFirst { fixture.sessions.reviewHooksInSettings() }
            try await show { window, offset in
                if isOpenFirst { fixture.sessions.reviewHooksInSettings() }
                await Views.expectSoon("the reason is under the fold") { offset() > 400 }
                let lines = try await expectShown("Session hooks", "Claude Code · Instances", in: window)
                // The section's footer in red, which the text recognizer passes over.
                let row = try #require(lines.first { $0.shows("Session hooks") })
                let next = try #require(lines.first { $0.shows("Claude Code · Instances") })
                let pixels = try ControlRoomNewChatCardTests.Pixels(window, dark: ControlRoomPaneMetrics.isDark(window.effectiveAppearance))
                var red = 0
                for y in Int(row.frame.maxY)..<Int(next.frame.minY) {
                    for x in 30..<300 {
                        let color = pixels.color(at: CGPoint(x: x, y: y))
                        if color.red > 180, color.green < 120, color.blue < 120 { red += 1 }
                    }
                }
                #expect(red > 100, "no reason in red under the hooks")
            }
        }
    }

    /// Asked for once, shown once: Settings opens at its top again, whatever the hooks' reason still says, and its own
    /// Connect… scrolls nothing.
    @Test func settingsStaysWhereItIsOtherwise() async throws {
        fixture.hooks.planError = ClaudeConnectorError.invalidSettings
        fixture.sessions.reviewHooksInSettings()
        try await show { _, offset in
            await Views.expectSoon { offset() > 400 }
        }
        try #require(fixture.sessions.hooksError != nil)
        try await show { _, offset in
            await ControlRoomHosting.poll(timeout: .milliseconds(400)) { false }
            #expect(offset() < 1, "a reason shown before scrolled Settings")
            fixture.hooks.planError = nil
            fixture.hooks.plan = sampleChange()
            fixture.sessions.reviewHooksConnect()
            await ControlRoomHosting.poll(timeout: .milliseconds(400)) { false }
            #expect(fixture.sessions.hooksReview != nil && offset() < 1, "Settings' own Connect… scrolled")
        }
    }

    /// The same for Codex's hooks, asked for from Control Room's setup card.
    @Test func codexsHooksReviewIsScrolledTo() async throws {
        fixture.codexHooks.plan = sampleChange("codex")
        fixture.codex.reviewHooksInSettings()
        try await show { window, offset in
            await Views.expectSoon("the review is under the fold") { offset() > 400 }
            #expect(!fixture.codex.asksForHooksInSettings)
            try await expectShown("\"x\" : 1", "Cancel", in: window)
        }
    }

    /// The way to Control Room's setup card, without scrolling.
    @Test func generalOpensTheSetupCard() async throws {
        try await show { window, _ in
            let lines = try await expectShown("Control Room", "Set Up…", in: window)
            let button = try #require(lines.first { $0.shows("Set Up") })
            Views.click(at: button.frame.center, in: window)
            #expect(fixture.setupOpened == 1)
        }
    }

    /// A click on the notch's alert of a new Mac.
    @Test func theMacsAreScrolledTo() async throws {
        let visitors = fixture.macs.visitors
        for isOpenFirst in [true, false] {
            if !isOpenFirst { visitors.asksForSettings = true }
            try await show { window, offset in
                if isOpenFirst { visitors.asksForSettings = true }
                await Views.expectSoon("the Macs are under the fold") { offset() > 400 }
                #expect(!visitors.asksForSettings)
                try await expectShown("Macs you see", "Macs that see this one", "Invite Another Mac", in: window)
            }
        }
    }

    // MARK: Helpers

    @discardableResult
    private func expectShown(_ texts: String..., in window: NSWindow) async throws -> [ControlRoomNewChatCardTests.Line] {
        await ControlRoomHosting.poll(timeout: .milliseconds(400)) { false }
        let lines = try ControlRoomNewChatCardTests.lines(in: window)
        for text in texts {
            #expect(lines.contains { $0.shows(text) }, "no \(text): \(lines.map(\.text))")
        }
        return lines
    }

    /// Settings in a window of its size, off every screen; `offset`: how far the form is scrolled.
    private func show(_ body: (NSWindow, _ offset: () -> CGFloat) async throws -> Void) async throws {
        let host = NSHostingView(rootView: fixture.view)
        host.sizingOptions = []
        let window = OffscreenWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 420, height: 600), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            window.close()
            window.contentView = nil
        }
        await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
        try await body(window) {
            Views.views(NSScrollView.self, in: host).filter { $0.frame.height > 400 }.map(\.contentView.bounds.minY).max() ?? 0
        }
    }
}

/// Everything Settings shows, over fakes: it reads no file of the user's and starts no process.
@MainActor
private final class SettingsFixture {
    let home = makeTemporaryDirectory()
    let work = makeTemporaryDirectory()
    let defaults = makeTestDefaults()
    let hooks = FakeHooksConnector()
    let codexHooks = FakeHooksConnector()
    let macs = FakeMacs()
    private let notch: NotchSettings
    private let claudeSettings: ClaudeCodeSettings
    let sessions: ClaudeSessionsController

    init() {
        notch = NotchSettings(defaults: defaults)
        claudeSettings = ClaudeCodeSettings(defaults: defaults, notch: notch)
        sessions = ClaudeSessionsController(
            settings: claudeSettings, store: ClaudeSessionStore(directory: work.appending(path: "sessions"), liveness: FakeLiveness()) { fixedNow },
            hooksConnector: hooks, activator: FakeActivator(), sleepPreventer: FakeSleepPreventer(), frontmostBundleID: { nil }, home: testTitleHome
        )
    }

    private(set) lazy var codex = CodexSessionsController(
        store: ClaudeSessionStore(directory: work.appending(path: "sessions-codex"), liveness: FakeLiveness(), agent: .codex) { fixedNow },
        hooksConnector: codexHooks, activator: FakeActivator(), sleepPreventer: FakeSleepPreventer(), notch: notch,
        frontmostBundleID: { nil }, home: testTitleHome
    )
    private(set) var setupOpened = 0

    private(set) lazy var view: SettingsView = {
        let settings = AppSettings(defaults: defaults, loginItem: FakeLoginItem())
        let claudeCode = ClaudeCodeController(
            settings: claudeSettings,
            limits: ClaudeLimitsController(
                settings: claudeSettings, store: ClaudeUsageStore(fileURL: work.appending(path: "claude-usage.json")) { fixedNow },
                connector: FakeConnector(), poller: FakePoller(), activity: FakeActivity()
            ),
            sessions: sessions, presenter: FakePresenter(), cameraHousings: { [true] }, clock: { fixedNow }
        )
        let codex = CodexController(
            settings: CodexSettings(defaults: defaults),
            limits: CodexLimitsSource(root: work.appending(path: "codex"), watcher: FakeSessionsWatcher(), fetcher: FakeFetcher(.failed), clock: { fixedNow }),
            sessions: self.codex,
            composer: NotchComposer(settings: notch, presenter: FakePresenter(), cameraHousings: { [true] }, clock: { fixedNow }), clock: { fixedNow }
        )
        let notes = NotesSettings(defaults: defaults)
        let instances = ClaudeInstancesController(
            store: ClaudeInstanceStore(defaults: defaults, home: home), aliasFile: ShellAliasFile(url: home.appending(path: ".zshrc")),
            launcher: FakeTerminalLauncher()
        )
        return SettingsView(
            settings: settings,
            controller: LidSleepController(
                helper: FakeHelperClient(), installer: FakeHelperInstaller(), powerMonitor: FakePowerSourceMonitor(),
                thermalMonitor: FakeThermalMonitor(), settings: settings, appVersion: "1.0 (1)"
            ),
            claudeCode: claudeCode, instances: instances, codex: codex,
            notes: NotesController(
                settings: notes, store: FakeRemindersStore(), launcher: FakeTerminalLauncher(), instances: { [] }, codexBinary: { nil },
                folderCandidates: { [] }, now: { fixedNow }
            ),
            notesShortcuts: NotesShortcutMonitor(settings: notes, poller: FakeKeyStatePolling(), hotKeys: FakeHotKeys(), onTap: {}),
            demo: DemoMode(clock: { fixedNow }),
            updates: UpdateController(
                updater: InertUpdater(), defaults: defaults, installedVersion: "1.8.0", installedBuild: 142, isDemoActive: { false }, showAlert: { _ in }
            ),
            feedback: FeedbackSender(
                system: NoFeedback(), folder: work.appending(path: "feedback"), report: { "" }, appVersion: "1.8.0", macOS: "27.0", model: "Mac"
            ),
            commandLineTool: CommandLineToolController(
                link: CommandLineToolLink(linkURL: home.appending(path: "bin/workdeck"), toolURL: home.appending(path: "workdeck")),
                runner: FakeProcessRunner(ProcessResult(exitCode: 0, stdout: Data(), timedOut: false))
            ),
            tmux: FakeWorkdeckTmux(),
            // Only Copy Diagnostics asks it.
            tmuxServer: TmuxServerStarter(
                supportDirectory: work, environment: [:], isExecutable: { _ in false }, socketName: "workdeck-test-none",
                label: "workdeck-test-none", call: { _ in nil }, signal: { _, _ in -1 }
            ),
            macs: macs.macs, visitors: macs.visitors, openAddMac: {}, openRemoveMac: { _ in }, openSetup: { [unowned self] in setupOpened += 1 }
        )
    }()
}

/// Sends nothing and opens nothing.
@MainActor
private final class NoFeedback: FeedbackSystem {
    func defaultMailApp() -> String? { nil }
    func mailCanCompose(items: [Any]) -> Bool { false }
    func composeMail(recipients: [String], subject: String, items: [Any]) {}
    func open(_ url: URL) {}
    func reveal(_ file: URL) {}
    func copy(_ text: String) {}
}
