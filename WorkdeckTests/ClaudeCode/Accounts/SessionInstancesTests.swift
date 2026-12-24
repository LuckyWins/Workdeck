import Foundation
import Testing
@testable import Workdeck

@MainActor
struct SessionInstancesTests {
    let root = makeTemporaryDirectory()
    let sessionsDirectory = makeTemporaryDirectory().appending(path: "sessions")
    let defaults = makeTestDefaults()
    let liveness = FakeLiveness()
    let mainHooks = FakeHooksConnector()
    let extraHooks = FakeHooksConnector()

    var personal: ClaudeInstance { .extra(named: "personal", home: root) }

    private func makeController(createFolder: Bool = true, home: URL = testTitleHome) -> ClaudeSessionsController {
        if createFolder {
            try? FileManager.default.createDirectory(at: personal.directory, withIntermediateDirectories: true)
        }
        let controller = ClaudeSessionsController(
            settings: ClaudeCodeSettings(defaults: defaults),
            store: ClaudeSessionStore(directory: sessionsDirectory, liveness: liveness) { fixedNow },
            hooksConnector: mainHooks,
            activator: FakeActivator(),
            sleepPreventer: FakeSleepPreventer(),
            frontmostBundleID: { nil },
            makeHooksConnector: { [extraHooks] _ in extraHooks },
            mainSettingsURL: root.appending(path: ".claude/settings.json"),
            home: home
        )
        controller.setInstances([.main(home: root), personal])
        return controller
    }

    private func session(_ id: String, instance: String?, pid: Int32, at seconds: TimeInterval) {
        liveness.startTimes[pid] = fixedNow.addingTimeInterval(-600)
        writeSessionEvent(hookEvent(.userPromptSubmit, at: seconds, session: id) { $0.pid = pid; $0.cwd = "/p/\(id)"; $0.instance = instance }, to: sessionsDirectory)
    }

