import Foundation
import Testing
@testable import Workdeck

/// The review planners without the window (CLI settings spec §6.2): one suite per controller.
@Suite struct ReviewPlanTests {
    static let changedAfter = "{\n  \"y\" : 2\n}"

    @MainActor
    @Suite struct StatusLine {
        let root = makeTemporaryDirectory()
        let defaults = makeTestDefaults()
        let mainConnector = FakeConnector()
        let extraConnector = FakeConnector()

        var personal: ClaudeInstance { .extra(named: "personal", home: root) }

        private func makeController() -> (ClaudeLimitsController, ClaudeCodeSettings) {
            try? FileManager.default.createDirectory(at: personal.directory, withIntermediateDirectories: true)
            let settings = ClaudeCodeSettings(defaults: defaults)
            let support = root.appending(path: "support")
            let controller = ClaudeLimitsController(
                settings: settings,
                store: ClaudeUsageStore(fileURL: support.appending(path: "claude-usage.json"), accountFile: root.appending(path: ".claude.json")) { fixedNow },
                connector: mainConnector,
                poller: FakePoller(),
                activity: FakeActivity(),
                makeAccount: { [extraConnector] instance in
                    AccountLimits(
                        name: instance.name,
                        directory: instance.directory,
                        store: ClaudeUsageStore(fileURL: support.appending(path: "claude-usage-\(instance.name).json")) { fixedNow },
                        connector: extraConnector,
                        poller: FakePoller(),
                        mainSettingsURL: root.appending(path: ".claude/settings.json")
                    )
                }
            )
            controller.setInstances([.main(home: root), personal])
            controller.start()
            return (controller, settings)
        }

        @Test func aPlanListsTheChanges() {
            mainConnector.plan = sampleChange("main")
            extraConnector.plan = sampleChange("personal")
            let (controller, _) = makeController()
            #expect(controller.planReview(.connect) == .changes([sampleChange("main"), sampleChange("personal")]))
            // Planning writes nothing and opens no review in the window.
            #expect(controller.review == nil)
            #expect(mainConnector.reviewedConnects.isEmpty)
            #expect(extraConnector.reviewedConnects.isEmpty)
        }

        @Test func anUnchangedFileIsNothingToWrite() {
            let (controller, _) = makeController()
            // The files got Workdeck's command outside Workdeck.
            mainConnector.status = .connected
            extraConnector.status = .connected
            #expect(controller.planReview(.connect) == .nothingToWrite)
            // Settling reads them again, as the window does.
            controller.settleNothingToWrite(.connect)
            #expect(controller.isConnected)
            #expect(controller.account(named: "personal")?.isConnected == true)
            #expect(mainConnector.reviewedConnects.isEmpty)
        }

        @Test func nothingToDisconnectStillDisconnects() {
            mainConnector.status = .connected
            let (controller, _) = makeController()
            #expect(controller.planReview(.disconnect) == .nothingToWrite)
            controller.settleNothingToWrite(.disconnect)
            #expect(!controller.isConnected)
        }

        @Test func anUnreadableMainFileFailsConnect() {
            mainConnector.planError = ClaudeConnectorError.invalidSettings
            extraConnector.plan = sampleChange("personal")
            let (controller, _) = makeController()
            #expect(controller.planReview(.connect) == .failed(ClaudeConnectorError.invalidSettings.localizedDescription))
            // The window shows the same text.
            #expect(controller.connectError == ClaudeConnectorError.invalidSettings.localizedDescription)
            #expect(controller.review == nil)
        }

        @Test func disconnectGoesOnPastABadExtra() {
            mainConnector.status = .connected
            mainConnector.plan = sampleChange("main")
            extraConnector.planError = ClaudeConnectorError.invalidSettings
            let (controller, _) = makeController()
            #expect(controller.planReview(.disconnect) == .changes([sampleChange("main")]))
            #expect(controller.account(named: "personal")?.connectError == ClaudeConnectorError.invalidSettingsMessage(directory: personal.directory))
        }

        @Test func planReviewLeavesTheWindowsReviewAlone() throws {
            mainConnector.plan = sampleChange("main")
            let (controller, settings) = makeController()
            controller.reviewConnect()
            let shown = try #require(controller.review)
            let plan = controller.planReview(.connect)
            guard case let .changes(changes) = plan else {
                Issue.record("Expected changes, got \(plan)")
                return
            }
            controller.applyReview(.connect, reviewed: changes)
            #expect(controller.review == shown)
            #expect(mainConnector.reviewedConnects == [sampleChange("main")])
            #expect(controller.isConnected)
            #expect(settings.isEnabled)
            #expect(settings.connectedAt == fixedNow)
            // A different change to the same file meanwhile: the window's diff is out of date.
            mainConnector.plan = sampleChange("main", after: ReviewPlanTests.changedAfter)
            controller.confirmReview()
            #expect(try #require(controller.review).changedSinceShown)
            #expect(mainConnector.reviewedConnects.count == 1)
        }

