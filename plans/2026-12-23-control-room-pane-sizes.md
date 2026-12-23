# Control Room: Panes of Any Size, and a Grid of Your Own — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** the borders between Control Room's panes and their crossings can be dragged, sizes last, and up to three grids of
one's own stand beside the four layouts, every layout a small drawing.

**Architecture:** one pure value, `ControlRoomGridShape` (columns of panes or rows of panes, with shares), carries every
layout; `ControlRoomGridLayout` turns from an enum into an identifier with a shape, the four fixed ones among them. A
second pure piece, `ControlRoomGridHandles`, says where borders and crossings are and what a drag does. One AppKit view
draws and drags them, over the window's panes and in the card's drawing alike.

**Tech Stack:** Swift 6, SwiftUI and AppKit (macOS 26), SwiftTerm, Swift Testing.

**Spec:** `specs/2026-12-23-control-room-pane-sizes-design.md`

## Global Constraints

- Every rule, limit, text and size is the spec's; copy verbatim. Look: artboards 0U, 0U′, 0V, 0V′ (their files are given
  with the brief); shared metrics where they exist (`ControlRoomDialogCardMetrics`, `ControlRoomPaneMetrics`,
  `ControlRoomLayoutSwitch.track` and `.pill`).
- Equal shares give today's frames to the point. Two to six panes; up to 4 columns of 3, or 3 rows of 4; three own grids.
- No drag, save, edit or delete ends a tmux session, restarts a client whose pane stays, or gives or takes the keyboard.
- `UserDefaults` get numbers and identifiers only.
- Nothing animates but the double-click's 0.2 s, and that not with Reduce Motion.
- Tests: `makeTestDefaults()`, `OffscreenWindow`, events sent straight to the view; no real pointer, no `workdeck` tmux
  socket. Test first, seen failing. Targeted suites per task with `-skipPackagePluginValidation`; the full suite once, at
  the end. No new build warnings.
- Commits per `CLAUDE.md`, scope `app`, without trailers. Nothing is pushed or installed.

## Review Focus

1. A window made small and large again: the sizes set before are back (Task 1, `aSmallWindowKeepsTheShares`).
2. An own grid saved with fewer panes while the chat with the keyboard, the zoom or an open picker sits in a pane that goes
   (Task 2, `editingTheShownGridToFewerPanes`).
3. A press on a pane's edge, to select text, right beside the gap: the terminal gets it (Task 4,
   `aPressBesideTheGapIsTheTerminals`).
4. A layout switched, a pane closed or the window closed in the middle of a drag: the drag ends, nothing is written for the
   wrong layout (Task 4, `aDragEndsWithItsLayout`).
5. Stored values from another build or damaged ones: the grid opens with its chats (Task 2, `damagedValuesLeaveTheChats`).

---

## Files

| File | Holds |
|---|---|
| `Grid/ControlRoomGridShape.swift` (new) | the shape, frames, numbers, limits, its stored form |
| `Grid/ControlRoomGridHandles.swift` (new) | borders, crossings, drag, lining up, evening |
| `Grid/ControlRoomGridBordersView.swift` (new) | the AppKit view and its SwiftUI wrapper |
| `Grid/ControlRoomLayoutSwitch.swift` (new) | the drawings, the switch (moved out of `ControlRoomGridView`), `+` and the menu |
| `Dialogs/OwnGridModel.swift`, `Views/ControlRoomOwnGridCard.swift` (new) | the card |
| `Grid/ControlRoomGrid.swift`, `…GridStore.swift`, `…GridController.swift`, `…GridView.swift`, `…Terminal.swift` | changed |

All under `Workdeck/Features/ControlRoom/`; tests under `WorkdeckTests/ControlRoom/`.

**Order:** 1, then 2 and 3 side by side in two working copies, with 4's throttle in the copy that is free; then 4 and 5 side
by side; 6; 7. Reviewed right after they are done: 2, 4 and 6. The rest is reviewed with the branch.

---

### Task 1: The shape