    @Test func titlesAreReadOnlyFromTheFoldersOfKnownAccounts() async throws {
        func transcript(_ id: String, in folder: String, title: String) throws {
            let directory = root.appending(path: "\(folder)/projects/-p")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data((#"{"type":"ai-title","aiTitle":"\#(title)"}"# + "\n").utf8).write(to: directory.appending(path: "\(id).jsonl"))
        }
        func chat(_ id: String, _ instance: String) -> ClaudeSession {
            var session = ClaudeSession(id: id, cwd: "/p", status: .working, since: fixedNow, lastEventAt: fixedNow)
            session.instance = instance
            return session
        }
        try transcript("p1", in: ".claude-personal", title: "Personal chat")
        try transcript("w1", in: ".claude-work", title: "Work chat")
        mainHooks.status = .connected
        let controller = makeController(home: root)
        controller.start()
        #expect(await controller.titles.title(waitingFor: chat("p1", "personal"), upTo: .seconds(60)) == "Personal chat")
        // An account Workdeck does not know (an old hook entry) is not read, though its folder holds the chat.
        #expect(await controller.titles.title(waitingFor: chat("w1", "work"), upTo: .seconds(60)) == nil)
        controller.removeInstance(named: "personal")
        try transcript("p2", in: ".claude-personal", title: "Another")
        #expect(await controller.titles.title(waitingFor: chat("p2", "personal"), upTo: .seconds(60)) == nil)
    }

    @Test func connectHooksConnectsEveryInstance() {
        let controller = makeController()
        controller.start()
        controller.connectHooks()
        #expect(controller.isHooksConnected)
        #expect(controller.instanceHooks["personal"] == .init(status: .connected, error: nil))
        controller.disconnectHooks()
        #expect(extraHooks.status == .notConnected)
    }

    // MARK: Since when main has them (other Macs clarity spec §3)

    private var connectedAt: Date? { ClaudeCodeSettings(defaults: defaults).hooksConnectedAt }

    @Test func connectKeepsWhenAndDisconnectForgets() {
        let controller = makeController()
        controller.start()
        #expect(connectedAt == nil)
        mainHooks.connectError = ClaudeConnectorError.invalidSettings
        controller.connectHooks()
        #expect(connectedAt == nil, "nothing was written")
        mainHooks.connectError = nil
        controller.connectHooks()
        #expect(connectedAt == controller.store.now)
        // Written again where they were: the chats since then reported.
        let before = Date(timeIntervalSince1970: 1000)
        controller.settings.hooksConnectedAt = before
        controller.connectHooks()
        controller.settleNothingToWrite(.connect)
        #expect(connectedAt == before)
        controller.disconnectHooks()
        #expect(connectedAt == nil)
    }

    /// Hooks of an earlier Workdeck, or put there by hand: nobody knows since when.
    @Test func hooksThatWereThereHaveNoDate() {
        mainHooks.status = .connected
        let controller = makeController()
        controller.start()
        controller.settleNothingToWrite(.connect)
        controller.connectHooks()
        #expect(controller.isHooksConnected && connectedAt == nil)
    }

    /// Workdeck renews the command's path as it starts.
    @Test func aRenewalKeepsTheDate() {
        mainHooks.status = .connected
        let before = Date(timeIntervalSince1970: 1000)
        ClaudeCodeSettings(defaults: defaults).hooksConnectedAt = before
        makeController().start()
        #expect(!mainHooks.repairs.isEmpty && connectedAt == before)
    }

    @Test func startConnectsExtrasWhenMainIsConnected() {
        mainHooks.status = .connected
        let controller = makeController()
        controller.start()
        #expect(extraHooks.status == .connected)
    }

    /// Read as the settings are now, not as they were at launch.
    @Test func theAccountsWithoutHooksAreReadAgain() async {
        mainHooks.status = .connected
        let controller = makeController()
        controller.start()
        #expect(await controller.accountsWithoutHooks() == [])
        extraHooks.status = .notConnected
        #expect(await controller.accountsWithoutHooks() == ["personal"])
        (mainHooks.status, extraHooks.status) = (.notConnected, .connected)
        #expect(await controller.accountsWithoutHooks() == ["main"])
    }

    @Test func aMissingFolderIsNotCreated() {
        mainHooks.status = .connected
        let controller = makeController(createFolder: false)
        controller.start()
        #expect(controller.instanceHooks["personal"]?.error == "Folder missing")
        #expect(extraHooks.status == .notConnected)
    }

    @Test func anInstanceSharingMainsSettingsIsLeftAlone() async throws {
        let mainSettings = root.appending(path: ".claude/settings.json")
        try FileManager.default.createDirectory(at: mainSettings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: mainSettings)
        try FileManager.default.createDirectory(at: personal.directory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: personal.directory.appending(path: "settings.json"), withDestinationURL: mainSettings)
        mainHooks.status = .connected
        let controller = makeController()
        controller.start()
        #expect(controller.instanceHooks["personal"]?.error == "Shares settings.json with main")
        #expect(extraHooks.status == .notConnected)
        #expect(extraHooks.repairs.isEmpty)
        // Its chats report through main's hooks, while main has them.
        #expect(await controller.accountsWithoutHooks() == [])
        mainHooks.status = .notConnected
        #expect(await controller.accountsWithoutHooks() == ["main", "personal"])
    }

    @Test func removeInstanceDisconnectsIt() {
        mainHooks.status = .connected
        let controller = makeController()
        controller.start()
        controller.removeInstance(named: "personal")
        #expect(extraHooks.status == .notConnected)
        #expect(controller.instanceHooks["personal"] == nil)
    }

    @Test func activeAccountAndLatestSessionComeFromEvents() {
        mainHooks.status = .connected
        session("m1", instance: nil, pid: 1, at: 10)
        session("p1", instance: "personal", pid: 2, at: 20)
        let controller = makeController()
        controller.start()
        controller.store.reload()
        #expect(controller.activeAccount == "personal")
        #expect(controller.latestSessionID(ofAccount: "personal") == "p1")
        #expect(controller.latestSessionID(ofAccount: "main") == "m1")
        #expect(controller.viewState.rows.first { $0.id == "p1" }?.account == "personal")
        #expect(controller.viewState.rows.first { $0.id == "m1" }?.account == nil)
    }

    @Test func unknownInstancesAreHidden() {
        mainHooks.status = .connected
        session("m1", instance: nil, pid: 1, at: 10)
        session("x1", instance: "old", pid: 3, at: 20)
        let controller = makeController()
        controller.start()
        controller.store.reload()
        #expect(controller.viewState.rows.map(\.id) == ["m1"])
    }

    @Test func accountTagsOnlyWithSeveralInstances() {
        mainHooks.status = .connected
        session("p1", instance: "personal", pid: 2, at: 20)
        let controller = makeController()
        controller.start()
        controller.store.reload()
        #expect(controller.viewState.rows.first?.account == "personal")
        controller.removeInstance(named: "personal")
        #expect(controller.viewState.rows.isEmpty)
    }

    @Test func theHooksReviewHoldsEveryInstanceTheActionChanges() {
        mainHooks.plan = sampleChange("main")
        extraHooks.plan = sampleChange("personal")
        let controller = makeController()
        controller.start()
        controller.reviewHooksConnect()
        #expect(controller.hooksReview?.changes.map(\.account) == ["main", "personal"])
        controller.confirmHooksReview()
        #expect(extraHooks.status == .connected)
        controller.reviewHooksDisconnect()
        #expect(controller.hooksReview?.action == .disconnect)
        controller.confirmHooksReview()
        #expect(extraHooks.status == .notConnected)
    }

    @Test func aMissingFolderGetsNoHooksTab() {
        mainHooks.plan = sampleChange("main")
        extraHooks.plan = sampleChange("personal")
        let controller = makeController(createFolder: false)
        controller.start()
        controller.reviewHooksConnect()
        #expect(controller.hooksReview?.changes.map(\.account) == ["main"])
    }

    @Test func mainsInvalidFileDoesNotBlockDisconnectingTheOtherHooks() {
        mainHooks.status = .connected
        mainHooks.planError = ClaudeConnectorError.invalidSettings
        extraHooks.plan = sampleChange("personal")
        let controller = makeController()
        controller.start()
        controller.reviewHooksDisconnect()
        #expect(controller.hooksReview?.changes.map(\.account) == ["personal"])
        #expect(controller.hooksError == ClaudeConnectorError.invalidSettings.localizedDescription)
    }

    @Test func aSuccessfulPlanClearsAnExtrasEarlierError() {
        mainHooks.plan = sampleChange("main")
        extraHooks.planError = ClaudeConnectorError.invalidSettings
        let controller = makeController()
        controller.start()
        controller.reviewHooksConnect()
        #expect(controller.instanceHooks["personal"]?.error != nil)
        extraHooks.planError = nil
        extraHooks.plan = sampleChange("personal")
        controller.reviewHooksConnect()
        #expect(controller.instanceHooks["personal"]?.error == nil)
    }

    @Test func confirmingWritesOnlyTheReviewedHooksFiles() {
        mainHooks.plan = sampleChange("main")
        let controller = makeController()
        controller.start()
        controller.reviewHooksConnect()
        controller.confirmHooksReview()
        #expect(mainHooks.reviewedConnects == [sampleChange("main")])
        #expect(extraHooks.reviewedConnects.isEmpty)
    }
}
