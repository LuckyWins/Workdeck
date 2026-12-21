# Control Room: Closing a Chat From Its Pane — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a × in a grid pane's header ends the pane's chat by ending its tmux session: at once when the chat is idle
with an empty box, after a confirmation otherwise.

**Architecture:** a pure `ControlRoomPaneClose.decide` turns the chat's state and a steady screen reading into "now" or
"ask, because …"; the writer gains a read-only `readComposer(sessionID:)`; `WorkdeckTmuxing` gains
`endSession(name:)`; `ControlRoomGridController.close(_:)` decides, asks through an observed `closeConfirmation`, ends
the session and empties the pane; the pane header draws × and the window shows the alert.

**Tech Stack:** Swift 6, SwiftUI (macOS 26), tmux, Swift Testing.

**Spec:** `specs/2026-12-21-control-room-pane-close-design.md`

## Global Constraints

- Active (asks): status `working`, `compacting` or `waiting`; or idle with a screen that is not `promptEmpty` in two
  agreeing captures (`promptWithDraft`, `unknown`, a menu, copy mode, no capture, no chat known).
- Copy, exact: help "End this chat"; alert title "End this chat?"; reasons "The agent is working.", "The chat is
  waiting for your answer.", "Text you typed in it has not been sent.", "Workdeck could not read its screen."; then
  " Ending it stops the agent and closes its terminal. You can continue the chat later from Chats."; buttons
  "End Chat" (destructive, the default) and "Cancel".
- Ending is `WorkdeckTmux.killSession(name:)` (`kill-session -t =<name>`) on Workdeck's tmux server; the session name
  is the only argument; checked right before: the pane still shows that session.
- After: the pane is empty at once (`clear`), a pinned pane stays pinned (kept empty), the keyboard leaves it, the
  fill refills an automatic pane and never with the session just ended.
- An ended pane's × only empties it, no tmux call, no question. An empty pane has no ×.
- Log: `WorkdeckLog.controlRoom`, the action and the pane's number only; never a session name, ID or title.
- × sits after ⤢, `xmark` at ⤢'s size and color; its width counts in the header's fixed widths.
- Build and test with `-skipPackagePluginValidation`; targeted suites per task.

## Review Focus

1. A second click on × while the first close is still reading the screen or waiting for tmux: one close, one alert at
   most (Task 2, `aSecondClickWhileClosingDoesNothingMore`).
2. The chat in the pane changes between the click and "End Chat" (another chat dropped in, the pane emptied): nothing
   is ended (Task 2, `aPaneThatChangedBeforeTheConfirmationEndsNothing`).
3. The fill right after a close: the ended session never comes back into the pane before tmux forgets it (Task 2,
   `theClosedChatIsNotPlacedAgain`).
4. tmux fails to end the session: the pane keeps its chat, nothing claims it ended (Task 2,
   `aFailedEndLeavesThePane`).
5. A chat in a zoomed pane or the pane with the keyboard: after the close the zoom and the keyboard are let go (Task 2,
   `closingTheZoomedPaneWithTheKeyboardLetsBothGo`).

---

### Task 1: The decision, the screen reading and the texts

**Files:**
- Create: `Workdeck/Features/ControlRoom/Grid/ControlRoomPaneClose.swift`
- Modify: `Workdeck/Features/ControlRoom/Writing/ControlRoomWriter.swift`, `Workdeck/Features/ControlRoom/Views/ControlRoomText.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomPaneCloseTests.swift` (new), `WorkdeckTests/ControlRoom/ControlRoomWriterTests.swift`

**Interfaces:**
- Produces:
  - `nonisolated enum ControlRoomPaneClose: Equatable, Sendable { case now; case ask(Reason) }` with
    `nonisolated enum Reason: Equatable, Sendable { case working, waitingForYou, draft, unreadable }` and
    `static func decide(status: SessionStatus?, screen: ChatScreen?) -> ControlRoomPaneClose`.
  - `ControlRoomWriter.readComposer(sessionID: String) async -> ChatScreen?` — reads only; `nil` when the chat is
    unknown, not in tmux, has no process, its pane is not found or is shared (`sharesPane`), the pane is in copy mode
    or its mode cannot be told, or a capture fails; else the steady screen (`.unknown` when the two captures differ).
  - `ControlRoomText.paneCloseHelp`, `paneCloseTitle`, `paneCloseConfirm`, `paneCloseCancel`,
    `static func paneCloseMessage(_ reason: ControlRoomPaneClose.Reason) -> String`.

