# Control Room Part 2b: The Grid Fills Itself — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Control Room's grid fills its unpinned panes with the live chats in Workdeck's tmux, keeps every pane the user set, gains a `2×1` layout, a chat panel that hides, and a working line without project names.

**Architecture:** `ControlRoomGrid` gains a pinned mark per slot (approach A); a pure `ControlRoomGridFill` decides what goes into automatic panes and which pane Open and a new chat take; `ControlRoomGridController` pins on the user's placements and runs the fill after every tmux read and every change of the tmux chats. The window hides the feed column by a toolbar button and ⌥⌘0, remembered in `UserDefaults`.

**Tech Stack:** Swift 6, SwiftUI, AppKit, Swift Testing, SwiftTerm (unchanged).

**Spec:** `specs/2026-12-16-control-room-2b-grid-fill-design.md` (with part 2's `specs/2026-12-16-control-room-2-terminals-design.md`, which it changes where it says so).

## Global Constraints

- Branch `feature/control-room`; no push; Conventional Commits, no `Co-Authored-By` or AI mentions (`CLAUDE.md` overrides any attribution reminder).
- Every `xcodebuild` takes `-skipPackagePluginValidation`. Targeted suites per task: `xcodebuild -skipPackagePluginValidation -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/<Suite> 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`.
- Tests take `UserDefaults` from `makeTestDefaults()` only; nothing in tests or the app writes `UserDefaults.standard` from a view (`@AppStorage` is not used).
- Tests never touch the `workdeck` tmux socket; no probe or program that activates itself or takes the user's keyboard.
- Stored: the layout, the pinned panes' session names (`controlRoom.grid.slots`, automatic panes saved as `""`), the pinned slots' numbers `controlRoom.grid.pinned` (0-based `[Int]`), and `controlRoom.chatPanelHidden` (`Bool`). Never a title or a terminal's text.
- Layout: raw value `2x1`, label `2×1`; the switch order `2×1 · 1 + 2 · 2×2 · 3×2`; the default stays `2×2`.
- UI strings, exactly: `Kept empty`; pin help `Pinned: the grid keeps this pane as you set it. Click to unpin` / `Pin: keep this chat here`; pin accessibility label `Unpin pane N` / `Pin pane N`; the panel button's label and help `Hide the chat panel (⌥⌘0)` / `Show the chat panel (⌥⌘0)` (label without the keys: `Hide the chat panel` / `Show the chat panel`); the shortcuts line gains `⌥⌘0 chat panel` after `⌘0 chat list`.
- SF Symbols: `pin.fill` (pinned, primary), `pin` (automatic, secondary, shown while the pointer is over the header); `sidebar.right` (the panel's toolbar button, after Needs you).
- The working line's text names chats by title alone (the project when the chat has no title); its spoken text keeps "in project".
- Pane look otherwise as part 2 and artboards 0, 2A, 0G; the new parts as artboard 0I (pin between the state and ⤢; a pinned empty pane: its header with the filled pin, "Kept empty" over "Show a chat…").

## Review Focus

1. **The fill must be stable.** It runs after every tmux read and every change of the chats' states (up to four times a second): a run on an unchanged world changes nothing, and a chat with newer activity never pushes out a shown one that is not idle. Test in Task 2 (`fillTwiceChangesNothing`, `aNewerWorkingChatDoesNotReplaceAShownOne`).
2. **The pane you type in.** The fill never replaces the pane with the keyboard, the zoomed pane, or a pane whose session has no chat yet (`/clear`'s gap); an ended pane that had the keyboard gave it up before it fills. Tests in Task 2 and Task 3.
3. **Upgrading from part 2.** Saved grids have no `controlRoom.grid.pinned`: every saved chat comes back pinned, so nothing the user placed moves. Test in Task 1 (`aGridSavedBeforePinsLoadsPinned`).
4. **Open with every automatic pane waiting on you.** Open must not push out a chat that needs you; it opens the picker. Test in Task 2 (`openNeverTakesAPaneThatNeedsYou`) and Task 3.
5. **Closing and reopening.** Automatic panes are never stored and come back empty, then fill; pinned ones come back as they were. Test in Task 3 (`automaticPanesAreNotStored`).

---

### Task 1: The grid model — `2×1`, pins and storage

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Grid/ControlRoomGrid.swift`
- Modify: `Workdeck/Features/ControlRoom/Grid/ControlRoomGridStore.swift`
- Modify: `Workdeck/Features/ControlRoom/Grid/ControlRoomGridView.swift` (`ControlRoomPaneArrangement.frame(of:layout:in:)`)
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridTests.swift`, `WorkdeckTests/ControlRoom/ControlRoomGridViewsTests.swift` (the arrangement's frames)

**Interfaces:**
- Produces:
  - `ControlRoomGridLayout` cases in this declaration order (it is `allCases`, the switch's order): `twoByOne = "2x1"` (2 slots, label `2×1`), `oneAndTwo`, `twoByTwo`, `threeByTwo`.
  - `ControlRoomGrid.init(layout:slots:pinned: Set<Int> = [])` (pinned numbers outside `0..<6` dropped); `private(set) var pinned: Set<Int>`; `func isPinned(_ slot: Int) -> Bool`; `mutating func setPinned(_ isPinned: Bool, _ slot: Int)` (ignores a slot out of range); `var automaticSlots: [Int]` (shown slots not pinned, in order); `mutating func forgetHiddenAutomatic()` (empties every unpinned slot past the layout's count); `keepOnly(_:)` also unpins every slot it empties (a pinned slot that was already empty stays pinned). `place` and `clear` leave pins alone.
  - `ControlRoomGridStore.save(_:)` writes the pinned slots' names (automatic ones as `""`) and `controlRoom.grid.pinned`; `load()` reads both; with no `controlRoom.grid.pinned` key every stored non-empty slot is pinned. `func loadChatPanelHidden() -> Bool`, `func saveChatPanelHidden(_ hidden: Bool)` (key `controlRoom.chatPanelHidden`, default `false`).
  - `ControlRoomPaneArrangement.frame(of:layout:in:)`: `2×1` is one row of two columns, each the full height.

- [ ] **Step 1: Write the failing tests** in `ControlRoomGridTests`:

```swift
@Test func twoByOneHasTwoSlotsAndComesFirst() {
    #expect(ControlRoomGridLayout.twoByOne.slotCount == 2)
    #expect(ControlRoomGridLayout.twoByOne.label == "2×1")
    #expect(ControlRoomGridLayout.twoByOne.rawValue == "2x1")
    #expect(ControlRoomGridLayout.allCases == [.twoByOne, .oneAndTwo, .twoByTwo, .threeByTwo])
    #expect(ControlRoomGrid().layout == .twoByTwo)
}

@Test func pinsBelongToSlotsAndPlacingLeavesThemAlone() {
    var grid = ControlRoomGrid(layout: .twoByTwo, slots: ["a", "b"], pinned: [0, 9])
    #expect(grid.pinned == [0])
    grid.place("b", in: 0)            // a swap
    #expect(grid.session(in: 0) == "b" && grid.session(in: 1) == "a")
    #expect(grid.isPinned(0) && !grid.isPinned(1))
    #expect(grid.automaticSlots == [1, 2, 3])
}

@Test func keepOnlyUnpinsTheSlotsItEmpties() {
    var grid = ControlRoomGrid(layout: .twoByTwo, slots: ["a", "gone", nil], pinned: [0, 1, 2])
    grid.keepOnly(["a"])
    #expect(grid.session(in: 1) == nil)
    #expect(grid.pinned == [0, 2])     // 2 was pinned empty: it stays
}

@Test func aSmallerLayoutForgetsHiddenAutomaticPanesOnly() {
    var grid = ControlRoomGrid(layout: .threeByTwo, slots: ["a", "b", "c", "d", "e", "f"], pinned: [4])
    grid.layout = .twoByOne
    grid.forgetHiddenAutomatic()
    #expect(grid.slots == ["a", "b", nil, nil, "e", nil])
}

@Test func onlyPinnedPanesAreStored() {
    let defaults = makeTestDefaults()
    let store = ControlRoomGridStore(defaults: defaults)
    store.save(ControlRoomGrid(layout: .twoByOne, slots: ["a", "b", nil], pinned: [0, 2]))
    #expect(defaults.stringArray(forKey: "controlRoom.grid.slots") == ["a", "", "", "", "", ""])
    #expect(defaults.array(forKey: "controlRoom.grid.pinned") as? [Int] == [0, 2])
    #expect(store.load() == ControlRoomGrid(layout: .twoByOne, slots: ["a"], pinned: [0, 2]))
}

@Test func aGridSavedBeforePinsLoadsPinned() {
    let defaults = makeTestDefaults()
    defaults.set("2x2", forKey: "controlRoom.grid.layout")
    defaults.set(["a", "", "b", "", "", ""], forKey: "controlRoom.grid.slots")
    #expect(ControlRoomGridStore(defaults: defaults).load().pinned == [0, 2])
}

@Test func theChatPanelsStateIsKept() {
    let store = ControlRoomGridStore(defaults: makeTestDefaults())
    #expect(store.loadChatPanelHidden() == false)
    store.saveChatPanelHidden(true)
    #expect(store.loadChatPanelHidden())
}
```

In `ControlRoomGridViewsTests`, beside the existing arrangement frame tests: `2×1` in a 1000 × 600 rect gives slot 0 at x 0 and slot 1 at x `(1000 + spacing) / 2`, both 600 high. Update `layoutsHaveTheirSlotsAndLabels` and any test that lists the layouts.

- [ ] **Step 2: Run `ControlRoomGridTests` and `ControlRoomGridViewsTests`;** expect compile errors (no `twoByOne`, no `pinned`).
- [ ] **Step 3: Implement** the Interfaces above. The store migrates by the key's absence (`defaults.object(forKey:) == nil`), not by an empty array.
- [ ] **Step 4: Run both suites;** expect PASS. Fix every other switch over the layout the compiler reports.
- [ ] **Step 5: Commit** `feat(app): add a two-pane layout and pinned panes to control room's grid`.

---

### Task 2: The fill — `ControlRoomGridFill`

**Files:**
- Create: `Workdeck/Features/ControlRoom/Grid/ControlRoomGridFill.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridFillTests.swift`

**Interfaces:**
- Consumes: Task 1's `ControlRoomGrid` (`automaticSlots`, `isPinned`, `place`), `ControlRoomTmuxChat` (`sessionName`, `status`, `lastActivity`, `isBlank`).
- Produces (`nonisolated enum ControlRoomGridFill`, pure):
  - `static func filled(_ grid: ControlRoomGrid, chats: [String: ControlRoomTmuxChat], ended: Set<String>, keyboard: Int?, zoomed: Int?) -> ControlRoomGrid` — spec §4.
  - `static func paneForOpen(in grid: ControlRoomGrid, chats: [String: ControlRoomTmuxChat], ended: Set<String>, keyboard: Int?) -> Int?` — spec §6, Open.
  - `static func paneForNew(in grid: ControlRoomGrid, ended: Set<String>) -> Int?` — spec §6, a new chat.
  - `ended` holds the sessions whose pane ended (part 2's R17, the controller's `isEnded`).

Rules (spec §4, §6), for the implementer to read with the spec:
- Candidates: `chats` not in any of the six slots; `status == .waiting` first, then the rest; each group by `lastActivity` newest first, then `sessionName`.
- Fill: shown automatic slots, in order, that are empty or hold an ended session, never `zoomed`, each take the next candidate.
- Give way: for each remaining candidate that waits, the shown automatic slot whose chat is idle (`status == .idle`, not blank, in `chats`), not `keyboard`, not `zoomed`, with the oldest `lastActivity`, takes it; stop when none is left.
- Open: the first empty shown automatic slot; else the first one with an ended session; else the idle one (as above) active longest ago; else the one whose chat is working or compacting (not blank) active longest ago; never `keyboard`, a pinned slot, a slot whose chat waits, or one whose session has no chat. `nil` when none.
- New chat: the first empty shown automatic slot, else the first with an ended session; `nil` otherwise.

- [ ] **Step 1: Write the failing tests** (a helper `chat(_ name:, _ status:, at minutesAgo:, blank: Bool = false)` builds a `ControlRoomTmuxChat` with `FeedChat` from the existing fixtures; `grid(_ slots:, pinned:)` builds a `2×2`):

```swift
@Test func emptyAutomaticPanesTakeWaitingChatsFirstThenTheNewest() {
    let chats = ["old": chat("old", .idle, at: 30), "new": chat("new", .working, at: 1), "ask": chat("ask", .waiting, at: 50)]
    let result = ControlRoomGridFill.filled(grid([nil, nil, nil, nil]), chats: chats, ended: [], keyboard: nil, zoomed: nil)
    #expect(result.slots.prefix(4) == ["ask", "new", "old", nil])
}

@Test func pinnedPanesAreNeverTouched() {
    let chats = ["a": chat("a", .waiting, at: 1)]
    let result = ControlRoomGridFill.filled(grid([nil, "x"], pinned: [0, 1]), chats: chats, ended: ["x"], keyboard: nil, zoomed: nil)
    #expect(result.session(in: 0) == nil && result.session(in: 1) == "x")
    #expect(result.session(in: 2) == "a")
}

@Test func anEndedAutomaticPaneTakesTheNextChat() {
    let chats = ["b": chat("b", .idle, at: 5)]
    let result = ControlRoomGridFill.filled(grid(["a", "x", "y", "z"]), chats: chats, ended: ["a"], keyboard: nil, zoomed: nil)
    #expect(result.session(in: 0) == "b")
}

@Test func aWaitingChatTakesTheIdlestAutomaticPane() {
    let chats = ["p": chat("p", .idle, at: 10), "q": chat("q", .idle, at: 40), "r": chat("r", .working, at: 90),
                 "s": chat("s", .idle, at: 60), "w": chat("w", .waiting, at: 1)]
    // s is idler than q but has the keyboard; r is older but works.
    let result = ControlRoomGridFill.filled(grid(["p", "q", "r", "s"]), chats: chats, ended: [], keyboard: 3, zoomed: nil)
    #expect(result.slots.prefix(4) == ["p", "w", "r", "s"])
}

@Test func nothingGivesWayToAChatThatDoesNotWait() {
    let chats = ["p": chat("p", .idle, at: 90), "n": chat("n", .working, at: 0)]
    let start = grid(["p"], pinned: [1, 2, 3])
    #expect(ControlRoomGridFill.filled(start, chats: chats, ended: [], keyboard: nil, zoomed: nil) == start)
}

@Test func theZoomedPaneAndAPaneWithoutAChatNeverGiveWay() {
    let chats = ["p": chat("p", .idle, at: 90), "b": chat("b", .idle, at: 99, blank: true), "w": chat("w", .waiting, at: 1)]
    // "gap" runs no chat (after /clear); p is zoomed; b is blank.
    let start = grid(["p", "gap", "b"], pinned: [3])
    let result = ControlRoomGridFill.filled(start, chats: chats, ended: [], keyboard: nil, zoomed: 0)
    #expect(result == start)
}

@Test func aChatRememberedInAHiddenPinnedSlotIsNotACandidate() {
    let start = ControlRoomGrid(layout: .twoByOne, slots: [nil, nil, nil, nil, "h"], pinned: [4])
    let result = ControlRoomGridFill.filled(start, chats: ["h": chat("h", .waiting, at: 1)], ended: [], keyboard: nil, zoomed: nil)
    #expect(result.session(in: 0) == nil)
}

@Test func fillTwiceChangesNothing() {
    let chats = ["a": chat("a", .idle, at: 9), "b": chat("b", .working, at: 2), "c": chat("c", .waiting, at: 4)]
    let once = ControlRoomGridFill.filled(grid([nil, nil]), chats: chats, ended: [], keyboard: nil, zoomed: nil)
    #expect(ControlRoomGridFill.filled(once, chats: chats, ended: [], keyboard: nil, zoomed: nil) == once)
}

@Test func aNewerWorkingChatDoesNotReplaceAShownOne() {
    let chats = ["a": chat("a", .idle, at: 90), "b": chat("b", .working, at: 0)]
    let start = grid(["a"], pinned: [1, 2, 3])
    #expect(ControlRoomGridFill.filled(start, chats: chats, ended: [], keyboard: nil, zoomed: nil) == start)
}

@Test func openTakesEmptyThenEndedThenIdlestThenOldestWorking() {
    let chats = ["i1": chat("i1", .idle, at: 5), "i2": chat("i2", .idle, at: 50), "w1": chat("w1", .working, at: 70), "w2": chat("w2", .working, at: 9)]
    #expect(ControlRoomGridFill.paneForOpen(in: grid(["i1", nil]), chats: chats, ended: [], keyboard: nil) == 1)
    #expect(ControlRoomGridFill.paneForOpen(in: grid(["i1", "e", "i2", "w1"]), chats: chats, ended: ["e"], keyboard: nil) == 1)
    #expect(ControlRoomGridFill.paneForOpen(in: grid(["i1", "w1", "i2", "w2"]), chats: chats, ended: [], keyboard: nil) == 2)
    #expect(ControlRoomGridFill.paneForOpen(in: grid(["w2", "w1", "i2", "i1"]), chats: chats, ended: [], keyboard: 2) == 3)
    #expect(ControlRoomGridFill.paneForOpen(in: grid(["w2", "w1"], pinned: [2, 3]), chats: chats, ended: [], keyboard: nil) == 1)
}

@Test func openNeverTakesAPaneThatNeedsYouThePinnedOrTheKeyboards() {
    let chats = ["a": chat("a", .waiting, at: 1), "b": chat("b", .waiting, at: 2), "k": chat("k", .idle, at: 99)]
    #expect(ControlRoomGridFill.paneForOpen(in: grid(["a", "b", "k", "x"], pinned: [3]), chats: chats, ended: [], keyboard: 2) == nil)
}

@Test func aNewChatTakesOnlyAnEmptyOrEndedAutomaticPane() {
    #expect(ControlRoomGridFill.paneForNew(in: grid(["a", nil], pinned: [1]), ended: []) == 2)
    #expect(ControlRoomGridFill.paneForNew(in: grid(["a", "e", "c", "d"], pinned: [0]), ended: ["a", "e"]) == 1)
    #expect(ControlRoomGridFill.paneForNew(in: grid(["a", "b", "c", "d"]), ended: []) == nil)
}
```

- [ ] **Step 2: Run `ControlRoomGridFillTests`;** expect compile errors.
- [ ] **Step 3: Implement** `ControlRoomGridFill` (`nonisolated`), using `ControlRoomGrid.place` for each assignment (a candidate is in no slot, so it replaces).
- [ ] **Step 4: Run it;** expect PASS.
- [ ] **Step 5: Commit** `feat(app): fill control room's automatic panes with live chats`.

---

### Task 3: The controller — pins, the fill, Open and new chats

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Grid/ControlRoomGridController.swift`
- Modify: `Workdeck/Features/ControlRoom/ControlRoomController.swift` (a hook when `tmuxChats` changes)
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridControllerTests.swift`

**Interfaces:**
- Consumes: Task 1 (`pinned`, `setPinned`, `forgetHiddenAutomatic`, `keepOnly`), Task 2 (`filled`, `paneForOpen`, `paneForNew`).
- Produces:
  - `ControlRoomController.onTmuxChatsChange: (() -> Void)?` (`@ObservationIgnored`), called in `rebuildRows()` right after `tmuxChats` changes.
  - `ControlRoomGridController.togglePin(_ slot: Int)` (the header's pin); `isPinned(_ slot: Int) -> Bool` passes through for the views.
  - Pinned by the controller: a pick and a drop (`put`), "Leave pane N empty" (`choose(.leaveEmpty)`: clear, then pin), Open's placement in `show(session:isNew: false)`. `place(_:in:)` stays neutral (no pin change); `show(isNew: true)` leaves its pane automatic.
  - The fill runs (only while open, after the opening's prune) at every tmux read, at `onTmuxChatsChange`, after `clientEnded`, and after every user action that changes the grid: `choose`, `drop`, `show`, `togglePin`, `setLayout` (which first calls `forgetHiddenAutomatic()`). A chat a pick pushed out of its pane is a candidate again and goes into a free automatic pane. `ended` for it is the on-screen sessions for which `isEnded` holds. It never changes a pinned slot, so it saves nothing; every pin change saves.
  - `show(session:isNew:)` (spec §6): on screen → as now; else Open takes `paneForOpen`, places, pins and focuses it, or opens the picker as now when `nil`; a new chat takes `paneForNew` and focuses it, or is only listed (no `bringForward`) when `nil`. Part 2's `firstEndedSlot` goes.
  - `windowOpenChanged(true)` still reloads the stored grid, so automatic panes start empty.

- [ ] **Step 1: Write the failing tests** (the suite's `make(chats:grid:open:)` opens the window and lets the first tmux read run, so the fill has run by the time a test looks):

```swift
@Test func openingFillsEmptyPanesWithLiveChats() async {
    let (controller, room) = await make(chats: ["a": .idle, "b": .waiting])
    #expect(controller.grid.session(in: 0) == "b")
    #expect(controller.grid.session(in: 1) == "a")
    #expect(controller.grid.pinned.isEmpty)
    room.isOpen = false
}

@Test func automaticPanesAreNotStored() async {
    let saved = ControlRoomGrid(layout: .twoByTwo, slots: ["p"], pinned: [0])
    let (controller, room) = await make(chats: ["p": .idle, "a": .idle], grid: saved)
    #expect(controller.grid.session(in: 1) == "a")
    #expect(stored() == saved)
    room.isOpen = false
    room.isOpen = true
    #expect(controller.grid.session(in: 1) == nil)       // reloaded from the store
    await room.settle()
    #expect(controller.grid.session(in: 1) == "a")       // filled again after the read
    room.isOpen = false
}

@Test func aPickAndADropPinTheirPaneOnly() async {
    let (controller, room) = await make(chats: ["a": .idle, "b": .idle, "c": .idle])
    controller.openPicker(for: 3)
    // The opening filled a, b, c into panes 1–3 (same activity: by name); pane 4 is empty.
    controller.choose(.chat("a"))                        // a swaps into pane 4
    #expect(controller.grid.session(in: 3) == "a" && controller.grid.pinned == [3])
    #expect(controller.drop(["b"], in: 2))               // b and c swap
    #expect(controller.grid.session(in: 2) == "b" && controller.grid.session(in: 1) == "c")
    #expect(controller.grid.pinned == [2, 3])
    room.isOpen = false
}

@Test func leavingAPaneEmptyPinsItEmpty() async {
    let (controller, room) = await make(chats: ["a": .idle])
    controller.openPicker(for: 0)
    controller.choose(.leaveEmpty)
    #expect(controller.grid.session(in: 0) == nil && controller.grid.isPinned(0))
    #expect(controller.grid.session(in: 1) == "a")       // the fill went on to the next automatic pane
    room.isOpen = false
}

@Test func unpinningAnEmptyPaneLetsItFill() async {
    let saved = ControlRoomGrid(layout: .twoByOne, slots: [], pinned: [0, 1])
    let (controller, room) = await make(chats: ["a": .idle], grid: saved)
    #expect(controller.grid.session(in: 0) == nil)
    controller.togglePin(0)
    #expect(controller.grid.session(in: 0) == "a" && !controller.grid.isPinned(0))
    room.isOpen = false
}

@Test func aChatThatComesToWaitTakesAnIdlePaneAsItsStateChanges() async {
    let saved = ControlRoomGrid(layout: .twoByOne, slots: ["p"], pinned: [0])
    let (controller, room) = await make(chats: ["p": .idle, "i": .idle, "w": .working], grid: saved)
    // Same activity, so by name: i is shown, w waits in the list.
    #expect(controller.grid.session(in: 1) == "i")
    fixture.lists.claude = fixture.lists.claude.map { $0.id == "w" ? session("w", status: .waiting) : $0 }
    await room.settle()
    #expect(controller.grid.session(in: 1) == "w")       // i, idle, gave way
    room.isOpen = false
}

@Test func openPinsThePaneItTakes() async {
    let saved = ControlRoomGrid(layout: .twoByOne, slots: ["p"], pinned: [0])
    let (controller, room) = await make(chats: ["p": .idle, "a": .idle, "b": .idle], grid: saved)
    #expect(controller.grid.session(in: 1) == "a")
    #expect(controller.show(session: "b", isNew: false))
    #expect(controller.grid.session(in: 1) == "b" && controller.grid.isPinned(1))
    #expect(controller.focusRequest == 1)
    room.isOpen = false
}

@Test func openWithEveryAutomaticPaneWaitingOpensThePicker() async {
    let saved = ControlRoomGrid(layout: .twoByOne, slots: ["p"], pinned: [0])
    let (controller, room) = await make(chats: ["p": .idle, "w": .waiting, "x": .idle], grid: saved)
    #expect(controller.grid.session(in: 1) == "w")
    #expect(controller.show(session: "x", isNew: false))
    #expect(controller.pickerSlot != nil && controller.pickerPreselect == "x")
    room.isOpen = false
}

@Test func aNewChatDoesNotTakeAPinnedEndedPane() async { /* a pinned pane whose client ended and session is gone; show(isNew: true) leaves it and returns true without bringForward when no automatic pane is free */ }

@Test func theFillLeavesTheKeyboardWhereItIs() async { /* keyboardSlot on an idle automatic pane; a chat comes to wait; another idle pane gives way, the keyboard's does not, keyboardSlot unchanged */ }

@Test func aSmallerLayoutForgetsItsHiddenAutomaticPanesAndALargerOneFills() async { /* 2×2 filled, setLayout(.twoByOne), then .twoByTwo: slots 2–3 refill from the candidates */ }
```

The last three are named with their scenario; write them in the suite's style with exact assertions.

**Existing tests in this suite:** `make` now fills empty panes after the first read. Every test whose setup relies on a pane staying empty (`showPlacesAChatInTheFirstEmptyPane`, `countsAreOnScreenTotalAndWaitingOffScreen`, `showTakesTheFirstEndedPaneWhenNoneIsEmpty`, …) either pins its arrangement through `make(grid:)` (pinned empty where it needs an empty pane) or is rewritten to the new rule (R25's ended pane is now only an automatic one). Never loosen an assertion to make a test pass; list each changed test and why in the report.

- [ ] **Step 2: Run `ControlRoomGridControllerTests`;** expect failures and compile errors.
- [ ] **Step 3: Implement** the Interfaces above.
- [ ] **Step 4: Run `ControlRoomGridControllerTests`, `ControlRoomGridFillTests`, `ControlRoomGridTests`, `ControlRoomControllerTests`;** expect PASS.
- [ ] **Step 5: Commit** `feat(app): let control room's grid fill itself and keep pinned panes`.

---

### Task 4: The pin in the panes

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Grid/ControlRoomPaneView.swift` (`ControlRoomPaneHeader`, `ControlRoomEmptyPane`, `ControlRoomSessionPane`)
- Modify: `Workdeck/Features/ControlRoom/Grid/ControlRoomGridView.swift` (passing the pin through)
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomText.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridViewsTests.swift`

**Interfaces:**
- Consumes: Task 3's `isPinned(_:)` and `togglePin(_:)`.
- Produces: `ControlRoomPaneHeader(…, isPinned: Bool, onTogglePin: () -> Void)`; the pin is a trailing part (`ControlRoomHeaderPartKey` `.trailing`) between the state and ⤢, of a fixed width like `zoomWidth`; the empty pane's header shows the same pin at its trailing end; `ControlRoomText.paneKeptEmpty = "Kept empty"`, `pinHelp(isPinned:)`, `pinLabel(isPinned:number:)`.

- [ ] **Step 1: Write the failing tests:** the header lays the pin out between the state and ⤢ and never shrinks the project before the title (as the existing header layout tests do, now with the pin); the pin's label and help for pinned and automatic panes match Global Constraints; a pinned empty pane says "Kept empty", an automatic one "Empty"; the automatic pin is hidden until hover (the view's hover state as the existing hover tests reach it, or the pure helper that decides its opacity).
- [ ] **Step 2: Run `ControlRoomGridViewsTests`;** expect failures.
- [ ] **Step 3: Implement.** The header tracks hover with `.onHover` on itself; the pin uses `.buttonStyle(.borderless)` and `.help`, as ⤢ does.
- [ ] **Step 4: Run `ControlRoomGridViewsTests`;** expect PASS.
- [ ] **Step 5: Commit** `feat(app): show and toggle a pane's pin in control room`.

---

### Task 5: The chat panel and the working line

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomWindow.swift`
- Modify: `Workdeck/Features/ControlRoom/Grid/ControlRoomGridController.swift` (`isChatPanelHidden`, `toggleChatPanel()`)
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomText.swift` (the shortcuts line, the panel's strings)
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomFeedLines.swift` (`ControlRoomWorkingLine.text`)
- Test: `WorkdeckTests/ControlRoom/ControlRoomViewsTests.swift`, `WorkdeckTests/ControlRoom/ControlRoomGridControllerTests.swift`, the working line's existing tests

**Interfaces:**
- Consumes: Task 1's `loadChatPanelHidden` / `saveChatPanelHidden`.
- Produces: `ControlRoomGridController.isChatPanelHidden` (observed, loaded at `init`), `toggleChatPanel()` (saves); `ControlRoomWindow.railBelow(chatPanelHidden: Bool) -> CGFloat` (`railBelow` when shown, `railBelow - feedWidth` when hidden); a hidden ⌥⌘0 button beside `ControlRoomRailKey`; the toolbar's `sidebar.right` button after Needs you.

- [ ] **Step 1: Write the failing tests:**

```swift
@Test func theChatPanelHidesAndIsRemembered() async {
    let (controller, room) = await make()
    #expect(!controller.isChatPanelHidden)
    controller.toggleChatPanel()
    #expect(controller.isChatPanelHidden)
    #expect(ControlRoomGridStore(defaults: defaults).loadChatPanelHidden())
    room.isOpen = false
}

@Test func theRailWidthCountsTheChatPanelOnlyWhenShown() {
    #expect(ControlRoomWindow.railBelow(chatPanelHidden: false) == 1130)
    #expect(ControlRoomWindow.railBelow(chatPanelHidden: true) == 1130 - 368)
}

@Test func theShortcutsLineNamesTheChatPanel() {
    #expect(ControlRoomText.shortcutsLine(for: .twoByOne) == "⌥1–2 focus a pane · ⌥Z zoom · ⌥N next that needs you · ⌘0 chat list · ⌥⌘0 chat panel")
}

@Test func theWorkingLineLeavesTheProjectOut() {
    let one = ControlRoomWorkingLine([chat(project: "Workdeck", title: "Review screen", status: .working)])
    #expect(one?.text == "Review screen is working")
    #expect(one?.spoken == "Review screen in Workdeck is working")
    let untitled = ControlRoomWorkingLine([chat(project: "Workdeck", title: nil, status: .working)])
    #expect(untitled?.text == "Workdeck is working")
}
```

Plus a window test in the suite's existing style: with the panel hidden the feed is not in the window, and the toolbar button's label is `Show the chat panel`. Update the working line's existing tests that expect `Workdeck › …`.

- [ ] **Step 2: Run the suites;** expect failures.
- [ ] **Step 3: Implement.** The window reads `grid.isChatPanelHidden`; the narrow check uses the width and `railBelow(chatPanelHidden:)`, re-evaluated when either changes (`onGeometryChange(for: CGFloat.self)` for the width, compared in an `onChange` of the panel's state too). The picker's scrim overlay stays on the feed only while it shows. The window's minimum width stays 940.
- [ ] **Step 4: Run the suites;** expect PASS.
- [ ] **Step 5: Commit** `feat(app): hide control room's chat panel and shorten its working line`.

---

### Task 6: Documentation

**Files:**
- Modify: `docs/control-room.md`, `docs/testing.md`, `CHANGELOG.md`, `CLAUDE.md`, `TODO.md`, `specs/2026-12-16-control-room-2b-grid-fill-design.md` (status)

- [ ] **Step 1:** `docs/control-room.md`: the grid fills itself, pinned and automatic panes, the pin, "Kept empty", `2×1`, hiding the chat panel (⌥⌘0), the shorter working line.
- [ ] **Step 2:** `docs/testing.md`: CR31 the grid fills on opening; CR32 a chat that comes to wait takes an idle pane, never the one you type in; CR33 pin and unpin, a pinned empty pane; CR34 Open takes an automatic pane and pins it; CR35 `2×1` and ⌥1–2; CR36 hiding the chat panel, ⌥⌘0 on a Russian layout, the rail while hidden, kept after a restart; CR37 the working line without projects. Each row as the CR19–CR30 rows are written (steps, expected).
- [ ] **Step 3:** `CHANGELOG.md` under Unreleased: rewrite the Control Room line so the grid fills itself with your live chats and keeps the panes you pin, offers a two-pane layout, and the chat panel can be hidden. `CLAUDE.md`'s Control Room `Grid/` paragraph: `ControlRoomGridFill`, pins and their keys, `controlRoom.chatPanelHidden`, ⌥⌘0, `2×1`. `TODO.md` item 22: part 2b done. The spec's status: Implemented.
- [ ] **Step 4: Commit** `docs: describe control room's self-filling grid and hidden chat panel`.