        @Test func reviewFilesNameEveryAccountsFiles() {
            mainConnector.reviewFiles = [URL(filePath: "/m/settings.json"), URL(filePath: "/s/statusline.json")]
            extraConnector.reviewFiles = [URL(filePath: "/p/settings.json")]
            let (controller, _) = makeController()
            #expect(controller.reviewFiles == mainConnector.reviewFiles + extraConnector.reviewFiles)
        }

        @Test func theConnectorNamesTheSettingsAndTheChainedStatusLine() {
            let paths = WorkdeckPaths(supportDirectory: root.appending(path: "Workdeck"))
            let settingsURL = personal.directory.appending(path: "settings.json")
            let connector = ClaudeCodeConnector(settingsURL: settingsURL, paths: paths, binaryPath: "/bin/sh", instance: "personal")
            #expect(connector.reviewFiles == [settingsURL, paths.statusLineConfigURL(for: "personal")])
        }
    }

    @MainActor
    @Suite struct ClaudeHooks {
        let root = makeTemporaryDirectory()
        let sessionsDirectory = makeTemporaryDirectory().appending(path: "sessions")
        let settings = ClaudeCodeSettings(defaults: makeTestDefaults())
        let mainHooks = FakeHooksConnector()
        let extraHooks = FakeHooksConnector()

        var personal: ClaudeInstance { .extra(named: "personal", home: root) }

        private func makeController() -> ClaudeSessionsController {
            try? FileManager.default.createDirectory(at: personal.directory, withIntermediateDirectories: true)
            let controller = ClaudeSessionsController(
                settings: settings,
                store: ClaudeSessionStore(directory: sessionsDirectory, liveness: FakeLiveness()) { fixedNow },
                hooksConnector: mainHooks,
                activator: FakeActivator(),
                sleepPreventer: FakeSleepPreventer(),
                frontmostBundleID: { nil },
                makeHooksConnector: { [extraHooks] _ in extraHooks },
                mainSettingsURL: root.appending(path: ".claude/settings.json"),
                home: testTitleHome
            )
            controller.setInstances([.main(home: root), personal])
            controller.start()
            return controller
        }

        @Test func aPlanListsTheChanges() {
            mainHooks.plan = sampleChange("main")
            extraHooks.plan = sampleChange("personal")
            let controller = makeController()
            #expect(controller.planReview(.connect) == .changes([sampleChange("main"), sampleChange("personal")]))
            #expect(controller.hooksReview == nil)
            #expect(mainHooks.reviewedConnects.isEmpty)
            #expect(extraHooks.reviewedConnects.isEmpty)
        }

        @Test func anUnchangedFileIsNothingToWrite() {
            let controller = makeController()
            // The file got Workdeck's hooks outside Workdeck.
            mainHooks.status = .connected
            #expect(controller.planReview(.connect) == .nothingToWrite)
            controller.settleNothingToWrite(.connect)
            #expect(controller.isHooksConnected)
            #expect(mainHooks.reviewedConnects.isEmpty)
        }

        @Test func nothingToDisconnectStillDisconnects() {
            mainHooks.status = .connected
            let controller = makeController()
            #expect(controller.planReview(.disconnect) == .nothingToWrite)
            controller.settleNothingToWrite(.disconnect)
            #expect(!controller.isHooksConnected)
        }

        @Test func anUnreadableMainFileFailsConnect() {
            mainHooks.planError = ClaudeConnectorError.invalidSettings
            extraHooks.plan = sampleChange("personal")
            let controller = makeController()
            #expect(controller.planReview(.connect) == .failed(ClaudeConnectorError.invalidSettings.localizedDescription))
            #expect(controller.hooksError == ClaudeConnectorError.invalidSettings.localizedDescription)
            #expect(controller.hooksReview == nil)
        }

        @Test func disconnectGoesOnPastABadExtra() {
            mainHooks.status = .connected
            mainHooks.plan = sampleChange("main")
            extraHooks.planError = ClaudeConnectorError.invalidSettings
            let controller = makeController()
            #expect(controller.planReview(.disconnect) == .changes([sampleChange("main")]))
            #expect(controller.instanceHooks["personal"]?.error == ClaudeConnectorError.invalidSettingsMessage(directory: personal.directory))
        }

        @Test func planReviewLeavesTheWindowsReviewAlone() throws {
            mainHooks.plan = sampleChange("main")
            let controller = makeController()
            controller.reviewHooksConnect()
            let shown = try #require(controller.hooksReview)
            let plan = controller.planReview(.connect)
            guard case let .changes(changes) = plan else {
                Issue.record("Expected changes, got \(plan)")
                return
            }
            controller.applyReview(.connect, reviewed: changes)
            #expect(controller.hooksReview == shown)
            #expect(mainHooks.reviewedConnects == [sampleChange("main")])
            #expect(controller.isHooksConnected)
            #expect(settings.isEnabled)
            // A different change to the same file meanwhile: the window's diff is out of date.
            mainHooks.plan = sampleChange("main", after: ReviewPlanTests.changedAfter)
            controller.confirmHooksReview()
            #expect(try #require(controller.hooksReview).changedSinceShown)
            #expect(mainHooks.reviewedConnects.count == 1)
        }

