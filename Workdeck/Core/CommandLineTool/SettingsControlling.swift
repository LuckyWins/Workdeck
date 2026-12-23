import Foundation

/// A refusal the command shows as the answer's `error`.
struct SettingsRefusal: Error, Equatable {
    var text: String
}

enum LinkReviewOutcome: Equatable {
    case review(LinkReview)
    case done
    case failed(String)
}

/// The settings and accounts as the command changes them: the same paths the Settings window uses.
@MainActor
protocol SettingsControlling: AnyObject {
    func report() async -> SettingsReport
    /// `nil` once applied, else why nothing was.
    func set(_ setting: LinkSetting, to value: LinkValue) async -> String?
    func review(_ kind: LinkReviewKind, _ action: SettingsReviewAction) -> LinkReviewOutcome
    func apply(_ kind: LinkReviewKind, _ action: SettingsReviewAction, digest: String) -> LinkReviewOutcome
    /// The success value is a note for the user, such as an alias line.
    func addAccount(named name: String) async -> Result<String?, SettingsRefusal>
    func removeAccount(named name: String) -> Result<String?, SettingsRefusal>
    func setDefaultAccount(_ account: String?, forProject project: String) async -> SettingsRefusal?
    /// Turns an account on or off as the Settings window's switch does; `nil` once applied, else why not. It reads and
    /// writes no file.
    func setAccountPower(name: String, on: Bool) -> SettingsRefusal?
}
