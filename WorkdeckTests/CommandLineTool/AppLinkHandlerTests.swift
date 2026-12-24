import Foundation
import Testing
@testable import Workdeck

@MainActor
struct AppLinkHandlerTests {
    @Test func lidStatusReportsTheController() async {
        let lid = FakeLidControl()
        let tmux = FakeTmuxStart()
        let handler = AppLinkHandler(lid: lid, tmux: tmux.closure, settings: FakeSettingsControl())

        let response = await handler.response(to: line("lid-status"))
        #expect(response == AppLinkResponse(error: nil, lid: FakeLidControl.sample))
        #expect(lid.setCalls.isEmpty)
        #expect(tmux.count == 0)
    }

    @Test func lidOnAndOffCallTheSwitchPathThenReport() async {
        var on = FakeLidControl.sample
        on.isActive = true
        on.isWanted = true
        let lid = FakeLidControl()
        lid.afterSet = on
        let tmux = FakeTmuxStart()
        let handler = AppLinkHandler(lid: lid, tmux: tmux.closure, settings: FakeSettingsControl())

        #expect(await handler.response(to: line("lid-on")) == AppLinkResponse(lid: on))
        #expect(lid.setCalls == [true])

        var off = FakeLidControl.sample
        off.notice = "Turned off: battery below 20%"
        lid.afterSet = off
        #expect(await handler.response(to: line("lid-off")) == AppLinkResponse(lid: off))
        #expect(lid.setCalls == [true, false])
        #expect(tmux.count == 0)
    }

