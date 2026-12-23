import Foundation
import Observation

/// The chats of the added Macs, in memory only (other Macs spec §4, §6). A Mac's are there while its link is: they go with it, and
/// come back whole with the next one.
@Observable
final class OtherMacs {
    struct Seen: Identifiable, Equatable {
        let id: MacID
        /// As `SeenMac` has it.
        var name: String
        var status: MacStatus
        /// `nil` without a link, and until its first one has come.
        var state: MacState?
    }

    private(set) var macs: [Seen] = []
    /// What is shown of a Mac changed, or it is gone.
    @ObservationIgnored var onChange: ((MacID) -> Void)?

    /// Of connected Macs, under `MacChatID`s.
    var sessions: [ClaudeSession] {
        macs.flatMap { mac in mac.state?.chats.compactMap { $0.chat(on: mac.id) } ?? [] }
    }

    /// By chat ID. For the screen only, as every title.
    var titles: [String: String] { byChat { $1.title } }

    /// The pane name of each chat in Workdeck's tmux there, by chat ID.
    var paneNames: [String: String] { byChat { mac, chat in chat.tmuxSession.flatMap { MacChatID.make(mac, $0) } } }

    func name(of mac: MacID) -> String? { macs.first { $0.id == mac }?.name }

    /// The Macs as they are now, in their order.
    func update(_ seen: [SeenMac]) {
        let old = Dictionary(macs.map { ($0.id, $0) }) { first, _ in first }
        let new = seen.map { mac in
            let before = old[mac.id]
            var state: MacState?
            // The same link still, by when it began.
            if case .connected = mac.status, before?.status == mac.status { state = before?.state }
            return Seen(id: mac.id, name: mac.name, status: mac.status, state: state)
        }
        guard new != macs else { return }
        macs = new
        let gone = Set(old.keys).subtracting(new.map(\.id))
        for id in new.filter({ old[$0.id] != $0 }).map(\.id) + gone { onChange?(id) }
    }

    /// One that comes when the link is over is nothing.
    func receive(_ state: MacState, from id: MacID) {
        guard let index = macs.firstIndex(where: { $0.id == id }), case .connected = macs[index].status, macs[index].state != state else { return }
        macs[index].state = state
        onChange?(id)
    }

    private func byChat(_ value: (MacID, MacChat) -> String?) -> [String: String] {
        var values: [String: String] = [:]
        for mac in macs {
            for chat in mac.state?.chats ?? [] {
                if let id = MacChatID.make(mac.id, chat.session) { values[id] = value(mac.id, chat) }
            }
        }
        return values
    }
}

/// What the notch shows of other Macs (other Macs spec §9). Titles and the Macs' names are for the screen only.
nonisolated struct OtherMacsPart: Equatable, Sendable, DescribedByType {
    /// Under `MacChatID`s, without the blank ones.
    var sessions: [ClaudeSession] = []
    var titles: [String: String] = [:]
    var names: [MacID: String] = [:]

    var type: String { "OtherMacsPart" }

    static let none = OtherMacsPart()

    func macName(ofChat id: String) -> String? { MacChatID.split(id).flatMap { names[$0.mac] } }
}

extension OtherMacs {
    var notchPart: OtherMacsPart {
        let shown = sessions.filter { !$0.isBlank }
        guard !shown.isEmpty else { return .none }
        return OtherMacsPart(sessions: shown, titles: titles, names: Dictionary(macs.map { ($0.id, $0.name) }) { first, _ in first })
    }
}
