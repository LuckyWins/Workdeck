import AppKit
import SwiftUI

/// Tells of the pointer over an item of the collapsed list; it takes no click. An AppKit view, as it also says where the
/// item is in the window, which a list's row does not.
struct ControlRoomRailItem: NSViewRepresentable {
    let pick: ControlRoomPick
    let model: ControlRoomRailRowModel

    func makeNSView(context: Context) -> ItemView { ItemView() }

    func updateNSView(_ view: ItemView, context: Context) {
        // The list uses a view again for another item.
        if let old = view.pick, old != pick { model.left(old) }
        view.pick = pick
        view.model = model
    }

    final class ItemView: NSView {
        var pick: ControlRoomPick?
        weak var model: ControlRoomRailRowModel?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard trackingAreas.isEmpty else { return }
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        /// An item that goes tells of no pointer that left it.
        override func viewWillMove(toWindow window: NSWindow?) {
            super.viewWillMove(toWindow: window)
            if window == nil, let pick { model?.left(pick) }
        }

        override func mouseEntered(with event: NSEvent) {
            if let pick { model?.entered(pick, self) }
        }

        override func mouseExited(with event: NSEvent) {
            if let pick { model?.left(pick) }
        }
    }
}

/// The row of the collapsed list's item under the pointer, as the open list has it, over whatever lies beside the rail; laid
/// over the whole window, as the list's column would cut it. VoiceOver does not see it: the rail's item says the same.
struct ControlRoomRailRowLayer: View {
    let list: ControlRoomSidebar
    let model: ControlRoomRailRowModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isRail: Bool { list.state.isRail }

    var body: some View {
        let isBlocked = !isRail || list.grid.map { $0.pickerSlot != nil || $0.showsCard } ?? false
        let picks = ControlRoomSidebar.picks(live: list.controller.live, ended: list.controller.ended, showsEnded: list.state.showsEnded)
        let shown = model.hover.shown
        GeometryReader { proxy in
            if let pick = shown ?? model.hover.dragged, picks.contains(pick), let item = model.itemFrame {
                let window = proxy.frame(in: .global)
                let place = ControlRoomRailRowPlace.card(of: pick, over: item, listWidth: model.listWidth, windowWidth: window.maxX)
                ControlRoomRailCard(content: ControlRoomRailCardContent(list: list, pick: pick, width: place.width), pick: pick, model: model)
                    .fixedSize()
                    .opacity(shown == nil ? 0 : 1)
                    .position(x: place.x + place.width / 2 - window.minX, y: place.midY - window.minY)
                    .id(pick)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .animation(ControlRoomMotion(reduceMotion: reduceMotion).hover, value: shown)
        .accessibilityHidden(true)
        .onChange(of: isBlocked, initial: true) { model.isBlocked = isBlocked }
        .onChange(of: picks) { model.listChanged(to: picks) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { model.windowLeft($0.object) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) {
            if let window = $0.object as? NSWindow, !window.occlusionState.contains(.visible) { model.windowLeft(window) }
        }
    }
}

/// The row itself, on the card a dragged row has.
struct ControlRoomRailCardContent: View {
    let list: ControlRoomSidebar
    let pick: ControlRoomPick
    let width: CGFloat

    var body: some View {
        let picked = ControlRoomSidebar.pick(for: list.controller.filter)
        switch pick {
        case .everyone:
            list.everyone(picked: picked, onCard: true)
                .modifier(ControlRoomRowCard(width: width, leading: ControlRoomListMetrics.highlightReach, leadingRadius: ControlRoomListMetrics.everyoneRadius))
        case let .chat(id):
            if let chat = (list.controller.live + list.controller.ended).first(where: { $0.id == id }) {
                list.row(chat, picked: picked, onCard: true)
                    .modifier(ControlRoomRowCard(width: width))
            }
        }
    }
}

private struct ControlRoomRailCard: NSViewRepresentable {
    let content: ControlRoomRailCardContent
    let pick: ControlRoomPick
    let model: ControlRoomRailRowModel

    func makeNSView(context: Context) -> ControlRoomRailCardView {
        ControlRoomRailCardView(content: content, pick: pick, model: model)
    }

    func updateNSView(_ view: ControlRoomRailCardView, context: Context) {
        view.host.rootView = content
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ControlRoomRailCardView, context: Context) -> CGSize? {
        nsView.host.fittingSize
    }
}

/// Holds the row over the panes' terminals, which are AppKit views: here the pointer is the row's, its arrow and its wheel
/// too, and no click goes past it or gives it the keyboard.
final class ControlRoomRailCardView: NSView {
    /// A click makes no one the first responder: the keyboard stays where it is.
    final class Host: NSHostingView<ControlRoomRailCardContent> {
        override var acceptsFirstResponder: Bool { false }
        override var mouseDownCanMoveWindow: Bool { false }
    }

    let host: Host
    private let pick: ControlRoomPick
    private let model: ControlRoomRailRowModel
    private var menus: [NSObjectProtocol] = []

    init(content: ControlRoomRailCardContent, pick: ControlRoomPick, model: ControlRoomRailRowModel) {
        host = Host(rootView: content)
        self.pick = pick
        self.model = model
        super.init(frame: .zero)
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// Only while it shows: not as it fades, nor under a drag.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard model.hover.shown == pick, frame.contains(point) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseEntered(with event: NSEvent) { model.enteredRow() }
    override func mouseExited(with event: NSEvent) { model.leftRow() }

    /// Over the rail the wheel is the rail's, whose scroll takes the row away; past it nothing scrolls.
    override func scrollWheel(with event: NSEvent) {
        guard let rail = model.scrollView, rail.bounds.contains(rail.convert(event.locationInWindow, from: nil)) else { return }
        rail.scrollWheel(with: event)
    }

    /// The pointer leaves the row for the row's own menu, which must not go with it.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        menus.forEach(NotificationCenter.default.removeObserver)
        menus = []
        guard window != nil else { return }
        menus = [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)].map { name, isOpen in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.menuChanged(isOpen: isOpen) }
            }
        }
    }

    private func menuChanged(isOpen: Bool) {
        guard model.hover.shown == pick else { return }
        if !isOpen, let window {
            // Where the pointer went meanwhile, no view was told.
            let isOver = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
            if isOver { model.enteredRow() } else { model.leftRow() }
        }
        model.menuChanged(isOpen: isOpen)
    }
}