    @Test func startTmuxAnswersTheStartersError() async {
        let lid = FakeLidControl()
        let running = FakeTmuxStart(result: nil)
        #expect(await AppLinkHandler(lid: lid, tmux: running.closure, settings: FakeSettingsControl()).response(to: line("start-tmux")) == AppLinkResponse())
        #expect(running.count == 1)

        let missing = FakeTmuxStart(result: "tmux is not installed on this Mac.")
        #expect(await AppLinkHandler(lid: lid, tmux: missing.closure, settings: FakeSettingsControl()).response(to: line("start-tmux"))
            == AppLinkResponse(error: "tmux is not installed on this Mac."))
        #expect(missing.count == 1)
        #expect(!lid.wasTouched)
    }

    @Test(arguments: [
        "rm -rf", "", "{}", "null", #""lid-on""#, #"["lid-on"]"#, #"{"request":"rm -rf"}"#, #"{"request":"LID-ON"}"#,
        #"{"request":"lid-on"#, #"{"request":"lid-on"} {"request":"lid-off"}"#, #"{"request":"lid-on"}x"#,
        #"{"request":"lid-on\u0000"}"#, #"{"request":null}"#, #"{"lid-on":true}"#, #"{"request":["lid-on"]}"#,
    ])
    func unknownRequestRunsNothing(request: String) async {
        let lid = FakeLidControl()
        let tmux = FakeTmuxStart()
        let handler = AppLinkHandler(lid: lid, tmux: tmux.closure, settings: FakeSettingsControl())

        #expect(await handler.response(to: request) == AppLinkResponse(error: "Unknown request."))
        #expect(!lid.wasTouched)
        #expect(tmux.count == 0)
    }

    /// The word form of the first version is not read any more: the command and the app ship together.
    @Test(arguments: ["lid-status", "lid-on", "lid-off", "start-tmux", "lid-on\r", " lid-status", "start-tmux\0"])
    func aBareWordIsUnknown(request: String) async {
        let lid = FakeLidControl()
        let tmux = FakeTmuxStart()
        let handler = AppLinkHandler(lid: lid, tmux: tmux.closure, settings: FakeSettingsControl())

        #expect(await handler.response(to: request) == AppLinkResponse(error: "Unknown request."))
        #expect(!lid.wasTouched)
        #expect(tmux.count == 0)
    }

    /// The cap holds for the line itself, whoever passes it in; a line of exactly the cap is read.
    @Test func aRequestOverTheCapIsRefused() async {
        let lid = FakeLidControl()
        let tmux = FakeTmuxStart()
        let handler = AppLinkHandler(lid: lid, tmux: tmux.closure, settings: FakeSettingsControl())
        let request = line("lid-on")
        let padding = String(repeating: " ", count: AppLink.maxRequestBytes - request.utf8.count)

        let atTheCap = request + padding
        #expect(atTheCap.utf8.count == 1024)
        #expect(await handler.response(to: atTheCap) == AppLinkResponse(lid: FakeLidControl.sample))
        #expect(lid.setCalls == [true])

        let overTheCap = request + padding + " "
        #expect(overTheCap.utf8.count == 1025)
        #expect(await handler.response(to: overTheCap) == AppLinkResponse(error: "Unknown request."))
        #expect(lid.setCalls == [true])
        #expect(tmux.count == 0)
    }

    /// Fields a request does not take are ignored; the request runs as without them.
    @Test func fieldsAnOldRequestDoesNotTakeAreIgnored() async {
        let lid = FakeLidControl()
        let handler = AppLinkHandler(lid: lid, tmux: FakeTmuxStart().closure, settings: FakeSettingsControl())

        let response = await handler.response(to: #"{"request":"lid-status","name":"work","value":true}"#)
        #expect(response == AppLinkResponse(lid: FakeLidControl.sample))
        #expect(lid.setCalls.isEmpty)
    }

    @Test func aWrongTypedFieldOnALidRequestIsABadRequest() async {
        let lid = FakeLidControl()
        let tmux = FakeTmuxStart()
        let handler = AppLinkHandler(lid: lid, tmux: tmux.closure, settings: FakeSettingsControl())

        #expect(await handler.response(to: #"{"request":"lid-on","name":5}"#) == AppLinkResponse(error: "Bad request."))
        #expect(await handler.response(to: #"{"request":"start-tmux","value":"x"}"#) == AppLinkResponse(error: "Bad request."))
        #expect(lid.setCalls.isEmpty)
        #expect(tmux.count == 0)
    }

    // MARK: Settings requests

    private func settingsHandler(_ fake: FakeSettingsControl = FakeSettingsControl()) -> AppLinkHandler {
        AppLinkHandler(lid: FakeLidControl(), tmux: FakeTmuxStart().closure, settings: fake)
    }

    @Test func settingsAnswersTheReport() async {
        let fake = FakeSettingsControl()
        #expect(await settingsHandler(fake).response(to: line("settings")) == AppLinkResponse(settings: FakeSettingsControl.sample))
    }

    @Test func setRoutesAndAnswersAFreshReport() async {
        let fake = FakeSettingsControl()
        var changed = FakeSettingsControl.sample
        changed.batteryFloor = 25
        fake.current = changed
        let response = await settingsHandler(fake).response(to: #"{"request":"set","setting":"battery-floor","value":25}"#)
        #expect(response == AppLinkResponse(settings: changed))
        #expect(fake.calls == [.set(.batteryFloor, .int(25)), .report])
    }

    @Test func setRefusalIsTheError() async {
        let fake = FakeSettingsControl()
        fake.setResult = "No."
        let response = await settingsHandler(fake).response(to: #"{"request":"set","setting":"tmux-chats","value":true}"#)
        #expect(response.error == "No.")
        #expect(response.settings != nil)
    }

    @Test func reviewAndApplyRoute() async {
        let fake = FakeSettingsControl()
        let handler = settingsHandler(fake)
        _ = await handler.response(to: #"{"request":"review","kind":"status-line","action":"connect"}"#)
        _ = await handler.response(to: #"{"request":"apply","kind":"codex-hooks","action":"disconnect","digest":"ab"}"#)
        #expect(fake.calls.contains(.review(.statusLine, .connect)))
        #expect(fake.calls.contains(.apply(.codexHooks, .disconnect, "ab")))
    }

    @Test func aReviewOutcomeIsAnswered() async {
        let fake = FakeSettingsControl()
        let review = LinkReview(
            kind: .claudeHooks, action: .connect,
            files: [LinkReviewFile(account: "main", path: "~/.claude/settings.json", blocks: [.unchanged(3)], reformatted: false)],
            explanation: nil, digest: "d", changedSinceShown: false)
        fake.reviewOutcome = .review(review)
        #expect(await settingsHandler(fake).response(to: #"{"request":"review","kind":"claude-hooks","action":"connect"}"#)
            == AppLinkResponse(review: review))
    }

    @Test func doneAnswersWithAFreshReport() async {
        let fake = FakeSettingsControl()
        fake.applyOutcome = .done
        let response = await settingsHandler(fake)
            .response(to: #"{"request":"apply","kind":"status-line","action":"connect","digest":"x"}"#)
        #expect(response == AppLinkResponse(settings: FakeSettingsControl.sample))
        #expect(fake.calls == [.apply(.statusLine, .connect, "x"), .report])
    }

    @Test func failedAnswersWithTheText() async {
        let fake = FakeSettingsControl()
        fake.applyOutcome = .failed("The file changed.")
        let response = await settingsHandler(fake)
            .response(to: #"{"request":"apply","kind":"status-line","action":"connect","digest":"x"}"#)
        #expect(response == AppLinkResponse(error: "The file changed."))
    }

    @Test func accountRequestsRoute() async {
        let fake = FakeSettingsControl()
        fake.addResult = .success("alias added")
        let handler = settingsHandler(fake)
        let added = await handler.response(to: #"{"request":"account-add","name":"work"}"#)
        #expect(added.note == "alias added")
        #expect(added.settings == FakeSettingsControl.sample)
        fake.removeResult = .failure(SettingsRefusal(text: "Not found."))
        #expect(await handler.response(to: #"{"request":"account-remove","name":"x"}"#).error == "Not found.")
        _ = await handler.response(to: #"{"request":"default-account","project":"-p","account":"work"}"#)
        _ = await handler.response(to: #"{"request":"default-account","project":"-p"}"#)
        #expect(fake.calls.contains(.addAccount("work")))
        #expect(fake.calls.contains(.removeAccount("x")))
        #expect(fake.calls.contains(.defaultAccount("work", "-p")))
        #expect(fake.calls.contains(.defaultAccount(nil, "-p")))
    }

    @Test func accountPowerRoutesAndAnswersTheReport() async {
        let fake = FakeSettingsControl()
        let handler = settingsHandler(fake)
        let answer = await handler.response(to: #"{"request":"account-power","name":"personal","value":false}"#)
        #expect(answer == AppLinkResponse(settings: FakeSettingsControl.sample))
        _ = await handler.response(to: #"{"request":"account-power","name":"main","value":true}"#)
        #expect(fake.calls.filter { if case .accountPower = $0 { true } else { false } } == [
            .accountPower("personal", false), .accountPower("main", true),
        ])
        fake.powerResult = SettingsRefusal(text: "At least one account stays on.")
        let refused = await handler.response(to: #"{"request":"account-power","name":"work","value":false}"#)
        #expect(refused.error == "At least one account stays on.")
        #expect(refused.settings == FakeSettingsControl.sample)
    }

    @Test func accountPowerLogsNoName() {
        let call = AppLinkCall(request: .accountPower, value: .bool(false), name: "secret-name")
        #expect(AppLinkHandler.logDescription(of: call) == "request account-power")
    }

    @Test func setWithAStringValueIsABadRequest() async {
        let fake = FakeSettingsControl()
        let response = await settingsHandler(fake).response(to: #"{"request":"set","setting":"battery-floor","value":"25"}"#)
        #expect(response == AppLinkResponse(error: "Bad request."))
        #expect(fake.calls.isEmpty)
    }

    @Test func reviewWithoutKindIsABadRequest() async {
        let fake = FakeSettingsControl()
        #expect(await settingsHandler(fake).response(to: #"{"request":"review","action":"connect"}"#)
            == AppLinkResponse(error: "Bad request."))
        #expect(fake.calls.isEmpty)
    }

    @Test(arguments: [
        #"{"request":"set","setting":"battery-floor"}"#,
        #"{"request":"set","value":true}"#,
        #"{"request":"apply","kind":"status-line","action":"connect"}"#,
        #"{"request":"account-add"}"#,
        #"{"request":"account-remove","name":5}"#,
        #"{"request":"default-account","account":"work"}"#,
        #"{"request":"review","kind":"nope","action":"connect"}"#,
        #"{"request":"account-power","value":false}"#,
        #"{"request":"account-power","name":"work"}"#,
        #"{"request":"account-power","name":"work","value":0}"#,
        #"{"request":"account-power","name":"work","value":"false"}"#,
        #"{"request":"account-power","name":"../x","value":false}"#,
        #"{"request":"account-power","name":"Work","value":true}"#,
    ])
    func aBadRequestCallsNothing(request: String) async {
        let fake = FakeSettingsControl()
        #expect(await settingsHandler(fake).response(to: request) == AppLinkResponse(error: "Bad request."))
        #expect(fake.calls.isEmpty)
    }

    @Test func anAccountNameNeverReachesTheLog() {
        let call = AppLinkCall(request: .defaultAccount, name: "secret-name", project: "-Users-me-secret", account: "secret-acct")
        let text = AppLinkHandler.logDescription(of: call)
        #expect(text == "request default-account")
        let add = AppLinkCall(request: .accountAdd, name: "secret-name")
        #expect(!AppLinkHandler.logDescription(of: add).contains("secret"))
        let apply = AppLinkCall(request: .apply, kind: .statusLine, action: .connect, digest: "dd")
        #expect(AppLinkHandler.logDescription(of: apply) == "request apply kind status-line action connect")
    }

    // MARK: Other Macs

    private let mini = "0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50"
    private let key = SSHKeyPair(seed: Data(32..<64))!.publicKey

    private func macsHandler(_ fake: FakeVisitors) -> AppLinkHandler {
        AppLinkHandler(lid: FakeLidControl(), tmux: FakeTmuxStart().closure, settings: FakeSettingsControl(), visitors: fake)
    }

    private func encoded(_ call: AppLinkCall) throws -> String { String(decoding: try JSONEncoder().encode(call), as: UTF8.self) }

    @Test func aMacsRequestsRoute() async throws {
        let fake = FakeVisitors()
        let handler = macsHandler(fake)
        #expect(await handler.response(to: line("mac-hello")) == AppLinkResponse(hello: FakeVisitors.hello))

        let pair = AppLinkCall(request: .macPair, mac: MacCall(id: mini, name: "Mac mini", key: key.line))
        #expect(await handler.response(to: try encoded(pair)) == AppLinkResponse())
        fake.refusal = .invitationEnded
        var invited = pair
        invited.mac?.invitation = "0123456789abcdef"
        #expect(await handler.response(to: try encoded(invited)) == AppLinkResponse(refusal: .invitationEnded))
        let request = MacPairRequest(id: MacID(mini)!, name: "Mac mini", key: key)
        #expect(fake.pairs == [request, request])
        #expect(fake.invitations == [nil, "0123456789abcdef"])

        let link = try encoded(AppLinkCall(request: .macLink, mac: MacCall(id: mini, key: key.fingerprint)))
        fake.refusal = .notPaired
        #expect(await handler.response(to: link) == AppLinkResponse(refusal: .notPaired))
        fake.refusal = nil
        guard case .stream(let open) = await handler.answer(link) else { return #expect(Bool(false), "no stream") }
        #expect(fake.channels.isEmpty)
        open(MemoryChannel.pair().0)
        #expect(fake.channels.count == 1)
        #expect(fake.links == [MacID(mini), MacID(mini)])
        #expect(fake.linkKeys == [key.fingerprint, key.fingerprint])
    }

    @Test func aTerminalsRequestRoutes() async throws {
        let fake = FakeVisitors()
        let handler = macsHandler(fake)
        let attach = try encoded(AppLinkCall(request: .macAttach, mac: MacCall(id: mini, key: key.fingerprint, session: "chat-1")))
        fake.refusal = .noSession
        #expect(await handler.response(to: attach) == AppLinkResponse(refusal: .noSession))
        fake.refusal = nil
        guard case .stream(let open) = await handler.answer(attach) else { return #expect(Bool(false), "no stream") }
        #expect(fake.terminals.isEmpty)
        open(MemoryChannel.pair().0)
        #expect(fake.terminals.count == 1 && fake.channels.isEmpty)
        #expect(fake.links == [MacID(mini), MacID(mini)] && fake.linkKeys == [key.fingerprint, key.fingerprint])
        #expect(fake.sessions == ["chat-1", "chat-1"])
    }

    @Test(arguments: [
        #"{"request":"mac-attach"}"#,
        #"{"request":"mac-attach","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","key":"PRINT"}}"#,
        #"{"request":"mac-attach","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","session":"chat-1"}}"#,
        #"{"request":"mac-attach","mac":{"key":"PRINT","session":"chat-1"}}"#,
        #"{"request":"mac-attach","mac":{"id":"../../x","key":"PRINT","session":"chat-1"}}"#,
        #"{"request":"mac-attach","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","key":"KEY","session":"chat-1"}}"#,
        #"{"request":"mac-attach","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","key":"PRINT","session":""}}"#,
        #"{"request":"mac-attach","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","key":"PRINT","session":"-t"}}"#,
        #"{"request":"mac-attach","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","key":"PRINT","session":"chat:1.0"}}"#,
        #"{"request":"mac-attach","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","key":"PRINT","session":"chat-1\n"}}"#,
        #"{"request":"mac-pair"}"#,
        #"{"request":"mac-pair","mac":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50"}"#,
        #"{"request":"mac-pair","mac":{"name":"Mac mini","key":"KEY"}}"#,
        #"{"request":"mac-pair","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","key":"KEY"}}"#,
        #"{"request":"mac-pair","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","name":"Mac mini"}}"#,
        #"{"request":"mac-pair","mac":{"id":"../../x","name":"Mac mini","key":"KEY"}}"#,
        #"{"request":"mac-pair","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","name":5,"key":"KEY"}}"#,
        #"{"request":"mac-pair","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","name":"Mac mini","key":"command=\"id\" KEY"}}"#,
        #"{"request":"mac-pair","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","name":"Mac mini","key":"KEY","invitation":7}}"#,
        #"{"request":"mac-link"}"#,
        #"{"request":"mac-link","mac":{}}"#,
        #"{"request":"mac-link","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50"}}"#,
        #"{"request":"mac-link","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","key":"KEY"}}"#,
        #"{"request":"mac-link","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","key":"SHA256:x"}}"#,
        #"{"request":"mac-link","mac":{"key":"PRINT"}}"#,
        #"{"request":"mac-link","mac":{"id":"0B7C3F1E-52D4-4C1A-9F6E-2A8D7B1C4E50","key":"PRINT"}}"#,
        #"{"request":"mac-link","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50 --x","key":"PRINT"}}"#,
        #"{"request":"mac-hello","mac":[]}"#,
    ])
    func aMacRequestWithABadFieldRunsNothing(request: String) async {
        let fake = FakeVisitors()
        #expect(await macsHandler(fake).response(to: request.replacing("KEY", with: key.line).replacing("PRINT", with: key.fingerprint)) == AppLinkResponse(error: "Bad request."))
        #expect(!fake.wasTouched)
    }

    @Test func logsNameTheRequestOnly() {
        let mac = MacCall(id: mini, name: "secret-name", key: key.line, invitation: "0123456789abcdef", target: "sam@studio", user: "sam", password: "p")
        for request in [AppLinkRequest.macHello, .macPair, .macLink] {
            #expect(AppLinkHandler.logDescription(of: AppLinkCall(request: request, mac: mac)) == "request \(request.rawValue)")
        }
    }

    @Test func theLogNamesNoSession() {
        let mac = MacCall(id: mini, key: key.fingerprint, session: "secret-chat")
        let call = AppLinkCall(request: .macAttach, mac: mac)
        #expect(AppLinkHandler.logDescription(of: call) == "request mac-attach")
        var dumped = ""
        dump(call, to: &dumped)
        for text in ["\(call)", String(reflecting: call), dumped] { #expect(!text.contains("secret") && text.contains("session")) }
    }

    @Test func reportFromTheController() async {
        let power = FakePowerSourceMonitor()
        power.current = PowerSnapshot(isOnBattery: true, batteryPercent: 10)
        let thermal = FakeThermalMonitor()
        thermal.current = .fair
        let installer = FakeHelperInstaller()
        let controller = LidSleepController(
            helper: FakeHelperClient(), installer: installer, powerMonitor: power, thermalMonitor: thermal,
            settings: AppSettings(defaults: makeTestDefaults()), appVersion: "1.0 (1)")

        let quiet = controller.report
        #expect(quiet == LidReport(
            isActive: false, isWanted: false, needsApproval: false, unavailable: nil, onBattery: true,
            batteryPercent: 10, threshold: 20, thermal: "fair", notice: nil))

        // Refused below the threshold: the notice is the subtitle's text.
        #expect(await controller.set(true) == nil)
        #expect(controller.report.notice == "Battery is below 20%")
        #expect(!controller.report.isActive)

        installer.status = .unavailable("Helper is missing")
        await controller.refresh()
        #expect(controller.report.unavailable == "Helper is missing")
        #expect(controller.report.notice == "Helper is missing")
    }

    @Test func aSwitchThatCannotApplyAnswersWhy() async {
        let lid = FakeLidControl()
        lid.setError = "Closed-Lid Mode is changing right now. Try again in a moment."
        let handler = AppLinkHandler(lid: lid, tmux: FakeTmuxStart().closure, settings: FakeSettingsControl())

        #expect(await handler.response(to: line("lid-off")) == AppLinkResponse(
            error: "Closed-Lid Mode is changing right now. Try again in a moment.", lid: FakeLidControl.sample))
        #expect(lid.setCalls == [false])
    }

    private func makeController(
        helper: FakeHelperClient, installer: FakeHelperInstaller = FakeHelperInstaller()
    ) -> LidSleepController {
        LidSleepController(
            helper: helper, installer: installer, powerMonitor: FakePowerSourceMonitor(),
            thermalMonitor: FakeThermalMonitor(), settings: AppSettings(defaults: makeTestDefaults()),
            appVersion: "1.0 (1)")
    }

    /// Starts `enable` and returns once it waits in the helper, the controller busy.
    private func enableUntilHeld(_ controller: LidSleepController, _ helper: FakeHelperClient) async -> Task<Void, Never> {
        helper.holdSets = true
        let enabling = Task { await controller.enable() }
        for _ in 0..<10_000 where !helper.isSetHeld {
            await Task.yield()
        }
        #expect(helper.isSetHeld)
        #expect(controller.isBusy)
        return enabling
    }

    /// The switch is disabled while the controller is busy; a request waits for it instead of being dropped, so the
    /// Mac never stays awake while the report says off.
    @Test func lidOffDuringABusySwitchIsAppliedAfterIt() async {
        let helper = FakeHelperClient()
        let controller = makeController(helper: helper)
        let enabling = await enableUntilHeld(controller, helper)

        let handler = AppLinkHandler(lid: controller, tmux: FakeTmuxStart().closure, settings: FakeSettingsControl())
        let answering = Task { await handler.response(to: line("lid-off")) }
        try? await Task.sleep(for: .milliseconds(150))
        // Still waiting: nothing applied yet.
        #expect(helper.setCalls == [true])
        helper.holdSets = false
        helper.releaseHeldSets()
        await enabling.value
        let response = await answering.value

        #expect(response.error == nil)
        #expect(response.lid?.isActive == false)
        #expect(response.lid?.isWanted == false)
        #expect(!controller.isActive)
        #expect(!controller.isWanted)
        #expect(!helper.sleepDisabled)
        #expect(helper.setCalls == [true, false])
    }

    @Test func aSwitchStillBusyAppliesNothing() async {
        let helper = FakeHelperClient()
        let controller = makeController(helper: helper)
        let enabling = await enableUntilHeld(controller, helper)

        #expect(await controller.set(false, settle: .milliseconds(200))
            == "Closed-Lid Mode is changing right now. Try again in a moment.")
        helper.holdSets = false
        helper.releaseHeldSets()
        await enabling.value
        // The change in flight stands, and the remembered choice with it.
        #expect(controller.isActive)
        #expect(controller.isWanted)
        #expect(helper.setCalls == [true])
    }

    /// Where the switch is disabled, the command changes nothing either and says why.
    @Test func lidOnWithApprovalPendingAnswersHowToApprove() async {
        let helper = FakeHelperClient()
        let installer = FakeHelperInstaller(status: .requiresApproval)
        let controller = makeController(helper: helper, installer: installer)
        let handler = AppLinkHandler(lid: controller, tmux: FakeTmuxStart().closure, settings: FakeSettingsControl())

        let response = await handler.response(to: line("lid-on"))
        #expect(response.error == "Approve Workdeck's helper in System Settings › General › Login Items on this Mac.")
        #expect(response.lid?.needsApproval == true)
        #expect(installer.registerCount == 0)
        #expect(helper.setCalls.isEmpty)
        #expect(!controller.isWanted)

        installer.status = .unavailable("Workdeck's helper is missing.")
        await controller.refresh()
        #expect(await handler.response(to: line("lid-on")).error == "Workdeck's helper is missing.")
        #expect(installer.registerCount == 0)
        #expect(helper.setCalls.isEmpty)
        #expect(!controller.isWanted)
    }

    /// A choice remembered while approval is pending can be taken back, as with the switch.
    @Test func lidOffOfARememberedChoiceWithApprovalPendingIsApplied() async {
        let helper = FakeHelperClient()
        let installer = FakeHelperInstaller(status: .notRegistered)
        installer.statusAfterRegister = .requiresApproval
        let controller = makeController(helper: helper, installer: installer)
        await controller.enable()
        #expect(controller.isWanted)
        #expect(controller.helperStatus == .requiresApproval)

        let response = await AppLinkHandler(lid: controller, tmux: FakeTmuxStart().closure, settings: FakeSettingsControl()).response(to: line("lid-off"))
        #expect(response.error == nil)
        #expect(response.lid?.isWanted == false)
        #expect(!controller.isWanted)
        #expect(helper.setCalls.isEmpty)
    }

    /// The switch shows a choice remembered while approval is pending as on: it can only be turned off, and turning
    /// it on again registers nothing.
    @Test func lidOnOfARememberedChoiceWithApprovalPendingRegistersNothing() async {
        let helper = FakeHelperClient()
        let installer = FakeHelperInstaller(status: .notRegistered)
        installer.statusAfterRegister = .requiresApproval
        let controller = makeController(helper: helper, installer: installer)
        await controller.enable()
        #expect(installer.registerCount == 1)

        let response = await AppLinkHandler(lid: controller, tmux: FakeTmuxStart().closure, settings: FakeSettingsControl()).response(to: line("lid-on"))
        #expect(response.error == "Approve Workdeck's helper in System Settings › General › Login Items on this Mac.")
        #expect(installer.registerCount == 1)
        #expect(controller.isWanted)
        #expect(helper.setCalls.isEmpty)
    }

    /// Turning off what is off is nothing to do, not an error, whatever the helper's state.
    @Test func lidOffOfSomethingAlreadyOffIsNoError() async {
        for status in [HelperStatus.requiresApproval, .unavailable("Workdeck's helper is missing."), .enabled] {
            let helper = FakeHelperClient()
            let installer = FakeHelperInstaller(status: status)
            let controller = makeController(helper: helper, installer: installer)
            let response = await AppLinkHandler(lid: controller, tmux: FakeTmuxStart().closure, settings: FakeSettingsControl()).response(to: line("lid-off"))
            #expect(response.error == nil)
            #expect(response.lid?.isActive == false)
            #expect(response.lid?.isWanted == false)
            #expect(installer.registerCount == 0)
            #expect(helper.setCalls.isEmpty)
        }
    }

    /// A cancelled request stops waiting at once and changes nothing.
    @Test(.hangGuard) func aCancelledWaitAppliesNothing() async {
        let helper = FakeHelperClient()
        let controller = makeController(helper: helper)
        let enabling = await enableUntilHeld(controller, helper)

        // Longer than any test runs: only the cancel ends it.
        let waiting = Task { await controller.set(false, settle: .seconds(3600)) }
        waiting.cancel()
        #expect(await waiting.value == "Closed-Lid Mode is changing right now. Try again in a moment.")
        helper.holdSets = false
        helper.releaseHeldSets()
        await enabling.value
        #expect(controller.isActive)
        #expect(controller.isWanted)
        #expect(helper.setCalls == [true])
    }

    @Test func thermalNames() {
        #expect(LidSleepController.thermalName(.nominal) == "nominal")
        #expect(LidSleepController.thermalName(.fair) == "fair")
        #expect(LidSleepController.thermalName(.serious) == "serious")
        #expect(LidSleepController.thermalName(.critical) == "critical")
    }
}

/// A request as the command sends it, without its newline: `{"request":"<name>"}`.
private func line(_ name: String) -> String {
    #"{"request":""# + name + #""}"#
}
