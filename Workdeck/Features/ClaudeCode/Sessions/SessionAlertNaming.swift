import Foundation

/// Gives session alerts their chat's title and account before they go to the notch, and picks the session an alert
/// opens. Alerts with every title cached go out at once; the others wait together for the missing titles, at most
/// `SessionTitles.alertWait`, and never overtake an earlier change's alerts. Titles are display-only: nothing here
/// stores or logs one.
@MainActor
final class SessionAlertNaming {
    private let titles: SessionTitles
    private var pendingCount = 0
    private var tail: Task<Void, Never>?
    /// Changes on `cancel`, so a task that was cancelled meanwhile leaves the count alone.
    private var generation = 0
    /// Every send still waiting or running, so `cancel` and `settle` reach all of them, not only the last.
    private var running: [UUID: Task<Void, Never>] = [:]

    init(titles: SessionTitles) {
        self.titles = titles
    }

    /// Hands `alerts` to `deliver`, named. `isWanted` is asked again after a wait: the indicator may have been
    /// switched off or the hooks disconnected meanwhile. `afterWait` runs after a delayed delivery (a redraw).
    func send(
        _ alerts: [LimitsAlert],
        sessions: [ClaudeSession],
        showsAccounts: Bool,
        isWanted: @escaping () -> Bool,
        deliver: @escaping ([LimitsAlert]) -> Void,
        afterWait: @escaping () -> Void
    ) {
        if pendingCount == 0, let ready = named(alerts, sessions: sessions, showsAccounts: showsAccounts) {
            deliver(ready)
            return
        }
        pendingCount += 1
        let previous = tail
        let generation = generation
        let key = UUID()
        let task = Task { [weak self] in
            defer { self?.running[key] = nil }
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            let result = await namedWaiting(alerts, sessions: sessions, showsAccounts: showsAccounts)
            if self.generation == generation { pendingCount -= 1 }
            guard !Task.isCancelled, self.generation == generation, isWanted() else { return }
            deliver(result)
            afterWait()
        }
        running[key] = task
        tail = task
    }

    /// Drops every alert still waiting (the hooks were disconnected): none of them is delivered later, even when
    /// the alerts are wanted again by then.
    func cancel() {
        running.values.forEach { $0.cancel() }
        tail?.cancel()
        tail = nil
        pendingCount = 0
        generation += 1
    }

    /// Returns when no send is waiting or running (for tests).
    func settle() async {
        for task in Array(running.values) { await task.value }
    }

    /// The alerts with their cached titles and accounts, or `nil` when a session alert's title is not cached yet.
    func named(_ alerts: [LimitsAlert], sessions: [ClaudeSession], showsAccounts: Bool) -> [LimitsAlert]? {
        var result: [LimitsAlert] = []
        for alert in alerts {
            guard let id = alert.sessionID else {
                result.append(alert)
                continue
            }
            guard let title = titles.titles[id] else { return nil }
            result.append(alert.named(title: title, account: Self.account(of: alert, in: sessions, showsAccounts: showsAccounts)))
        }
        return result
    }

    /// Like `named`, waiting together for every missing title; an alert still without one goes without.
    func namedWaiting(_ alerts: [LimitsAlert], sessions: [ClaudeSession], showsAccounts: Bool) async -> [LimitsAlert] {
        let missing = Set(alerts.compactMap(\.sessionID).filter { titles.titles[$0] == nil })
        let waiting = sessions.filter { missing.contains($0.id) }
        let titles = titles
        await withTaskGroup(of: Void.self) { group in
            for session in waiting {
                group.addTask { _ = await titles.title(waitingFor: session) }
            }
        }
        return alerts.map { alert in
            guard let id = alert.sessionID else { return alert }
            return alert.named(title: titles.titles[id], account: Self.account(of: alert, in: sessions, showsAccounts: showsAccounts))
        }
    }

    /// The session an alert opens: the one with its ID while listed, else the project's first.
    static func session(named project: String, sessionID: String?, in sessions: [ClaudeSession]) -> ClaudeSession? {
        sessionID.flatMap { id in sessions.first { $0.id == id } } ?? sessions.first { $0.projectName == project }
    }

    /// The session's account as its row shows it: the extra instance's name, nothing for the main one.
    private static func account(of alert: LimitsAlert, in sessions: [ClaudeSession], showsAccounts: Bool) -> String? {
        guard showsAccounts, case .sessionNeedsYou = alert, let id = alert.sessionID else { return nil }
        return sessions.first { $0.id == id }?.instance
    }
}