**Files:** create `Grid/ControlRoomGridShape.swift`; modify `Grid/ControlRoomGrid.swift`, `Grid/ControlRoomGridView.swift`
(`ControlRoomPaneArrangement`); test `ControlRoomGridShapeTests.swift`, `ControlRoomGridTests.swift`.

**Produces:**

```swift
nonisolated struct ControlRoomGridShape: Equatable, Sendable {
    enum Axis: String, Sendable { case columns, rows }
    /// A column of panes, or a row: its share of the grid, and its panes' shares of it.
    struct Line: Equatable, Sendable { var share: Double; var panes: [Double] }
    static let paneLimits = 2...6
    let axis: Axis
    let lines: [Line]
    /// `nil` past a limit, for a share that is not finite and above zero, or a sum more than 0.001 from 1.
    init?(axis: Axis, lines: [Line])
    static func equal(_ axis: Axis, _ counts: [Int]) -> ControlRoomGridShape?
    static func lineLimit(_ axis: Axis) -> Int      // columns 4, rows 3
    static func paneLimit(_ axis: Axis) -> Int      // in one line: columns 3, rows 4
    var counts: [Int] { get }
    var paneCount: Int { get }
    /// Which line and pane slot `slot` (from 0) is.
    func place(of slot: Int) -> (line: Int, pane: Int)
    /// By slot, `spacing` (8 pt) between them; `smallest` holds as the spec's §4 says.
    func frames(in bounds: CGRect, smallest: CGSize) -> [CGRect]
    /// Whether that direction has the room for its borders to move.
    func canResize(lineBordersIn bounds: CGRect, smallest: CGSize) -> Bool
    func canResize(panesOf line: Int, in bounds: CGRect, smallest: CGSize) -> Bool
    /// The shares that draw `frames` as they are now: where a drag begins.
    func asDrawn(in bounds: CGRect, smallest: CGSize) -> ControlRoomGridShape
}

nonisolated struct ControlRoomGridLayout: Equatable, Sendable {
    let id: String                    // "2x1", "1+2", "2x2", "3x2", or "own-<UUID>"
    var shape: ControlRoomGridShape
    static let twoByOne, oneAndTwo, twoByTwo, threeByTwo: ControlRoomGridLayout
    static let fixed: [ControlRoomGridLayout]
    static func own(_ shape: ControlRoomGridShape) -> ControlRoomGridLayout   // a new identifier
    var isOwn: Bool { get }
    var slotCount: Int { get }        // shape.paneCount
    var label: String { get }         // "2×1", …; own: "Columns of 1, 2 and 1 panes", "Rows of 1 and 3 panes"
}
```

`ControlRoomPaneArrangement(layout:zoomed:)` keeps its use; its static `frame(of:layout:in:)` asks the shape. The smallest
pane is `ControlRoomPaneMetrics.smallestPane: CGSize`, worked out from `smallestColumns = 40` and `smallestRows = 8`, the
terminal's cell, its paddings and the header.

- [ ] **Step 1: Try the smallest pane.** In a private tmux server in a temporary folder (as `LiveScreenTests` does), run a
  `claude --model haiku` chat that asks with `AskUserQuestion` and four answers with descriptions, and one permission
  menu, at 40 × 8, 40 × 10, 40 × 12 and 40 × 14. Write to the report, for each, whether the question's highlighted answer
  can be seen while ↑↓ moves through all four, and picked. `smallestRows` is the least size that does; when none does, 14.
  End only that server.
