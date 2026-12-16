import Foundation

/// Keeps the grid in `UserDefaults`: the layout and six tmux session names (a session name, never a chat's text).
@MainActor final class ControlRoomGridStore {
    private enum Keys {
        static let layout = "controlRoom.grid.layout"
        static let slots = "controlRoom.grid.slots"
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
        return ControlRoomGrid(layout: layout, slots: stored.map { $0.isEmpty ? nil : $0 })
    }

    func save(_ grid: ControlRoomGrid) {
        defaults.set(grid.layout.rawValue, forKey: Keys.layout)
        defaults.set(grid.slots.map { $0 ?? "" }, forKey: Keys.slots)
    }
}
