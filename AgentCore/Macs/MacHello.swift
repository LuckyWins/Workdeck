import Foundation

/// What two Workdecks tell each other as their link opens (other Macs spec §4). Read as a stranger's: what is only shown is
/// cleaned, what `ssh` would be given is checked.
nonisolated struct MacHello: Codable, Equatable, Sendable {
    var id: MacID
    /// The computer's name.
    var name: String
    var user: String
    /// "Mac16,10".
    var model: String
    /// "M5 Pro".
    var chip: String
    /// Workdeck's.
    var version: String
    /// The link versions it speaks, from and to.
    var oldest: Int
    var newest: Int
    /// Hosts, each an `SSHAddress`, `maxAddresses` at most.
    var addresses: [String]
    /// `maxHostKeys` at most, each `maxHostKeyBytes` long at most.
    var hostKeys: [SSHPublicKey]

    static let maxAddresses = 8
    static let maxHostKeys = 8
    /// An RSA key of 16384 bits, the longest that `ssh` takes, has half of it.
    static let maxHostKeyBytes = 4096
    /// The link versions this Workdeck speaks. 1 had no chats, and no release has it.
    static let versions = 2...2

    /// The highest link version both speak.
    static func common(_ a: MacHello, _ b: MacHello) -> Int? {
        let newest = min(a.newest, b.newest)
        return newest >= max(a.oldest, b.oldest) ? newest : nil
    }
}

nonisolated extension MacHello {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) throws -> String { MacName.clean(try values.decode(String.self, forKey: key)) }
        id = try values.decode(MacID.self, forKey: .id)
        name = try text(.name)
        user = try values.decode(String.self, forKey: .user)
        guard SSHAddress.isUser(user) else {
            throw DecodingError.dataCorruptedError(forKey: .user, in: values, debugDescription: "Not a user name")
        }
        model = try text(.model)
        chip = try text(.chip)
        version = try text(.version)
        oldest = try values.decode(Int.self, forKey: .oldest)
        newest = try values.decode(Int.self, forKey: .newest)
        addresses = Array(try values.decode([String].self, forKey: .addresses).filter { SSHAddress($0) != nil }.prefix(Self.maxAddresses))
        hostKeys = Array(try values.decode([SSHPublicKey].self, forKey: .hostKeys)
            .filter { $0.blob.count <= Self.maxHostKeyBytes }.prefix(Self.maxHostKeys))
    }
}

/// A Mac's name as another Mac gives it.
nonisolated enum MacName {
    /// Shown for one of which nothing is left.
    static let none = "Another Mac"

    /// Without control characters and line separators, nor the format characters that reorder or hide text (all but the joiner
    /// inside an emoji), and 63 characters at most (Unicode scalars, so its length in bytes has an end too).
    static func clean(_ name: String, limit: Int = 63) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: false
            case .format: scalar == "\u{200D}"
            default: true
            }
        }.prefix(limit)))
    }

    /// Nothing of it would show: spaces, characters no font draws, and the Braille blank, which one draws as a space.
    static func isUnseen(_ name: String) -> Bool {
        name.unicodeScalars.allSatisfy { $0.properties.isWhitespace || $0.properties.isDefaultIgnorableCodePoint || $0 == "\u{2800}" }
    }
}
