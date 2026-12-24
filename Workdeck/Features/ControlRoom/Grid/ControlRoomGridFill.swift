import Foundation

/// What goes into the grid's automatic panes (control room part 2b spec §4, §6). Pure: the controller passes what it
/// knows and applies the answer. A pane the user pinned, a protected one (in use: the keyboard's, the picker's), the
/// zoomed one and one whose session runs no chat yet are never replaced, and protected panes are never filled either,
/// empty or ended: the fill runs again when the protection lifts. Only Open and a new chat take a pinned pane, one left
/// empty or ended, when no automatic pane is empty or ended; Open does so before it displaces a chat.
nonisolated enum ControlRoomGridFill {
    /// `grid` with its shown automatic panes filled: empty and ended ones (not protected, not zoomed) take the chats
    /// not in the grid (those that wait on you first, then the newest), then each chat that still waits takes the
    /// idlest automatic pane that is not protected.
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

    /// The pane Open puts a chat in (ruling C49): an automatic one that is empty, then ended; a shown pinned one that is
    /// empty or ended (`freePinned`), before any chat is displaced; then an automatic one whose Mac is away (`away`, its
    /// sessions), which shows a last screen at most; then the idlest automatic one, then the quietest working one. `nil`
    /// when every pane is protected, waits on you, has no chat yet or shows a pinned chat.
    static func paneForOpen(
        in grid: ControlRoomGrid,
        chats: [String: ControlRoomTmuxChat],
        ended: Set<String>,
        away: Set<String> = [],
        protected: Set<Int>
    ) -> Int? {
        let slots = grid.automaticSlots.filter { !protected.contains($0) }
        if let slot = firstFree(slots, of: grid, ended: ended) { return slot }
        if let slot = freePinned(in: grid, ended: ended, protected: protected) { return slot }
        if let slot = slots.first(where: { grid.session(in: $0).map(away.contains) ?? false }) { return slot }
        if let slot = idlest(in: grid, chats: chats, protected: protected, zoomed: nil) { return slot }
        return slots
            .compactMap { slot -> (Int, Date)? in
                guard let chat = chat(in: slot, of: grid, chats),
                      !chat.isBlank, chat.status == .working || chat.status == .compacting else { return nil }
                return (slot, chat.lastActivity)
            }
            .min { $0.1 < $1.1 }?.0
    }

    /// The pane a new chat in Workdeck's tmux takes: an automatic one that is empty, else ended; with none, a shown
    /// pinned one that is empty or ended (`freePinned`). Never one that shows a chat, nor one of `reserved`, kept for a
    /// chat that is starting.
    static func paneForNew(in grid: ControlRoomGrid, ended: Set<String>, reserved: Set<Int> = []) -> Int? {
        firstFree(grid.automaticSlots.filter { !reserved.contains($0) }, of: grid, ended: ended)
            ?? freePinned(in: grid, ended: ended, protected: reserved)
    }

    /// The first of `slots` that is empty, else the first whose chat ended.
    private static func firstFree(_ slots: [Int], of grid: ControlRoomGrid, ended: Set<String>) -> Int? {
        if let slot = slots.first(where: { grid.session(in: $0) == nil }) { return slot }
        return slots.first { grid.session(in: $0).map(ended.contains) ?? false }
    }

    /// When no automatic pane is free for a chat: a shown pinned pane, not protected, that the user left empty or whose
    /// chat ended. It stays pinned with the chat; a pinned pane that shows a chat, or a session with none yet, is kept.
    private static func freePinned(in grid: ControlRoomGrid, ended: Set<String>, protected: Set<Int>) -> Int? {
        firstFree(grid.visibleSlots.filter { grid.isPinned($0) && !protected.contains($0) }, of: grid, ended: ended)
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
