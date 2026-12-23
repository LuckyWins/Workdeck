/// What someone typed or pasted to add a Mac (other Macs spec §5), as the command and the app read it.
nonisolated enum MacLine: Equatable, Sendable {
    case invitation(MacInvitation)
    /// Starts as an invitation and cannot be used, for this reason. As secret as a whole one: never taken for a name.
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
        // A name server would be asked for one that no name can be.
        guard let login = SSHAddress.login(text.filter { !$0.isWhitespace }),
              login.address.host.split(separator: ".").allSatisfy({ $0.utf8.count <= 63 }) else {
            self = .other
            return
        }
        self = .address(user: login.user, login.address)
    }

    static func isInvitation(_ text: String) -> Bool { text.filter { !$0.isWhitespace }.hasPrefix(MacInvitation.prefix) }
}
