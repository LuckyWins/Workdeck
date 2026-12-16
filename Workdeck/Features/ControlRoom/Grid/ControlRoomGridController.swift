import Foundation
import Observation

/// The state the terminal grid's window, panes and picker share (control room terminals spec §4, §7, §7a, §8): the
/// grid, which pane has the keyboard, the zoom, the picker, and the rules for placing a chat. App-level like
/// `ControlRoomController`; it holds session names only, never a chat's text.
@MainActor @Observable
final class ControlRoomGridController {
    private(set) var grid: ControlRoomGrid {
        didSet { forgetPanesOffScreen() }
    }
    /// Sessions whose pane's client ended (detached, tmux gone, its session ended) or did not start, since the pane
    /// last attached; told by the panes. A pane that leaves the screen, or the window's closing, forgets it.
    private(set) var endedClients: Set<String> = []
    /// How many times each session's pane attached again this opening: a new number gives the pane a new terminal,
    /// which attaches.
    private(set) var attaches: [String: Int] = [:]
    /// The pane that is first responder; set by the panes.
    var keyboardSlot: Int?
    /// A pane to make first responder; the pane clears it with `focusHandled()`.
    private(set) var focusRequest: Int?
    private(set) var zoomedSlot: Int?
    /// The pane whose picker shows.
    var pickerSlot: Int?
    /// A chat the picker opens on, when `show` found no free pane for it.
    private(set) var pickerPreselect: String?
    /// Counts the picker's openings: each one is a new picker (its field, search and selection), even when it closes
    /// and opens again before the window is drawn.
    private(set) var pickerOpenings = 0
    /// The pane that had the keyboard when the picker opened: the picker's field takes the keyboard while it shows, and
    /// gives it back when it is done (spec §8: placing a chat never moves the keyboard).
    @ObservationIgnored private var keyboardBeforePicker: Int?
    /// The picker's field while it holds the keyboard: let go when the picker closes, and handed back to whoever had it
    /// before (the list) when no pane did. Set by the field.
    @ObservationIgnored var pickerKeyboard: ControlRoomPickerKeyboard?

    @ObservationIgnored private let controlRoom: ControlRoomController
    @ObservationIgnored private let store: ControlRoomGridStore
    @ObservationIgnored private let bringForward: () -> Void
    /// Gone sessions are pruned once per opening, at the first tmux read.
    @ObservationIgnored private var hasPruned = false
    /// Sessions placed since the window opened: a new chat's agent has not reported yet, so the first tmux read does not
    /// list it, and the prune must not empty its pane. Observed: such a pane attaches at once (`mayAttach`).
    private var placedThisOpening: Set<String> = []

    init(controlRoom: ControlRoomController, store: ControlRoomGridStore, bringForward: @escaping () -> Void) {
        self.controlRoom = controlRoom
        self.store = store
        self.bringForward = bringForward
        grid = store.load()
        // The controller tells each finished tmux refresh; the first one of an opening prunes.
        controlRoom.onTmuxRead = { [weak self] in self?.tmuxWasRead() }
    }

    func windowOpenChanged(_ isOpen: Bool) {
        endedClients = []
        attaches = [:]
        // A placement belongs to its opening: the next one's first pass must not count it (`mayAttach`).
        placedThisOpening = []
        if isOpen {
            grid = store.load()
            hasPruned = false
        } else {
            keyboardSlot = nil
            focusRequest = nil
            zoomedSlot = nil
            closePicker()
        }
    }

    // MARK: Picker

    /// "Show a chat…", the title's ⌄. The picker's field takes the keyboard, so no pane has it while it shows; moving an
    /// open picker to another pane keeps the pane to give it back to.
    func openPicker(for slot: Int) {
        if pickerSlot == nil {
            keyboardBeforePicker = keyboardSlot
            keyboardSlot = nil
            pickerOpenings += 1
        }
        pickerPreselect = nil
        pickerSlot = slot
    }

    /// A pane header's title and ⌄: opens its picker, or, when that is open (its header lifted above the scrim), closes it
    /// as Esc does.
    func togglePicker(for slot: Int) {
        if pickerSlot == slot {
            finishPicker()
        } else {
            openPicker(for: slot)
        }
    }

    func closePicker() {
        pickerSlot = nil
        pickerPreselect = nil
        keyboardBeforePicker = nil
        let keyboard = pickerKeyboard
        pickerKeyboard = nil
        keyboard?.release()
    }

    /// The picker is done (a pick, "Leave pane N empty", Esc, a click outside it, a layout that hides its pane): it
    /// closes, and the pane that had the keyboard before it opened takes it back, unless the zoom now hides that pane
    /// (R20). When no pane had it, the picker's field gives it back to whoever had it (the list).
    func finishPicker() {
        let back = keyboardBeforePicker
        let keyboard = pickerKeyboard
        closePicker()
        if let back {
            if zoomedSlot == nil || zoomedSlot == back {
                focus(back)
            }
        } else {
            keyboard?.giveBack()
        }
    }

