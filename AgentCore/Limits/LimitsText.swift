import Foundation

/// Texts for limits shared by the app and the command line tool. Pure, so they can be tested with a fixed clock and calendar.
nonisolated enum LimitsText {
    /// Beside "Fetch usage from Anthropic (unofficial)" in Settings, and in `/settings`'s question before it turns on.
    static let apiDisclaimer = "Fetching from Anthropic uses the login token Claude Code stores in your Keychain to call an undocumented Anthropic endpoint every 5 minutes. Anthropic's terms do not allow third-party use of Claude Code credentials, and the endpoint may change or stop working."

    /// "resets in 1h 20m" within a day, otherwise "resets Thu 09:00".
    static func resetText(_ resetsAt: Date, now: Date, calendar: Calendar = .current) -> String {
        let short = shortResetText(resetsAt, now: now, calendar: calendar)
        return resetsAt.timeIntervalSince(now) < 24 * 60 * 60 ? "resets in \(short)" : "resets \(short)"
    }

    /// "1h 20m" within a day, otherwise "Thu 09:00".
    static func shortResetText(_ resetsAt: Date, now: Date, calendar: Calendar = .current) -> String {
        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining < 24 * 60 * 60 else {
            return formatted(resetsAt, "EEE HH:mm", calendar: calendar)
        }
        let minutes = max(Int((remaining / 60).rounded(.up)), 1)
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    /// For a window that is not running: it begins with the next Claude Code message.
    static let notStartedText = "starts with your next message"

    /// The right column of a window row in the expanded notch: "↺ 2h 52m", "↺ Sat 13:00", "↺ next msg" for a window
    /// that starts with the next message, or nothing. No longer than "↺ Sat 13:00", or the bar runs out of room.
    static func windowResetLabel(resetsAt: Date?, notStarted: Bool, now: Date, calendar: Calendar = .current) -> String {
        if let resetsAt {
            return "↺ " + shortResetText(resetsAt, now: now, calendar: calendar)
        }
        return notStarted ? "↺ next msg" : ""
    }

    /// "runs out ~16:40" today, "runs out ~tomorrow 09:00", otherwise "runs out ~Wed 12:00".
    static func forecastText(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        "runs out ~\(clockText(date, now: now, calendar: calendar))"
    }

    /// "resets 18:00" today, "resets tomorrow 09:00", otherwise "resets Thu 09:00"; shown next to a forecast.
    static func resetClockText(_ resetsAt: Date, now: Date, calendar: Calendar = .current) -> String {
        "resets \(clockText(resetsAt, now: now, calendar: calendar))"
    }

    /// The time alone only for today: a time tomorrow, less than a day away, would read as a time that has passed.
    static func clockText(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return formatted(date, "HH:mm", calendar: calendar)
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "tomorrow " + formatted(date, "HH:mm", calendar: calendar)
        }
        return formatted(date, "EEE HH:mm", calendar: calendar)
    }

    static func shortAge(_ age: TimeInterval) -> String {
        if age < 60 { return "just now" }
        if age < 3600 { return "\(Int(age / 60))m ago" }
        if age < 48 * 3600 { return "\(Int(age / 3600))h ago" }
        return "\(Int(age / 86_400))d ago"
    }

    static func formatted(_ date: Date, _ format: String, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
