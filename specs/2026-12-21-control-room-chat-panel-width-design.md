# Workdeck — Control Room: A Wider Chat Panel

**Status:** Implemented, 2026-12-21 (the grab area is an AppKit view taking the press, drags and release, not a SwiftUI drag gesture, so a test can drive it). `TODO.md` item 22. Branch `feature/control-room` (the merge into `develop` is the
user's call). Changes part 2b's chat panel (`specs/2026-12-16-control-room-2b-grid-fill-design.md`, §7), which keeps
its fixed width of 368 pt until now.

## Intent

The user (2026-12-21): the chat panel on the right has a fixed width; they want to make it wider by dragging its left
border, up to about 640 pt.

**Goals:** the border between the grid and the chat panel can be dragged; the panel is 368–640 pt wide; the width is
remembered between launches.

**Non-goals:** a panel narrower than 368 pt (artboard 0's width, which the feed's bubbles, capsules and composer are
drawn for); a resizable list on the left (it already is, 220–420 pt); a double-click that resets the width *(my
call)*.

**Anti-goals:** the window's look changing: the toolbar, its buttons and the panel's contents stay as they are; a
wide panel squeezing the terminals below what they have today.

## Approaches

- **A. Our own handle on the panel's border (picked by the user).** The divider before the panel gets a grab area a
  few points wide with the column-resize pointer; a drag changes the width, clamped, and the width is stored. Keeps
  the layout, the toolbar and the existing tests; the clamping and the rail threshold are ours.
- B. SwiftUI's `.inspector`: native resizing and hiding, but it takes the window's full height with the toolbar (the
  filter and panel buttons move), does not reliably remember its width, and its width reaches the rail rule only
  indirectly.
- C. `HSplitView` between the grid and the panel: native divider, but it loses its position when the panel is hidden
  and shown again, its width has to be read back to be stored, and it is quirky with min and max widths.

## Behavior

- **The handle:** the panel's left divider stays a 1 pt line as drawn; a grab area of 8 pt over it and the grid's
  8 pt padding to its left (its right edge is the feed's, so the feed keeps every click and scroll) takes the drag and
  shows the column-resize pointer (`.pointerStyle(.columnResize)` and an AppKit cursor rect, macOS 26 target), which
  stays during the drag. Dragging left widens the panel. The width follows the pointer live; it is stored when the drag
  ends, or when the panel is hidden mid-drag. While the pane picker shows there is no grab area (its scrim takes the
  click).
- **Limits:** the stored width is 368…640 pt (`ControlRoomWindow.feedWidth` stays the minimum;
  `ControlRoomChatPanelWidth.maximum = 640`). A missing or unreadable stored value reads as 368; an out-of-range one is
  clamped to 368…640.
- **A narrow window:** the panel shown is `min(stored, max(368, windowWidth − 762))`, where 762 is today's room for
  the list and the grid at the rail threshold (`railBelow` 1130 − 368). Narrowing the window first shrinks the panel
  back toward 368; only below 1130 pt does the list go to its rail, as today. So `railBelow(chatPanelHidden:)` and
  the window's minimum width (940 pt) do not change, and the list and the grid never get less than the 762 pt they
  have at the rail threshold. A drag cannot go past that bound either, and a drag that reaches it keeps a wider stored
  width; widening the window again brings the stored width back.
- **Hidden panel:** hiding keeps the stored width; showing the panel again uses it.
- **Stored:** `controlRoom.chatPanelWidth` (a number of points) in `UserDefaults`, beside `controlRoom.chatPanelHidden`,
  through `ControlRoomGridStore`. Nothing else is stored.
- **Terminals:** the panes resize with the drag as they do with the window today (tmux and the agent redraw).

## Left to the builder

- Where the live width lives (the grid controller, which already holds `isChatPanelHidden`, is the natural place) and
  the name of the pure clamping function (one function for the shown width, tested on its own: below, inside and
  above the limits; a narrow window; a missing stored value).
- A hosted test: the feed's width follows a stored width at 1400 pt and shrinks toward 368 at a narrower window; the
  existing width checks keep passing with no stored width.
- Docs: `docs/control-room.md` (the panel's border can be dragged, 368–640 pt, remembered), a manual check in
  `docs/testing.md` (drag, relaunch, narrow window), `CLAUDE.md`'s list of Control Room's `UserDefaults` keys, and the
  `CHANGELOG.md` Control Room entry under Unreleased if it lists the panel.
