import Foundation
import Security

/// Decides whether the process on the other end of a connected Unix socket may be trusted.
nonisolated protocol PeerVerifying: Sendable {
    func isTrusted(_ socket: Int32) -> Bool
}

/// Trusts a peer of this user whose code satisfies a signing requirement (CLI spec §7.3). The app checks the command
/// with `.command`; the command can check the app with `.app`.
///
/// The uid from `LOCAL_PEERCRED` is the boundary. The code check is defense in depth: the kernel computes
/// `LOCAL_PEERTOKEN`'s audit token from the peer's PID when it is asked, so a process of the same user can make it name
/// a signed binary (a child it hands the connection to, then execs). That is why the requests take no arguments and do
/// nothing the switch does not.
nonisolated struct SignedPeerVerifier: PeerVerifying, @unchecked Sendable {
    /// A code-signing requirement, as text.
    struct Requirement: Equatable, Sendable {
        let text: String

        /// The `workdeck` command signed by Workdeck's team.
        static let command = Requirement(
            text: "anchor apple generic and identifier \"\(HelperConstants.appIdentifier).cli\" and certificate leaf[subject.OU] = \"\(HelperConstants.teamIdentifier)\"")
        /// Workdeck.app signed by Workdeck's team (the requirement the helper puts on its clients).
        static let app = Requirement(text: HelperConstants.clientRequirement)
    }

    /// Compiled once; `nil` (a requirement that does not compile) trusts no one. `SecRequirement` is immutable, which
    /// makes sharing it across threads safe.
    private let compiled: SecRequirement?

    init(requirement: Requirement) {
        var compiled: SecRequirement?
        if SecRequirementCreateWithString(requirement.text as CFString, [], &compiled) != errSecSuccess {
            compiled = nil
        }
        self.compiled = compiled
    }

    func isTrusted(_ socket: Int32) -> Bool {
        guard let compiled else { return false }
        var credentials = xucred()
        var credentialsLength = socklen_t(MemoryLayout<xucred>.size)
        guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERCRED, &credentials, &credentialsLength) == 0,
              credentials.cr_version == XUCRED_VERSION,
              credentials.cr_uid == getuid() else { return false }

        var token = audit_token_t()
        var tokenLength = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &tokenLength) == 0,
              Int(tokenLength) == MemoryLayout<audit_token_t>.size else { return false }
        let tokenData = withUnsafeBytes(of: token) { Data($0) }

        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit: tokenData] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], compiled) == errSecSuccess
    }
}
