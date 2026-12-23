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

    /// `isOn`: the notch shows agents at all. `deliver` is called for every change, mostly with nothing: the rows are drawn again.
    init(others: OtherMacs, settings: NotchSettings, isOn: @escaping () -> Bool, deliver: @escaping ([LimitsAlert]) -> Void) {
        (self.others, self.settings, self.isOn, self.deliver) = (others, settings, isOn, deliver)
    }

    func changed(_ id: MacID) { deliver(alerts(of: id)) }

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
        return (before.isOver ? afterBreak(before.sessions, current, name: mac.name) : told(before.sessions, current))
            .map { $0.on(mac: mac.name, title: $0.sessionID.flatMap { others.titles[$0] }) }
    }

    /// The policy's notes go nowhere: they name a stranger's projects, and the notch logs the alerts itself.
    private func told(_ previous: [ClaudeSession], _ current: [ClaudeSession]) -> [LimitsAlert] {
        SessionAlertPolicy.alerts(
            previous: previous, current: current, notifyFinished: settings.notifyWhenFinished,
            finishedAfter: TimeInterval(settings.finishedAfterMinutes * 60), notifyNeedsYou: settings.notifyWhenNeedsYou,
            frontmostBundleID: nil)
    }

    /// Only what waits now and did not before, told at once.
    private func afterBreak(_ previous: [ClaudeSession], _ current: [ClaudeSession], name: String) -> [LimitsAlert] {
        let waited = Set(previous.filter { $0.status == .waiting }.map(\.id))
        let waiting = current.filter { $0.status == .waiting && !waited.contains($0.id) }
        guard settings.notifyWhenNeedsYou, let first = waiting.first else { return [] }
        guard waiting.count == 1 else { return [.macIsBack(name: name, waiting: waiting.count, sessionID: first.id)] }
        return [.sessionNeedsYou(project: first.projectName, agent: first.agent, sessionID: first.id)]
    }
}
