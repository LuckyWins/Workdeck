import Foundation

/// What the command may ask the app over its socket (settings spec §6.2). A request is one `AppLinkCall`: one JSON
/// object on one line.
nonisolated enum AppLinkRequest: String, Codable, Equatable, Sendable, CaseIterable {
    case lidStatus = "lid-status"
    case lidOn = "lid-on"
    case lidOff = "lid-off"
    case startTmux = "start-tmux"
    case settings
    case set
    case review
    case apply
    case accountAdd = "account-add"
    case accountRemove = "account-remove"
    case defaultAccount = "default-account"
    case accountPower = "account-power"
    /// Who this Mac is, for one that wants to see it (other Macs spec §4, §5).
    case macHello = "mac-hello"
    /// Lets another Mac's key in.
    case macPair = "mac-pair"
    /// Another Mac's link. After its answer, an empty one, the connection carries the link's lines until either side ends it.
    case macLink = "mac-link"
    /// A chat's terminal on another Mac. After its answer, an empty one, the connection carries nothing: its end ends the terminal.
    case macAttach = "mac-attach"
    /// The other Macs as `/macs` lists them. This one and those below are answered with that list.
    case macs
    case macInvite = "mac-invite"
    case macInviteCancel = "mac-invite-cancel"
    /// The same with the Macs that can be added, which are looked for until 10 s after the last ask.
    case macLook = "mac-look"
    /// Signs in to a Mac and adds it. The only one whose work ends with the command.
    case macAdd = "mac-add"
    case macTry = "mac-try"
    case macRemove = "mac-remove"
}

/// A setting `set` changes.
nonisolated enum LinkSetting: String, Codable, Equatable, Sendable, CaseIterable {
    case launchAtLogin = "launch-at-login"
    case batteryFloor = "battery-floor"
    case fetchUsage = "fetch-usage"
    case tmuxChats = "tmux-chats"
}

/// A setting's new value: a single JSON bool or number, never a string or an object.
nonisolated enum LinkValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case int(Int)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let flag = try? container.decode(Bool.self) {
            self = .bool(flag)
        } else {
            self = .int(try container.decode(Int.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let flag): try container.encode(flag)
        case .int(let number): try container.encode(number)
        }
    }
}

/// What a `review` or `apply` is about.
nonisolated enum LinkReviewKind: String, Codable, Equatable, Sendable, CaseIterable {
    case statusLine = "status-line"
    case claudeHooks = "claude-hooks"
    case codexHooks = "codex-hooks"
}

/// What a request about other Macs carries (other Macs spec §4, §5). A password and an invitation are among them, so the
/// descriptions name the fields that are set, never their values.
nonisolated struct MacCall: Codable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// A Mac's, or a row's of the list (`MacsReport.Row`).
    var id: String?
    var name: String?
    /// A public key as `SSHPublicKey` writes it; for a link or a terminal the fingerprint of the one it came by.
    var key: String?
    /// The one a pairing came by: 16 hex digits, not its text.
    var invitation: String?
    /// The Mac to add: an invitation, `user@host` or a candidate's ID.
    var target: String?
    var user: String?
    var password: String?
    /// The tmux session a terminal is to show.
    var session: String?

    private var fields: [String] {
        [("id", id), ("name", name), ("key", key), ("invitation", invitation), ("target", target), ("user", user), ("password", password),
         ("session", session)]
            .filter { $0.1 != nil }.map(\.0)
    }

    var description: String { "MacCall(\(fields.joined(separator: ", ")))" }
    var customMirror: Mirror { Mirror(self, unlabeledChildren: fields, displayStyle: .struct) }
}

/// One request with its fields, as sent: `{"request":"<name>", …fields}`, the fields left out when `nil`. Anything
/// that does not decode into it, an unknown name or a value of another type, is not a request.
nonisolated struct AppLinkCall: Codable, Equatable, Sendable {
    var request: AppLinkRequest
    var setting: LinkSetting?
    var value: LinkValue?
    var kind: LinkReviewKind?
    var action: SettingsReviewAction?
    var digest: String?
    var name: String?
    var project: String?
    var account: String?
    var mac: MacCall?

    init(
        request: AppLinkRequest,
        setting: LinkSetting? = nil,
        value: LinkValue? = nil,
        kind: LinkReviewKind? = nil,
        action: SettingsReviewAction? = nil,
        digest: String? = nil,
        name: String? = nil,
        project: String? = nil,
        account: String? = nil,
        mac: MacCall? = nil
    ) {
        self.request = request
        self.setting = setting
        self.value = value
        self.kind = kind
        self.action = action
        self.digest = digest
        self.name = name
        self.project = project
        self.account = account
        self.mac = mac
    }

    /// `account-power` as the app acts on it: the account's name in `name` and the new state as a bool in `value`.
    /// `nil` for another request, a missing or invalid name (an account's name, `main` included, never a path) and a
    /// value that is not a bool, so the app refuses all of them before it acts.
    var accountPower: (name: String, on: Bool)? {
        guard request == .accountPower, let name, case .bool(let on)? = value,
              name == ClaudeInstance.mainName || InstanceNameError.check(name, existing: []) == nil else { return nil }
        return (name, on)
    }

    /// A request without fields, such as `lid-status`.
    init(_ request: AppLinkRequest) {
        self.init(request: request)
    }
}

nonisolated struct LidReport: Codable, Equatable, Sendable {
    var isActive: Bool
    var isWanted: Bool
    var needsApproval: Bool
    var unavailable: String?
    var onBattery: Bool
    var batteryPercent: Int?
    var threshold: Int
    /// "nominal", "fair", "serious" or "critical".
    var thermal: String
    /// The subtitle's text when it explains a refusal, a cut-off or an error.
    var notice: String?
}

nonisolated struct AppLinkResponse: Codable, Equatable, Sendable {
    var error: String?
    var lid: LidReport?
    var settings: SettingsReport?
    var review: LinkReview?
    /// A line to show beside the answer, such as an alias note.
    var note: String?
    var hello: MacHello?
    /// Why another Mac is not let in.
    var refusal: LinkRefusal?
    var macs: MacsReport?
    /// `error` is that a Mac to add refused the name or the password: the command's mark, not a text of its own.
    var isPasswordRefused: Bool?
}

/// Its texts may have the name that was tried on another Mac.
nonisolated extension AppLinkResponse: DescribedByType {
    var type: String { "AppLinkResponse" }
}

nonisolated enum AppLink {
    static func socketURL(supportDirectory: URL) -> URL {
        supportDirectory.appending(path: "cli.sock")
    }

    /// A request line's length, without its newline.
    static let maxRequestBytes = 1024

    /// The app's answer to a request it does not know: from an app older than the command, its cue to say so.
    static let unknownRequest = "Unknown request."

    /// The error of a `mac-add` that no key of the user's opens: the command's cue to ask for a name and a password.
    static let needsPassword = "This Mac needs a name and a password."

    /// Workdeck started with it opens no window and does not come forward: another Mac asked for it (other Macs spec §4).
    static let backgroundArgument = "--background"
}
