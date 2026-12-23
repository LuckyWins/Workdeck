import AppKit
import Observation

/// When the collapsed list shows the row of the item under the pointer (the user, 2026-12-23): after a short rest on it, at
/// once when another item's row shows, and until the pointer has left both the item and the row. The list moves all the time
/// while chats work: only the pointer's own way (`moved`) changes which row shows.
nonisolated struct ControlRoomRailHover: Equatable, Sendable {
    static let rest: Duration = .milliseconds(150)
    /// For the way from the item to the row's far end, or back.
    static let grace: Duration = .milliseconds(100)

    /// Whose row shows.
    private(set) var shown: ControlRoomPick?
    /// The row a drag began on: the view the drag comes from stays, unseen, until the pointer is over an item again.
    private(set) var dragged: ControlRoomPick?
    /// How long after the last change `timeCame` is due; `nil`: nothing is waited for.
    private(set) var due: Duration?
    /// The one under the pointer, the row aside.
    private(set) var item: ControlRoomPick?
    /// The item went from under a still pointer, and nothing is there now: `timeCame` is due only once the pointer moved.
    private(set) var isSlidAway = false
    private var isOverRow = false
    /// The row's menu is open: the pointer is in that.
    private var isHeld = false

    /// `moved`: the pointer came to the item, not the item to the pointer.
    mutating func entered(_ item: ControlRoomPick, moved: Bool = true) {
        self.item = item
        isSlidAway = false
        if moved { dragged = nil }
        guard dragged == nil else { return }
        if shown == nil {
            due = Self.rest
        } else if moved {
            settle()
        } else {
            due = nil
        }
    }

    /// The pointer moves on an item that may have come under it by itself.
    mutating func moved(over item: ControlRoomPick) {
        if self.item != item || dragged != nil || shown != nil && shown != item { entered(item) }
    }

    mutating func left(_ item: ControlRoomPick, moved: Bool = true) {
        guard self.item == item else { return }
        self.item = nil
        guard shown != nil else { return due = nil }
        settle()
        isSlidAway = !moved && due != nil
    }

    /// `row`: another one may still fade.
    mutating func enteredRow(_ row: ControlRoomPick) {
        guard shown == row else { return }
        (isOverRow, isSlidAway) = (true, false)
        due = nil
    }

    mutating func leftRow(_ row: ControlRoomPick) {
        guard shown == row else { return }
        isOverRow = false
        settle()
    }

    /// On the row whatever slides under it changes nothing; off it the item there has its row, and with none there it goes.
    private mutating func settle() {
        guard shown != nil, !isOverRow, !isHeld else { return }
        if let item { shown = item }
        due = item == nil ? Self.grace : nil
    }

    mutating func menuChanged(isOpen: Bool) {
        guard shown != nil else { return }
        isHeld = isOpen
        if isOpen { due = nil } else { settle() }
    }

    mutating func timeCame() {
        (due, isSlidAway) = (nil, false)
        shown = item
    }

    /// The row goes with its chat, not when the order changes.
    mutating func listChanged(to items: [ControlRoomPick]) {
        if let pick = shown ?? item, !items.contains(pick) { hide() }
    }

    /// The list moves under the pointer: what is there when it is still has its row after a rest.
    mutating func scrolled() {
        let item = item
        hide()
        if let item { entered(item, moved: false) }
    }

    mutating func dragBegan() {
        let shown = shown
        self = Self()
        dragged = shown
    }

    mutating func hide() {
        let dragged = dragged
        self = Self()
        self.dragged = dragged
    }
}

/// Where the row lies, in the window's coordinates from its top left.
nonisolated enum ControlRoomRailRowPlace {
    /// From the card's leading edge to the middle of its avatar, or of Everyone's tile.
    static func avatarCenter(of pick: ControlRoomPick) -> CGFloat {
        pick == .everyone ? 21 : 24
    }

    /// What the window keeps free past the card.
    static let margin: CGFloat = 8

    /// The card's leading edge, its middle and its width: its avatar lies on the one of `item`, the rail's row of `pick`, and
    /// it is as wide as the open list, where the window has the room.
    static func card(of pick: ControlRoomPick, over item: CGRect, listWidth: CGFloat, windowWidth: CGFloat) -> (x: CGFloat, midY: CGFloat, width: CGFloat) {
        let x = item.midX - avatarCenter(of: pick)
        return (x, item.midY, max(0, min(listWidth, windowWidth - x - margin)))
    }
}

