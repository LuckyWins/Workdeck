import Foundation

/// Other Macs as `workdeck macs` and `/macs` show them (other Macs spec §5).
nonisolated struct MacsReport: Codable, Equatable, Sendable {
    nonisolated struct Row: Codable, Equatable, Sendable {
        /// In which list it is and the Mac's ID: two Macs that see each other are in both.
        var id: String
        var name: String
        /// The one it has here, where it is another; `nil` too from an app before 1.5.2.
        var shortName: String?
        /// Without a time.
        var state: String
        var isConnected: Bool
        /// Since when it is connected, or was last seen.
        var since: Date?
    }

    /// Whoever has its text can connect, so the descriptions leave it out.
    nonisolated struct Invitation: Codable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        var text: String
        var until: Date

        var description: String { "Invitation" }
        var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
    }

    /// Those that see this one.
    var visitors: [Row]
    /// Those seen from here.
    var macs: [Row]
    /// The one that is open.
    var invitation: Invitation?
    /// `nil` when it is not known.
    var isRemoteLoginOn: Bool?
    /// Macs to add, while they are looked for.
    var candidates: [MacCandidate]

    /// What `mac-remove` leaves behind when the Mac there did not confirm.
    static func keyStays(_ name: String) -> String {
        "\(name) is offline, so this Mac's key stays there. Take it out there too, in Workdeck's Settings → Macs."
    }
}

nonisolated extension MacsReport.Row {
    private static let visitorPrefix = "visitor/", seenPrefix = "seen/"

    static func id(ofVisitor mac: MacID) -> String { visitorPrefix + mac.text }
    static func id(ofSeen mac: MacID) -> String { seenPrefix + mac.text }

    /// The Mac's ID and whether it is one seen from here; `nil` for anything else.
    static func read(_ id: String) -> (mac: MacID, isSeen: Bool)? {
        for (prefix, isSeen) in [(visitorPrefix, false), (seenPrefix, true)] where id.hasPrefix(prefix) {
            return MacID(String(id.dropFirst(prefix.count))).map { ($0, isSeen) }
        }
        return nil
    }

    /// Its name, and the short one it has here where that is another.
    var names: String { shortName.map { "\(name) · \($0)" } ?? name }

    var isSeen: Bool { id.hasPrefix(Self.seenPrefix) }
}
