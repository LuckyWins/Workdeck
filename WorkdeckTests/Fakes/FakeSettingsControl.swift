import Foundation
@testable import Workdeck

/// Records what the handler calls and answers what the test sets.
@MainActor
final class FakeSettingsControl: SettingsControlling {
    enum Call: Equatable {
        case report
        case set(LinkSetting, LinkValue)
        case review(LinkReviewKind, SettingsReviewAction)
        case apply(LinkReviewKind, SettingsReviewAction, String)
        case addAccount(String)
        case removeAccount(String)
        case defaultAccount(String?, String)
        case accountPower(String, Bool)
    }

    static let sample = SettingsReport(
        launchAtLogin: true, batteryFloor: 20,
        helper: HelperReport(state: .approved, message: nil),
        statusLine: ConnectionReport(connected: true, error: nil),
        claudeHooks: ConnectionReport(connected: false, error: nil),
        fetchUsage: false, tmuxChats: false, tmuxInstalled: true,
        accounts: [AccountReport(name: "main", email: nil, summary: nil, note: nil)],
        codexFound: false, codexHooks: ConnectionReport(connected: false, error: nil),
        version: "1.0", build: 1)

    var calls: [Call] = []
    var current = FakeSettingsControl.sample
    var setResult: String?
    var reviewOutcome: LinkReviewOutcome = .done
    var applyOutcome: LinkReviewOutcome = .done
    var addResult: Result<String?, SettingsRefusal> = .success(nil)
    var removeResult: Result<String?, SettingsRefusal> = .success(nil)
    var defaultResult: SettingsRefusal?
    var powerResult: SettingsRefusal?

    func report() async -> SettingsReport {
        calls.append(.report)
        return current
    }

    func set(_ setting: LinkSetting, to value: LinkValue) async -> String? {
        calls.append(.set(setting, value))
        return setResult
    }

    func review(_ kind: LinkReviewKind, _ action: SettingsReviewAction) -> LinkReviewOutcome {
        calls.append(.review(kind, action))
        return reviewOutcome
    }

    func apply(_ kind: LinkReviewKind, _ action: SettingsReviewAction, digest: String) -> LinkReviewOutcome {
        calls.append(.apply(kind, action, digest))
        return applyOutcome
    }

    func addAccount(named name: String) async -> Result<String?, SettingsRefusal> {
        calls.append(.addAccount(name))
        return addResult
    }

    func removeAccount(named name: String) -> Result<String?, SettingsRefusal> {
        calls.append(.removeAccount(name))
        return removeResult
    }

    func setDefaultAccount(_ account: String?, forProject project: String) async -> SettingsRefusal? {
        calls.append(.defaultAccount(account, project))
        return defaultResult
    }

    func setAccountPower(name: String, on: Bool) -> SettingsRefusal? {
        calls.append(.accountPower(name, on))
        return powerResult
    }
}
