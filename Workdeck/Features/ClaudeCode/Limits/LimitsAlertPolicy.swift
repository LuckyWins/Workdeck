import Foundation

/// A session alert's `title` and another Mac's name are display-only: the descriptions and the mirror leave them out.
nonisolated enum LimitsAlert: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// `account` is the block's label ("main", "personal", "codex"); `nil` means Claude's main account.
    case threshold(UsageWindow, threshold: Int, account: String? = nil, agent: AgentKind = .claudeCode)
    /// Every window of one account that reset at the same check, in `UsageWindowKind.allCases` order.
    case reset([UsageWindowKind], account: String? = nil, agent: AgentKind = .claudeCode)
    /// `sessionID` lets a click open that very chat; `title` is the chat's name when the alert fired, `mac` the names of the
    /// other Mac it runs on.
    case sessionFinished(project: String, worked: TimeInterval, agent: AgentKind = .claudeCode, sessionID: String? = nil, title: String? = nil, mac: MacNames? = nil)
    /// `account` is the session's account label, set only while the rows show accounts.
    case sessionNeedsYou(project: String, agent: AgentKind = .claudeCode, sessionID: String? = nil, title: String? = nil, account: String? = nil, mac: MacNames? = nil)
    /// A newer Workdeck was found; about the app, not an agent (in-app updates spec §2.3).
    case updateAvailable(version: String)
    /// A Mac that was let in just now has its first link (other Macs spec §5).
    case macConnected(name: String)
    /// An added Mac is back after a break with several chats that began to wait meanwhile (other Macs spec §9). `sessionID` is the
    /// first of them.
    case macIsBack(mac: MacNames, waiting: Int, sessionID: String? = nil)
}

nonisolated extension LimitsAlert {
    /// The same alert, labeled with the account it is about; session alerts are unchanged.
    func forAccount(_ label: String) -> LimitsAlert {
        switch self {
        case let .threshold(window, threshold, _, agent): .threshold(window, threshold: threshold, account: label, agent: agent)
        case let .reset(kinds, _, agent): .reset(kinds, account: label, agent: agent)
        case .sessionFinished, .sessionNeedsYou, .updateAvailable, .macConnected, .macIsBack: self
        }
    }

    /// The same limit alert, about another agent's limits.
    func forAgent(_ agent: AgentKind) -> LimitsAlert {
        switch self {
        case let .threshold(window, threshold, account, _): .threshold(window, threshold: threshold, account: account, agent: agent)
        case let .reset(kinds, account, _): .reset(kinds, account: account, agent: agent)
        case .sessionFinished, .sessionNeedsYou, .updateAvailable, .macConnected, .macIsBack: self
        }
    }

    /// The agent an alert is about; one about the app reports Claude Code, but nothing marks or routes it by agent
    /// (`isAboutApp`).
    var agent: AgentKind {
        switch self {
        case let .threshold(_, _, _, agent), let .reset(_, _, agent), let .sessionFinished(_, _, agent, _, _, _), let .sessionNeedsYou(_, agent, _, _, _, _): agent
        case .updateAvailable, .macConnected, .macIsBack: .claudeCode
        }
    }

    /// About Workdeck itself: a new version, a Mac that sees this one.
    var isAboutApp: Bool {
        switch self {
        case .updateAvailable, .macConnected: true
        case .threshold, .reset, .sessionFinished, .sessionNeedsYou, .macIsBack: false
        }
    }

    /// The session ID a session alert opens.
    var sessionID: String? {
        switch self {
        case let .sessionFinished(_, _, _, id, _, _), let .sessionNeedsYou(_, _, id, _, _, _), let .macIsBack(_, _, id): id
        case .threshold, .reset, .updateAvailable, .macConnected: nil
        }
    }

    /// A session alert with its chat's title and, for one that needs you, its account; other alerts are unchanged.
    func named(title: String?, account: String? = nil) -> LimitsAlert {
        switch self {
        case let .sessionFinished(project, worked, agent, id, _, mac):
            .sessionFinished(project: project, worked: worked, agent: agent, sessionID: id, title: title, mac: mac)
        case let .sessionNeedsYou(project, agent, id, _, _, mac):
            .sessionNeedsYou(project: project, agent: agent, sessionID: id, title: title, account: account, mac: mac)
        case .threshold, .reset, .updateAvailable, .macConnected, .macIsBack: self
        }
    }

    /// A session alert of a chat on another Mac; other alerts are unchanged. An account there is none of this Mac's.
    func on(mac: MacNames, title: String?) -> LimitsAlert {
        switch self {
        case let .sessionFinished(project, worked, agent, id, _, _):
            .sessionFinished(project: project, worked: worked, agent: agent, sessionID: id, title: title, mac: mac)
        case let .sessionNeedsYou(project, agent, id, _, _, _):
            .sessionNeedsYou(project: project, agent: agent, sessionID: id, title: title, mac: mac)
        case .threshold, .reset, .updateAvailable, .macConnected, .macIsBack: self
        }
    }

    /// The other Mac whose chats an alert is about.
    var mac: MacNames? {
        switch self {
        case let .sessionFinished(_, _, _, _, _, mac), let .sessionNeedsYou(_, _, _, _, _, mac): mac
        case let .macIsBack(mac, _, _): mac
        case .threshold, .reset, .updateAvailable, .macConnected: nil
        }
    }

    /// A chat waits for you, or several on a Mac that is back.
    var needsYou: Bool {
        switch self {
        case .sessionNeedsYou, .macIsBack: true
        case .threshold, .reset, .sessionFinished, .updateAvailable, .macConnected: false
        }
    }

    /// Without the title and the Mac's name.
    var description: String {
        switch self {
        case let .sessionFinished(project, worked, agent, id, _, _): "sessionFinished(\(project), \(worked), \(agent.rawValue), \(id ?? "-"))"
        case let .sessionNeedsYou(project, agent, id, _, account, _): "sessionNeedsYou(\(project), \(agent.rawValue), \(id ?? "-"), \(account ?? "-"))"
        case let .threshold(window, threshold, account, agent): "threshold(\(window), \(threshold), \(account ?? "-"), \(agent.rawValue))"
        case let .reset(kinds, account, agent): "reset(\(kinds), \(account ?? "-"), \(agent.rawValue))"
        case let .updateAvailable(version): "updateAvailable(\(version))"
        case .macConnected: "macConnected"
        case let .macIsBack(_, waiting, id): "macIsBack(\(waiting), \(id ?? "-"))"
        }
    }

    var customMirror: Mirror {
        Mirror(self, children: ["alert": description], displayStyle: .enum)
    }
}

