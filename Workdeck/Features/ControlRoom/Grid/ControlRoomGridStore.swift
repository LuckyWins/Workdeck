import Foundation

/// Keeps the grid in `UserDefaults`: the layout and six tmux session names (a session name, never a chat's text; another
/// Mac's with that Mac's ID, never its name), the pinned slots, and among them the ones the user left empty; each
/// layout's sizes and the user's own grids, in numbers; the chat panel's state and width; whether first run's card has
/// been seen; and what the setup line was hidden for, by its kind.
@MainActor final class ControlRoomGridStore {
    private enum Keys {
        static let layout = "controlRoom.grid.layout"
        static let slots = "controlRoom.grid.slots"
        static let pinned = "controlRoom.grid.pinned"
        static let keptEmpty = "controlRoom.grid.keptEmpty"
        static let sizes = "controlRoom.grid.sizes"
        static let own = "controlRoom.grid.own"
        static let ownID = "id"
        static let chatPanelHidden = "controlRoom.chatPanelHidden"
        static let foldedMacs = "controlRoom.list.folded"
        static let chatPanelWidth = "controlRoom.chatPanelWidth"
        static let welcomeShown = "controlRoom.welcomeShown"
        static let setupHidden = "controlRoom.setup.hidden"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Each missing or unreadable value costs only itself: a layout that is not there (any more) loads as 2×2 with the
    /// chats in their slots, slots that cannot be read (or are not six) as empty ones.
    func load() -> ControlRoomGrid {
        let id = defaults.string(forKey: Keys.layout)
        let layout = sized((ControlRoomGridLayout.fixed + loadOwnGrids()).first { $0.id == id } ?? .twoByTwo)
        let stored = defaults.stringArray(forKey: Keys.slots).flatMap { $0.count == ControlRoomGrid.slotLimit ? $0 : nil }
        let slots = (stored ?? Array(repeating: "", count: ControlRoomGrid.slotLimit)).map { $0.isEmpty ? nil : $0 }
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

    /// `layout` with the sizes kept for it; those of another form (its axis or its counts), or damaged, are none.
    func sized(_ layout: ControlRoomGridLayout) -> ControlRoomGridLayout {
        guard let shape = ControlRoomGridShape(stored: defaults.dictionary(forKey: Keys.sizes)?[layout.id]),
              shape.hasForm(of: layout.shape)
        else { return layout }
        var sized = layout
        sized.shape = shape
        return sized
    }

    func saveSizes(of layout: ControlRoomGridLayout) {
        setSizes(layout.shape.stored, of: layout.id)
    }

    func forgetSizes(of id: String) {
        setSizes(nil, of: id)
    }

    /// The other layouts' entries stay as they are stored.
    private func setSizes(_ sizes: [String: Any]?, of id: String) {
        var all = defaults.dictionary(forKey: Keys.sizes) ?? [:]
        all[id] = sizes
        defaults.set(all, forKey: Keys.sizes)
    }

    /// The user's own grids as they were saved, in the order they were made; a damaged one, one without an identifier of
    /// its own and those past the limit are left out.
    func loadOwnGrids() -> [ControlRoomGridLayout] {
        var grids: [ControlRoomGridLayout] = []
        for case let entry as [String: Any] in defaults.array(forKey: Keys.own) ?? [] {
            guard grids.count < ControlRoomGridController.ownGridLimit, let id = entry[Keys.ownID] as? String,
                  let shape = ControlRoomGridShape(stored: entry)
            else { continue }
            let grid = ControlRoomGridLayout(id: id, shape: shape)
            if grid.isOwn, !grids.contains(where: { $0.id == id }) { grids.append(grid) }
        }
        return grids
    }

    func saveOwnGrids(_ grids: [ControlRoomGridLayout]) {
        defaults.set(grids.map { grid in
            var entry = grid.shape.stored
            entry[Keys.ownID] = grid.id
            return entry
        }, forKey: Keys.own)
    }

    func loadChatPanelHidden() -> Bool {
        defaults.bool(forKey: Keys.chatPanelHidden)
    }

    func saveChatPanelHidden(_ hidden: Bool) {
        defaults.set(hidden, forKey: Keys.chatPanelHidden)
    }

    /// The Macs folded in the list, by the IDs of their parts (`ControlRoomListPart.id`), never a name.
    func loadFoldedMacs() -> Set<String> {
        Set(defaults.stringArray(forKey: Keys.foldedMacs) ?? [])
    }

    func saveFoldedMacs(_ macs: Set<String>) {
        defaults.set(macs.sorted(), forKey: Keys.foldedMacs)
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

    /// What was missing as the setup line was hidden (`SetupItem.name`, no account's name).
    func loadSetupHidden() -> Set<String> {
        Set(defaults.stringArray(forKey: Keys.setupHidden) ?? [])
    }

    func saveSetupHidden(_ names: Set<String>) {
        defaults.set(names.sorted(), forKey: Keys.setupHidden)
    }

    /// The layout's identifier, not its sizes: a drag under way is not over yet (`saveSizes`).
    func save(_ grid: ControlRoomGrid) {
        defaults.set(grid.layout.id, forKey: Keys.layout)
        // Automatic panes too: a chat that still runs is back in its place, under the number it had.
        defaults.set(grid.slots.map { $0 ?? "" }, forKey: Keys.slots)
        defaults.set(grid.pinned.sorted(), forKey: Keys.pinned)
        defaults.set(grid.pinned.filter { grid.session(in: $0) == nil }.sorted(), forKey: Keys.keptEmpty)
    }
}
