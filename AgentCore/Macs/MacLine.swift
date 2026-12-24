import Foundation

/// What someone typed or pasted to add a Mac (other Macs spec §5), as the command and the app read it.
nonisolated enum MacLine: Equatable, Sendable {
    case invitation(MacInvitation)
    /// Cannot be used, for this reason: it starts as an invitation, as secret as a whole one and never taken for a name, or has a
    /// name with spaces before its `@`.
    case unusable(String)
    case address(user: String?, SSHAddress)
    case other

    static let incomplete = "This invitation is not complete. Copy it again."

    init(_ text: String) {
        guard !Self.isInvitation(text) else {
            self = switch MacInvitation.read(text) {
            case .success(let invitation): .invitation(invitation)
            case .failure(.incomplete): .unusable(Self.incomplete)
            case .failure(.notOne): .unusable("Workdeck on this Mac is too old for this. Update it first.")
            }
            return
        }
        if let problem = Self.nameProblem(in: text) {
            self = .unusable(problem)
            return
        }
        // A name server would be asked for one that no name can be.
        guard let login = SSHAddress.login(text.filter { !$0.isWhitespace }),
              login.address.host.split(separator: ".").allSatisfy({ $0.utf8.count <= 63 }) else {
            self = .other
            return
        }
        self = .address(user: login.user, login.address)
    }

    /// Why what stands before the `@` can be no user's name. Its spaces are not left out, as those a terminal breaks a line with
    /// are: another name would be tried.
    static func nameProblem(in text: String) -> String? {
        guard !isInvitation(text), let at = text.firstIndex(of: "@") else { return nil }
        let name = text[..<at].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.contains(where: \.isWhitespace) ? MacsText.userProblem(name) : nil
    }

    static func isInvitation(_ text: String) -> Bool { text.filter { !$0.isWhitespace }.hasPrefix(MacInvitation.prefix) }
}
