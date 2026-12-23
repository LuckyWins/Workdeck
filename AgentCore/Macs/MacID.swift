import Foundation

/// An installation of Workdeck: one user on one Mac (other Macs spec §4). A lowercase UUID and nothing else, as it stands in
/// `authorized_keys`, `ssh`'s configuration and file names.
nonisolated struct MacID: RawRepresentable, Hashable, Codable, CodingKeyRepresentable, Sendable {
    let text: String
    var rawValue: String { text }

    init?(_ text: String) {
        guard UUID(uuidString: text)?.uuidString.lowercased() == text else { return nil }
        self.text = text
    }

    init?(rawValue: String) { self.init(rawValue) }
}
