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
            "offline · " + time(since, now: now, calendar: calendar)
        case .offline(.otherMac, _): "Another Mac answers at its address. Nothing was sent."
        case .offline(.newInstallation, _): "Workdeck was set up anew there. Remove this Mac, then add it again."
        case .offline(.removedThere, _): "removed there"
        case .offline(.notRunning, _): "Workdeck isn't running there"
        case .offline(.nobodyLoggedIn, _): "no one is logged in there"
        case .offline(.updateThere, _): "update Workdeck there"
        case .offline(.updateHere, _): "update Workdeck here"
        }
    }

    /// A Mac that sees this one, beside its name.
    static func visitor(isConnected: Bool, lastSeen: Date?, now: Date, calendar: Calendar = .current) -> String {
        guard !isConnected else { return "connected now" }
        return lastSeen.map { "last seen " + time($0, now: now, calendar: calendar) } ?? "not connected"
    }

    /// Why nothing can start on another Mac, said on this one.
    static func nobodyLoggedIn(at mac: String) -> String {
        "Workdeck's chats need someone logged in at \(mac)'s screen (or automatic login)."
    }

    // MARK: The user's name on a Mac to add. What is in ` is a command.

    static let userHint = "The short one. `whoami` in Terminal there prints it."

    /// Why this can be no user's name; `nil` when it may be one, and when nothing was typed.
    static func userProblem(_ typed: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !SSHAddress.isUser(name) else { return nil }
        return (name.contains(where: \.isWhitespace) ? "A user name has no spaces." : "This is not a user name.") + " It is the short one, like “sam”."
    }

    /// The Mac refused the name or the password: whom it was tried for, then the two usual reasons.
    static func refused(_ mac: String, user: String) -> [String] {
        ["\(mac) did not let “\(user)” in.", "Check the name: `whoami` in Terminal there prints it.",
         "System Settings → General → Sharing → Remote Login → ⓘ: this user is allowed."]
    }

    static func removeVisitorTitle(_ name: String) -> String { "Remove \(name)?" }
    static func removeVisitorMessage(_ name: String) -> String { "\(name) will no longer see this Mac's chats." }

    /// An invitation's: "9:41".
    static func timeLeft(until: Date, now: Date) -> String {
        let seconds = max(0, Int(until.timeIntervalSince(now).rounded()))
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }

    private static func time(_ date: Date, now: Date, calendar: Calendar) -> String {
        LimitsText.formatted(date, calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "MMM d", calendar: calendar)
    }
}
