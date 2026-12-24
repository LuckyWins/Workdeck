import Foundation

/// The list's live chats of one Mac, under its heading (other Macs clarity spec §2). A repository on two Macs stands in both parts.
nonisolated struct ControlRoomListPart: Identifiable, Equatable, Sendable {
    /// `nil` for this Mac.
    let mac: MacID?
    var groups: [ControlRoomGroup]

    var id: String { mac?.text ?? "" }

    /// In the list's order.
    var chats: [ControlRoomChat] { groups.flatMap(\.chats) }

    /// One part without a heading while no Mac is added; else this Mac's and one for each of `macs`, in their order, empty ones too.
    static func parts(live: [ControlRoomChat], macs: [MacID]) -> [ControlRoomListPart] {
        let rows = Dictionary(grouping: live) { MacChatID.split($0.id)?.mac }
        return ([nil] + macs).map { mac in
            ControlRoomListPart(mac: mac, groups: ControlRoomGroup.groups(ControlRoomChat.grouped(rows[mac] ?? []), on: mac))
        }
    }
}