nonisolated enum LimitsAlertPolicy {
    struct Result: Equatable, Sendable {
        var alerts: [LimitsAlert]
        var firedKeys: Set<String>
    }

    /// Keys older than this are dropped; no window period lasts longer than a week.
    static let keyRetention: TimeInterval = 8 * 24 * 60 * 60
    /// A fall of at least this many points within one period is a reset (one done on claude.ai keeps the
    /// period's end); smaller ones are rounding between sources (spec 2026-10-22 §2).
    static let inPeriodResetDrop: Double = 10

    static func evaluate(
        previous: [UsageWindow],
        current: [UsageWindow],
        thresholds: [Int],
        notifyOnReset: Bool,
        firedKeys: Set<String>,
        now: Date
    ) -> Result {
        let sortedThresholds = thresholds.sorted()
        var fired = firedKeys.filter { key in
            guard let resetsAt = resetsAt(fromKey: key) else { return false }
            return resetsAt >= now.timeIntervalSince1970 - keyRetention
        }
        var alerts: [LimitsAlert] = []

        var dropped: Set<UsageWindowKind> = []
        for window in previous {
            guard let latest = current.first(where: { $0.kind == window.kind && $0.resetsAt == window.resetsAt }),
                  latest.usedPercent <= window.usedPercent - inPeriodResetDrop
            else { continue }
            dropped.insert(window.kind)
            // Thresholds above the new value alert again when usage climbs back within this period.
            for threshold in sortedThresholds where Double(threshold) > latest.usedPercent {
                fired.remove(key(latest, threshold: threshold))
            }
        }
        // A reset Workdeck did not see (it was not running, or the snapshot was hidden) re-arms too: within a
        // period usage never sits this far below a threshold it reached.
        for window in current {
            for threshold in sortedThresholds where Double(threshold) - inPeriodResetDrop > window.usedPercent {
                fired.remove(key(window, threshold: threshold))
            }
        }

        if notifyOnReset, let first = sortedThresholds.first {
            var resetKinds: [UsageWindowKind] = []
            for window in previous where window.usedPercent >= Double(first) {
                // A window resets when its time passes, a new period arrives or it drops within its period;
                // missing data is not a reset.
                let expired = window.resetsAt <= now
                let newPeriod = current.contains { $0.kind == window.kind && $0.resetsAt != window.resetsAt }
                if expired || newPeriod || dropped.contains(window.kind) {
                    resetKinds.append(window.kind)
                }
            }
            // Windows that reset together make one alert.
            if !resetKinds.isEmpty {
                alerts.append(.reset(UsageWindowKind.allCases.filter(resetKinds.contains)))
            }
        }

        for window in current.sorted(by: { $0.kind.rawValue < $1.kind.rawValue }) {
            let newlyReached = sortedThresholds.filter { threshold in
                window.usedPercent >= Double(threshold) && !fired.contains(key(window, threshold: threshold))
            }
            for threshold in newlyReached {
                fired.insert(key(window, threshold: threshold))
            }
            // Jumping past both thresholds at once shows only the higher one.
            if let highest = newlyReached.last {
                alerts.append(.threshold(window, threshold: highest))
            }
        }

        return Result(alerts: alerts, firedKeys: fired)
    }

    static func key(_ window: UsageWindow, threshold: Int) -> String {
        "\(window.kind.rawValue)|\(Int(window.resetsAt.timeIntervalSince1970))|\(threshold)"
    }

    private static func resetsAt(fromKey key: String) -> TimeInterval? {
        let parts = key.split(separator: "|")
        guard parts.count == 3, let seconds = TimeInterval(parts[1]) else { return nil }
        return seconds
    }
}
