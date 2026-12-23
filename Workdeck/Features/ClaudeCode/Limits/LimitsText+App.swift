import Foundation

/// The limits texts that need app-only types (alerts, sessions, the usage poller).
nonisolated extension LimitsText {
    static let waitingHelp = "Waiting for Claude Code to renew its login"

    /// The refresh button's tooltip; while waiting it also says why the figures are old.
    static func refreshHelp(isWaiting: Bool) -> String {
        isWaiting ? "\(waitingHelp) — click to check again" : "Refresh usage"
    }

    /// The age line in the expanded notch, one line next to `↻`: "updated 4 min ago"; while the usage API waits for
    /// Claude Code to renew its login, "13h ago · waiting for Claude Code" (spec §12.3).
    static func notchAgeText(_ age: TimeInterval?, isWaiting: Bool) -> String {
        let waiting = "waiting for Claude Code"
        guard let age else { return isWaiting ? waiting : "" }
        let short = if age < 60 {
            "just now"
        } else if age < 60 * 60 {
            "\(Int(age / 60)) min ago"
        } else {
            shortAge(age)
        }
        return isWaiting ? "\(short) · \(waiting)" : "updated \(short)"
    }

    static func alertTitle(_ alert: LimitsAlert, showsAccount: Bool = false) -> String {
        let suffix = showsAccount && alert.agent == .claudeCode ? alertAccount(alert).map { " · \($0)" } ?? "" : ""
        switch alert {
        case let .threshold(window, threshold, _, _):
            return "\(window.kind.title) limit at \(threshold)%" + suffix
        case let .reset(kinds, _, _):
            // "5-hour limit reset", "5-hour and weekly limits reset".
            let names = kinds.enumerated().map { $0.offset == 0 ? $0.element.title : $0.element.title.lowercased() }
            return names.joined(separator: " and ") + (kinds.count > 1 ? " limits reset" : " limit reset") + suffix
        case let .sessionFinished(project, _, _, _, _):
            return "\(project) finished"
        case let .sessionNeedsYou(project, _, _, _, _):
            return "\(project) needs you"
        case let .updateAvailable(version):
            return "Workdeck \(version) available"
        case let .macConnected(name):
            return "\(name) connected"
        }
    }

    /// An alert in the log, which Copy Diagnostics hands on: as its title, without another Mac's name.
    static func alertLogText(_ alert: LimitsAlert) -> String {
        if case .macConnected = alert { "A new Mac connected" } else { alertTitle(alert, showsAccount: true) }
    }

    static func alertSubtitle(_ alert: LimitsAlert, now: Date, calendar: Calendar = .current) -> String? {
        switch alert {
        case let .threshold(window, _, _, _):
            let today = calendar.isDate(window.resetsAt, inSameDayAs: now)
            return "Resets \(today ? "at " : "")\(clockText(window.resetsAt, now: now, calendar: calendar))"
        case .reset:
            return "back to 0%"
        case let .sessionFinished(_, worked, _, _, _):
            return "worked \(SessionsText.duration(from: now.addingTimeInterval(-worked), to: now))"
        case .sessionNeedsYou:
            return "permission prompt"
        case .updateAvailable:
            return nil
        case .macConnected:
            return "it sees this Mac's chats · Settings"
        }
    }

    /// A session alert's line under its headline: the chat's title (drawn cut at the end) and what follows it (never
    /// cut). `nil` for other alerts, which keep `alertSubtitle`.
    static func alertDetail(_ alert: LimitsAlert, now: Date) -> (title: String?, rest: String)? {
        switch alert {
        case let .sessionFinished(_, worked, _, _, title):
            let duration = SessionsText.duration(from: now.addingTimeInterval(-worked), to: now)
            return title.map { ($0, duration) } ?? (nil, "worked \(duration)")
        case let .sessionNeedsYou(_, _, _, title, account):
            return title.map { ($0, account ?? "") } ?? (nil, "permission prompt")
        case .threshold, .reset, .updateAvailable, .macConnected:
            return nil
        }
    }

    /// The header of several alerts shown together: "2 sessions finished", "2 sessions need you", "3 alerts".
    static func batchTitle(_ alerts: [LimitsAlert]) -> String {
        let count = alerts.count
        if alerts.allSatisfy({ if case .sessionFinished = $0 { true } else { false } }) {
            return "\(count) sessions finished"
        }
        if alerts.allSatisfy({ if case .sessionNeedsYou = $0 { true } else { false } }) {
            return "\(count) sessions need you"
        }
        return "\(count) alerts"
    }

    /// One alert as a line under a batch header.
    static func batchLine(_ alert: LimitsAlert, now: Date, showsAccount: Bool = false) -> String {
        switch alert {
        case let .sessionFinished(project, worked, _, _, title):
            "\(project)  \(title ?? "worked \(SessionsText.duration(from: now.addingTimeInterval(-worked), to: now))")"
        case let .sessionNeedsYou(project, _, _, title, _):
            "\(project)  \(title ?? "needs you")"
        case .threshold, .reset, .updateAvailable, .macConnected:
            alertTitle(alert, showsAccount: showsAccount)
        }
    }

    /// Only a Claude limit alert opens the Chats window; a Codex one opens nothing (Codex spec §3.2).
    static func opensChats(_ alert: LimitsAlert) -> Bool {
        alertProject(alert) == nil && !alert.isAboutApp && alert.agent == .claudeCode
    }

    /// The account a limit alert is about; clicking it opens the Chats window (spec §4.4).
    static func alertAccount(_ alert: LimitsAlert) -> String? {
        switch alert {
        case let .threshold(_, _, account, _), let .reset(_, account, _): account ?? ClaudeInstance.mainName
        case .sessionFinished, .sessionNeedsYou, .updateAvailable, .macConnected: nil
        }
    }

    /// The project a session alert is about; clicking the alert opens it.
    static func alertProject(_ alert: LimitsAlert) -> String? {
        switch alert {
        case let .sessionFinished(project, _, _, _, _), let .sessionNeedsYou(project, _, _, _, _): project
        case .threshold, .reset, .updateAvailable, .macConnected: nil
        }
    }

    /// "!" for something to act on, "✓" for good news, "↑" for a new Workdeck, "+" for a new Mac.
    static func alertSymbol(_ alert: LimitsAlert) -> String {
        switch alert {
        case .threshold, .sessionNeedsYou: "!"
        case .reset, .sessionFinished: "✓"
        case .updateAvailable: "↑"
        case .macConnected: "+"
        }
    }

    /// The popover row subtitle.
    static func rowSubtitle(
        isConnected: Bool,
        currentWindows: [UsageWindow],
        age: TimeInterval?,
        connectedAt: Date?,
        now: Date
    ) -> String {
        guard isConnected else { return "Not connected to Claude Code" }
        guard let age else {
            if let connectedAt, now.timeIntervalSince(connectedAt) > 24 * 60 * 60 {
                return "Requires a Claude Pro or Max plan"
            }
            return "Waiting for data — start a Claude Code session"
        }
        let windows = UsageWindowKind.allCases.map { kind in
            currentWindows.first { $0.kind == kind }.map(UsageFormatting.compactText) ?? "\(kind.shortLabel) 0%"
        }
        return (windows + ["updated \(shortAge(age))"]).joined(separator: " · ")
    }

    /// The usage API status shown in Settings; `nil` before the first attempt.
    static func pollerStatusText(_ status: UsagePollerStatus, now: Date, calendar: Calendar = .current) -> String? {
        switch status {
        case .idle:
            nil
        case let .ok(fetchedAt):
            "Last fetched \(shortAge(now.timeIntervalSince(fetchedAt)))"
        case .loginExpired:
            "Login expired — open Claude Code to refresh"
        case let .rateLimited(until):
            "Rate limited — retrying at \(formatted(until, "HH:mm", calendar: calendar))"
        case .noCredentials:
            "Claude Code login not found"
        case .keychainDenied:
            "Keychain access denied — click Refresh to try again"
        case let .failed(message):
            message
        case .waitingForClaudeCode:
            waitingHelp
        }
    }
}
