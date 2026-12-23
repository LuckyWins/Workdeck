import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// The notch as a new Mac connects to this one (other Macs spec §5).
@MainActor
struct MacAlertTests {
    private let alert = LimitsAlert.macConnected(name: "MacBook Pro")

    private func composer(_ presenter: FakePresenter) -> NotchComposer {
        NotchComposer(settings: NotchSettings(defaults: makeTestDefaults()), presenter: presenter, cameraHousings: { [true] }, clock: { fixedNow })
    }

    @Test func theAlertNamesTheMacAndOpensSettings() async throws {
        #expect(LimitsText.alertTitle(alert, showsAccount: true) == "MacBook Pro connected")
        #expect(LimitsText.alertSubtitle(alert, now: fixedNow) == "it sees this Mac's chats · Settings")
        #expect(LimitsText.alertSymbol(alert) == "+")
        #expect(LimitsText.batchLine(alert, now: fixedNow) == "MacBook Pro connected")

        let presenter = FakePresenter()
        let composer = composer(presenter)
        var opened = 0
        composer.onOpenMacsSettings = { opened += 1 }
        composer.start()
        presenter.macsSettingsAction?()
        #expect(opened == 1)

        // The alert itself is the button.
        let model = LimitsNotchModel()
        model.alerts = [alert]
        model.onOpenMacsSettings = { opened += 1 }
        let host = NSHostingView(rootView: LimitsExpandedView(model: model))
        let window = OffscreenWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 300, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
        ControlRoomGridViewsTests.click(at: CGPoint(x: 120, y: 30), in: window)
        await ControlRoomGridViewsTests.expectSoon("the alert's click opens Settings") { opened == 2 }
    }

    @Test func itIsNewsAboutWorkdeckNotAnAgent() {
        #expect(alert.isAboutApp && !alert.tapsHaptic)
        #expect(LimitsText.alertAccount(alert) == nil && LimitsText.alertProject(alert) == nil && !LimitsText.opensChats(alert))
        #expect(ControlRoomHistory.limitLabel(alert) == nil)
        #expect(NotchFlash.event(for: [alert], thresholds: [80, 95], id: 1) == nil)
        #expect(NotchFlash.color(of: alert, thresholds: [80, 95]) == .teal)
        // What waits for you colors them both.
        #expect(NotchFlash.color(of: [alert, .sessionNeedsYou(project: "p")], thresholds: [80, 95]) == .orange)
    }

    /// Copy Diagnostics hands the log on.
    @Test func itsDescriptionHasNoName() async {
        var dumped = ""
        dump(alert, to: &dumped)
        for text in ["\(alert)", String(reflecting: alert), dumped, "\([alert])"] {
            #expect(text.contains("macConnected") && !text.contains("MacBook"), "\(text)")
        }
        let started = Date()
        composer(FakePresenter()).flash([alert])
        let lines = await Task.detached { DiagnosticsReport.recentLogLines(since: started) }.value
        #expect(lines.contains { $0.hasSuffix("A new Mac connected, alert") })
        #expect(!lines.contains { $0.contains("MacBook Pro") }, "the log names the Mac")
    }
}
