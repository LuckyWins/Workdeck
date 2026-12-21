import SwiftUI

/// The chat panel's width (chat panel width spec): dragged by its left border between artboard 0's 368 pt and 640 pt,
/// and in a narrow window no wider than leaves the list and the grid the room they have at the rail threshold, so the
/// panel narrows before the list goes to its rail.
nonisolated enum ControlRoomChatPanelWidth {
    static let minimum: CGFloat = 368
    static let maximum: CGFloat = 640
    /// The list and the grid at the rail threshold: `ControlRoomWindow.railBelow` (1130) less the panel's minimum.
    static let listAndGrid: CGFloat = 762

    /// A stored or proposed width within the limits; anything not finite is the minimum.
    static func clamped(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return minimum }
        return min(max(width, minimum), maximum)
    }

    /// The widest the panel may be in a window this wide.
    static func room(windowWidth: CGFloat) -> CGFloat {
        min(maximum, max(minimum, windowWidth - listAndGrid))
    }

    /// The width the panel shows: the stored one, narrowed when the window has no room for it.
    static func shown(stored: CGFloat, room: CGFloat) -> CGFloat {
        min(clamped(stored), room)
    }

    /// The width a drag of the panel's border stores. It is counted from the width shown at the press (to the left, a
    /// negative translation, widens) and never shows past the window's room; a drag that reaches the room keeps a wider
    /// stored width, since the window, not the user, narrowed the panel, and a wider window shows it again.
    static func dragged(from shownWidth: CGFloat, stored: CGFloat, by translation: CGFloat, room: CGFloat) -> CGFloat {
        let proposed = min(max(shownWidth - translation, minimum), room)
        return proposed >= room ? max(proposed, clamped(stored)) : proposed
    }
}

/// The chat panel's left border: the 1 pt divider as drawn, with an 8 pt grab area over it and the grid's padding to its
/// left (its right edge is the feed's, so the feed keeps every click and scroll) showing the column-resize pointer. A
/// drag follows the pointer live (`resize`) and ends with `ended`, where the width is stored. While the pane picker
/// shows there is no grab area: its scrim takes the click. The grab area is an AppKit view, as AppKit's own dividers
/// are: it gets the press, the drags and the release in order.
struct ControlRoomChatPanelHandle: View {
    static let grabWidth: CGFloat = 8

    let shownWidth: CGFloat
    let storedWidth: CGFloat
    let room: CGFloat
    let isEnabled: Bool
    let resize: (CGFloat) -> Void
    let ended: () -> Void

    var body: some View {
        Divider()
            .overlay(alignment: .trailing) {
                if isEnabled {
                    ControlRoomChatPanelGrab(
                        shownWidth: shownWidth, storedWidth: storedWidth, room: room, resize: resize, ended: ended
                    )
                    .frame(width: Self.grabWidth)
                    .pointerStyle(.columnResize)
                }
            }
            .accessibilityHidden(true)
    }
}

private struct ControlRoomChatPanelGrab: NSViewRepresentable {
    let shownWidth: CGFloat
    let storedWidth: CGFloat
    let room: CGFloat
    let resize: (CGFloat) -> Void
    let ended: () -> Void

    func makeNSView(context: Context) -> ControlRoomChatPanelGrabView {
        let view = ControlRoomChatPanelGrabView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: ControlRoomChatPanelGrabView, context: Context) {
        view.shownWidth = shownWidth
        view.storedWidth = storedWidth
        view.room = room
        view.resize = resize
        view.ended = ended
    }
}

/// The border's grab area (`ControlRoomChatPanelHandle`).
final class ControlRoomChatPanelGrabView: NSView {
    var shownWidth: CGFloat = ControlRoomChatPanelWidth.minimum
    var storedWidth: CGFloat = ControlRoomChatPanelWidth.minimum
    var room: CGFloat = ControlRoomChatPanelWidth.minimum
    var resize: (CGFloat) -> Void = { _ in }
    var ended: () -> Void = {}
    /// Where the press was, in the window, and the widths then; the drag is counted from them.
    private var start: (x: CGFloat, shown: CGFloat, stored: CGFloat)?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .columnResize)
    }

    override func mouseDown(with event: NSEvent) {
        start = (event.locationInWindow.x, shownWidth, storedWidth)
        // The pointer stays ↔ while the drag goes past a limit and over the feed, as with AppKit's dividers.
        NSCursor.columnResize.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        resize(ControlRoomChatPanelWidth.dragged(
            from: start.shown, stored: start.stored, by: event.locationInWindow.x - start.x, room: room
        ))
    }

    override func mouseUp(with event: NSEvent) {
        finishDrag()
    }

    /// Hidden mid-drag (⌥⌘0, the picker, the window closing): the release never comes, the drag ends here.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            finishDrag()
        }
    }

    private func finishDrag() {
        guard start != nil else { return }
        start = nil
        NSCursor.pop()
        ended()
    }
}
