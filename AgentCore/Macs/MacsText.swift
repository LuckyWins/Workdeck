import Foundation

/// Texts for other Macs that the window, Settings and the terminal share.
nonisolated enum MacsText {
    /// A Mac's state beside its name.
    static func state(_ status: MacStatus, now: Date, calendar: Calendar = .current) -> String {
        switch status {
        case .connecting: "connecting…"
        case .connected: "connected"
        case .offline(.noAnswer, nil): "offline"
        case .offline(.noAnswer, let since?):
            "offline · " + LimitsText.formatted(since, calendar.isDate(since, inSameDayAs: now) ? "HH:mm" : "MMM d", calendar: calendar)
        case .offline(.otherMac, _): "Another Mac answers at its address. Nothing was sent."
        case .offline(.removedThere, _): "removed there"
        case .offline(.notRunning, _): "Workdeck isn't running there"
        case .offline(.nobodyLoggedIn, _): "no one is logged in there"
        case .offline(.updateThere, _): "update Workdeck there"
        case .offline(.updateHere, _): "update Workdeck here"
        }
    }
}
