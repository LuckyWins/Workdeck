/// A Mac that can be added, as Add a Mac and `/macs` list it (other Macs spec §5).
nonisolated struct MacCandidate: Codable, Equatable, Identifiable, Sendable {
    nonisolated enum Kind: String, Codable, Sendable {
        /// Found on this network.
        case network
        /// A host of the user's SSH configuration.
        case config
    }

    /// Never what could be typed as an address: it has a slash.
    var id: String
    var name: String
    /// Where it is, or what the way there goes through.
    var detail: String
    var kind: Kind
}
