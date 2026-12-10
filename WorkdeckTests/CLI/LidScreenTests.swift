import Foundation
import Testing
@testable import Workdeck

struct LidScreenTests {
    private typealias F = InteractiveFixtures

    private func report(isOn: Bool = false, battery: Int? = nil, onBattery: Bool = false, thermal: String = "nominal",
                        needsApproval: Bool = false, unavailable: String? = nil, notice: String? = nil) -> LidReport {
        LidReport(isActive: isOn, isWanted: isOn, needsApproval: needsApproval, unavailable: unavailable, onBattery: onBattery,
                  batteryPercent: battery, threshold: 20, thermal: thermal, notice: notice)
    }

    private func state(_ view: LidView?) -> InteractiveState {
        var data = F.data()
        data.lid = view
        var state = F.state(data)
        state.stack.append(.lid)
        state.selection = 0
        return state
    }

    private func text(_ view: LidView?, width: Int = 80) -> [String] {
        InteractiveModel.lines(state(view), width: width, height: 40, now: fixedNow).map(\.plainText)
    }

    private func press(_ key: TerminalKey, _ state: inout InteractiveState) -> [InteractiveEffect] {
        InteractiveModel.handle(key, &state, now: fixedNow)
    }

    @Test func onOnBattery() {
        #expect(text(.report(report(isOn: true, battery: 64, onBattery: true))) == [
            " Closed-Lid Mode",
            " › ● On · stays on after restarts until you turn it off",
            "   Power   battery 64% · turns off below 20%",
            "   Heat    normal",
            " ⏎ turn off · esc back",
        ])
    }

    @Test func offOnTheAdapter() {
        #expect(text(.report(report())) == [
            " Closed-Lid Mode", " › ○ Off", "   Power   power adapter", "   Heat    normal", " ⏎ turn on · esc back",
        ])
    }

    @Test func heatWords() {
        for (thermal, word) in [("nominal", "normal"), ("fair", "warm"), ("serious", "hot"), ("critical", "too hot")] {
            #expect(text(.report(report(thermal: thermal))).contains("   Heat    " + word))
        }
    }

    @Test func approvalReplacesTheSwitch() {
        let lines = text(.report(report(needsApproval: true)), width: 120)
        #expect(lines[1] == " Approve Workdeck's helper in System Settings › General › Login Items on this Mac.")
        #expect(!lines.contains { $0.contains("›  ") || $0.hasPrefix(" › ") })
        #expect(lines.last == " esc back")
    }

    @Test func unavailableShowsItsText() {
        let lines = text(.report(report(unavailable: "The helper is missing.")))
        #expect(lines[1] == " The helper is missing.")
        #expect(lines.last == " esc back")
    }

    @Test func aNoticeIsUnderTheSwitch() {
        let lines = text(.report(report(battery: 15, onBattery: true, notice: "Turned off: battery below 20%.")))
        #expect(lines[1] == " › ○ Off")
        #expect(lines[2] == "   Turned off: battery below 20%.")
        #expect(lines[3].hasPrefix("   Power"))
    }

    @Test func notRunningSaysHowToStartIt() {
        let lines = text(.unreachable(AppLinkError.notRunning.message), width: 120)
        #expect(lines == [" Closed-Lid Mode", " " + AppLinkError.notRunning.message, " esc back"])
    }

    @Test func longTextsWrapInsideTheTerminal() {
        let lines = text(.unreachable(AppLinkError.notRunning.message), width: 50)
        #expect(lines.count > 3)
        #expect(lines.allSatisfy { CLIText.displayWidth($0) < 50 })
    }

    @Test func beforeTheAnswerTheScreenSaysItAsks() {
        #expect(text(nil) == [" Closed-Lid Mode", "   Asking Workdeck…", " esc back"])
    }

    @Test func returnOnTurnsItOn() {
        var state = state(.report(report()))
        #expect(press(.enter, &state) == [.setLid(true)])
    }

    @Test func returnOnAskedBeforeTurningOff() {
        var state = state(.report(report(isOn: true)))
        #expect(press(.enter, &state).isEmpty)
        #expect(state.screen == .confirmLidOff)
        let box = InteractiveModel.lines(state, width: 80, height: 40, now: fixedNow)
        let plain = box.map(\.plainText)
        #expect(plain.contains("│ ! Turn off Closed-Lid Mode?                      │"))
        #expect(plain.contains("│ If the lid is closed, this Mac sleeps right away │"))
        #expect(plain.contains("│ ❯ 1. Turn off                                    │"))
        #expect(plain.contains("│   2. Cancel                                      │"))
        #expect(box.first?.spans.contains { $0.role == .waiting } == true)
        #expect(press(.character("1"), &state) == [.setLid(false)])
        #expect(state.screen == .lid)
    }

    @Test func theWarningBoxFitsANarrowTerminal() {
        var state = state(.report(report(isOn: true)))
        _ = press(.enter, &state)
        let box = InteractiveModel.lines(state, width: 50, height: 40, now: fixedNow).map(\.plainText)
        #expect(box.allSatisfy { CLIText.displayWidth($0) < 50 })
        #expect(box.contains { $0.contains("Turn off Closed-Lid Mode?") })
        #expect(box.contains { $0.contains("1. Turn off") })
        #expect(box.contains { $0.contains("2. Cancel") })
    }

    /// A remembered choice that is on while the helper needs approval still shows the approval text and still turns off.
    @Test func aStuckRememberedChoiceCanStillBeTurnedOff() {
        let stuck = LidView.report(report(isOn: true, needsApproval: true))
        #expect(text(stuck, width: 120)[1].hasPrefix(" Approve Workdeck's helper"))
        #expect(text(stuck, width: 120).last == " ⏎ turn off · esc back")
        var state = state(stuck)
        _ = press(.enter, &state)
        #expect(state.screen == .confirmLidOff)
        #expect(press(.character("1"), &state) == [.setLid(false)])
    }

    @Test func cancelAndEscapeKeepItOn() {
        var state = state(.report(report(isOn: true)))
        _ = press(.enter, &state)
        #expect(press(.character("2"), &state).isEmpty)
        #expect(state.screen == .lid)
        _ = press(.enter, &state)
        #expect(press(.escape, &state).isEmpty)
        #expect(state.screen == .lid)
    }

    @Test func returnDoesNothingWithoutAnAnswerOrAReadyHelper() {
        var asking = state(nil)
        #expect(press(.enter, &asking).isEmpty)
        var approval = state(.report(report(needsApproval: true)))
        #expect(press(.enter, &approval).isEmpty)
        var gone = state(.unreachable("x"))
        #expect(press(.enter, &gone).isEmpty)
        #expect(gone.screen == .lid)
    }

    @Test func theCommandOpensTheScreenAndAsks() {
        var state = F.state()
        var effects: [InteractiveEffect] = []
        for key in [TerminalKey.character("/")] + "lid".map(TerminalKey.character) + [.enter] {
            effects += press(key, &state)
        }
        #expect(state.screen == .lid)
        #expect(effects == [.loadLid])
        #expect(state.data.lid == nil)
    }

    @Test func escapeGoesBack() {
        var state = state(.report(report()))
        _ = press(.escape, &state)
        #expect(state.stack == [.home])
    }

    @Test func slashOpensTheMenuHere() {
        var state = state(.report(report()))
        _ = press(.character("/"), &state)
        #expect(state.commandMenu == "")
    }

    @Test func theSwitchNoticeBeforeAnEffect() {
        #expect(EffectRunner.notice(before: .setLid(true)) == StyledLine("Turning Closed-Lid Mode on…", .dim))
        #expect(EffectRunner.notice(before: .setLid(false)) == StyledLine("Turning Closed-Lid Mode off…", .dim))
        #expect(EffectRunner.notice(before: .loadLid) == nil)
    }
}
