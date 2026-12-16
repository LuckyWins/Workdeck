import Foundation

/// What goes into the grid's automatic panes (control room part 2b spec §4, §6). Pure: the controller passes what it
/// knows and applies the answer. A pane the user pinned, a protected one (in use: the keyboard's, the picker's), the
/// zoomed one and one whose session runs no chat yet are never replaced, and protected panes are never filled either,
/// empty or ended: the fill runs again when the protection lifts.
nonisolated enum ControlRoomGridFill {
    /// `grid` with its shown automatic panes filled: empty and ended ones (not protected, not zoomed) take the chats not in the grid (those that
    /// wait on you first, then the newest), then each chat that still waits takes the idlest automatic pane that is not
    /// protected.
    static func filled(
        _ grid: ControlRoomGrid,
        chats: [String: ControlRoomTmuxChat],
        ended: Set<String>,
        protected: Set<Int>,
        zoomed: Int?
    ) -> ControlRoomGrid {
        var result = grid
        let shown = Set(grid.slots.compactMap { $0 })
        var candidates = chats.values.filter { !shown.contains($0.sessionName) }.sorted(by: isBefore)

        for slot in grid.automaticSlots where slot != zoomed && !protected.contains(slot) {
            guard !candidates.isEmpty else { break }
            if let name = grid.session(in: slot), !ended.contains(name) { continue }
            result.place(candidates.removeFirst().sessionName, in: slot)
        }

        for candidate in candidates where candidate.status == .waiting {
            guard let slot = idlest(in: result, chats: chats, protected: protected, zoomed: zoomed) else { break }
            result.place(candidate.sessionName, in: slot)
        }
        return result
    }

    /// The pane Open puts a chat in: an empty one, an ended one, the idlest one, the quietest working one; `nil` when
    /// every automatic pane is protected, waits on you, has no chat yet or is pinned.
    static func paneForOpen(
        in grid: ControlRoomGrid,
        chats: [String: ControlRoomTmuxChat],
        ended: Set<String>,
        protected: Set<Int>
    ) -> Int? {
        let slots = grid.automaticSlots.filter { !protected.contains($0) }
        if let slot = slots.first(where: { grid.session(in: $0) == nil }) { return slot }
        if let slot = slots.first(where: { grid.session(in: $0).map(ended.contains) ?? false }) { return slot }
        if let slot = idlest(in: grid, chats: chats, protected: protected, zoomed: nil) { return slot }
        return slots
            .compactMap { slot -> (Int, Date)? in
                guard let chat = chat(in: slot, of: grid, chats),
                      !chat.isBlank, chat.status == .working || chat.status == .compacting else { return nil }
                return (slot, chat.lastActivity)
            }
            .min { $0.1 < $1.1 }?.0
    }

    /// The pane a new chat in Workdeck's tmux takes: an empty one, else an ended one; never one that shows a chat.
    static func paneForNew(in grid: ControlRoomGrid, ended: Set<String>) -> Int? {
        let slots = grid.automaticSlots
        if let slot = slots.first(where: { grid.session(in: $0) == nil }) { return slot }
        return slots.first { grid.session(in: $0).map(ended.contains) ?? false }
    }

    private static func isBefore(_ a: ControlRoomTmuxChat, _ b: ControlRoomTmuxChat) -> Bool {
        let aWaits = a.status == .waiting, bWaits = b.status == .waiting
        if aWaits != bWaits { return aWaits }
        if a.lastActivity != b.lastActivity { return a.lastActivity > b.lastActivity }
        return a.sessionName < b.sessionName
    }

    private static func chat(in slot: Int, of grid: ControlRoomGrid, _ chats: [String: ControlRoomTmuxChat]) -> ControlRoomTmuxChat? {
        grid.session(in: slot).flatMap { chats[$0] }
    }

    /// The shown automatic pane whose chat is idle, not blank, not protected or zoomed, active longest ago.
    private static func idlest(
        in grid: ControlRoomGrid,
        chats: [String: ControlRoomTmuxChat],
        protected: Set<Int>,
        zoomed: Int?
    ) -> Int? {
        grid.automaticSlots
            .compactMap { slot -> (Int, Date)? in
                guard !protected.contains(slot), slot != zoomed, let chat = chat(in: slot, of: grid, chats),
                      chat.status == .idle, !chat.isBlank else { return nil }
                return (slot, chat.lastActivity)
            }
            .min { $0.1 < $1.1 }?.0
    }
}
