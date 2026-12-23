import AppKit
import Observation

/// When the collapsed list shows the row of the item under the pointer (the user, 2026-12-23): after a short rest on it, at
/// once when another item's row shows, and until the pointer has left both the item and the row.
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
    private(set) var item: ControlRoomPick?
    private var isOverRow = false
    /// The row's menu is open: the pointer is in that.
    private var isHeld = false

    mutating func entered(_ item: ControlRoomPick) {
        self.item = item
        dragged = nil
        if shown == nil {
            due = Self.rest
        } else {
            shown = item
            due = nil
        }
    }

    mutating func left(_ item: ControlRoomPick) {
        guard self.item == item else { return }
        self.item = nil
        leftOne()
    }

    mutating func enteredRow() {
        guard shown != nil else { return }
        isOverRow = true
        due = nil
    }

    mutating func leftRow() {
        isOverRow = false
        leftOne()
    }

    private mutating func leftOne() {
        guard item == nil, !isOverRow, !isHeld else { return }
        due = shown == nil ? nil : Self.grace
    }

    mutating func menuChanged(isOpen: Bool) {
        guard shown != nil else { return }
        isHeld = isOpen
        if isOpen { due = nil } else { leftOne() }
    }

    mutating func timeCame() {
        due = nil
        shown = item
    }

    /// An item came, went or moved: the row may not lie on its avatar any more.
    mutating func listChanged(to items: [ControlRoomPick]) {
        if let item, items.contains(item) { scrolled() } else { hide() }
    }

    /// The list moves under the pointer: what is there when it is still has its row after a rest.
    mutating func scrolled() {
        let item = item
        self = Self()
        if let item { entered(item) }
    }

    mutating func dragBegan() {
        let shown = shown
        self = Self()
        dragged = shown
    }

    mutating func hide() {
        self = Self()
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
    @ObservationIgnored private weak var view: NSView?
    @ObservationIgnored private var scrolling: NSObjectProtocol?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let sleep: (Duration) async -> Void

    init(sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    var scrollView: NSScrollView? { view?.enclosingScrollView }

    func entered(_ item: ControlRoomPick, _ view: NSView) {
        guard !isBlocked else { return }
        self.view = view
        observeScrolling()
        change { $0.entered(item) }
    }

    func left(_ item: ControlRoomPick) { change { $0.left(item) } }
    func enteredRow() { change { $0.enteredRow() } }
    func leftRow() { change { $0.leftRow() } }
    func menuChanged(isOpen: Bool) { change { $0.menuChanged(isOpen: isOpen) } }
    func dragBegan() { change { $0.dragBegan() } }
    func listChanged(to items: [ControlRoomPick]) { change { $0.listChanged(to: items) } }
    func hide() { change { $0.hide() } }

    /// The window is no longer the one in use, or is not seen.
    func windowLeft(_ window: Any?) {
        if let own = view?.window, own === window as? NSWindow { hide() }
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
                await sleep(due)
                guard !Task.isCancelled else { return }
                self?.change { $0.timeCame() }
            }
        }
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
                origin = clip.bounds.origin
                self?.change { $0.scrolled() }
            }
        }
    }
}
