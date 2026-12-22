# Workdeck — Control Room: The Close Dialog in Control Room's Style, and Hover on Pane Buttons

**Status:** Implemented, 2026-12-21. Follows `specs/2026-12-21-control-room-pane-close-design.md` (implemented). Branch
`feature/control-room`.

## Intent

The user tried the pane's × (2026-12-21): it works, but (1) its confirmation is the system alert while Control Room's
other dialogs are drawn in its own style on the design canvas, and (2) the pane header's buttons (pin, ⤢, ×, ⌄) show
no hover, so they do not feel clickable. Both confirmed as proposed below ("да, всё так, делай").

**Non-goals:** changing what the close decides or when it asks; other dialogs (part 4).

## Approaches

- **The dialog drawn as artboard 0H ("Remove a Mac") inside the window (picked).** The window is dimmed as the pane
  picker dims it (0G's scrim, `ControlRoomPickerScrim`'s pattern) and a card sits over the grid and the chat panel.
  Matches the canvas; keys must be taken from the panes while it shows.
- A native sheet or alert (today's): the system's look, not the canvas's. Rejected by the user.
- A child window holding the card: native keyboard focus, but the Control Room window loses key (its toolbar and
  panes dim) and the card is a second window to manage. Not needed.

## Behavior

- **The card (0H):** 560 pt wide (never wider than the area minus 40 pt), 60 pt below the top of the area over the
  grid and the chat panel, centered in that area *(my call: 0H centers on the whole window; centering on the area
  the card lies over keeps it clear of the list)*; background `#1F2025`, 1 pt border `#48484E`, radius 16, shadow
  `0 30 80 rgba(0,0,0,.6)`, padding 20 × 22, 16 pt between its rows.
  - Header row: a 36 × 36 tile, radius 10, background `#3A1E1E`, the `xmark` symbol in `#FF6961` (0H's red tile);
    beside it the title, 18 pt bold, "End this chat?", and under it 13 pt `#C7C7CC`, line height 1.5: the reason's
    sentence and "Ending it stops the agent and closes its terminal." (`paneCloseMessage` without its last
    sentence).
  - The chat's line in a box (background `#26272D`, radius 10, padding 10 × 12, 12.5 pt): the project's tile
    (`RepositoryColor`), "project › title" ("new chat" without a title), and its state word in its status color
    *(my call: 0H's box lists what removing changes; here it names which chat ends)*. Display-only, as everywhere.
  - A footnote, 12 pt `#98989D`: "You can continue it later, here or from Chats." None for a Codex chat, which neither
    continues.
  - Buttons trailing, 8 pt apart: "Cancel" (13 pt, background white 10 %, border white 14 %, radius 8, padding
    6 × 14) and "End Chat" (the same, background and border `#C9342C`).
- **The failure:** the same card, its tile the same, title "Workdeck could not end this chat.", no box, one button
  "OK" (the Cancel look). No footnote.
- **Light appearance** *(my call; the canvas draws dark only)*: the same layout with the system's colors: card
  `windowBackgroundColor`, border `separatorColor`, message and footnote `secondaryLabelColor`, box
  `quaternarySystemFill`, tile `systemRed` at 14 % with a `systemRed` ×; Cancel and OK with `labelColor` text on the
  picker's light button (black 5 % fill, 12 % line); End Chat `systemRed` with its title white in both appearances
  (`labelColor` on the red reads poorly; ruling, 2026-12-21); the dark values above are used in dark appearance.
- **The scrim:** the list, the grid and the chat panel are dimmed as for the picker; a click on the dim cancels
  (the failure card: dismisses) *(my call: as the picker's scrim closes the picker)*.
- **Keys:** while the card shows, keys without ⌘ are taken: Return is End Chat (OK on the failure), Esc is Cancel
  (OK), the rest do nothing, ⌥1–6, ⌥Z and ⌥N included. A failure, and a question that takes another card's place,
  ignore both for half a second: they may be meant for what was there before. The buttons work at once. ⌘ key
  equivalents (⌘Q, ⌘W, ⌘H, ⌘M, ⌘, ⌘0, ⌥⌘0) act as usual, except that none reaches a pane or the composer. The pane
  that had the keyboard has it again once the card is gone (unless the close emptied it).
- **Accessibility:** the card is one modal group labelled by its title; its buttons are buttons with their titles.

## Hover on the pane header's buttons

- Pin, ⤢, × and the title's ⌄: on hover a rounded fill appears behind the symbol (radius 5, as the canvas's `.ib`;
  white 10 % in dark, black 6 % in light) and the symbol turns primary; pressed, the fill is white 16 % / black
  10 %. One shared button style *(my call)*.
- × on hover: its symbol turns `systemRed` *(my call: a destructive action shows as one)*.
- Sizes and the header's width accounting do not change: the fill is drawn behind, within the button's frame.

## Left to the builder

- How the card takes the keys (the window's key monitor, `ControlRoomWindowKeys`, while a card shows, is the natural
  place) and how the keyboard goes back.
- Tests: the card's presence and words for each reason and for the failure; Return ends, Esc cancels, other keys and
  ⌥ keys do nothing and never reach a pane's terminal; a click on the scrim cancels; the keyboard returns to its
  pane; the hover style's states (a style tested as a value or by rendering). Replace the tests that looked for the
  system sheet.
- Docs: `docs/control-room.md` (the card), `CLAUDE.md` where the alert is described, `docs/testing.md` CR55's
  expected results; the spec's status.