- [ ] **Step 1: Write the failing tests**

`ControlRoomPaneCloseTests` (pure):
```swift
@Test func aWorkingOrWaitingChatAsks() {
    #expect(ControlRoomPaneClose.decide(status: .working, screen: .promptEmpty) == .ask(.working))
    #expect(ControlRoomPaneClose.decide(status: .compacting, screen: .promptEmpty) == .ask(.working))
    #expect(ControlRoomPaneClose.decide(status: .waiting, screen: .promptEmpty) == .ask(.waitingForYou))
}
@Test func anIdleChatClosesOnlyWithAnEmptyBox() {
    #expect(ControlRoomPaneClose.decide(status: .idle, screen: .promptEmpty) == .now)
    #expect(ControlRoomPaneClose.decide(status: .idle, screen: .promptWithDraft) == .ask(.draft))
    #expect(ControlRoomPaneClose.decide(status: .idle, screen: .unknown) == .ask(.unreadable))
    #expect(ControlRoomPaneClose.decide(status: .idle, screen: nil) == .ask(.unreadable))
    #expect(ControlRoomPaneClose.decide(status: nil, screen: .promptEmpty) == .ask(.unreadable))
}
@Test func theAlertsWords() {
    #expect(ControlRoomText.paneCloseHelp == "End this chat")
    #expect(ControlRoomText.paneCloseTitle == "End this chat?")
    #expect(ControlRoomText.paneCloseConfirm == "End Chat")
    #expect(ControlRoomText.paneCloseMessage(.working) == "The agent is working. Ending it stops the agent and closes its terminal. You can continue the chat later from Chats.")
    #expect(ControlRoomText.paneCloseMessage(.waitingForYou).hasPrefix("The chat is waiting for your answer. "))
    #expect(ControlRoomText.paneCloseMessage(.draft).hasPrefix("Text you typed in it has not been sent. "))
    #expect(ControlRoomText.paneCloseMessage(.unreadable).hasPrefix("Workdeck could not read its screen. "))
}
```
A menu screen (`.permission`, `.question`) for an idle chat is `.ask(.unreadable)` too: add it to the second test with
a menu value the file's fixtures already build (`ChatScreen.recognize(Screens.bash, agent: .claudeCode)`).

