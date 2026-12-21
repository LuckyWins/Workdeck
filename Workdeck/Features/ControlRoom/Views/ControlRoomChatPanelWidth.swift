import CoreGraphics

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