- [ ] **Step 2: Write the failing tests** in `ControlRoomGridShapeTests`:
  - `equalSharesAreTodaysPanes`: for the four fixed layouts in 1000 × 700 at (10, 20), the frames equal the old formula's,
    written into the test as numbers, within 0.001.
  - `rowsAreColumnsTurned`: `equal(.rows, [1, 3])` in 1000 × 700: slot 0 is 1000 × 346, slot 1 starts at (0, 354) and is
    328 wide.
  - `numbersGoByLinesOrAcross`: `[1, 2, 1]` columns: slots at (0,0) (1,0) (1,1) (2,0); `[2, 2, 2]` columns: slot 1 is (1,0),
    slot 3 is (0,1); `[2, 2]` rows: slot 1 is (0,1), slot 2 is (1,0).
  - `aSmallWindowKeepsTheShares`: 2×2 with column 1 at 0.7/0.3, in a height where 0.3 is under the smallest: that pane is the
    smallest height, the other has the rest; the shape itself is unchanged, and in the first height the frames are as before.
  - `tooSmallForAllIsEqual`: under twice the smallest height both are equal and `canResize(panesOf:)` is `false`.
  - `whatIsNoShape` (arguments): one pane, seven panes, five columns, four rows, a column of 4, a zero, a NaN, a sum of 0.9.
  - `labels`: the five texts above.
- [ ] **Step 3: See them fail**, implement, see them pass. Fix the callers of the old enum: `allCases` is `fixed`,
  `rawValue` is `id`; equality of layouts where only the choice matters compares `id`.
- [ ] **Step 4: Run** `ControlRoomGridShapeTests`, `ControlRoomGridTests`, `ControlRoomGridControllerTests`,
  `ControlRoomGridViewsTests`: all pass, the old ones without a change in what they expect.
- [ ] **Step 5: Commit** `refactor(app): let a shape carry the grid's layouts`.

### Task 2: Sizes and own grids, kept

**Files:** modify `Grid/ControlRoomGridStore.swift`, `Grid/ControlRoomGridController.swift`; test
`ControlRoomGridTests.swift`, `ControlRoomGridControllerTests.swift`.

**Consumes:** Task 1. **Produces** on `ControlRoomGridController`:

```swift
private(set) var ownGrids: [ControlRoomGridLayout]         // as saved: the switch draws these
static let ownGridLimit = 3
func setLayout(_ layout: ControlRoomGridLayout)            // by id, with the sizes kept for it
func resize(to shape: ControlRoomGridShape, of layoutID: String)  // while a drag goes on; ignored for another layout or form
func resizeEnded()                                         // writes the sizes, once
@discardableResult func saveOwnGrid(_ shape: ControlRoomGridShape, replacing id: String?) -> Bool  // and shows it
func deleteOwnGrid(_ id: String)                           // shown: 2×2 takes its place
func chatsLeaving(for shape: ControlRoomGridShape) -> Int  // chats on screen past its last pane
```

Store: `controlRoom.grid.sizes` (`[id: form]`) and `controlRoom.grid.own` (`[form with "id"]`), a form being
`["axis": String, "lines": [["share": Double, "panes": [Double]]]]`. Loading: the layout by its id among the fixed and own
ones; one that is unknown gives 2×2 **with the slots, pins and kept-empty panes as stored** (today it gives an empty grid).
A size whose axis or counts differ from its layout's is dropped.

- [ ] **Step 1: Failing tests.** Store: `sizesAreKeptForEachLayout`, `ownGridsComeBackInOrder`, `damagedValuesLeaveTheChats`
  (arguments: unknown layout id, a string in place of the sizes, a sum of 2, another count, a fourth own grid: the slots
  load, the bad part is left out), `onlyNumbersAndIdentifiersAreStored`. Controller:
  - `aDragWritesOnce`: ten `resize`, nothing in the defaults; `resizeEnded()`: there, and a new controller has it.
  - `aLayoutHasItsOwnSizes`: resize 2×2, switch to 3×2 and back.
  - `savingShowsTheGrid`: `layout.isOwn`, chats at their pane numbers, a fourth save is `false`.
  - `editingTheShownGridToFewerPanes`: five panes, the keyboard, a focus request, the zoom and the picker (one at a time) in
    slot 4; saved with three: all are given up as `setLayout` to a smaller layout does, pinned chats past the end are
    remembered, `FakeTmux` saw no session ended.
  - `deletingTheShownGridGivesTwoByTwo`, `deletingAnotherChangesNothingOnScreen`; its sizes are gone from the defaults.
  - `chatsLeavingCountsChatsOnly`: an empty pane past the end does not count.
