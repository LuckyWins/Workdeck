import Foundation

/// How the link to an added Mac is (other Macs spec §4).
nonisolated enum MacStatus: Equatable, Sendable {
    case connecting
    case connected(since: Date)
    /// `since` is its last sign of life, `nil` without one.
    case offline(MacOffline, since: Date?)
}

/// Why there is no link.
nonisolated enum MacOffline: Equatable, Sendable {
    case noAnswer
    /// Only Macs with another key answer at its addresses.
    case otherMac
    /// It is the Mac, with a Workdeck that was set up anew: under its new ID it would never be this one again.
    case newInstallation
    /// This Mac's key is not let in there any more.
    case removedThere
    case notRunning
    case nobodyLoggedIn
    case updateThere
    case updateHere
}
