# Control Room: A Wider Chat Panel — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** the chat panel on Control Room's right can be dragged wider by its left border, 368–640 pt, remembered.

**Architecture:** a pure `ControlRoomChatPanelWidth` enum holds the limits and the arithmetic (clamp, shown width for a
window width, a drag's result); `ControlRoomGridStore` stores the width beside `chatPanelHidden`;
`ControlRoomGridController` holds it live; `ControlRoomWindow` replaces the panel's `Divider()` with a handle view and
frames the feed with the shown width.

**Tech Stack:** Swift 6, SwiftUI (macOS 26), Swift Testing.

**Spec:** `specs/2026-12-21-control-room-chat-panel-width-design.md`

## Global Constraints

- Limits: minimum 368 pt (`ControlRoomWindow.feedWidth`, unchanged), maximum 640 pt.
- Shown width: `min(stored, max(368, windowWidth − 762))`; 762 = `ControlRoomWindow.railBelow` (1130) − 368.
- `railBelow` (1130), `railBelow(chatPanelHidden:)` and `ControlRoomWindow.minWidth` (940) do not change.
- `UserDefaults` key `controlRoom.chatPanelWidth`, a number of points; missing or unreadable reads as 368; any read or
  written value is clamped to 368…640 (NaN and infinities read as 368).
- The divider stays a 1 pt line as drawn; the grab area is 8 pt centred on it, pointer `.pointerStyle(.columnResize)`.
- The width follows the drag live and is stored only when the drag ends.
- Hiding the panel keeps the stored width.
- Build and test with `-skipPackagePluginValidation`; targeted suites only.

## Review Focus

1. A drag that starts while a narrow window caps the panel: the panel must not jump; the drag starts from the shown
   width (Task 1, `aDragStartsFromTheShownWidth`).
2. A stored value that is garbage (negative, NaN, 10 000): reads as a clamped width, never a broken layout (Task 1,
   `aStoredWidthIsClamped`).
3. A wide stored width in a window under 1130 pt: the panel is 368 and the list goes to its rail exactly as today
   (Task 2, `aWidePanelShrinksBeforeTheListRails`).
4. The handle must sit above both the feed and the grid's edge, so a press on it drags rather than reaching a pane or
   the feed (Task 2, `draggingThePanelsBorderWidensIt`).
5. Hiding and showing the panel: the width comes back (Task 1, `theWidthOutlivesHidingThePanel`).

---

### Task 1: The width's rules, store and live state

**Files:**
- Create: `Workdeck/Features/ControlRoom/Views/ControlRoomChatPanelWidth.swift`
- Modify: `Workdeck/Features/ControlRoom/Grid/ControlRoomGridStore.swift`,
  `Workdeck/Features/ControlRoom/Grid/ControlRoomGridController.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridTests.swift`, `WorkdeckTests/ControlRoom/ControlRoomGridControllerTests.swift`

**Interfaces:**
- Produces:
  - `nonisolated enum ControlRoomChatPanelWidth` with `static let minimum: CGFloat = 368` (`ControlRoomWindow.feedWidth`
    becomes `ControlRoomChatPanelWidth.minimum`), `static let maximum: CGFloat = 640`,
    `static func clamped(_ width: CGFloat) -> CGFloat`,
    `static func shown(stored: CGFloat, windowWidth: CGFloat) -> CGFloat`,
    `static func dragged(from shownWidth: CGFloat, by translation: CGFloat, windowWidth: CGFloat) -> CGFloat`
    (a drag to the left is a negative translation and widens; the result is clamped to
    `minimum…min(maximum, max(minimum, windowWidth − 762))`).
  - `ControlRoomGridStore.loadChatPanelWidth() -> CGFloat`, `saveChatPanelWidth(_ width: CGFloat)`.
  - `ControlRoomGridController.chatPanelWidth: CGFloat` (`private(set)`, observed),
    `func resizeChatPanel(to width: CGFloat)` (clamped, memory only),
    `func chatPanelResizeEnded()` (stores the current width).

- [ ] **Step 1: Write the failing tests**

In `ControlRoomGridTests`:
```swift
@Test func theChatPanelsWidthIsKept() {
    let store = ControlRoomGridStore(defaults: makeTestDefaults())
    #expect(store.loadChatPanelWidth() == 368)
    store.saveChatPanelWidth(520)
    #expect(store.loadChatPanelWidth() == 520)
}

@Test func aStoredWidthIsClamped() {
    let defaults = makeTestDefaults()
    let store = ControlRoomGridStore(defaults: defaults)
    for (stored, read) in [(-5.0, 368.0), (10_000, 640), (.nan, 368), (.infinity, 368)] as [(Double, CGFloat)] {
        defaults.set(stored, forKey: "controlRoom.chatPanelWidth")
        #expect(store.loadChatPanelWidth() == read)
    }
    defaults.set("wide", forKey: "controlRoom.chatPanelWidth")
    #expect(store.loadChatPanelWidth() == 368)
    store.saveChatPanelWidth(900)
    #expect(store.loadChatPanelWidth() == 640)
}

@Test func theShownWidthLeavesTheGridItsRoom() {
    typealias W = ControlRoomChatPanelWidth
    #expect(W.shown(stored: 640, windowWidth: 1600) == 640)
    #expect(W.shown(stored: 640, windowWidth: 1402) == 640)
    #expect(W.shown(stored: 640, windowWidth: 1300) == 538)
    #expect(W.shown(stored: 640, windowWidth: 1130) == 368)
    #expect(W.shown(stored: 640, windowWidth: 940) == 368)
    #expect(W.shown(stored: 400, windowWidth: 1600) == 400)
    #expect(W.shown(stored: 100, windowWidth: 1600) == 368)
}

@Test func aDragStartsFromTheShownWidth() {
    typealias W = ControlRoomChatPanelWidth
    #expect(W.dragged(from: 368, by: -100, windowWidth: 1600) == 468)
    #expect(W.dragged(from: 368, by: -400, windowWidth: 1600) == 640)
    #expect(W.dragged(from: 500, by: 300, windowWidth: 1600) == 368)
    // A narrow window caps the drag where the shown width is capped.
    #expect(W.dragged(from: 438, by: -100, windowWidth: 1200) == 438)
    #expect(W.dragged(from: 438, by: 20, windowWidth: 1200) == 418)
}
```

In `ControlRoomGridControllerTests` (beside `theChatPanelHidesAndIsRemembered`, same setup):
```swift
@Test func theChatPanelsWidthFollowsADragAndIsStoredWhenItEnds() async {
    // controller over `defaults` as in theChatPanelHidesAndIsRemembered
    #expect(controller.chatPanelWidth == 368)
    controller.resizeChatPanel(to: 500)
    #expect(controller.chatPanelWidth == 500)
    #expect(ControlRoomGridStore(defaults: defaults).loadChatPanelWidth() == 368)
    controller.resizeChatPanel(to: 2000)
    #expect(controller.chatPanelWidth == 640)
    controller.chatPanelResizeEnded()
    #expect(ControlRoomGridStore(defaults: defaults).loadChatPanelWidth() == 640)
}

@Test func theWidthOutlivesHidingThePanel() async {
    // controller over `defaults`; a second controller made over the same defaults reads it back
    controller.resizeChatPanel(to: 480)
    controller.chatPanelResizeEnded()
    controller.toggleChatPanel()
    controller.toggleChatPanel()
    #expect(controller.chatPanelWidth == 480)
    // a new controller over the same defaults: chatPanelWidth == 480
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `xcodebuild -skipPackagePluginValidation -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/ControlRoomGridTests -only-testing:WorkdeckTests/ControlRoomGridControllerTests 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`
Expected: build errors (`ControlRoomChatPanelWidth`, `loadChatPanelWidth`, `chatPanelWidth` unknown).

- [ ] **Step 3: Implement** the enum, the store's two methods (key `controlRoom.chatPanelWidth`, read with
  `defaults.object(forKey:) as? Double`, anything else or non-finite → 368) and the controller's property (loaded in
  `init` beside `isChatPanelHidden`) and two methods. `ControlRoomWindow.feedWidth` stays as a name for the minimum.

- [ ] **Step 4: Run the same command.** Expected: `** TEST SUCCEEDED **`, every test of both suites passing.

- [ ] **Step 5: Commit** `feat(app): keep a width for control room's chat panel`

### Task 2: The handle, the window and the docs

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomChatPanelWidth.swift` (add the handle view),
  `Workdeck/Features/ControlRoom/Views/ControlRoomWindow.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridViewsTests.swift`
- Docs: `docs/control-room.md`, `docs/testing.md`, `CLAUDE.md`, `CHANGELOG.md`, the spec's status line

**Interfaces:**
- Consumes: Task 1's `ControlRoomChatPanelWidth`, `chatPanelWidth`, `resizeChatPanel(to:)`, `chatPanelResizeEnded()`.
- Produces: `struct ControlRoomChatPanelHandle: View` (`let shownWidth: CGFloat`, `let windowWidth: CGFloat`,
  `let resize: (CGFloat) -> Void`, `let ended: () -> Void`): a `Divider()` with an 8 pt wide clear, hit-testable
  overlay centred on it, `.pointerStyle(.columnResize)`, a `DragGesture(minimumDistance: 1, coordinateSpace: .global)`
  that remembers the shown width at its start and calls `resize(ControlRoomChatPanelWidth.dragged(from:by:windowWidth:))`
  on each change and `ended()` at its end; `.zIndex(1)` in the window's `HStack` so it draws over the feed's first
  points; accessibility hidden, like the divider it replaces.

- [ ] **Step 1: Write the failing hosted tests** (in the `// MARK: Hosted` part, with `Self.show` and `make`)

```swift
@Test func aStoredWidthWidensTheFeed() async throws {
    // defaults hold controlRoom.chatPanelWidth = 520 before `make`; window 1400 × 900
    // expectSoon: feed width (Self.feedScrollView) ≈ 520 (±1), its right edge at the window's
}

@Test func aWidePanelShrinksBeforeTheListRails() async throws {
    // stored 640; window 1300: feed ≈ 538 and the list not a rail (sidebarWidth > railWidth + 1)
    // setContentSize 1100: feed ≈ 368 and the list a rail (≈ railWidth)
    // setContentSize 1600: feed ≈ 640 and the list back
}

@Test func draggingThePanelsBorderWidensIt() async throws {
    // window 1400; the press at the feed's minX − 0.5, midY: window.sendEvent leftMouseDown, leftMouseDragged
    // 60 pt left, 120 pt left, leftMouseUp (NSEvent.mouseEvent with window.windowNumber)
    // expectSoon: grid.chatPanelWidth ≈ 488 and the feed ≈ 488; the store reads 488 after the up
}
```
The existing `theFeedIsBesideTheGridAndANarrowWindowRailsTheList` and
`aHiddenChatPanelLeavesTheFeedOutAndKeepsTheListWideDownTo762` keep passing unchanged (no stored width).

- [ ] **Step 2: Run them to see them fail**

Run: `xcodebuild -skipPackagePluginValidation -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/ControlRoomGridViewsTests 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`
Expected: the three new tests fail (the feed stays 368).

- [ ] **Step 3: Implement.** In `ControlRoomWindow`: `@State private var windowWidth: CGFloat = 0`, set by an
  `onGeometryChange(for: CGFloat.self)` on the split view beside the existing one; the panel's `Divider()` becomes
  `ControlRoomChatPanelHandle(shownWidth: shown, windowWidth: windowWidth, resize: grid.resizeChatPanel, ended:
  grid.chatPanelResizeEnded)`; the feed's frame is `shown = ControlRoomChatPanelWidth.shown(stored:
  grid.chatPanelWidth, windowWidth: windowWidth)` (368 until the width is measured).

- [ ] **Step 4: Run the same command, then `ControlRoomComposerViewTests` and `ControlRoomQuickAnswerViewTests`.**
  Expected: `** TEST SUCCEEDED **` for each.

- [ ] **Step 5: Docs.**
  - `docs/control-room.md`, the panel's line: "Drag the border between the grid and the chat panel to widen the panel,
    368–640 pt; the width is kept. In a narrow window the panel narrows first, then the list goes to its rail."
  - `docs/testing.md`: a row `CR53 | Chat panel width` after CR52: drag the border left and right, hide and show the
    panel, quit and start Workdeck, narrow the window below 1300 pt and 1130 pt → the panel follows the pointer between
    368 and 640, the pointer is ↔ over the border, the width comes back after hiding and after the restart, a narrow
    window narrows the panel before the list goes to its rail.
  - `CLAUDE.md`: beside `controlRoom.chatPanelHidden`, "and the chat panel's width under `controlRoom.chatPanelWidth`
    (368–640 pt, dragged by its border)".
  - `CHANGELOG.md` line 8 (the Control Room entry): "the chat panel on the right can be hidden (toolbar button or ⌥⌘0)
    to give the terminals its width" → add "or widened by dragging its border".
  - The spec's status: `Implemented, 2026-12-21`.

- [ ] **Step 6: Commit** `feat(app): drag control room's chat panel wider`
