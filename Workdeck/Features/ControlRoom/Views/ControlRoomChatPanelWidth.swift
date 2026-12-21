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
/// shows there is no grab area: its scrim takes the click. The grab area is a `ControlRoomBorderGrabView`.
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

    /// The widths at the press; the drag is counted from them.
    final class Coordinator {
        var start: (shown: CGFloat, stored: CGFloat)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ControlRoomBorderGrabView {
        let view = ControlRoomBorderGrabView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: ControlRoomBorderGrabView, context: Context) {
        let drag = context.coordinator
        let (shownWidth, storedWidth, room, resize, ended) = (shownWidth, storedWidth, room, resize, ended)
        view.began = { _ in drag.start = (shownWidth, storedWidth) }
        view.moved = { translation in
            guard let start = drag.start else { return }
            resize(ControlRoomChatPanelWidth.dragged(from: start.shown, stored: start.stored, by: translation, room: room))
        }
        view.ended = {
            guard drag.start != nil else { return }
            drag.start = nil
            ended()
        }
    }
}