- [ ] **Step 2: See them fail**, implement (one private `apply(_ layout:)` behind `setLayout`, save and delete), pass.
- [ ] **Step 3: Run** both suites and `ControlRoomGridFillTests`. **Commit** `feat(app): keep the grid's sizes and own grids`.

### Task 3: Borders and crossings

**Files:** create `Grid/ControlRoomGridHandles.swift`; test `ControlRoomGridHandlesTests.swift`.

**Consumes:** Task 1. **Produces:**

```swift
nonisolated enum ControlRoomGridBorder: Hashable, Sendable {
    case between(Int)                      // lines i and i + 1
    case inside(line: Int, pane: Int)      // panes p and p + 1 of a line
}
/// One border; or, where they meet, a `between` with one `inside` (a T) or two (a cross).
nonisolated struct ControlRoomGridHandle: Hashable, Sendable { let borders: [ControlRoomGridBorder] }
nonisolated struct ControlRoomGridHandles {
    init(shape: ControlRoomGridShape, bounds: CGRect, smallest: CGSize, crossing: CGFloat = 20)
    /// Crossings first: they win over the borders under them. None for borders that cannot move.
    var all: [(handle: ControlRoomGridHandle, area: CGRect)] { get }
    func handle(at point: CGPoint) -> ControlRoomGridHandle?
    /// The lines to draw for it, 2 pt wide, and where the dot is (`nil` for a border alone).
    func marks(of handle: ControlRoomGridHandle) -> (lines: [CGRect], dot: CGPoint?)
    /// From the shape as drawn when the drag began; `translation` since then.
    func dragged(_ handle: ControlRoomGridHandle, by translation: CGSize) -> ControlRoomGridShape
    func evened(_ handle: ControlRoomGridHandle) -> ControlRoomGridShape
    func moved(_ border: ControlRoomGridBorder, by share: Double) -> ControlRoomGridShape   // VoiceOver's 5 % steps
}
```

- [ ] **Step 1: Failing tests** (bounds 1008 × 708, smallest 300 × 200):
  - `everyLayoutsHandles`: counts of borders and crossings: 2×1 1 and 0; 1 + 2 2 and 1; 2×2 3 and 1; 3×2 5 and 2; 2×2 with
    heights 0.5 and 0.7: 3 and 2, each a T.
  - `aBorderInAColumnMovesOnlyItsPanes`, `aBorderBetweenColumnsMovesBoth`, `aCrossMovesThreeBorders`, `aTMovesTwo`.
  - `itStopsAtTheSmallest`: a translation of 10000 leaves 200 pt, and the third pane of a column of three does not move.
  - `itLinesUpWithTheNextColumn`: 7 pt from its border: equal to 0.001, and `all` has the cross again; 9 pt: not.
  - `itLinesUpWithTheMiddle`, for a height and for a width; a column of three: halfway between its neighbors.
  - `aDragStartsFromWhatIsDrawn`: in a window where a pane is held at the smallest, a 10 pt drag moves the border 10 pt.
  - `doubleClickMakesEqual`, on a border and on a cross; the sum of the two shares does not change.
  - `rowsDoTheSame`: 1 over 3: three borders and two Ts; a T moves the rows' heights and those two panes' widths.
  - `theGapOnly`: a point 1 pt inside a pane, away from crossings, has no handle.
- [ ] **Step 2: See them fail**, implement, pass. **Commit** `feat(app): work out the grid's borders and crossings`.

### Task 4: Dragging them

**Files:** create `Grid/ControlRoomGridBordersView.swift`; modify `Grid/ControlRoomGridView.swift`,
`Grid/ControlRoomTerminal.swift`; test `ControlRoomGridBordersTests.swift`, `ControlRoomTerminalTests.swift`.

