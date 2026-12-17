import Foundation

/// How Control Room's panes are arranged (control room part 2 spec §4).
nonisolated enum ControlRoomGridLayout: String, CaseIterable, Sendable {
    case twoByOne = "2x1"
    case oneAndTwo = "1+2"
    case twoByTwo = "2x2"
    case threeByTwo = "3x2"

    var slotCount: Int {
        switch self {
        case .twoByOne: 2
        case .oneAndTwo: 3
        case .twoByTwo: 4
        case .threeByTwo: 6
        }
    }

    var label: String {
        switch self {
        case .twoByOne: "2×1"
        case .oneAndTwo: "1 + 2"
        case .twoByTwo: "2×2"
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
    /// Slots the user placed a chat in by hand; the others are filled automatically. A pinned slot without a session is
    /// one the user left empty ("Leave pane N empty", the pin of an empty pane): nothing else leaves a pinned slot empty.
    private(set) var pinned: Set<Int>

    /// Pads with empty slots or cuts to six; a name that is empty leaves that slot empty, and one that repeats an earlier
    /// one leaves it empty and unpinned.
    init(layout: ControlRoomGridLayout = .twoByTwo, slots: [String?]? = nil, pinned: Set<Int> = []) {
        self.layout = layout
        var kept = pinned.filter { (0..<Self.slotLimit).contains($0) }
        var seen = Set<String>()
        let given = (slots ?? []).prefix(Self.slotLimit).enumerated().map { slot, name -> String? in
            guard let name, !name.isEmpty else { return nil }
            guard seen.insert(name).inserted else {
                kept.remove(slot)
                return nil
            }
            return name
        }
        self.pinned = kept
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

    /// Puts `session` in `slot`. A chat already in the grid, on screen or remembered, swaps places with whatever
    /// the slot held; a new one replaces it. A slot the chat leaves empty is unpinned: its pin was the chat's, not a
    /// pane left empty.
    mutating func place(_ session: String, in slot: Int) {
        guard slots.indices.contains(slot), !session.isEmpty else { return }
        if let old = slots.firstIndex(of: session), old != slot {
            slots[old] = slots[slot]
            if slots[old] == nil { pinned.remove(old) }
        }
        slots[slot] = session
    }

    func isPinned(_ slot: Int) -> Bool {
        pinned.contains(slot)
    }

    mutating func setPinned(_ isPinned: Bool, _ slot: Int) {
        guard slots.indices.contains(slot) else { return }
        if isPinned { pinned.insert(slot) } else { pinned.remove(slot) }
    }

    /// The shown slots that are not pinned, in order.
    var automaticSlots: [Int] {
        visibleSlots.filter { !pinned.contains($0) }
    }

    /// Empties every unpinned slot past the layout's count.
    mutating func forgetHiddenAutomatic() {
        for slot in slots.indices where slot >= layout.slotCount && !pinned.contains(slot) {
            slots[slot] = nil
        }
    }

    mutating func clear(_ slot: Int) {
        guard slots.indices.contains(slot) else { return }
        slots[slot] = nil
    }

    /// Empties every slot, remembered ones too, whose session is not in `alive`, and unpins the slots it empties.
    mutating func keepOnly(_ alive: Set<String>) {
        for (slot, name) in slots.enumerated() {
            if let name, !alive.contains(name) { pinned.remove(slot) }
        }
        slots = slots.map { name in name.flatMap { alive.contains($0) ? $0 : nil } }
    }
}
