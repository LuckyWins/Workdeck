import CryptoKit
import Foundation

/// A public key as SSH writes it on a line. One from another Mac goes into files that `ssh` and `sshd` read, so the line is
/// taken apart and written anew: no option, comment or second line comes along.
nonisolated struct SSHPublicKey: RawRepresentable, Hashable, Codable, Sendable {
    static let ed25519 = "ssh-ed25519"

    let type: String
    let blob: Data
    /// Without a comment.
    var line: String { "\(type) \(blob.base64EncodedString())" }
    /// As `ssh-keygen -l` prints it. Nothing in it is special to a shell.
    var fingerprint: String {
        Self.fingerprintStart + Data(SHA256.hash(data: blob)).base64EncodedString().replacing("=", with: "")
    }

    private static let fingerprintStart = "SHA256:"

    static func isFingerprint(_ text: String) -> Bool {
        text.hasPrefix(fingerprintStart) && text.utf8.count == 50 && String(text.dropFirst(fingerprintStart.count)).isPlain(with: "+/")
    }

    init?(line: String) {
        let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count >= 2, parts[0].isPlain(with: "-@."), let blob = Data(base64Encoded: parts[1]),
              let fields = blob.sshFields, fields.count >= 2, fields[0] == Data(parts[0].utf8),
              parts[0] != Self.ed25519 || fields.count == 2 && fields[1].count == 32 else { return nil }
        (type, self.blob) = (parts[0], blob)
    }

    /// An ed25519 key from its 32 bytes.
    init(ed25519 key: Data) {
        type = Self.ed25519
        blob = Data(sshFields: [Data(Self.ed25519.utf8), key])
    }

    var rawValue: String { line }
    init?(rawValue: String) { self.init(line: rawValue) }
}

/// An ed25519 key pair: this Mac's own, or one made for an invitation. The descriptions leave it out.
nonisolated struct SSHKeyPair: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let seed: Data
    let publicKey: SSHPublicKey

    init() { self.init(Curve25519.Signing.PrivateKey()) }

    init?(seed: Data) {
        guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else { return nil }
        self.init(key)
    }

    private init(_ key: Curve25519.Signing.PrivateKey) {
        seed = key.rawRepresentation
        publicKey = SSHPublicKey(ed25519: key.publicKey.rawRepresentation)
    }

    /// The pair in a file that `privateFile()` wrote, and in no other.
    init?(privateFile: String) {
        let base64 = privateFile.split(separator: "\n").dropFirst().dropLast().joined()
        // The file ends with the seed, the public key (32 each), an empty comment (4) and the padding (5).
        guard let bytes = Data(base64Encoded: base64), let pair = SSHKeyPair(seed: bytes.suffix(73).prefix(32)),
              pair.privateFile() == privateFile else { return nil }
        self = pair
    }

    /// The file `ssh` reads: OpenSSH's own form (PROTOCOL.key), without a passphrase, as nobody is there to type one.
    func privateFile() -> String {
        let key = Data(publicKey.blob.suffix(32))
        // Two equal numbers tell `ssh` that a passphrase was right; without one any will do.
        var secret = Data(count: 8) + publicKey.blob + Data(sshFields: [seed + key, Data()])
        secret += (1...8).prefix((8 - secret.count % 8) % 8)
        let none = Data("none".utf8)
        let file = Data("openssh-key-v1\0".utf8) + Data(sshFields: [none, none, Data()]) + Data([0, 0, 0, 1])
            + Data(sshFields: [publicKey.blob, secret])
        return """
        -----BEGIN OPENSSH PRIVATE KEY-----
        \(file.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]))
        -----END OPENSSH PRIVATE KEY-----

        """
    }

    var description: String { "SSHKeyPair" }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// SSH writes a string as its length in four bytes, then its bytes.
private nonisolated extension Data {
    init(sshFields: [Data]) {
        self = sshFields.reduce(into: Data()) { data, field in
            data += Swift.withUnsafeBytes(of: UInt32(field.count).bigEndian) { Data($0) } + field
        }
    }

    /// The strings these bytes are made of; `nil` when they do not add up.
    var sshFields: [Data]? {
        var (rest, fields) = (self, [Data]())
        while !rest.isEmpty {
            let length = rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard rest.count >= 4, length <= rest.count - 4 else { return nil }
            fields.append(rest.dropFirst(4).prefix(length))
            rest = rest.dropFirst(4 + length)
        }
        return fields
    }
}
