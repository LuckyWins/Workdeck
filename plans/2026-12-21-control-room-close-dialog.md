# Control Room: The Close Dialog in Control Room's Style, and Hover on Pane Buttons — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** the pane close confirmation and its failure message become artboard 0H's card inside the window, and the
pane header's buttons show hover and press.

**Architecture:** a `ControlRoomCloseCard` view (0H) shown over the grid and the chat panel while
`grid.closeConfirmation` or `grid.showsCloseFailure` is set, with the picker's scrim pattern dimming the columns and
the window's key monitor taking Return/Esc and swallowing every other key; a shared `ControlRoomHeaderButtonStyle`
for the header's buttons.

**Tech Stack:** Swift 6, SwiftUI (macOS 26), AppKit, Swift Testing.

**Spec:** `specs/2026-12-21-control-room-close-dialog-design.md`

## Global Constraints

- Card: 560 pt wide (at most the area's width − 40), 60 pt from the top of the grid-and-panel area, centered in it;
  dark: background `#1F2025`, border 1 pt `#48484E`, radius 16, shadow 0/30/80 black 60 %, padding 20 × 22, rows
  16 pt apart; tile 36 × 36 radius 10 `#3A1E1E` with `xmark` `#FF6961`; title 18 pt bold; message 13 pt `#C7C7CC`
  line height 1.5; box `#26272D` radius 10 padding 10 × 12, 12.5 pt; footnote 12 pt `#98989D`; buttons 13 pt,
  padding 6 × 14, radius 8, Cancel white 10 % fill / 14 % border, End Chat `#C9342C`, 8 pt apart, trailing.
- Light: card `windowBackgroundColor`, border `separatorColor`, message `secondaryLabelColor`, box
  `quaternarySystemFill`, button text `labelColor`, End Chat `systemRed`.
- Copy: title "End this chat?"; message = the reason's sentence + " Ending it stops the agent and closes its
  terminal."; footnote "You can continue the chat later from Chats."; buttons "Cancel", "End Chat"; failure title
  "Workdeck could not end this chat.", button "OK". The box: project tile, "project › title" or "project › new chat",
  the state word in its status color. Titles display-only.
- Keys while a card shows: Return = End Chat / OK, Esc = Cancel / OK, all other keys (⌥ shortcuts included) do
  nothing and never reach a pane or the composer; afterwards the keyboard returns to the pane that had it.
- A click on the dim cancels (failure: dismisses).
- Header buttons (pin, ⤢, ×, ⌄): hover fill radius 5, white 10 % dark / black 6 % light, symbol primary; pressed
  white 16 % / black 10 %; × hovered: symbol `systemRed`. No size change.
- Build/test: `-skipPackagePluginValidation`, targeted suites only.

## Review Focus

1. A pane's terminal must never get Return or Esc while the card shows (Task 1, `aCardKeepsEveryKeyFromThePanes`).
2. Return pressed twice quickly: one end, no second card (Task 1, `returnTwiceEndsOnce`).
3. The card appears while the picker is open, or the picker opens while the card shows: one modal at a time, the card
   wins *(the close is user-started; the picker closes)* (Task 1, `theCardClosesThePicker`).
4. The window narrower than 600 pt of grid-and-panel area: the card shrinks to the area − 40, nothing clipped
   (Task 1, `aNarrowAreaNarrowsTheCard`).
5. The failure card after a confirmed end that failed while another question opened: one card at a time, the open
   question first (Task 1, as `aFailedEndShowsOnceTheOpenQuestionIsAnswered` already orders it in the controller).

---

### Task 1: The card, the scrim and the keys

**Files:**
- Create: `Workdeck/Features/ControlRoom/Views/ControlRoomCloseCard.swift`
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomWindow.swift` (drop the two `.alert`s, show the card),
  `Workdeck/Features/ControlRoom/Views/ControlRoomWindowKeys.swift` (keys while a card shows),
  `Workdeck/Features/ControlRoom/Grid/ControlRoomPanePickerView.swift` (the scrim also shows for the card, its click
  cancelling it), `Workdeck/Features/ControlRoom/Views/ControlRoomText.swift` (split the message: reason + "Ending
  it…" for the card, the footnote on its own), `Workdeck/Features/ControlRoom/Grid/ControlRoomGridController.swift`
  (opening the card closes the picker; `pickerSlot` cannot open while a card shows)
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridViewsTests.swift` (replace the system-sheet tests),
  `WorkdeckTests/ControlRoom/ControlRoomPaneCloseTests.swift` (the copy), a new `ControlRoomCloseCardTests.swift`
  if the card's rendering tests fit better there

**Interfaces:**
- Produces: `struct ControlRoomCloseCard: View` with `enum Content { case confirm(ControlRoomCloseConfirmation, chat: ControlRoomTmuxChat?), failed }`
  and actions `onConfirm`, `onCancel`; `ControlRoomText.paneCloseFootnote = "You can continue the chat later from Chats."`,
  `ControlRoomText.paneCloseCardMessage(_ reason:) -> String` (reason sentence + " Ending it stops the agent and
  closes its terminal."); `paneCloseMessage` keeps its full text for accessibility and logs nothing.

- [ ] **Step 1: Write the failing tests** (hosted, `Self.show` and the close tests' setup)
  - `aCardShowsForAQuestionWithItsWordsAndChat` — working chat → × → the card is in the window (find its hosting
    subview or its accessibility group) and no `attachedSheet`; its words: title, the card message for `.working`,
    the footnote, the chat's project and title; Cancel and End Chat present.
  - `returnEndsAndEscCancels` — Return (through the window as AppKit sends it) → `fixture.tmux.endRequests ==
    [session]`, card gone; second case Esc → no end request, card gone, pane still shows the chat.
  - `aCardKeepsEveryKeyFromThePanes` — the pane had the keyboard; with the card showing, "a", Return, Esc, ⌥1, ⌥Z
    reach no terminal (the fake terminal records no input; use the pane terminal's recorded sends as the existing
    terminal tests do) and the composer's text is unchanged; after Cancel the pane has the keyboard again.
  - `returnTwiceEndsOnce` — two Returns in a row → one end request.
  - `aClickOnTheDimCancels` — click on the dimmed list → no end request, card gone.
  - `theCardClosesThePicker` — picker open on pane 1, × on pane 0 (working) → picker closed, card shown; while the
    card shows, `openPicker` does nothing.
  - `aNarrowAreaNarrowsTheCard` — window 940 pt with the panel shown → the card's width ≤ area − 40.
  - `theFailureCardHasOneButton` — a failed end → the card with "Workdeck could not end this chat." and "OK";
    Return dismisses it.
  - Copy: `#expect(ControlRoomText.paneCloseCardMessage(.working) == "The agent is working. Ending it stops the agent and closes its terminal.")`,
    `#expect(ControlRoomText.paneCloseFootnote == "You can continue the chat later from Chats.")`.

- [ ] **Step 2: Run them to see them fail**

Run: `xcodebuild -skipPackagePluginValidation -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/ControlRoomGridViewsTests -only-testing:WorkdeckTests/ControlRoomPaneCloseTests 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`
Expected: build errors, then the new tests failing.

- [ ] **Step 3: Implement** the card per the Global Constraints, shown in the window over the grid-and-panel area
  (the detail's `HStack`) with the scrim over the list, the grid and the panel; the key monitor's rule while
  `grid.closeConfirmation != nil || grid.showsCloseFailure`; End Chat calls `grid.beginConfirmedClose()`, Cancel
  `grid.cancelClose()`, OK `grid.dismissCloseFailure()`; focus returns as the picker returns it.

- [ ] **Step 4: Run the same command, then ControlRoomGridControllerTests, ControlRoomBorderTests,
  ControlRoomComposerViewTests, ControlRoomViewsTests, ControlRoomTerminalTests.** Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 5: Commit** `feat(app): ask before ending a chat in control room's own card`

### Task 2: Hover on the header's buttons, and the docs

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Grid/ControlRoomPaneView.swift` (header buttons, `ControlRoomPinButton`)
- Create: the style in `Workdeck/Features/ControlRoom/Grid/ControlRoomHeaderButtonStyle.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridViewsTests.swift`
- Docs: `docs/control-room.md`, `CLAUDE.md`, `docs/testing.md` (CR55's expected results: the card; a new line for
  hover), the spec's status

**Interfaces:**
- Produces: `struct ControlRoomHeaderButtonStyle: ButtonStyle` (`var isDestructive = false`) with
  `static func fill(isHovered: Bool, isPressed: Bool, dark: Bool) -> Color?` and
  `static func symbolColor(isHovered: Bool, isDestructive: Bool, base: Color) -> Color` as the testable pure parts.

- [ ] **Step 1: Write the failing tests** — the pure parts: no fill at rest; hovered white 10 % (dark) / black 6 %
  (light); pressed white 16 % / black 10 %; symbol primary when hovered, `systemRed` for a destructive one; and a
  hosted check that the header still fits the same widths (the existing header-width tests pass unchanged).

- [ ] **Step 2: Run them to see them fail** (same command form, `ControlRoomGridViewsTests`).

- [ ] **Step 3: Implement** the style (hover through `.onHover` inside the style's view, the fill as a background
  with radius 5 inside the button's frame) and use it on pin, ⤢, × (`isDestructive: true`) and the title's ⌄.

- [ ] **Step 4: Run ControlRoomGridViewsTests and ControlRoomBorderTests.** Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 5: Docs** — `docs/control-room.md` ("Ending a chat": the card in Control Room's style, Return ends, Esc
  or a click outside cancels); `CLAUDE.md` (the alert → the card, `ControlRoomCloseCard`; header buttons share
  `ControlRoomHeaderButtonStyle`); `docs/testing.md` CR55 (the card's words and keys) and a row `CR56 | Pane header
  hover` (hover and press on pin, ⤢, ×, ⌄; × turns red); the spec's status `Implemented, 2026-12-21`.

- [ ] **Step 6: Commit** `feat(app): show hover on control room's pane buttons`
