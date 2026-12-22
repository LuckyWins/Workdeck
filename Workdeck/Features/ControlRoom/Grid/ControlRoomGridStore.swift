import Foundation

/// Keeps the grid in `UserDefaults`: the layout and six tmux session names (a session name, never a chat's text), the
/// pinned slots, and among them the ones the user left empty; the chat panel's state and width; and whether first run's
/// card has been seen.
@MainActor final class ControlRoomGridStore {
    private enum Keys {
        static let layout = "controlRoom.grid.layout"
        static let slots = "controlRoom.grid.slots"
        static let pinned = "controlRoom.grid.pinned"
        static let keptEmpty = "controlRoom.grid.keptEmpty"
        static let chatPanelHidden = "controlRoom.chatPanelHidden"
        static let chatPanelWidth = "controlRoom.chatPanelWidth"
        static let welcomeShown = "controlRoom.welcomeShown"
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
        // A grid saved before pins existed has every stored chat pinned (after the grid dropped repeated names).
        guard defaults.object(forKey: Keys.pinned) != nil else {
            let grid = ControlRoomGrid(layout: layout, slots: slots)
            return ControlRoomGrid(layout: layout, slots: grid.slots, pinned: Set(grid.slots.indices.filter { grid.slots[$0] != nil }))
        }
        // A pinned slot stored empty stays pinned only when the user left it empty (`keptEmpty`). Before that key, a
        // pinned slot could be stored empty after its chat moved out of it, and such a grid kept every new chat out of
        // its panes: those slots load automatic.
        let keptEmpty = Set(defaults.array(forKey: Keys.keptEmpty) as? [Int] ?? [])
        let pinned = Set(defaults.array(forKey: Keys.pinned) as? [Int] ?? []).filter { slot in
            slots.indices.contains(slot) && (slots[slot] != nil || keptEmpty.contains(slot))
        }
        return ControlRoomGrid(layout: layout, slots: slots, pinned: pinned)
    }

    func loadChatPanelHidden() -> Bool {
        defaults.bool(forKey: Keys.chatPanelHidden)
    }

    func saveChatPanelHidden(_ hidden: Bool) {
        defaults.set(hidden, forKey: Keys.chatPanelHidden)
    }

    /// The chat panel's width in points, 368–640; a missing or unreadable value is 368.
    func loadChatPanelWidth() -> CGFloat {
        guard let stored = defaults.object(forKey: Keys.chatPanelWidth) as? Double else {
            return ControlRoomChatPanelWidth.minimum
        }
        return ControlRoomChatPanelWidth.clamped(CGFloat(stored))
    }

    func saveChatPanelWidth(_ width: CGFloat) {
        defaults.set(Double(ControlRoomChatPanelWidth.clamped(width)), forKey: Keys.chatPanelWidth)
    }

    /// First run's card was seen (dialogs spec §6): never again.
    func loadWelcomeShown() -> Bool {
        defaults.bool(forKey: Keys.welcomeShown)
    }

    func saveWelcomeShown() {
        defaults.set(true, forKey: Keys.welcomeShown)
    }

    func save(_ grid: ControlRoomGrid) {
        defaults.set(grid.layout.rawValue, forKey: Keys.layout)
        // Only pinned panes are kept; automatic ones are filled again on the next launch.
        defaults.set(grid.slots.enumerated().map { grid.isPinned($0.offset) ? $0.element ?? "" : "" }, forKey: Keys.slots)
        defaults.set(grid.pinned.sorted(), forKey: Keys.pinned)
        defaults.set(grid.pinned.filter { grid.session(in: $0) == nil }.sorted(), forKey: Keys.keptEmpty)
    }
}
