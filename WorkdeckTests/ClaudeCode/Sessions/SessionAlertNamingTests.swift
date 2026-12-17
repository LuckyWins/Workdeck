import Foundation
import Testing
@testable import Workdeck

@MainActor
struct SessionAlertNamingTests {
    private func session(_ id: String, instance: String? = nil) -> ClaudeSession {
        ClaudeSession(id: id, cwd: "/p/Workdeck", status: .waiting, since: fixedNow, instance: instance, lastEventAt: fixedNow)
    }

    private func titles(_ known: [String: String], slow: Set<String> = []) -> SessionTitles {
        SessionTitles(read: { session in
            if slow.contains(session.id) { Thread.sleep(forTimeInterval: 0.3) }
            return known[session.id]
        })
    }

    private func cached(_ known: [String: String], sessions: [ClaudeSession]) async -> SessionTitles {
        let titles = titles(known)
        titles.update(sessions)
        await titles.settle()
        return titles
    }

    @Test func cachedTitlesAndTheAccountNameTheAlert() async {
        let sessions = [session("a", instance: "personal"), session("b")]
        let naming = SessionAlertNaming(titles: await cached(["a": "Add last_seen", "b": "Other"], sessions: sessions))
        let named = naming.named([.sessionNeedsYou(project: "Workdeck", sessionID: "a"), .sessionNeedsYou(project: "Workdeck", sessionID: "b")], sessions: sessions, showsAccounts: true)
        // An extra instance's name shows as its row shows it; the main account has none.
        #expect(named == [
            .sessionNeedsYou(project: "Workdeck", sessionID: "a", title: "Add last_seen", account: "personal"),
            .sessionNeedsYou(project: "Workdeck", sessionID: "b", title: "Other"),
        ])
        let hidden = naming.named([.sessionNeedsYou(project: "Workdeck", sessionID: "a")], sessions: sessions, showsAccounts: false)
        #expect(hidden == [.sessionNeedsYou(project: "Workdeck", sessionID: "a", title: "Add last_seen")])
    }

    @Test func aMissingTitleWaitsThenGoesWithoutOne() async {
        let sessions = [session("s1")]
        let naming = SessionAlertNaming(titles: titles([:]))
        let alert = LimitsAlert.sessionNeedsYou(project: "Workdeck", sessionID: "s1")
        #expect(naming.named([alert], sessions: sessions, showsAccounts: true) == nil)
        let named = await naming.namedWaiting([alert], sessions: sessions, showsAccounts: true)
        #expect(named == [alert])
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(25)) }
    }

    @Test func aLaterChangeNeverOvertakesAnEarlierOne() async {
        let sessions = [session("slow"), session("fast")]
        let titles = titles(["slow": "Slow", "fast": "Fast"], slow: ["slow"])
        titles.update([sessions[1]])
        await titles.settle()
        let naming = SessionAlertNaming(titles: titles)
        var delivered: [[LimitsAlert]] = []
        let send: ([LimitsAlert]) -> Void = { alerts in
            naming.send(alerts, sessions: sessions, showsAccounts: false, isWanted: { true }, deliver: { delivered.append($0) }, afterWait: {})
        }
        send([.sessionFinished(project: "Workdeck", worked: 60, sessionID: "slow")])
        send([.sessionFinished(project: "Workdeck", worked: 60, sessionID: "fast")])
        #expect(delivered.isEmpty)
        await wait { delivered.count == 2 }
        #expect(delivered.compactMap { $0.first?.sessionID } == ["slow", "fast"])
    }

    @Test func alertsAreDroppedWhenNoLongerWanted() async {
        let sessions = [session("slow")]
        let naming = SessionAlertNaming(titles: titles(["slow": "Slow"], slow: ["slow"]))
        var delivered = 0
        var wanted = true
        naming.send([.sessionFinished(project: "Workdeck", worked: 60, sessionID: "slow")], sessions: sessions, showsAccounts: false, isWanted: { wanted }, deliver: { _ in delivered += 1 }, afterWait: {})
        wanted = false
        await naming.settle()
        #expect(delivered == 0)
    }

    @Test func cancellingDropsEveryQueuedSendEvenWhenWantedAgain() async {
        let sessions = [session("slow"), session("slower")]
        let naming = SessionAlertNaming(titles: titles(["slow": "Slow", "slower": "Slower"], slow: ["slow", "slower"]))
        var delivered: [String?] = []
        for id in ["slow", "slower", "slow"] {
            naming.send([.sessionFinished(project: "Workdeck", worked: 60, sessionID: id)], sessions: sessions, showsAccounts: false, isWanted: { true }, deliver: { delivered.append($0.first?.sessionID) }, afterWait: {})
        }
        naming.cancel()
        // Reconnected before their wait ends: wanted again, yet none of the old alerts arrives.
        await naming.settle()
        #expect(delivered.isEmpty)
        // A new alert after the cancel is not held behind them.
        naming.send([.sessionFinished(project: "Workdeck", worked: 60, sessionID: "slow")], sessions: sessions, showsAccounts: false, isWanted: { true }, deliver: { delivered.append($0.first?.sessionID) }, afterWait: {})
        await naming.settle()
        #expect(delivered == ["slow"])
    }

    @Test func theSessionAnAlertOpensIsItsOwnWhileListed() {
        let sessions = [session("a"), session("b")]
        #expect(SessionAlertNaming.session(named: "Workdeck", sessionID: "b", in: sessions)?.id == "b")
        #expect(SessionAlertNaming.session(named: "Workdeck", sessionID: "gone", in: sessions)?.id == "a")
        #expect(SessionAlertNaming.session(named: "Workdeck", sessionID: nil, in: sessions)?.id == "a")
        #expect(SessionAlertNaming.session(named: "other", sessionID: nil, in: sessions) == nil)
    }
}
