import Foundation
import Testing
@testable import Workdeck

struct AppLinkMessagesTests {
    @Test func requestRawValues() {
        #expect(AppLinkRequest.allCases.map(\.rawValue) == [
            "lid-status", "lid-on", "lid-off", "start-tmux", "settings", "set", "review", "apply", "account-add",
            "account-remove", "default-account", "account-power", "mac-hello", "mac-pair", "mac-link", "mac-attach",
            "macs", "mac-invite", "mac-invite-cancel", "mac-look", "mac-add", "mac-try", "mac-remove",
        ])
        #expect(LinkSetting.allCases.map(\.rawValue) == ["launch-at-login", "battery-floor", "fetch-usage", "tmux-chats"])
        #expect(LinkReviewKind.allCases.map(\.rawValue) == ["status-line", "claude-hooks", "codex-hooks"])
        #expect(SettingsReviewAction.allCases.map(\.rawValue) == ["connect", "disconnect"])
    }

    @Test func aCallEncodesWithoutNils() throws {
        let data = try JSONEncoder().encode(AppLinkCall(.lidStatus))
        #expect(String(decoding: data, as: UTF8.self) == #"{"request":"lid-status"}"#)
    }

    @Test func aValueIsABareBoolOrNumber() throws {
        let number = #"{"request":"set","setting":"battery-floor","value":25}"#
        let call = try JSONDecoder().decode(AppLinkCall.self, from: Data(number.utf8))
        #expect(call == AppLinkCall(request: .set, setting: .batteryFloor, value: .int(25)))
        let encoded = try JSONEncoder().encode(call)
        #expect(String(decoding: encoded, as: UTF8.self).contains(#""value":25"#))
        #expect(try JSONDecoder().decode(AppLinkCall.self, from: encoded) == call)

        let flag = #"{"request":"set","setting":"fetch-usage","value":true}"#
        let switched = try JSONDecoder().decode(AppLinkCall.self, from: Data(flag.utf8))
        #expect(switched == AppLinkCall(request: .set, setting: .fetchUsage, value: .bool(true)))
        let encodedFlag = try JSONEncoder().encode(switched)
        #expect(String(decoding: encodedFlag, as: UTF8.self).contains(#""value":true"#))
        #expect(try JSONDecoder().decode(AppLinkCall.self, from: encodedFlag) == switched)

        // A number is never taken for a bool, nor a bool for a number.
        let one = #"{"request":"set","setting":"battery-floor","value":1}"#
        #expect(try JSONDecoder().decode(AppLinkCall.self, from: Data(one.utf8)).value == .int(1))
        let off = #"{"request":"set","setting":"tmux-chats","value":false}"#
        #expect(try JSONDecoder().decode(AppLinkCall.self, from: Data(off.utf8)).value == .bool(false))
    }

    @Test(arguments: [
        #"{"request":"set","setting":"battery-floor","value":"25"}"#,
        #"{"request":"set","setting":"battery-floor","value":2.5}"#,
        #"{"request":"set","setting":"battery-floor","value":[25]}"#,
        #"{"request":"set","setting":"battery-floor","value":{"int":25}}"#,
    ])
    func aValueOfAnotherShapeDoesNotDecode(line: String) {
        #expect((try? JSONDecoder().decode(AppLinkCall.self, from: Data(line.utf8))) == nil)
    }

    @Test func everyFieldRoundTrips() throws {
        let call = AppLinkCall(
            request: .apply, setting: .tmuxChats, value: .bool(false), kind: .codexHooks, action: .disconnect,
            digest: String(repeating: "ab", count: 32), name: "work", project: "-Users-me-code", account: "work",
            mac: MacCall(id: "i", name: "n", key: "k", invitation: "v", target: "t", user: "u", password: "p"))
        #expect(try JSONDecoder().decode(AppLinkCall.self, from: JSONEncoder().encode(call)) == call)
    }

    @Test(arguments: [
        #"{"request":"rm -rf"}"#,
        #"{"request":"LID-ON"}"#,
        #"{"request":"review","kind":"settings-json","action":"connect"}"#,
        #"{"request":"review","kind":"status-line","action":"replace"}"#,
        #"{"request":"set","setting":"notch","value":true}"#,
        #"{"setting":"battery-floor","value":25}"#,
        #"{"request":null}"#,
        #""lid-status""#,
        "lid-status",
    ])
    func anUnknownNameDoesNotDecode(line: String) {
        #expect((try? JSONDecoder().decode(AppLinkCall.self, from: Data(line.utf8))) == nil)
    }

    @Test func lidReportRoundTrips() throws {
        let report = LidReport(isActive: true, isWanted: true, needsApproval: false, unavailable: nil, onBattery: true,
                               batteryPercent: 42, threshold: 20, thermal: "fair", notice: "Cut off")
        let response = AppLinkResponse(error: nil, lid: report)
        let decoded = try JSONDecoder().decode(AppLinkResponse.self, from: JSONEncoder().encode(response))
        #expect(decoded == response)
    }

    /// Logs and test failures print descriptions, and an invitation or a password lets someone in.
    @Test func aMacsFieldsAreNamedOnly() {
        let mac = MacCall(name: "Mac mini", invitation: "0123456789abcdef", password: "s3cret")
        let call = AppLinkCall(request: .macPair, mac: mac)
        #expect("\(mac)" == "MacCall(name, invitation, password)")
        for text in ["\(call)", String(reflecting: call), { var out = ""; dump(call, to: &out); return out }()] {
            #expect(text.contains("invitation"))
            #expect(!text.contains("mini") && !text.contains("0123") && !text.contains("s3cret"))
        }
    }

    @Test func requestsAreCappedAtOneKilobyte() {
        #expect(AppLink.maxRequestBytes == 1024)
    }

    @Test func socketLivesInTheSupportFolder() {
        let url = AppLink.socketURL(supportDirectory: WorkdeckPaths.standard().supportDirectory)
        #expect(url.path.hasSuffix("Workdeck/cli.sock"))
    }

    @Test func accountPowerNeedsANameAndABool() {
        #expect(AppLinkCall(request: .accountPower, value: .bool(false), name: "personal").accountPower?.name == "personal")
        #expect(AppLinkCall(request: .accountPower, value: .bool(false), name: "personal").accountPower?.on == false)
        #expect(AppLinkCall(request: .accountPower, value: .bool(true), name: "main").accountPower?.on == true)
        // No name, no value, a number, an invalid name (never a path), or another request: refused.
        #expect(AppLinkCall(request: .accountPower, value: .bool(false)).accountPower == nil)
        #expect(AppLinkCall(request: .accountPower, name: "personal").accountPower == nil)
        #expect(AppLinkCall(request: .accountPower, value: .int(0), name: "personal").accountPower == nil)
        #expect(AppLinkCall(request: .accountPower, value: .int(1), name: "personal").accountPower == nil)
        #expect(AppLinkCall(request: .accountPower, value: .bool(false), name: "../etc").accountPower == nil)
        #expect(AppLinkCall(request: .accountPower, value: .bool(false), name: "Personal").accountPower == nil)
        #expect(AppLinkCall(request: .accountPower, value: .bool(false), name: "").accountPower == nil)
        #expect(AppLinkCall(request: .defaultAccount, value: .bool(false), name: "personal").accountPower == nil)
    }

    @Test func anOlderReportReadsEveryAccountAsOn() throws {
        let old = #"{"name":"personal","email":"a@b.c"}"#
        #expect(try JSONDecoder().decode(AccountReport.self, from: Data(old.utf8)).isOn)
        let off = AccountReport(name: "personal", email: nil, summary: nil, note: nil, isOn: false)
        let data = try JSONEncoder().encode(off)
        #expect(try JSONDecoder().decode(AccountReport.self, from: data) == off)
    }
}
