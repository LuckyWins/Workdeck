import Foundation

/// The alerts of other Macs' chats, by this Mac's settings (other Macs spec §9). What a Mac had at first is no news: it was so
/// before this Mac looked.
final class OtherMacsAlerts {
    private struct Last {
        var sessions: [ClaudeSession]
        /// The link they came over has ended since.
        var isOver = false
    }

    private let others: OtherMacs
    private let settings: NotchSettings
    private let isOn: () -> Bool
    private let deliver: ([LimitsAlert]) -> Void
    private var last: [MacID: Last] = [:]

    /// How many alerts a Mac may give at once, and how long one of them takes to come back: well over the time an alert shows,
    /// as each that joins it keeps the notch open longer.
    private static let burst = 10.0
    private static let pause: Duration = .seconds(30)
    /// The last ones of a burst are for chats that need you.
    private static let keptForWaiting = 3
    /// What each Mac has left of its burst, and since when.
    private var left: [MacID: (alerts: Double, at: Duration)] = [:]
    private let passed: () -> Duration

    /// `isOn`: the notch shows agents at all. `deliver` is called for every change, mostly with nothing: the rows are drawn again.
    init(others: OtherMacs, settings: NotchSettings, clock: any Clock<Duration> = ContinuousClock(), isOn: @escaping () -> Bool,
         deliver: @escaping ([LimitsAlert]) -> Void) {
        (self.others, self.settings, self.isOn, self.deliver) = (others, settings, isOn, deliver)
        passed = LinkSession.stopwatch(clock)
    }

    func changed(_ id: MacID) { deliver(allowed(alerts(of: id), of: id)) }

    /// What is over a Mac's measure is dropped: one that flips its chats would keep the notch open for good.
    private func allowed(_ alerts: [LimitsAlert], of id: MacID) -> [LimitsAlert] {
        guard !alerts.isEmpty else { return [] }
        let now = passed(), old = left[id] ?? (Self.burst, now)
        let has = min(Self.burst, old.alerts + (now - old.at) / Self.pause)
        let waiting = alerts.filter(\.needsYou).prefix(Int(has))
        let told = waiting + alerts.filter { !$0.needsYou }.prefix(max(0, Int(has) - waiting.count - Self.keptForWaiting))
        left[id] = (has - Double(told.count), now)
        return Array(told)
    }

    private func alerts(of id: MacID) -> [LimitsAlert] {
        guard let mac = others.macs.first(where: { $0.id == id }) else {
            last[id] = nil
            return []
        }
        guard let state = mac.state else {
            last[id]?.isOver = true
            return []
        }
        // As on this Mac, a chat is one with its first prompt.
        let current = state.chats.compactMap { $0.chat(on: id) }.filter { !$0.isBlank }
        guard let before = last.updateValue(Last(sessions: current), forKey: id), isOn() else { return [] }
        return (before.isOver ? afterBreak(before.sessions, current, mac: mac.names) : told(before.sessions, current))
            .map { $0.on(mac: mac.names, title: $0.sessionID.flatMap { others.titles[$0] }) }
    }

    /// The policy's notes go nowhere: they name a stranger's projects, and the notch logs the alerts itself.
    private func told(_ previous: [ClaudeSession], _ current: [ClaudeSession]) -> [LimitsAlert] {
        SessionAlertPolicy.alerts(
            previous: previous, current: current, notifyFinished: settings.notifyWhenFinished,
            finishedAfter: TimeInterval(settings.finishedAfterMinutes * 60), notifyNeedsYou: settings.notifyWhenNeedsYou,
            frontmostBundleID: nil)
    }

    /// Only what waits now and did not before, told at once.
    private func afterBreak(_ previous: [ClaudeSession], _ current: [ClaudeSession], mac: MacNames) -> [LimitsAlert] {
        let waited = Set(previous.filter { $0.status == .waiting }.map(\.id))
        let waiting = current.filter { $0.status == .waiting && !waited.contains($0.id) }
        guard settings.notifyWhenNeedsYou, let first = waiting.first else { return [] }
        guard waiting.count == 1 else { return [.macIsBack(mac: mac, waiting: waiting.count, sessionID: first.id)] }
        return [.sessionNeedsYou(project: first.projectName, agent: first.agent, sessionID: first.id)]
    }
}
