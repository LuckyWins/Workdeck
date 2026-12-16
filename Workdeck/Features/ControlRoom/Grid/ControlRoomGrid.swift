import Foundation

/// How Control Room's panes are arranged (control room part 2 spec §4).
nonisolated enum ControlRoomGridLayout: String, CaseIterable, Sendable {
    case twoByTwo = "2x2"
    case oneAndTwo = "1+2"
    case threeByTwo = "3x2"

    var slotCount: Int {
        switch self {
        case .twoByTwo: 4
        case .oneAndTwo: 3
        case .threeByTwo: 6
        }
    }

    var label: String {
        switch self {
        case .twoByTwo: "2×2"
        case .oneAndTwo: "1 + 2"
        case .threeByTwo: "3×2"
        }
    }
}

/// The panes' chats by tmux session name. Six slots always exist; those past the layout's count are not shown but
/// remembered, so going back to a larger layout finds the chats where they were.
nonisolated struct ControlRoomGrid: Equatable, Sendable {
    static let slotLimit = 6

    var layout: ControlRoomGridLayout = .twoByTwo
    private(set) var slots: [String?]

    /// Pads with empty slots or cuts to six; a name that is empty, or repeats an earlier one, leaves that slot itself empty.
    init(layout: ControlRoomGridLayout = .twoByTwo, slots: [String?]? = nil) {
        self.layout = layout
        var seen = Set<String>()
        let given = (slots ?? []).prefix(Self.slotLimit).map { name -> String? in
            guard let name, !name.isEmpty, seen.insert(name).inserted else { return nil }
            return name
        }
        self.slots = given + Array(repeating: nil, count: Self.slotLimit - given.count)
    }

    var visibleSlots: Range<Int> { 0..<layout.slotCount }

    func session(in slot: Int) -> String? {
        slots.indices.contains(slot) ? slots[slot] : nil
    }

    func slot(of session: String) -> Int? {
        visibleSlots.first { slots[$0] == session }
    }

    var onScreen: [String] {
        visibleSlots.compactMap { slots[$0] }
    }

    var firstEmptySlot: Int? {
        visibleSlots.first { slots[$0] == nil }
    }

    /// Puts `session` in `slot`. A chat already in the grid, on screen or remembered, swaps places with whatever
    /// the slot held; a new one replaces it.
    mutating func place(_ session: String, in slot: Int) {
        guard slots.indices.contains(slot), !session.isEmpty else { return }
        if let old = slots.firstIndex(of: session) {
            slots[old] = slots[slot]
        }
        slots[slot] = session
    }

    mutating func clear(_ slot: Int) {
        guard slots.indices.contains(slot) else { return }
        slots[slot] = nil
    }

    /// Empties every slot, remembered ones too, whose session is not in `alive`.
    mutating func keepOnly(_ alive: Set<String>) {
        slots = slots.map { name in name.flatMap { alive.contains($0) ? $0 : nil } }
    }
}