    /// Return or a click in the picker (spec §7): its chat goes into the picker's pane (one on screen swaps places), or
    /// "Leave pane N empty" empties it. A chat that left Workdeck's tmux meanwhile is not placed.
    func choose(_ item: ControlRoomPickerItem) {
        guard let slot = pickerSlot else { return }
        switch item {
        case let .chat(name):
            if controlRoom.tmuxChats[name] != nil {
                put(name, in: slot)
            }
        case .leaveEmpty:
            clear(slot)
        }
        finishPicker()
    }

    /// Whether a drop of `items` on `slot` would be placed: exactly one name, a tmux session the window knows, a pane
    /// the layout shows. Text dragged from another app is not.
    func accepts(_ items: [String], in slot: Int) -> Bool {
        guard items.count == 1, let name = items.first else { return false }
        return controlRoom.tmuxChats[name] != nil && grid.visibleSlots.contains(slot)
    }

    /// A list row dropped on a pane (spec §7): placed when `accepts` takes it, swapping with its pane when on screen;
    /// anything else changes nothing. The keyboard follows R20, as a pick does.
    func drop(_ items: [String], in slot: Int) -> Bool {
        guard accepts(items, in: slot), let name = items.first else { return false }
        put(name, in: slot)
        return true
    }

    /// A chat the user put into `slot`, with the picker or a drop (R20). The pane that had the keyboard keeps it, now on
    /// its new chat; otherwise the keyboard stays with its terminal, which a swap may move (`place`). Under the zoom the
    /// zoom stays on `slot`: a terminal it now hides gets no keyboard back (`finishPicker`).
    private func put(_ session: String, in slot: Int) {
        let keyboard = keyboardSlot
        let back = keyboardBeforePicker
        place(session, in: slot)
        if back == slot {
            keyboardBeforePicker = slot
        }
        if zoomedSlot != nil {
            zoomedSlot = slot
        }
        if keyboard == slot {
            // The chat's terminal takes the keyboard from the one that left the pane.
            keyboardSlot = slot
            focus(slot)
        }
    }

    // MARK: Grid

    func setLayout(_ layout: ControlRoomGridLayout) {
        guard layout != grid.layout else { return }
        grid.layout = layout
        zoomedSlot = nil
        if let slot = keyboardSlot, !grid.visibleSlots.contains(slot) { keyboardSlot = nil }
        // No pane is left to take a request for a pane the layout hides.
        if let slot = focusRequest, !grid.visibleSlots.contains(slot) { focusRequest = nil }
        // A picker whose pane the layout hides is done, as with Esc.
        if let slot = pickerSlot, !grid.visibleSlots.contains(slot) { finishPicker() }
        save()
    }

    func place(_ session: String, in slot: Int) {
        let before = grid
        let from = grid.slot(of: session)
        grid.place(session, in: slot)
        // A hand placement (pick, drop, Open) pins its pane; a swap leaves the other pane's pin as it was.
        if !session.isEmpty { grid.setPinned(true, slot) }
        placedThisOpening.insert(session)
        guard grid != before else { return }
        // A pane's terminal moves with its session, and the keyboard with the terminal: a swap of two panes on screen
        // moves the blue border along, and the pane an open picker gives the keyboard back to.
        if let from {
            keyboardSlot = Self.carried(keyboardSlot, from: from, to: slot)
            keyboardBeforePicker = Self.carried(keyboardBeforePicker, from: from, to: slot)
        }
        save()
    }

    /// Where a pane is after the panes `from` and `to` swapped their sessions.
    private static func carried(_ pane: Int?, from: Int, to: Int) -> Int? {
        switch pane {
        case from?: to
        case to?: from
        default: pane
        }
    }

    func clear(_ slot: Int) {
        grid.clear(slot)
        if zoomedSlot == slot { zoomedSlot = nil }
        save()
    }

    /// Gives `slot` the keyboard. An open picker closes: it has the keyboard, which goes to the pane instead.
    func focus(_ slot: Int) {
        guard grid.visibleSlots.contains(slot) else { return }
        closePicker()
        // A zoomed grid shows one pane: the zoom follows the focus.
        if zoomedSlot != nil { zoomedSlot = slot }
        focusRequest = slot
    }

    func focusHandled() {
        focusRequest = nil
    }

    // MARK: Clients

    /// A pane's client ended (detached, tmux gone, its session ended) or did not start: the pane shows "Detached" or
    /// "ended" and gives up the keyboard's blue; nothing typed there reaches a chat.
    func clientEnded(_ session: String) {
        endedClients.insert(session)
        if let slot = grid.slot(of: session), keyboardSlot == slot {
            keyboardSlot = nil
        }
    }

    /// A new terminal for `session`'s pane, which attaches, with the keyboard: a click on "Detached", or Open and the
    /// notch on a detached pane (R25).
    func attachAgain(_ session: String) {
        guard let slot = grid.slot(of: session) else { return }
        endedClients.remove(session)
        attaches[session, default: 0] += 1
        focus(slot)
    }

