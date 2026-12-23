import CryptoKit
import Foundation

/// Lets one other Mac in without a password (other Macs spec §5): where this Mac is, which key it answers with, and a key made
/// for this alone. The text is as good as a password until it ends, so the descriptions leave everything out.
///
/// The text is `prefix` and base64url of: the version (1), the Mac's ID (16 bytes), when it ends (seconds, 4 bytes), the key's
/// seed (32), the host's ed25519 key (32), name, user, how many addresses and each of them, and 4 bytes of the SHA-256 of all
/// that, which tell a cut one. A text is its length in a byte, then its bytes.
nonisolated struct MacInvitation: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    var mac: MacID
    var name: String
    var user: String
    /// The text has room for the first four.
    var addresses: [SSHAddress]
    /// An ed25519 one: the text has room for no other.
    var hostKey: SSHPublicKey
    var key: SSHKeyPair
    /// Whole seconds in the text.
    var until: Date

    nonisolated enum ReadError: Error, Equatable, Sendable {
        /// Something else, or an invitation this version cannot use.
        case notOne
        /// Cut short or damaged on its way.
        case incomplete
    }

    static let prefix = "workdeck-invite-"
    private static let version: UInt8 = 1
    private static let maxAddresses = 4

    var text: String {
        let addresses = addresses.prefix(Self.maxAddresses)
        var bytes = Data([Self.version])
        bytes += withUnsafeBytes(of: UUID(uuidString: mac.text)!.uuid) { Data($0) }
        bytes += withUnsafeBytes(of: UInt32(clamping: Int(until.timeIntervalSince1970)).bigEndian) { Data($0) }
        bytes += key.seed + hostKey.blob.suffix(32)
        bytes += Self.counted(MacName.clean(name)) + Self.counted(user)
        bytes += [UInt8(addresses.count)] + addresses.flatMap { Self.counted($0.text) }
        bytes += Self.check(bytes)
        return Self.prefix + bytes.base64EncodedString()
            .replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }

    /// White space anywhere is left out first: a terminal or a chat may have wrapped it.
    static func read(_ text: String) -> Result<MacInvitation, ReadError> {
        let text = text.filter { !$0.isWhitespace }
        guard text.hasPrefix(prefix) else { return .failure(.notOne) }
        var base64 = text.dropFirst(prefix.count).replacing("-", with: "+").replacing("_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let bytes = Data(base64Encoded: String(base64)), bytes.count > 4, check(bytes.dropLast(4)) == bytes.suffix(4) else {
            return .failure(.incomplete)
        }
        var rest = InvitationReader(rest: bytes.dropLast(4))
        guard rest.take(1)?.first == version,
              let id = rest.take(16), let until = rest.take(4), let seed = rest.take(32), let hostKey = rest.take(32),
              let key = SSHKeyPair(seed: seed), let name = rest.text(), let user = rest.text(), SSHAddress.isUser(user),
              let count = rest.take(1)?.first, count <= maxAddresses else { return .failure(.notOne) }
        let addresses = (0..<count).compactMap { _ in rest.text().flatMap { SSHAddress($0) } }
        let uuid = UUID(uuid: id.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
        guard addresses.count == count, rest.rest.isEmpty, let mac = MacID(uuid.uuidString.lowercased()) else { return .failure(.notOne) }
        return .success(MacInvitation(
            mac: mac, name: MacName.clean(name), user: user, addresses: addresses, hostKey: SSHPublicKey(ed25519: hostKey), key: key,
            until: Date(timeIntervalSince1970: until.reduce(0) { $0 * 256 + TimeInterval($1) })))
    }

    private static func check(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes).prefix(4)) }

    private static func counted(_ text: String) -> Data {
        let bytes = Data(text.utf8.prefix(255))
        return Data([UInt8(bytes.count)]) + bytes
    }

    var description: String { "MacInvitation" }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// Takes an invitation's parts from the front of its bytes; `nil` where too few are left.
private nonisolated struct InvitationReader {
    var rest: Data

    mutating func take(_ count: Int) -> Data? {
        guard rest.count >= count else { return nil }
        defer { rest = rest.dropFirst(count) }
        return rest.prefix(count)
    }

    mutating func text() -> String? {
        take(1)?.first.flatMap { take(Int($0)) }.flatMap { String(bytes: $0, encoding: .utf8) }
    }
}
