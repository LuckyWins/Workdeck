import Foundation

/// The settings and accounts as `workdeck settings` shows them. Values only: no secrets, no chat titles.
nonisolated struct SettingsReport: Codable, Equatable, Sendable {
    var launchAtLogin: Bool
    var batteryFloor: Int
    var helper: HelperReport
    var statusLine: ConnectionReport
    var claudeHooks: ConnectionReport
    var fetchUsage: Bool
    var tmuxChats: Bool
    var tmuxInstalled: Bool
    /// The main account first.
    var accounts: [AccountReport]
    var codexFound: Bool
    var codexHooks: ConnectionReport
    var version: String
    var build: Int
}

/// Closed-Lid Mode's battery floor: the values the window's "Turn off below" picker and `/settings`'s box offer.
nonisolated enum BatteryFloor {
    static let range = 10...50
    static let step = 5
    static let options = Array(stride(from: range.lowerBound, through: range.upperBound, by: step))
}

nonisolated struct HelperReport: Codable, Equatable, Sendable {
    enum State: String, Codable, Equatable, Sendable {
        case approved
        case needsApproval = "needs-approval"
        case notRegistered = "not-registered"
        case unavailable
    }

    var state: State
    var message: String?
}

nonisolated struct ConnectionReport: Codable, Equatable, Sendable {
    var connected: Bool
    var error: String?
}

nonisolated struct AccountReport: Codable, Equatable, Sendable {
    var name: String
    var email: String?
    var summary: String?
    var note: String?
    /// Whether the account is on (accounts turned off spec §4); a report from an app without the field reads as on.
    var isOn: Bool = true

    init(name: String, email: String?, summary: String?, note: String?, isOn: Bool = true) {
        self.name = name
        self.email = email
        self.summary = summary
        self.note = note
        self.isOn = isOn
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        email = try container.decodeIfPresent(String.self, forKey: .email)
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        isOn = try container.decodeIfPresent(Bool.self, forKey: .isOn) ?? true
    }
}

/// A settings review as the command sees it: masked diff blocks only, never the file's bytes.
nonisolated struct LinkReview: Codable, Equatable, Sendable {
    var kind: LinkReviewKind
    var action: SettingsReviewAction
    var files: [LinkReviewFile]
    var explanation: String?
    var digest: String
    var changedSinceShown: Bool
}

nonisolated struct LinkReviewFile: Codable, Equatable, Sendable {
    var account: String
    /// With `~` for the home folder.
    var path: String
    /// `nil` when the change is too large to show.
    var blocks: [DiffBlock]?
    var reformatted: Bool
}