**Consumes:** Tasks 2 and 3. **Produces:** `ControlRoomGridBorders(shape:smallest:isEnabled:onResize:onEnd:)`, an
`NSViewRepresentable` of `ControlRoomGridBordersView`, laid over whatever draws the shape in the same bounds.

- [ ] **Step 1: The terminal's sizes.** Failing test `sizesGoOutTenTimesASecond` with an injected clock: thirty changes in
  one second reach the client at most ten times, the first at once, and the last one always; a change back to the size the
  client has sends nothing. Implement in `sizeChanged`: at most one per 100 ms and the latest once they are over. **Commit**
  `perf(app): tell a pane's client its size ten times a second`.
- [ ] **Step 2: Failing tests** in an `OffscreenWindow` with real `ControlRoomTerminal`s:
  - `draggingABorderResizes`, `draggingACrossingMovesBoth`, `aDoubleClickMakesEqual`: events sent to the view; `onResize`
    has the shape, `onEnd` comes once.
  - `aPressBesideTheGapIsTheTerminals`: `hitTest` 1 pt inside a pane is the terminal, in the gap the borders' view, and in
    the gap's outer ends still that; a drop and the wheel over the gap go where they went before.
  - `aDragKeepsClientsAndKeyboard`: the same processes, the first responder unchanged.
  - `aDragEndsWithItsLayout`: `setLayout`, a removed view, a closed window in mid-drag: `onEnd` once, no resize after.
  - `noBordersUnderZoomPickerOrCard`: `isEnabled` false: `hitTest` is `nil`, nothing drawn.
  - `voiceOverMovesABorder`: elements of role splitter, "Between panes 2 and 4", "Between columns 1 and 2" (or rows), the
    value in percent, increment and decrement by 5 %; crossings are not there.
- [ ] **Step 3: Implement.** One `NSView`: `hitTest` answers only in a handle's area; tracking area for the hover; draws
  `marks(of:)`, white 55 % (black 45 % on a light window), the dot 10 pt. Pointer: `.rowResize`, `.columnResize`; for a
  crossing look in AppKit's headers for a public four-way cursor, and when there is none make an `NSCursor` from the symbol
  `arrow.up.and.down.and.arrow.left.and.right`, white with a dark outline, 18 pt. Pushed for the drag, popped as it ends in
  any way. The evening after a double-click runs 0.2 s through the arrangement's animation, not with Reduce Motion.
- [ ] **Step 4: Run** `ControlRoomGridBordersTests`, `ControlRoomGridViewsTests`, `ControlRoomTerminalTests`,
  `ControlRoomPickerTests`, `ControlRoomRowDragTests`, `ControlRoomBorderTests`. **Commit** `feat(app): resize panes by their borders`.

### Task 5: The switch

**Files:** create `Grid/ControlRoomLayoutSwitch.swift` (moves `ControlRoomLayoutSwitch` there); modify
`Grid/ControlRoomGridView.swift`; test `ControlRoomGridViewsTests.swift`.

**Consumes:** Task 2. **Produces:** `ControlRoomGridDrawing(shape:size:)` (22 × 14 pt) and
`ControlRoomLayoutSwitch(shown:ownGrids:onPick:onNew:onEdit:onDelete:)`; `onNew` and `onEdit` go to
`ControlRoomGridController.openOwnGrid(editing: String?)`, which does nothing until Task 6.

