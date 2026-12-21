import SwiftUI

/// A border's grab area: an AppKit view, as AppKit's own dividers are, so it gets the press, the drags and the release
/// in order (a SwiftUI drag gesture gets no synthetic events, so no test could drive one). The pointer is the
/// column-resize one over it and for the whole drag, also past a limit and over the next view.
final class ControlRoomBorderGrabView: NSView {
    /// The press; the drag that follows is counted from it.
    var began: (ControlRoomBorderGrabView) -> Void = { _ in }
    /// How far the pointer moved since the press, in points, to the right positive.
    var moved: (CGFloat) -> Void = { _ in }
    /// The release, or the view leaving its window mid-drag (⌥⌘0, the picker, the window closing).
    var ended: () -> Void = {}
    private var startX: CGFloat?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .columnResize)
    }

    override func mouseDown(with event: NSEvent) {
        startX = event.locationInWindow.x
        NSCursor.columnResize.push()
        began(self)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startX else { return }
        moved(event.locationInWindow.x - startX)
    }

    override func mouseUp(with event: NSEvent) {
        finishDrag()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            finishDrag()
        }
    }

    private func finishDrag() {
        guard startX != nil else { return }
        startX = nil
        NSCursor.pop()
        ended()
    }
}

/// The chat list's width (terminals spec §3): 220–420 pt, 270 at first, by the split view's divider. Its divider's own
/// grab area is a few points; the user (2026-12-21) wanted it as wide as the chat panel's, so a grab area over the
/// grid's padding right of it drags the divider too.
nonisolated enum ControlRoomListBorder {
    static let minimum: CGFloat = 220
    static let ideal: CGFloat = 270
    static let maximum: CGFloat = 420
    /// Inside the grid's 8 pt padding, so no pane loses a point.
    static let grabWidth: CGFloat = 7

    /// The list's width after a drag of `translation` (to the right positive) that started at `width`.
    static func dragged(from width: CGFloat, by translation: CGFloat) -> CGFloat {
        min(max(width + translation, minimum), maximum)
    }
}

/// The grab area right of the list's divider (`ControlRoomListBorder`): moves the split view's divider, which the window's
/// column widths bound as before.
struct ControlRoomListBorderGrab: NSViewRepresentable {
    final class Coordinator {
        weak var split: NSSplitView?
        var start: CGFloat?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ControlRoomBorderGrabView {
        let view = ControlRoomBorderGrabView()
        let drag = context.coordinator
        view.began = { grab in
            let split = sequence(first: grab as NSView, next: { $0.superview }).lazy.compactMap { $0 as? NSSplitView }.first
            drag.split = split
            drag.start = split?.arrangedSubviews.first?.frame.width
        }
        view.moved = { translation in
            guard let split = drag.split, let start = drag.start else { return }
            split.setPosition(ControlRoomListBorder.dragged(from: start, by: translation), ofDividerAt: 0)
        }
        view.ended = {
            drag.split = nil
            drag.start = nil
        }
        return view
    }

    func updateNSView(_ view: ControlRoomBorderGrabView, context: Context) {}
}