    /// The pane's chat ended (spec §5, R17): its client ended, and tmux, read this opening, runs no chat in its
    /// session. Before tmux was read nothing is known to be gone.
    func isEnded(_ session: String) -> Bool {
        endedClients.contains(session) && controlRoom.hasReadTmux && controlRoom.tmuxChats[session] == nil
    }

    /// The pane's client left while its session may still run: "Detached — click to attach again".
    func isDetached(_ session: String) -> Bool {
        endedClients.contains(session) && !isEnded(session)
    }

    /// Zooms the pane with the keyboard (or the first), or leaves the zoom.
    func toggleZoom() {
        if zoomedSlot != nil {
            zoomedSlot = nil
        } else {
            zoomedSlot = keyboardPane.flatMap { grid.visibleSlots.contains($0) ? $0 : nil } ?? 0
        }
    }

    /// The pane the window's keys act on: the one with the keyboard, or, while the picker has it, the picker's.
    private var keyboardPane: Int? {
        keyboardSlot ?? pickerSlot
    }

    /// A pane's ⤢: zooms that pane, or leaves the zoom. The pane also takes the keyboard, so typing never goes to a
    /// pane the zoom hides.
    func toggleZoom(of slot: Int) {
        guard grid.visibleSlots.contains(slot) else { return }
        focus(slot)
        zoomedSlot = zoomedSlot == nil ? slot : nil
    }

    // MARK: Needs you

    /// ⌥N (spec §8): the next pane after the keyboard's (or the open picker's) that waits for you, wrapping. With none
    /// on screen but a chat off screen waiting, the keyboard's pane's picker opens to pick it.
    func nextNeedingYou() {
        let count = grid.layout.slotCount
        let start = keyboardPane ?? -1
        // The last offset wraps to where the walk started: the keyboard's own pane, which keeps the focus when it is the
        // only one waiting, or the last slot when no pane has the keyboard.
        for offset in 1...count {
            let slot = ((start + offset) % count + count) % count
            guard let name = grid.session(in: slot), controlRoom.tmuxChats[name]?.status == .waiting else { continue }
            focus(slot)
            return
        }
        if counts.waitingOffScreen > 0 {
            openPicker(for: keyboardPane ?? 0)
        }
    }

    /// The chats on screen, those in tmux, and those off screen that wait for you.
    var counts: (onScreen: Int, total: Int, waitingOffScreen: Int) {
        let chats = controlRoom.tmuxChats
        let onScreen = Set(grid.onScreen)
        let waiting = chats.values.filter { $0.status == .waiting && !onScreen.contains($0.sessionName) }
        return (onScreen.filter { chats[$0] != nil }.count, chats.count, waiting.count)
    }

    /// Whether a pane may run a tmux client for `session` (spec §7, §10). A slot restored at the opening may hold a
    /// session that is gone: it starts none before the opening's first tmux read, which empties its slot then. A
    /// session tmux runs a chat in, or one placed during this opening (a new chat whose agent has not reported yet),
    /// starts at once.
    func mayAttach(_ session: String) -> Bool {
        controlRoom.hasReadTmux || controlRoom.tmuxChats[session] != nil || placedThisOpening.contains(session)
    }

    // MARK: Opening a chat (spec §7a)

    /// A chat opened from elsewhere in the app while the window is open: focused when on screen (a detached pane
    /// attaches again first, R25), else put in the first empty pane, else in the first pane whose chat ended (R25),
    /// else (the grid full) offered in the picker of the keyboard's pane. A new chat with a full grid is only listed in
    /// the sidebar. `false` while the window is closed; `bringForward` runs on every `true` but the listed-only one.
    func show(session: String, isNew: Bool) -> Bool {
        guard controlRoom.isOpen else { return false }
        if let slot = grid.slot(of: session) {
            if isDetached(session) {
                attachAgain(session)
            } else {
                focus(slot)
            }
        } else if let slot = grid.firstEmptySlot ?? firstEndedSlot {
            place(session, in: slot)
            focus(slot)
        } else if isNew {
            return true
        } else {
            openPicker(for: keyboardPane ?? 0)
            pickerPreselect = session
        }
        bringForward()
        return true
    }

    // MARK: Private

    /// The first pane on screen whose chat ended (R25).
    private var firstEndedSlot: Int? {
        grid.visibleSlots.first { grid.session(in: $0).map(isEnded) ?? false }
    }

    /// A pane that leaves the screen takes its terminal along: shown again, it starts afresh.
    private func forgetPanesOffScreen() {
        let shown = Set(grid.onScreen)
        if !endedClients.isSubset(of: shown) {
            endedClients.formIntersection(shown)
        }
        if attaches.keys.contains(where: { !shown.contains($0) }) {
            attaches = attaches.filter { shown.contains($0.key) }
        }
    }

    private func tmuxWasRead() {
        guard controlRoom.isOpen, controlRoom.hasReadTmux, !hasPruned else { return }
        hasPruned = true
        let before = grid
        grid.keepOnly(Set(controlRoom.tmuxChats.keys).union(placedThisOpening))
        if grid != before { save() }
    }

    private func save() {
        store.save(grid)
    }
}