- [ ] **Step 1: Failing tests:** `theSwitchHasDrawingsOnly` (no `2×2` text drawn; help and VoiceOver have the names),
  `ownGridsComeAfterALine`, `threeGridsDimThePlus` (help "Delete a grid first", a click does nothing), `theMenuOfAnOwnGrid`
  (Edit… and Delete; none on a fixed one), `aDragLeavesTheDrawing` (after `resize` the picture's rects are the saved ones),
  `theCountsAreCutFirst` (at 480 pt with three own grids the switch and `+` are whole).
- [ ] **Step 2: See them fail**, implement as 0V′ draws it, pass. Look at a picture of the header, dark and light.
- [ ] **Step 3: Run** `ControlRoomGridViewsTests`, `ControlRoomViewsTests`. **Commit** `feat(app): draw the layouts in the switch`.

### Task 6: The card

**Files:** create `Dialogs/OwnGridModel.swift`, `Views/ControlRoomOwnGridCard.swift`; modify `ControlRoomDialogs` (kind
`.ownGrid(OwnGridModel)`), `Views/ControlRoomWindow.swift`, `Grid/ControlRoomGridController.swift`, `ControlRoomText.swift`;
test `OwnGridModelTests.swift`, `ControlRoomOwnGridCardTests.swift`.

**Consumes:** Tasks 2, 3, 4, 5. **Produces:**

```swift
@MainActor @Observable final class OwnGridModel {
    init(shape: ControlRoomGridShape, editing: String?, leaving: @escaping (ControlRoomGridShape) -> Int)
    private(set) var shape: ControlRoomGridShape
    var isEditing: Bool { get }
    func turn(_ axis: ControlRoomGridShape.Axis)
    func canAddPane(to line: Int) -> Bool;  func addPane(to line: Int)
    func canTakePane(from line: Int) -> Bool; func takePane(from line: Int)   // the last one takes the line
    var canAddLine: Bool { get };           func addLine()
    func resize(to shape: ControlRoomGridShape)
    var note: String { get }   // "4 of 6 panes", "3 of 6 panes · 1 chat leaves the screen and keeps running"
}
```

- [ ] **Step 1: Failing model tests:** `addingEvensOnlyItsLine`, `aNewLineTakesAnEqualShare` (three lines at 0.36, 0.36,
  0.28 become 0.27, 0.27, 0.21, 0.25), `takingTheLastPaneTakesTheLine` (the others grow in proportion), `theLimits` (each of
  the spec's; two panes left: nothing to take), `turningKeepsTheCountsUpToTheLimit` (`[3, 1, 1]` columns ↔ rows; four
  columns of one become three rows and stay within two to six panes), `theNotes` (one and several chats).
- [ ] **Step 2: Pass them. Commit** `feat(app): build a grid of one's own`.
- [ ] **Step 3: Failing card tests** in an `OffscreenWindow`: Return saves and the grid is shown; Esc and Cancel change
  nothing; Delete only while editing; no key reaches a pane; the keyboard goes back; `+` with another card open does
  nothing; borders and crossings drag in the drawing, down to the smallest pane at the grid's present size; Tab reaches
  every control and VoiceOver reads "Column 2, one pane more".
- [ ] **Step 4: Implement** as 0V draws it (700 pt wide, drawing 580 × 376), on `ControlRoomDialogCard`; the drawing takes
  the grid's proportions within that box *(the plan's call: a wide grid must not look square)*. Look at it, dark and light,
  as columns, as rows and at six panes.
- [ ] **Step 5: Run** both suites, `ControlRoomDialogCardTests`, `ControlRoomGridControllerTests`. **Commit**
  `feat(app): add the card that builds a grid`.

### Task 7: Docs, the whole

- [ ] **Step 1:** `docs/control-room.md` (the panes' sizes, own grids, keys), `docs/testing.md` (new rows after the last CR
  number: borders with two working chats in Claude Code and Codex; a crossing and its pointer; a restart; an own grid made,
  edited, deleted; CR26, CR27 and CR35 speak of drawings), `CHANGELOG.md` under `### New` (one line each for sizes and own
  grids) and `### Improved` (the drawings), `CLAUDE.md`'s Control Room part, `README.md` only if it names the layouts. Remove
  the `TODO.md` line; mark the spec implemented with what was decided on the way.
- [ ] **Step 2:** the whole-branch review (Opus) with this Review Focus, then its fixes in one pass, then `make test` and
  `python3 -I scripts/release/test_release.py`: all pass.
- [ ] **Step 3: Commit** `docs: panes of any size in Control Room`. Then the user is asked before anything is installed.
