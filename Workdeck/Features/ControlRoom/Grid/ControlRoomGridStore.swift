import Foundation

/// Keeps the grid in `UserDefaults`: the layout and six tmux session names (a session name, never a chat's text).
@MainActor final class ControlRoomGridStore {
    private enum Keys {
        static let layout = "controlRoom.grid.layout"
        static let slots = "controlRoom.grid.slots"
        static let pinned = "controlRoom.grid.pinned"
        static let chatPanelHidden = "controlRoom.chatPanelHidden"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// A missing or unreadable value (unknown layout, a slots array of the wrong length) gives the default grid.
    func load() -> ControlRoomGrid {
        guard let raw = defaults.string(forKey: Keys.layout),
              let layout = ControlRoomGridLayout(rawValue: raw),
              let stored = defaults.stringArray(forKey: Keys.slots),
              stored.count == ControlRoomGrid.slotLimit
        else { return ControlRoomGrid() }
        let slots = stored.map { $0.isEmpty ? nil : $0 }
        // A grid saved before pins existed has every stored chat pinned.
        let pinned: Set<Int>
        if defaults.object(forKey: Keys.pinned) == nil {
            pinned = Set(slots.indices.filter { slots[$0] != nil })
        } else {
            pinned = Set(defaults.array(forKey: Keys.pinned) as? [Int] ?? [])
        }
        return ControlRoomGrid(layout: layout, slots: slots, pinned: pinned)
    }

    func loadChatPanelHidden() -> Bool {
        defaults.bool(forKey: Keys.chatPanelHidden)
    }

    func saveChatPanelHidden(_ hidden: Bool) {
        defaults.set(hidden, forKey: Keys.chatPanelHidden)
    }

    func save(_ grid: ControlRoomGrid) {
        defaults.set(grid.layout.rawValue, forKey: Keys.layout)
        // Only pinned panes are kept; automatic ones are filled again on the next launch.
        defaults.set(grid.slots.enumerated().map { grid.isPinned($0.offset) ? $0.element ?? "" : "" }, forKey: Keys.slots)
        defaults.set(grid.pinned.sorted(), forKey: Keys.pinned)
    }
}