/// The collapsed list's row under the pointer: runs `ControlRoomRailHover` on the time, and knows where the item is. The
/// rail's items (`ControlRoomRailItem`) and the row's card (`ControlRoomRailCardView`) tell it of the pointer.
@MainActor @Observable
final class ControlRoomRailRowModel {
    private(set) var hover = ControlRoomRailHover()
    /// The frame of the item whose row shows, in the window's coordinates from its top left.
    private(set) var itemFrame: CGRect?
    /// The open list's width, as it was last.
    @ObservationIgnored var listWidth = ControlRoomListBorder.ideal
    /// The list is open, or a card or the picker covers the window.
    @ObservationIgnored var isBlocked = false {
        didSet {
            if isBlocked { hide() }
        }
    }
    /// The item under the pointer.
    @ObservationIgnored private weak var view: NSView?
    @ObservationIgnored private weak var card: ControlRoomRailCardView?
    /// Where the pointer was as it was last told of, in its window: an item told of there once more came or went by itself.
    @ObservationIgnored private var place: CGPoint?
    /// Where it is now.
    @ObservationIgnored var pointer: (NSWindow) -> CGPoint = { $0.mouseLocationOutsideOfEventStream }
    @ObservationIgnored private var scrolling: NSObjectProtocol?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let sleep: (Duration) async -> Void

    init(sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    var scrollView: NSScrollView? { view?.enclosingScrollView }

    func entered(_ item: ControlRoomPick, _ view: NSView, at place: CGPoint) {
        guard !isBlocked else { return }
        let moved = place != self.place
        cameOver(view, at: place)
        change { $0.entered(item, moved: moved) }
        if moved { follow(item) }
    }

    func moved(over item: ControlRoomPick, _ view: NSView, at place: CGPoint) {
        guard !isBlocked else { return }
        cameOver(view, at: place)
        change { $0.moved(over: item) }
        follow(item)
    }

    /// `place`: `nil` when the item went, not the pointer.
    func left(_ item: ControlRoomPick, at place: CGPoint?) {
        let moved = place != nil && place != self.place
        if let place { self.place = place }
        change { $0.left(item, moved: moved) }
    }

    func enteredRow(_ row: ControlRoomPick, at place: CGPoint) {
        self.place = place
        change { $0.enteredRow(row) }
    }

    func leftRow(_ row: ControlRoomPick) { change { $0.leftRow(row) } }

    func shows(_ card: ControlRoomRailCardView) { self.card = card }

    private func cameOver(_ view: NSView, at place: CGPoint) {
        self.view = view
        observeScrolling()
        // The row came under a still pointer, which no view was told.
        if place != self.place, let card, hover.shown == card.pick, card.holds(place) {
            change { $0.enteredRow(card.pick) }
        }
        self.place = place
    }

    /// The pointer is off the row and on the row's own item, which may be elsewhere by now.
    private func follow(_ item: ControlRoomPick) {
        guard hover.shown == item, let card, card.pick == item, let place, !card.holds(place),
              let frame = view.flatMap(Self.frame(of:)), frame != itemFrame else { return }
        itemFrame = frame
    }

    func menuChanged(isOpen: Bool) { change { $0.menuChanged(isOpen: isOpen) } }
    func dragBegan() { change { $0.dragBegan() } }
    func listChanged(to items: [ControlRoomPick]) { change { $0.listChanged(to: items) } }
    func hide() { change { $0.hide() } }

    /// The window is no longer the one in use, or is not seen.
    func windowLeft(_ window: Any?) {
        // The item may have gone from the window, and the row not.
        if let own = card?.window ?? view?.window, own === window as? NSWindow { hide() }
    }

    private func change(_ change: (inout ControlRoomRailHover) -> Void) {
        var next = hover
        change(&next)
        guard next != hover else { return }
        if next.shown != nil, next.shown != hover.shown {
            itemFrame = view.flatMap(Self.frame(of:))
        }
        hover = next
        timer?.cancel()
        timer = next.due.map { due in
            Task { [weak self, sleep] in
                repeat {
                    await sleep(due)
                    guard !Task.isCancelled else { return }
                } while self?.isWaitingForThePointer == true
                self?.timeCame()
            }
        }
    }

    /// The pointer may have gone on along the row since its item went, and no view was told of it yet.
    private func timeCame() {
        if hover.isSlidAway, let card, card.pick == hover.shown, let window = card.window {
            let place = pointer(window)
            if card.holds(place) { return enteredRow(card.pick, at: place) }
        }
        change { $0.timeCame() }
    }

    private var isWaitingForThePointer: Bool {
        guard hover.isSlidAway, let window = card?.window else { return false }
        return pointer(window) == place
    }

    private static func frame(of view: NSView) -> CGRect? {
        guard let content = view.window?.contentView else { return nil }
        var frame = view.convert(view.bounds, to: content)
        if !content.isFlipped { frame.origin.y = content.bounds.height - frame.maxY }
        return frame
    }

    /// The rail's scrolls, from the first item the pointer is over on.
    private func observeScrolling() {
        guard let clip = scrollView?.contentView else { return }
        scrolling.map(NotificationCenter.default.removeObserver)
        clip.postsBoundsChangedNotifications = true
        var origin = clip.bounds.origin
        scrolling = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { [weak self, weak clip] _ in
            MainActor.assumeIsolated {
                guard let clip, clip.bounds.origin != origin else { return }
                // A list that got shorter than it was scrolled goes back to its end by itself.
                let kept = clip.constrainBoundsRect(CGRect(origin: origin, size: clip.bounds.size)).origin
                origin = clip.bounds.origin
                guard kept != origin else { return }
                self?.change { $0.scrolled() }
            }
        }
    }
}
