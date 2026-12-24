import Foundation
import Observation

/// The chats of the added Macs, in memory only (other Macs spec §4, §6). A Mac's are there while its link is: they go with it, and
/// come back whole with the next one.
@Observable
final class OtherMacs: DescribedByType {
    let type = "other Macs"

    struct Seen: Identifiable, Equatable, DescribedByType {
        let id: MacID
        /// As `SeenMac` has it.
        var name: String
        var fullName: String
        var status: MacStatus
        /// `nil` without a link, and until its first one has come.
        var state: MacState?
        var icon = MacIcon.display

        var type: String { "mac" }
        var names: MacNames { MacNames(name: name, fullName: fullName, icon: icon) }
    }

    /// Of each Mac one state in this time at most is taken: how many it sends is that Mac's to say, and each has the lists drawn anew.
    static let pause: Duration = .milliseconds(250)

    private(set) var macs: [Seen] = [] {
        didSet { workOut() }
    }
    /// What is shown of a Mac changed, or it is gone.
    @ObservationIgnored var onChange: ((MacID) -> Void)?

    // Worked out once for each state, as they are read far more often.

    /// Of connected Macs, under `MacChatID`s.
    private(set) var sessions: [ClaudeSession] = []
    /// By chat ID. For the screen only, as every title.
    private(set) var titles: [String: String] = [:]
    /// The pane name of each chat in Workdeck's tmux there, by chat ID.
    private(set) var paneNames: [String: String] = [:]

    /// Since a Mac's last state was taken.
    private struct Rest {
        let since: Duration
        /// The newest that came meanwhile.
        var late: MacState?
        /// Takes it.
        var end: Task<Void, Never>?
    }

    @ObservationIgnored private var rests: [MacID: Rest] = [:]
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let passed: () -> Duration

    init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
        passed = LinkSession.stopwatch(clock)
    }

    func names(of mac: MacID) -> MacNames? { macs.first { $0.id == mac }?.names }
    func name(of mac: MacID) -> String? { names(of: mac)?.name }

    /// The computer's own, for tooltips and VoiceOver.
    func fullName(of mac: MacID) -> String? { names(of: mac)?.fullName }

    /// The Macs as they are now, in their order.
    func update(_ seen: [SeenMac]) {
        let old = Dictionary(macs.map { ($0.id, $0) }) { first, _ in first }
        let new = seen.map { mac in
            let before = old[mac.id]
            var state: MacState?
            // The same link still, by when it began.
            if case .connected = mac.status, before?.status == mac.status { state = before?.state }
            return Seen(id: mac.id, name: mac.name, fullName: mac.fullName, status: mac.status, state: state, icon: mac.icon)
        }
        guard new != macs else { return }
        // What waits goes with its link, and the next one's first is taken at once.
        let kept = Set(new.filter { old[$0.id]?.status == $0.status }.map(\.id))
        for id in rests.keys where !kept.contains(id) { rests.removeValue(forKey: id)?.end?.cancel() }
        macs = new
        let gone = Set(old.keys).subtracting(new.map(\.id))
        for id in new.filter({ old[$0.id] != $0 }).map(\.id) + gone { onChange?(id) }
    }

    /// One that comes when the link is over is nothing.
    func receive(_ state: MacState, from id: MacID) {
        guard let mac = macs.first(where: { $0.id == id }), case .connected = mac.status else { return }
        guard let since = rests[id]?.since, passed() - since < Self.pause else { return take(state, from: id) }
        rests[id]?.late = state
        guard rests[id]?.end == nil else { return }
        rests[id]?.end = Task { [weak self, clock, left = Self.pause - (passed() - since)] in
            guard (try? await clock.sleep(for: left)) != nil, !Task.isCancelled, let self, let late = rests[id]?.late else { return }
            take(late, from: id)
        }
    }

    private func take(_ state: MacState, from id: MacID) {
        rests[id]?.end?.cancel()
        rests[id] = Rest(since: passed())
        guard let index = macs.firstIndex(where: { $0.id == id }), macs[index].state != state else { return }
        macs[index].state = state
        onChange?(id)
    }

    private func workOut() {
        var sessions: [ClaudeSession] = [], titles: [String: String] = [:], paneNames: [String: String] = [:]
        for mac in macs {
            for chat in mac.state?.chats ?? [] {
                guard let session = chat.chat(on: mac.id) else { continue }
                sessions.append(session)
                titles[session.id] = chat.title
                paneNames[session.id] = chat.tmuxSession.flatMap { MacChatID.make(mac.id, $0) }
            }
        }
        (self.sessions, self.titles, self.paneNames) = (sessions, titles, paneNames)
    }
}

/// What another Mac is called where its chats show: its short name, and the computer's own for tooltips and VoiceOver. For the
/// screen only.
nonisolated struct MacNames: Equatable, Sendable, DescribedByType {
    let name: String
    let fullName: String
    var icon = MacIcon.display

    var type: String { "MacNames" }
}

/// What the notch shows of other Macs (other Macs spec §9). Titles and the Macs' names are for the screen only.
nonisolated struct OtherMacsPart: Equatable, Sendable, DescribedByType {
    /// Under `MacChatID`s, without the blank ones.
    var sessions: [ClaudeSession] = []
    var titles: [String: String] = [:]
    var names: [MacID: MacNames] = [:]

    var type: String { "OtherMacsPart" }

    static let none = OtherMacsPart()

    func macNames(ofChat id: String) -> MacNames? { MacChatID.split(id).flatMap { names[$0.mac] } }
}

extension OtherMacs {
    var notchPart: OtherMacsPart {
        let shown = sessions.filter { !$0.isBlank }
        guard !shown.isEmpty else { return .none }
        return OtherMacsPart(sessions: shown, titles: titles, names: Dictionary(macs.map { ($0.id, $0.names) }) { first, _ in first })
    }
}
