import Foundation
import Testing
@testable import Workdeck

@MainActor
struct AppLinkHandlerTests {
    @Test func lidStatusReportsTheController() async {
        let lid = FakeLidControl()
        let tmux = FakeTmuxStart()
        let handler = AppLinkHandler(lid: lid, tmux: tmux.closure)

        let response = await handler.answer("lid-status")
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
        let handler = AppLinkHandler(lid: lid, tmux: tmux.closure)

        #expect(await handler.answer("lid-on") == AppLinkResponse(lid: on))
        #expect(lid.setCalls == [true])

        var off = FakeLidControl.sample
        off.notice = "Turned off: battery below 20%"
        lid.afterSet = off
        #expect(await handler.answer("lid-off") == AppLinkResponse(lid: off))
        #expect(lid.setCalls == [true, false])
        #expect(tmux.count == 0)
    }

    @Test func startTmuxAnswersTheStartersError() async {
        let lid = FakeLidControl()
        let running = FakeTmuxStart(result: nil)
        #expect(await AppLinkHandler(lid: lid, tmux: running.closure).answer("start-tmux") == AppLinkResponse())
        #expect(running.count == 1)

        let missing = FakeTmuxStart(result: "tmux is not installed on this Mac.")
        #expect(await AppLinkHandler(lid: lid, tmux: missing.closure).answer("start-tmux")
            == AppLinkResponse(error: "tmux is not installed on this Mac."))
        #expect(missing.count == 1)
        #expect(!lid.wasTouched)
    }

    @Test(arguments: ["rm -rf", "lid-on now", "", "lid-on\r", " lid-status", "LID-ON", "start-tmux\0"])
    func unknownRequestRunsNothing(request: String) async {
        let lid = FakeLidControl()
        let tmux = FakeTmuxStart()
        let handler = AppLinkHandler(lid: lid, tmux: tmux.closure)

        #expect(await handler.answer(request) == AppLinkResponse(error: "Unknown request."))
        #expect(!lid.wasTouched)
        #expect(tmux.count == 0)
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
        await controller.set(true)
        #expect(controller.report.notice == "Battery is below 20%")
        #expect(!controller.report.isActive)

        installer.status = .unavailable("Helper is missing")
        await controller.refresh()
        #expect(controller.report.unavailable == "Helper is missing")
        #expect(controller.report.notice == "Helper is missing")
    }

    @Test func thermalNames() {
        #expect(LidSleepController.thermalName(.nominal) == "nominal")
        #expect(LidSleepController.thermalName(.fair) == "fair")
        #expect(LidSleepController.thermalName(.serious) == "serious")
        #expect(LidSleepController.thermalName(.critical) == "critical")
    }
}