        @Test func reviewFilesNameEveryAccountsFiles() {
            mainHooks.reviewFiles = [URL(filePath: "/m/settings.json")]
            extraHooks.reviewFiles = [URL(filePath: "/p/settings.json")]
            let controller = makeController()
            #expect(controller.reviewFiles == mainHooks.reviewFiles + extraHooks.reviewFiles)
        }

        @Test func theConnectorNamesItsSettings() {
            let url = personal.directory.appending(path: "settings.json")
            let connector = SessionHooksConnector(file: ClaudeSettingsFile(url: url), binaryPath: "/bin/sh", instance: "personal")
            #expect(connector.reviewFiles == [url])
        }
    }

    @MainActor
    @Suite struct CodexHooks {
        let directory = makeTemporaryDirectory()
        let hooks = FakeHooksConnector()

        private func makeController() -> CodexSessionsController {
            let store = ClaudeSessionStore(directory: directory, liveness: FakeLiveness(), agent: .codex, oneSessionPerProcess: false) { fixedNow }
            let controller = CodexSessionsController(
                store: store,
                hooksConnector: hooks,
                activator: FakeActivator(),
                sleepPreventer: FakeSleepPreventer(),
                notch: NotchSettings(defaults: makeTestDefaults()),
                frontmostBundleID: { nil },
                home: testTitleHome
            )
            controller.start()
            return controller
        }

        @Test func aPlanListsTheChanges() {
            hooks.plan = sampleChange("codex")
            let controller = makeController()
            #expect(controller.planReview(.connect) == .changes([sampleChange("codex")]))
            #expect(controller.hooksReview == nil)
            #expect(hooks.reviewedConnects.isEmpty)
        }

        @Test func anUnchangedFileIsNothingToWrite() {
            let controller = makeController()
            // The file got Workdeck's hooks outside Workdeck.
            hooks.status = .connected
            #expect(controller.planReview(.connect) == .nothingToWrite)
            controller.settleNothingToWrite(.connect)
            #expect(controller.isHooksConnected)
            #expect(hooks.reviewedConnects.isEmpty)
        }

        @Test func nothingToDisconnectStillDisconnects() {
            hooks.status = .connected
            let controller = makeController()
            #expect(controller.planReview(.disconnect) == .nothingToWrite)
            controller.settleNothingToWrite(.disconnect)
            #expect(!controller.isHooksConnected)
        }

        @Test func anUnreadableFileFailsConnect() {
            hooks.planError = ClaudeConnectorError.invalidSettings
            let controller = makeController()
            #expect(controller.planReview(.connect) == .failed(ClaudeConnectorError.invalidSettings.localizedDescription))
            #expect(controller.hooksError == ClaudeConnectorError.invalidSettings.localizedDescription)
        }

        @Test func disconnectGoesOnPastABadFile() {
            // Codex has one file and no extra accounts: as in the window, disconnecting still runs and reports the error.
            hooks.status = .connected
            hooks.planError = ClaudeConnectorError.invalidSettings
            let controller = makeController()
            #expect(controller.planReview(.disconnect) == .nothingToWrite)
            #expect(controller.hooksError == ClaudeConnectorError.invalidSettings.localizedDescription)
        }

        @Test func planReviewLeavesTheWindowsReviewAlone() throws {
            hooks.plan = sampleChange("codex")
            let controller = makeController()
            controller.reviewHooksConnect()
            let shown = try #require(controller.hooksReview)
            let plan = controller.planReview(.connect)
            guard case let .changes(changes) = plan else {
                Issue.record("Expected changes, got \(plan)")
                return
            }
            controller.applyReview(.connect, reviewed: changes)
            #expect(controller.hooksReview == shown)
            #expect(hooks.reviewedConnects == [sampleChange("codex")])
            #expect(controller.isHooksConnected)
            // A different change to the same file meanwhile: the window's diff is out of date.
            hooks.plan = sampleChange("codex", after: ReviewPlanTests.changedAfter)
            controller.confirmHooksReview()
            #expect(try #require(controller.hooksReview).changedSinceShown)
            #expect(hooks.reviewedConnects.count == 1)
        }

        @Test func applyingNoChangeWritesNothing() {
            let controller = makeController()
            controller.applyReview(.connect, reviewed: [])
            controller.applyReview(.disconnect, reviewed: [])
            #expect(hooks.reviewedConnects.isEmpty)
            #expect(hooks.reviewedDisconnects.isEmpty)
        }

        @Test func reviewFilesNameTheHooksFile() {
            hooks.reviewFiles = [URL(filePath: "/c/hooks.json")]
            #expect(makeController().reviewFiles == [URL(filePath: "/c/hooks.json")])
        }

        @Test func theConnectorNamesTheHooksFile() {
            let url = directory.appending(path: "hooks.json")
            let connector = CodexHooksConnector(file: ClaudeSettingsFile(url: url), binaryPath: "/bin/sh", isExecutable: { _ in true })
            #expect(connector.reviewFiles == [url])
        }
    }
}
