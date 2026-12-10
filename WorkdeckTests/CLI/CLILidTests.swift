import Foundation
import Testing
@testable import Workdeck

@MainActor
struct CLILidTests {
    let environment = CLIEnvironment.test()
    let link: FakeAppLinking

    init() throws {
        link = FakeAppLinking(timeline: TmuxTimeline(tmux: try FakeTmux()))
    }

    private func report(isOn: Bool, notice: String? = nil) -> LidReport {
        LidReport(isActive: isOn, isWanted: isOn, needsApproval: false, unavailable: nil, onBattery: true, batteryPercent: 64,
                  threshold: 20, thermal: "fair", notice: notice)
    }

    private let onLines = """
        Closed-Lid Mode
        ● On · stays on after restarts until you turn it off
        Power   battery 64% · turns off below 20%
        Heat    warm

        """

    @Test func statusPrintsTheLinesWithoutMarkerOrHints() {
        link.answer = .success(AppLinkResponse(lid: report(isOn: true)))
        let result = CLILid.run(nil, yes: false, environment: environment, appLink: link)
        #expect(result == CLIResult(out: onLines, err: "", code: 0))
        #expect(link.timeline.events == ["lid-status"])
        #expect(CLILid.run(.status, yes: false, environment: environment, appLink: link).out == onLines)
    }

    @Test func anAnswerWithoutAStateExitsOne() {
        link.answer = .success(AppLinkResponse())
        for action in [LidAction.status, .on] {
            let result = CLILid.run(action, yes: false, environment: environment, appLink: link)
            #expect(result == CLIResult(out: "", err: "Workdeck's answer was unreadable.\n", code: 1))
        }
    }

    @Test func notRunningExitsOneAndStartsNothing() {
        link.answer = .failure(.notRunning)
        let result = CLILid.run(.status, yes: false, environment: environment, appLink: link)
        #expect(result == CLIResult(out: "", err: AppLinkError.notRunning.message + "\n", code: 1))
        #expect(!link.timeline.events.contains("ensure-app"))
    }

    @Test func onTurnsItOnAndPrintsTheStatus() {
        link.answer = .success(AppLinkResponse(lid: report(isOn: true)))
        let result = CLILid.run(.on, yes: false, environment: environment, appLink: link)
        #expect(result == CLIResult(out: onLines, err: "", code: 0))
        #expect(link.timeline.events == ["lid-on"])
    }

    @Test func aRefusalExitsOneWithItsTextAndTheState() {
        link.respond = { request in
            request == .lidOn ? .failure(.failed("Battery is below 20%.")) : .success(AppLinkResponse(lid: self.report(isOn: false)))
        }
        let result = CLILid.run(.on, yes: false, environment: environment, appLink: link)
        #expect(result.code == 1)
        #expect(result.err == "Battery is below 20%.\n")
        #expect(result.out.contains("○ Off"))
        #expect(link.timeline.events == ["lid-on", "lid-status"])
    }

    @Test func offWithoutYesSendsNothing() {
        let result = CLILid.run(.off, yes: false, environment: environment, appLink: link)
        #expect(result == CLIResult(out: "", err: """
            Turn off Closed-Lid Mode?
            If the lid is closed, this Mac sleeps right away and this connection drops.
            Run workdeck lid off --yes to turn it off.

            """, code: 1))
        #expect(link.timeline.events.isEmpty)
    }

    @Test func offWithYesTurnsItOff() {
        link.answer = .success(AppLinkResponse(lid: report(isOn: false)))
        let result = CLILid.run(.off, yes: true, environment: environment, appLink: link)
        #expect(result.code == 0)
        #expect(result.out.contains("○ Off"))
        #expect(link.timeline.events == ["lid-off"])
    }

    @Test func runnerRoutesTheCommand() async {
        link.answer = .success(AppLinkResponse(lid: report(isOn: true)))
        let result = await CLIRunner.run(["lid", "on"], environment: environment, appLink: link)
        #expect(result.out == onLines)
    }

    @Test func effectsReadTheStateAfterAFailureMidway() async {
        link.respond = { request in
            request == .lidOn ? .failure(.failed("Workdeck didn't answer in time.")) : .success(AppLinkResponse(lid: self.report(isOn: true)))
        }
        let outcome = await link.setLid(true)
        #expect(outcome.view == .report(report(isOn: true)))
        #expect(outcome.error == "Workdeck didn't answer in time.")
        link.answer = .failure(.notRunning)
        link.respond = nil
        let gone = await link.setLid(true)
        #expect(gone.view == .unreachable(AppLinkError.notRunning.message))
        #expect(gone.error == nil)
    }
}
