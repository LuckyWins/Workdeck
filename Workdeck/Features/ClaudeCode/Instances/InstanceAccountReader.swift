import Foundation

/// The signed-in account from Claude Code's `.claude.json`: its email and plan; nothing else is read (spec §4).
nonisolated enum InstanceAccountReader {
    struct Account: Equatable, Sendable {
        var email: String?
        /// "Pro", "Max 20x", "Team 5x"; `nil` when the fields are missing or unknown.
        var plan: String?
    }

    /// What the file says about who is signed in.
    enum SignIn: Equatable, Sendable {
        case signedIn(Account)
        /// It names no account, or there is no file.
        case signedOut
        /// It cannot be read now.
        case unknown
    }

    static func signIn(in file: URL) -> SignIn {
        do {
            let data = try Data(contentsOf: file)
            if let account = account(from: data) { return .signedIn(account) }
            // Cut short while Claude Code writes it, it reads as no JSON.
            return (try? JSONSerialization.jsonObject(with: data)) == nil ? .unknown : .signedOut
        } catch CocoaError.fileReadNoSuchFile {
            return .signedOut
        } catch {
            return .unknown
        }
    }

    static func account(in file: URL) -> Account? {
        guard case let .signedIn(account) = signIn(in: file) else { return nil }
        return account
    }

    /// The account in a `.claude.json` read by the caller, such as the app link's `LinkSafeRead`.
    static func account(from data: Data) -> Account? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = root["oauthAccount"] as? [String: Any] else { return nil }
        let email = (oauth["emailAddress"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let plan = planLabel(
            organizationType: oauth["organizationType"] as? String,
            rateLimitTier: oauth["userRateLimitTier"] as? String ?? oauth["organizationRateLimitTier"] as? String
        )
        return Account(email: email, plan: plan)
    }

    static func email(in file: URL) -> String? {
        account(in: file)?.email
    }

    /// Claude Code's undocumented plan fields as a short label; unknown values give no label.
    static func planLabel(organizationType: String?, rateLimitTier: String?) -> String? {
        let name: String
        switch organizationType {
        case "claude_pro": name = "Pro"
        case "claude_max": name = "Max"
        case "claude_team": name = "Team"
        case "claude_enterprise": name = "Enterprise"
        default: return nil
        }
        let multiplier = ["20x", "5x"].first { rateLimitTier?.hasSuffix("_max_\($0)") == true }
        return multiplier.map { "\(name) \($0)" } ?? name
    }
}