`ControlRoomWriterTests` (with the suite's `place` and `Screens`):
```swift
@Test func readComposerReadsTheBoxAndNeverWrites() async {
    place("empty", pid: 21, screens: [Screens.empty])
    place("draft", pid: 22, screens: [Screens.draft])
    #expect(await writer.readComposer(sessionID: "empty") == .promptEmpty)
    #expect(await writer.readComposer(sessionID: "draft") == .promptWithDraft)
    #expect(await writer.readComposer(sessionID: "gone") == nil)
    // nothing pasted, no keys: only captures and mode checks in terminal.calls
}
@Test func readComposerGivesNothingInCopyModeOrOutsideTmux() async { … modes["%23"] = true → nil; isInTmux false → nil }
@Test func readComposerNeedsTwoAgreeingCaptures() async { screens [Screens.empty, Screens.draft] → .unknown }
```

- [ ] **Step 2: Run them to see them fail**

Run: `xcodebuild -skipPackagePluginValidation -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/ControlRoomPaneCloseTests -only-testing:WorkdeckTests/ControlRoomWriterTests 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`
Expected: build errors (`ControlRoomPaneClose`, `readComposer`, the texts unknown).

- [ ] **Step 3: Implement** the enum, the texts and `readComposer` (the same checks as `readPermission`, plus the mode
  check the writer's sends make; no `oneAtATime`: a reading during a write sees the paste as a draft and asks).

- [ ] **Step 4: Run the same command.** Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 5: Commit** `feat(app): decide whether closing a control room chat asks first`

### Task 2: Ending the session from the grid

**Files:**
- Modify: `Workdeck/Core/CommandLineTool/WorkdeckTmuxController.swift` (protocol and controller),
  `WorkdeckTests/Fakes/FakeWorkdeckTmux.swift`, `Workdeck/Features/ControlRoom/ControlRoomController.swift`,
  `Workdeck/Features/ControlRoom/Grid/ControlRoomGridController.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridControllerTests.swift`

**Interfaces:**
- Consumes: Task 1's `ControlRoomPaneClose.decide`, `readComposer(sessionID:)`.
- Produces:
  - `WorkdeckTmuxing.endSession(name: String) async -> Bool` (`true` when tmux ended it); the controller runs
    `WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.killSession(name:))` off the main actor as its other calls do.
    `FakeWorkdeckTmux`: `private(set) var endedSessions: [String]`, `var endSucceeds = true`; a successful end also
    removes the session from `names`.
  - `ControlRoomController.endTmuxSession(_ name: String) async -> Bool`: ends it, then reads tmux again (as
    `refreshTmux` does) so `tmuxChats` no longer holds it before it returns.
  - `nonisolated struct ControlRoomCloseConfirmation: Equatable, Sendable { let slot: Int; let session: String; let reason: ControlRoomPaneClose.Reason }`
  - `ControlRoomGridController`: `private(set) var closeConfirmation: ControlRoomCloseConfirmation?`,
    `func close(_ slot: Int) async`, `func confirmClose() async`, `func cancelClose()`.

- [ ] **Step 1: Write the failing tests** (the suite's `make(chats:grid:)`; sessions need a `pid` the fixture's
  `FakeChatTerminal`, passed to `fixture.makeController(terminal:)`, places in a pane with `add(pid:pane:screens:)`;
  give `make` a `terminal` parameter for it)
```swift
@Test func anIdleChatWithAnEmptyBoxEndsAtOnce()        // close(0) → tmux.endedSessions == ["s1"], closeConfirmation nil, slot 0 not "s1"
@Test func aWorkingChatAsksAndEndsOnlyOnConfirm()      // close → closeConfirmation == (0, "s1", .working), endedSessions []; confirmClose → ["s1"]
@Test func aWaitingChatOrADraftAsks()                  // .waiting → .waitingForYou; idle + Screens.draft → .draft
@Test func cancelLeavesEverything()                    // close → cancelClose → nil confirmation, endedSessions [], slot 0 still "s1"
@Test func aPinnedPaneStaysPinnedAndEmpty()            // pinned "s1", idle, empty box → slot 0 nil, isPinned(0)
@Test func anEndedPanesCloseOnlyEmptiesIt()            // clientEnded("s1"), s1 gone from tmux → close → endedSessions [], slot 0 empty
@Test func aSecondClickWhileClosingDoesNothingMore()   // two close(0) started together on a working chat → one confirmation; on idle → one end
@Test func aPaneThatChangedBeforeTheConfirmationEndsNothing() // working → close → place("s2", in: 0) → confirmClose → endedSessions []
@Test func theClosedChatIsNotPlacedAgain()             // automatic panes, chats s1 (slot 0, idle, empty) and s2 off screen → after close slot 0 is "s2" or empty, never "s1"
@Test func aFailedEndLeavesThePane()                   // tmux.endSucceeds = false → slot 0 still "s1", no confirmation
@Test func closingTheZoomedPaneWithTheKeyboardLetsBothGo() // zoomedSlot 0, keyboardSlot 0 → after close both nil
```

- [ ] **Step 2: Run them to see them fail**

Run: `xcodebuild -skipPackagePluginValidation -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/ControlRoomGridControllerTests 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`
Expected: build errors (`close`, `endedSessions`, … unknown).

- [ ] **Step 3: Implement.** `close(_:)`: no session in the slot → nothing; a slot already closing (a `Set<Int>` held
  for the call) → nothing; `isEnded(session)` → `clear(slot)`; else the chat `controlRoom.tmuxChats[session]`, its
  screen through `controlRoom.writer.readComposer(sessionID:)` only when its status is `.idle`, then `decide`: `.now`
  ends, `.ask(r)` sets `closeConfirmation`. Ending: the slot still shows the session, `endTmuxSession` succeeds, the
  slot still shows it → `clear(slot)` (keeps the pin), let go of the keyboard when it was the slot's, `requestFill()`;
  log `close: pane N ended its chat` (or `close: pane N could not end its chat`). `confirmClose` takes and clears the
  confirmation, then ends; `cancelClose` clears it.

- [ ] **Step 4: Run the same command, then `-only-testing:WorkdeckTests/ControlRoomControllerTests` and
  `-only-testing:WorkdeckTests/WorkdeckTmuxControllerTests` (if that suite exists; else the suite that tests
  `WorkdeckTmuxController`).** Expected: `** TEST SUCCEEDED **` each.

- [ ] **Step 5: Commit** `feat(app): end a control room chat's session from its pane`

### Task 3: The × and the alert, and the docs

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Grid/ControlRoomPaneView.swift` (header and pane),
  `Workdeck/Features/ControlRoom/Views/ControlRoomWindow.swift` (the alert)
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridViewsTests.swift`
- Docs: `docs/control-room.md`, `docs/testing.md`, `CLAUDE.md`, `CHANGELOG.md`, `TODO.md`, the spec's status

**Interfaces:**
- Consumes: Task 2's `close(_:)`, `closeConfirmation`, `confirmClose()`, `cancelClose()`; Task 1's texts.
- Produces: `ControlRoomPaneHeader.closeWidth: CGFloat = 14`; the header's `onClose: (() -> Void)?` (`nil`: no ×).

- [ ] **Step 1: Write the failing hosted tests**
```swift
@Test func aPaneWithAChatHasACloseButtonAndAnEmptyPaneNone() // the header's × (found as the zoom tests find ⤢) on pane 0 with "review", none on an empty pane
@Test func clickingTheCloseButtonOfAnIdleChatEndsIt()        // idle chat, empty box (FakeChatTerminal) → click × → fixture.tmux.endedSessions == ["review"], pane 0 no longer shows it
@Test func clickingTheCloseButtonOfAWorkingChatShowsTheAlert() // working → click × → grid.closeConfirmation?.reason == .working and the window shows a sheet or alert titled "End this chat?"
```
Also update the header-width helper in `ControlRoomGridViewsTests` (`fit`'s `fixed`, which adds
`ControlRoomPaneHeader.zoomWidth`) by `ControlRoomPaneHeader.closeWidth + 7`, and every expected width that changes
because of it: list each changed expectation and why in the commit body; never loosen one to pass.

- [ ] **Step 2: Run them to see them fail**

Run: `xcodebuild -skipPackagePluginValidation -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/ControlRoomGridViewsTests 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`
Expected: the three new tests fail.

- [ ] **Step 3: Implement.** The header's × after ⤢, `Image(systemName: "xmark")` styled as ⤢, `.help(ControlRoomText.paneCloseHelp)`,
  accessibility label the same; its width in the fixed widths the header layout subtracts. The pane passes
  `onClose: { Task { await grid.close(slot) } }` when its slot shows a session. The window:
  `.alert(ControlRoomText.paneCloseTitle, isPresented:, presenting: grid.closeConfirmation)` with
  `Button(ControlRoomText.paneCloseConfirm, role: .destructive) { Task { await grid.confirmClose() } }.keyboardShortcut(.defaultAction)`,
  `Button(ControlRoomText.paneCloseCancel, role: .cancel) { grid.cancelClose() }`, message
  `Text(ControlRoomText.paneCloseMessage(confirmation.reason))`; dismissing it any other way cancels.

- [ ] **Step 4: Run the same command, then `ControlRoomBorderTests`, `ControlRoomComposerViewTests`,
  `ControlRoomViewsTests`.** Expected: `** TEST SUCCEEDED **` each.

- [ ] **Step 5: Docs.**
  - `docs/control-room.md`: "**Ending a chat:** × in a pane's header ends its chat (its tmux session). An idle chat with
    an empty box ends at once; a working chat, one waiting for you, one with text typed in its box or whose screen
    Workdeck cannot read asks first. The chat can be continued later from Chats. On a pane whose chat ended, × empties
    it."
  - `docs/testing.md`: `CR55 | Ending a chat from its pane` (idle with empty box, idle with a draft, working, Cancel,
    a pinned pane, an ended pane) with the expected results from the spec.
  - `CLAUDE.md`: where it says closing a pane "ends its client, never the session", add "except × in the pane's header,
    which ends the session (`ControlRoomPaneClose`, `ControlRoomGridController.close`)".
  - `CHANGELOG.md` line 8 (the Control Room entry): add "End a chat from its pane's ×; a chat that is busy or has
    unsent text asks first."
  - `TODO.md` item 22: the close (×) button is done (2026-12-21, hard close by the user's choice).
  - The spec's status: `Implemented, 2026-12-21`.

- [ ] **Step 6: Commit** `feat(app): close a control room chat from its pane's header`
