import Foundation
import Observation

/// The state the terminal grid's window, panes and picker share (control room terminals spec §4, §7, §7a, §8): the
/// grid, which pane has the keyboard, the zoom, the picker, and the rules for placing a chat. App-level like
/// `ControlRoomController`; it holds session names only, never a chat's text.
@MainActor @Observable
final class ControlRoomGridController {
    private(set) var grid: ControlRoomGrid
    /// The pane that is first responder; set by the panes.
    var keyboardSlot: Int?
    /// A pane to make first responder; the pane clears it with `focusHandled()`.
    private(set) var focusRequest: Int?
    private(set) var zoomedSlot: Int?
    /// The pane whose picker shows.
    var pickerSlot: Int?
    /// A chat the picker opens on, when `show` found no free pane for it.
    private(set) var pickerPreselect: String?

    @ObservationIgnored private let controlRoom: ControlRoomController
    @ObservationIgnored private let store: ControlRoomGridStore
    @ObservationIgnored private let bringForward: () -> Void
    /// Gone sessions are pruned once per opening, at the first tmux read.
    @ObservationIgnored private var hasPruned = false

    init(controlRoom: ControlRoomController, store: ControlRoomGridStore, bringForward: @escaping () -> Void) {
        self.controlRoom = controlRoom
        self.store = store
        self.bringForward = bringForward
        grid = store.load()
        // The controller tells each finished tmux refresh; the first one of an opening prunes.
        controlRoom.onTmuxRead = { [weak self] in self?.tmuxWasRead() }
    }

    func windowOpenChanged(_ isOpen: Bool) {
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

    /// "Show a chat…", the title's ⌄.
    func openPicker(for slot: Int) {
        pickerPreselect = nil
        pickerSlot = slot
    }

    func closePicker() {
        pickerSlot = nil
        pickerPreselect = nil
    }

    // MARK: Grid

    func setLayout(_ layout: ControlRoomGridLayout) {
        guard layout != grid.layout else { return }
        grid.layout = layout
        zoomedSlot = nil
        if let slot = keyboardSlot, !grid.visibleSlots.contains(slot) { keyboardSlot = nil }
        if let slot = pickerSlot, !grid.visibleSlots.contains(slot) { closePicker() }
        save()
    }

    func place(_ session: String, in slot: Int) {
        let before = grid
        let from = grid.slot(of: session)
        grid.place(session, in: slot)
        guard grid != before else { return }
        // A pane's terminal moves with its session, and the keyboard with the terminal: a swap of two panes on screen
        // moves the blue border along.
        if let from, let keyboard = keyboardSlot {
            if keyboard == from {
                keyboardSlot = slot
            } else if keyboard == slot {
                keyboardSlot = from
            }
        }
        save()
    }

    func clear(_ slot: Int) {
        grid.clear(slot)
        if zoomedSlot == slot { zoomedSlot = nil }
        save()
    }

    func focus(_ slot: Int) {
        guard grid.visibleSlots.contains(slot) else { return }
        // A zoomed grid shows one pane: the zoom follows the focus.
        if zoomedSlot != nil { zoomedSlot = slot }
        focusRequest = slot
    }

    func focusHandled() {
        focusRequest = nil
    }

    /// Zooms the pane with the keyboard (or the first), or leaves the zoom.
    func toggleZoom() {
        if zoomedSlot != nil {
            zoomedSlot = nil
        } else {
            zoomedSlot = keyboardSlot.flatMap { grid.visibleSlots.contains($0) ? $0 : nil } ?? 0
        }
    }

    /// A pane's ⤢: zooms that pane, or leaves the zoom. The pane also takes the keyboard, so typing never goes to a
    /// pane the zoom hides.
    func toggleZoom(of slot: Int) {
        guard grid.visibleSlots.contains(slot) else { return }
        focus(slot)
        zoomedSlot = zoomedSlot == nil ? slot : nil
    }

    // MARK: Needs you

    /// ⌥N (spec §8): the next pane after the keyboard's that waits for you, wrapping. With none on screen but a chat
    /// off screen waiting, the keyboard's pane's picker opens to pick it.
    func nextNeedingYou() {
        let count = grid.layout.slotCount
        let start = keyboardSlot ?? -1
        // The last offset wraps to where the walk started: the keyboard's own pane, which keeps the focus when it is the
        // only one waiting, or the last slot when no pane has the keyboard.
        for offset in 1...count {
            let slot = ((start + offset) % count + count) % count
            guard let name = grid.session(in: slot), controlRoom.tmuxChats[name]?.status == .waiting else { continue }
            focus(slot)
            return
        }
        if counts.waitingOffScreen > 0 {
            openPicker(for: keyboardSlot ?? 0)
        }
    }

    /// The chats on screen, those in tmux, and those off screen that wait for you.
    var counts: (onScreen: Int, total: Int, waitingOffScreen: Int) {
        let chats = controlRoom.tmuxChats
        let onScreen = Set(grid.onScreen)
        let waiting = chats.values.filter { $0.status == .waiting && !onScreen.contains($0.sessionName) }
        return (onScreen.filter { chats[$0] != nil }.count, chats.count, waiting.count)
    }

    // MARK: Opening a chat (spec §7a)

    /// A chat opened from elsewhere in the app while the window is open: focused when on screen, else put in the first
    /// empty pane, else (the grid full) offered in the picker of the keyboard's pane. A new chat with a full grid is
    /// only listed in the sidebar. `false` while the window is closed; `bringForward` runs on every `true` but the
    /// listed-only one.
    func show(session: String, isNew: Bool) -> Bool {
        guard controlRoom.isOpen else { return false }
        if let slot = grid.slot(of: session) {
            focus(slot)
        } else if let slot = grid.firstEmptySlot {
            place(session, in: slot)
            focus(slot)
        } else if isNew {
            return true
        } else {
            openPicker(for: keyboardSlot ?? 0)
            pickerPreselect = session
        }
        bringForward()
        return true
    }

    // MARK: Private

    private func tmuxWasRead() {
        guard controlRoom.isOpen, controlRoom.hasReadTmux, !hasPruned else { return }
        hasPruned = true
        let before = grid
        grid.keepOnly(Set(controlRoom.tmuxChats.keys))
        if grid != before { save() }
    }

    private func save() {
        store.save(grid)
    }
}
