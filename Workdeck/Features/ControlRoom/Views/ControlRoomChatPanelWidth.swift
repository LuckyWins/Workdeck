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
    static func shown(stored: CGFloat, windowWidth: CGFloat) -> CGFloat {
        min(clamped(stored), room(windowWidth: windowWidth))
    }

    /// A drag of the panel's border that started at `shownWidth`: to the left (a negative translation) widens it, never
    /// past the window's room.
    static func dragged(from shownWidth: CGFloat, by translation: CGFloat, windowWidth: CGFloat) -> CGFloat {
        min(max(shownWidth - translation, minimum), room(windowWidth: windowWidth))
    }
}

/// The chat panel's left border: the 1 pt divider as drawn, with an 8 pt grab area centred on it and the column-resize
/// pointer. A drag follows the pointer live (`resize`) and ends with `ended`, where the width is stored. The grab area is
/// an AppKit view, as AppKit's own dividers are: it gets the press, the drags and the release in order.
struct ControlRoomChatPanelHandle: View {
    static let grabWidth: CGFloat = 8

    let shownWidth: CGFloat
    let windowWidth: CGFloat
    let resize: (CGFloat) -> Void
    let ended: () -> Void

    var body: some View {
        Divider()
            .overlay {
                ControlRoomChatPanelGrab(shownWidth: shownWidth, windowWidth: windowWidth, resize: resize, ended: ended)
                    .frame(width: Self.grabWidth)
                    .pointerStyle(.columnResize)
            }
            .accessibilityHidden(true)
    }
}

private struct ControlRoomChatPanelGrab: NSViewRepresentable {
    let shownWidth: CGFloat
    let windowWidth: CGFloat
    let resize: (CGFloat) -> Void
    let ended: () -> Void

    func makeNSView(context: Context) -> GrabView {
        let view = GrabView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: GrabView, context: Context) {
        view.shownWidth = shownWidth
        view.windowWidth = windowWidth
        view.resize = resize
        view.ended = ended
    }

    final class GrabView: NSView {
        var shownWidth: CGFloat = ControlRoomChatPanelWidth.minimum
        var windowWidth: CGFloat = 0
        var resize: (CGFloat) -> Void = { _ in }
        var ended: () -> Void = {}
        /// Where the press was, in the window, and the width shown then; the drag is counted from them.
        private var start: (x: CGFloat, width: CGFloat)?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            start = (event.locationInWindow.x, shownWidth)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            resize(ControlRoomChatPanelWidth.dragged(
                from: start.width, by: event.locationInWindow.x - start.x, windowWidth: windowWidth
            ))
        }

        override func mouseUp(with event: NSEvent) {
            guard start != nil else { return }
            start = nil
            ended()
        }
    }
}
