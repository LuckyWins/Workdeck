# Workdeck 1.5.2: Clear Which Mac, Clear What Is Missing — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** it is plain at a glance which Mac a chat is on, and Control Room says what is not set up and how to set it up.

**Architecture:** a Mac gets a short name where its shown name is made (`MacsController.show`), so the list, the notch and the panes take it
through the code they have. The list is split into parts by one pure function that the rows, ↑↓ and the collapsed list share. First run's
card grows into a check built from facts read behind one protocol. No message between Macs and no request to the app or helper is added.

**Tech Stack:** Swift 6, SwiftUI and AppKit (macOS 26), Swift Testing.

**Status:** approved 2026-12-24.

**Spec:** `specs/2026-12-24-other-macs-clarity-design.md`. The approved drawings (`MacsInList` variant B, `MacsInNotch`, `MacsMention`,
`SetupCheck`, `AddMacGuide`) are given to each implementer as files; read yours before any layout. Sizes and colors come from them.

## Global Constraints

- The short name: 12 characters at most, the badge is never cut; the project and the title are.
- A pane's 40-column minimum stays. Another Mac's chats are written to in their terminal only.
- What another Mac says is a stranger's: cleaned (`MacName.clean`), never in a command, log, `description`, `customMirror`, `UserDefaults`
  or Copy Diagnostics. The short name is kept in `macs.json` only.
- The other Mac may run 1.5.1: `MacHello.versions` stays `2...2` and `MacState` keeps its form.
- Nothing here changes another Mac's settings, and Workdeck installs nothing itself.
- Unknown `claude` processes are counted only: no argument, folder or title is kept, shown or logged.
- UI strings are the spec's, word for word. English only. No new dependency.
- Tests: `makeTestDefaults()`, `OffscreenWindow`, fakes; never `~/.ssh`, port 22, the network, the `workdeck` tmux socket, Homebrew,
  Terminal, or a copy of a program. Made-up names only.
- Commits follow CLAUDE.md, without trailers. No push.

## Review Focus

1. Another Mac's name of only spaces, emoji, or right-to-left marks: a readable short name ("Mac"), never an empty badge. (Task 1)
2. Two Macs with one name, or the user giving a taken one: told apart ("mini", "mini 2"), each 12 characters at most. (Task 1)
3. A picked chat whose Mac goes offline: the pick falls back to Everyone, ↑↓ go on, nothing crashes. (Task 2)
4. tmux or hooks changed outside the app while the card is open: it says what is true as the window becomes key. (Task 7)
5. The password typed, then the name corrected after a refusal: the password stays, and is tried once per press only. (Task 8)

## Order

Two lines in working copies of their own, merged into `feature/control-room` before Task 9. **Line A:** 1, 2, 3, 4, 5, 6 (the list, the
notch, the panes, `@`). **Line B:** 7, 8 (setup, adding). Then 9. Reviewed right after they are done: 2, 6, 7, 8; the others by the
whole-branch review.

---

### Task 1 (A): A short name for each Mac

**Files:** Create `AgentCore/Macs/MacShortName.swift`, `Workdeck/Features/ControlRoom/Views/ControlRoomRenameMacCard.swift`,
`WorkdeckTests/Macs/MacShortNameTests.swift`. Modify `Workdeck/Core/Macs/MacsController.swift` (`rename`, `show`, `SeenMac`),
`MacsSettingsSection.swift`, `ControlRoomDialogs.swift`, `Grid/ControlRoomGridController.swift`, `Views/ControlRoomMacRows.swift`
(`Action.rename`), `Core/CommandLineTool/AppMacsLink.swift`. Tests also: `MacsControllerTests`, `MacsSettingsTests`, `ControlRoomMacRowsTests`.

**Interfaces — Produces:**
- `nonisolated enum MacShortName { static let limit = 12; static func suggested(_ computerName: String) -> String; static func clean(_ typed: String) -> String; static func distinct(_ names: [String]) -> [String] }`
- `SeenMac.name` is the short name from now on; `SeenMac.fullName: String` the computer's, with the chip where two are alike.
- `OtherMacs.Seen.fullName`, `OtherMacs.fullName(of: MacID) -> String?`
- `ControlRoomGridController.openRenameMac(_ id: MacID) -> Bool`, `ControlRoomDialogs.Kind.renameMac(RenameMacModel)`

- [ ] **Step 1: failing tests** in `MacShortNameTests`:

```swift
@Test(arguments: [
    ("Mac mini — sam.rivers", "mini"), ("Sam’s Mac mini", "mini"), ("Sam's Mac Studio", "Studio"), ("Mac Pro (office)", "Pro"),
    ("MacBook Pro - Sam", "MacBook Pro"), ("build-server-berlin-07", "build-server"), ("Büro", "Büro"), ("   ", "Mac"), ("\u{202E}", "Mac"),
])
func suggests(name: String, short: String) { #expect(MacShortName.suggested(name) == short) }

@Test func tellsEqualNamesApart() {
    #expect(MacShortName.distinct(["mini", "mini", "Studio"]) == ["mini", "mini 2", "Studio"])
    #expect(MacShortName.distinct(["mini", "mini 2", "mini"]) == ["mini", "mini 2", "mini 3"])
    #expect(MacShortName.distinct(["build-server", "build-server"]) == ["build-server", "build-serv 2"])
}
```

  In `MacsControllerTests`: a Mac saved without `givenName` shows its suggestion at once; `rename` to 70 letters keeps 12; `rename` to " "
  gives the suggestion back; `givenName` is kept as typed, the number is only shown. Characters are counted as `Character`s.
- [ ] **Step 2:** run `MacShortNameTests MacsControllerTests`; the new ones fail.
- [ ] **Step 3: implement.** `show()` builds `distinct(connections.map { $0.mac.givenName.map(MacShortName.clean) ?? .suggested($0.mac.name) })`.
  Update the existing tests that expected the long name.
- [ ] **Step 4: Rename….** `Action.rename` ("Rename…") for every other Mac. `actions(for:)`: this Mac `[.settings]`, a connected one
  `[.rename, .remove]`, one that is away `[.tryNow, .rename, .remove]`; no other Mac has `.settings`, which opens this Mac's (a test). The card: title "Rename
  “Mac mini — sam.rivers”", one field with the short name, "Up to 12 characters. Empty gives the suggested name back.", Cancel and Rename
  (Return). It uses `ControlRoomDialogCard`. Settings → Macs: the same field in the Mac's row, saved on Return and when it loses the keyboard.
- [ ] **Step 5:** where the full name stays: Settings' rows, the remove and rename cards, tooltips, VoiceOver, and `workdeck macs`
  (`AppMacsLink` takes `fullName`). A test for the command's report.
- [ ] **Step 6:** run `MacShortNameTests MacsControllerTests MacsSettingsTests ControlRoomMacRowsTests OtherMacsTests` and the suites of
  `AppMacsLink`; pass. Commit `feat(notch): give other Macs a short name`.

### Task 2 (A): The list, a part for each Mac

**Files:** Create `Workdeck/Features/ControlRoom/ControlRoomListParts.swift`, `Views/ControlRoomMacBadge.swift`,
`WorkdeckTests/ControlRoom/ControlRoomListPartsTests.swift`. Modify `Views/ControlRoomSidebar.swift`, `Views/ControlRoomMacRows.swift`,
`Views/ControlRoomRailRow.swift`, `ControlRoomController.swift`, `ControlRoomChat.swift`, `Views/ControlRoomText.swift`.

**Interfaces — Consumes:** Task 1's `SeenMac.name`/`fullName`. **Produces:**

```swift
nonisolated struct ControlRoomListPart: Identifiable, Equatable, Sendable {
    /// `nil` for this Mac.
    let mac: MacID?
    var groups: [ControlRoomGroup]
    var id: String { mac?.text ?? "" }
    /// One part without a heading while no Mac is added; else this Mac's and one for each of `macs`, in their order, empty ones too.
    static func parts(live: [ControlRoomChat], macs: [MacID]) -> [ControlRoomListPart]
}
```
- `ControlRoomController.listParts`; `listedLive` is its rows in order.
- `ControlRoomSidebar.picks(parts:ended:showsEnded:)` in place of `picks(live:ended:showsEnded:)`.
- `struct ControlRoomMacBadge: View { let name: String; let fullName: String; var size: Size }`, `Size { case text, corner, header }`; the
  color `ControlRoomTint.otherMac` as the notch's `Terminal.otherMac`.

- [ ] **Step 1: failing tests** in `ControlRoomListPartsTests`: no Macs → one part, as `ControlRoomGroup.groups` today; "api-server" on
  both → once in each part; a Mac without chats keeps its part; two Macs stay in the order added whatever is newest; `picks` goes
  Everyone, here, mini, studio, Ended; a row whose Mac is not in `macs` is left out.
- [ ] **Step 2:** run; fail. **Step 3:** implement, with `ControlRoomGroup.id` unique across parts (the Mac's ID before the project).
- [ ] **Step 4: headings and rows** as variant B: heading "This Mac" gray, others blue with the Mac's glyph; at the end "2 chats", "1 waits" (orange) or
  `MacsText.state`; a click opens the menu of `ControlRoomMacRows.actions`. An offline heading is gray. The bottom section becomes "Add a
  Mac…" alone, still at the window's bottom. A repository header's `+` only in this Mac's part. `ControlRoomChatRow` loses the Mac from its
  second line and gets the corner mark. The collapsed list: the short name over that Mac's avatars, the corner mark, no menu.
- [ ] **Step 5: failing, then passing view tests** in `ControlRoomOtherMacsListTests`, `ControlRoomMacRowsTests`, `ControlRoomRailRowTests`:
  the long name "Mac mini — sam.rivers" is in no row and in the heading's tooltip; at 220 pt the heading's "1 waits" is whole; VoiceOver
  says "mini, Mac mini — sam.rivers, 2 chats"; a picked chat whose Mac goes offline leaves `picked == .everyone` and ↓ moves on.
- [ ] **Step 6:** render the list at 220 and 300 pt and as the rail, dark and light, to PNG in the workspace; compare with the drawing.
- [ ] **Step 7:** run the four suites, `ControlRoomViewsTests ControlRoomControllerTests ControlRoomOtherMacsTests`. Commit
  `feat(app): list each Mac's chats in a part of its own`.

### Task 3 (A): Why there are no chats, and a chat without a message

**Files:** Create `Workdeck/Features/ControlRoom/ControlRoomMacNote.swift`, `Views/ControlRoomMacHelpCard.swift`,
`WorkdeckTests/ControlRoom/ControlRoomMacNoteTests.swift`. Modify `ControlRoomController.swift`, `ControlRoomChat.swift`, `ControlRoomSidebar.swift`,
`ControlRoomDialogs.swift`, `AgentCore/Macs/Link/MacState.swift` (comments only: a blank chat is listed now).

**Interfaces — Produces:** `nonisolated enum ControlRoomMacNote: Equatable { case hooksOff, noTmux; var text: String; static func of(_ state: MacState?) -> ControlRoomMacNote? }`;
`ControlRoomChat.isBlank: Bool`; `ControlRoomNoteRow(text:button:action:)`, which Task 6 uses.

- [ ] **Step 1: failing tests:** `of(nil) == nil`; no hooks of either agent → `.hooksOff` also without tmux; one agent's hooks on and no tmux →
  `.noTmux`; all there → `nil`. The texts are the spec's §3.
- [ ] **Step 2: failing tests** in `ControlRoomControllerTests`, `ControlRoomOtherMacsTests`: a blank chat here and there is in `listParts`,
  last in its repository, title "new chat", second line "No message yet"; it is not in `live`, `composerChats`, `everyoneLine`, the load
  bar's chats or the notch's part; with its first message it is an ordinary row under the same ID; the heading counts it.
- [ ] **Step 3:** implement: blank rows are kept beside `live`, and joined only in `listParts`.
- [ ] **Step 4: How to…** opens a card for `.hooksOff` ("On mini: open Workdeck → Settings → Claude Code → Session hooks → Connect…"; Codex's
  line too) or `.noTmux` ("On mini: open Workdeck's Set up Control Room and choose Install tmux…, or run `brew install tmux`."), with Done.
- [ ] **Step 5:** run `ControlRoomMacNoteTests ControlRoomControllerTests ControlRoomOtherMacsTests ControlRoomOtherMacsListTests ComposerModelTests
  MacStateTests`. Commit `feat(app): say why another Mac shows no chats`.

### Task 4 (A): The notch, alerts and a pane's header

**Files:** Modify `Workdeck/Features/Notch/SessionsNotchViews.swift`, `TerminalStyle.swift`, `LimitsNotchViews.swift`,
`Features/ClaudeCode/Sessions/SessionsPresentation.swift`, `Features/ClaudeCode/Limits/LimitsText+App.swift`, `Core/Macs/OtherMacs.swift` (`OtherMacsPart`),
`Grid/ControlRoomPaneView.swift`, `ControlRoomPaneLook` and the pane picker. Tests: the suites in `WorkdeckTests/Notch` and `ClaudeCode` that
cover these, `ControlRoomGridViewsTests`, `ControlRoomPickerTests`.

**Interfaces — Produces:** `SessionsViewState.parts: [SessionMacPart]` (`mac: String?`, `count: Int`, `groups`), this Mac's first.

- [ ] **Step 1: failing tests:** `parts` with chats here and on two Macs; the count is of all that Mac's chats, not only the shown ones; no
  Mac → one part and the notch as before. `alertDetail` for a chat of another Mac: `(mac: "mini", title: "Fix login", rest: "")`, the title line
  without the Mac; `macIsBack`: title "2 chats need you", detail "The Mac is back online"; `batchLine` "[mini] api-server  Fix login".
- [ ] **Step 2:** run; fail. **Step 3:** implement, and draw: the blue line `─ [glyph mini] ─── 2 chats ─`; the badge before an alert's title with
  layout priority, the title cut at its end; the badge before the project in the pane's header and picker; the pane's blue edge, under the
  waiting orange and the keyboard's ring.
- [ ] **Step 4:** render the expanded notch, both alerts and a 40-column pane's header with a 12-character name; compare with the drawing.
- [ ] **Step 5:** run the touched suites. The notch without other Macs is unchanged: its screenshot tests' inputs give the same view state.
  Commit `feat(notch): put the Mac first in groups, alerts and panes`.

### Task 5 (A): Another Mac's chats in `@`

**Files:** Modify `Writing/ComposerModel.swift`, `ControlRoomController.swift` (`composerPicker`), `Views/ControlRoomComposer.swift`,
`Views/ControlRoomText.swift`. Tests: `ComposerModelTests`, `ControlRoomComposerViewTests`, `ControlRoomControllerTests`.

**Interfaces — Produces:** `nonisolated struct ComposerOtherMac: Equatable, Sendable { let id: MacID; let name: String; let chats: [ComposerOtherChat] }`
(`ComposerOtherChat`: `id`, `project`, `name`, `canOpen`; names left out of descriptions); `ComposerPicker.others: [ComposerOtherMac]`;
`picker(in:caret:chats:others:)`.

- [ ] **Step 1: failing tests:** others come after this Mac's; none is ever `highlighted`, by ↑↓ or alone; Return with only others matching
  inserts nothing and sends nothing; a query filters them by title, project and the Mac's name; a query that matches only them still shows
  the picker; an offline Mac's and blank chats are not there; `@all` never addresses them, its note is "2 chats on this Mac" while a Mac is added.
- [ ] **Step 2:** run; fail. **Step 3:** implement. They are no `ComposerPickerEntry`, so no path can address them.
- [ ] **Step 4: Open** under the pointer calls `ControlRoomGridController.openOtherMacsChat` with the keyboard given to the pane; the draft stays, the
  picker closes. No button when `canOpen` is false. A click on the row itself does nothing. Tests for both.
- [ ] **Step 5:** run the three suites; render against the drawing. Commit `feat(app): show other Macs' chats in the @ list`.

### Task 6 (A): A chat that started before the hooks

**Files:** Create `Workdeck/Features/ControlRoom/UnseenChats.swift`, `WorkdeckTests/ControlRoom/UnseenChatsTests.swift`. Modify
`Dialogs/ClaudeProcesses.swift`, `ControlRoomController.swift`, `ControlRoomSidebar.swift`, `App/AppDelegate.swift`.

**Interfaces — Consumes:** `ControlRoomNoteRow`. **Produces:** `ClaudeProcessLooking.chats(besides known: Set<Int32>) async -> Set<ClaudeProcess>`
(`ClaudeProcess`: `pid`, `start`); `@Observable final class UnseenChats { var count: Int; var isShown: Bool }`.

- [ ] **Step 1: failing tests** in `ClaudeProcessesTests` (linked system programs, as that suite does): a `claude` with a controlling terminal counts;
  one without, `-p`, `--print`, `daemon`, `--bg-pty-host`, a child of a known chat, and one of `known` do not; what cannot be read does not count
  (here a doubt says nothing, unlike `mayRun`).
- [ ] **Step 2: failing tests** in `UnseenChatsTests` (manual clock): counted only when seen in two looks over 30 s apart, by `pid` and `start`; gone at
  the next look once known; looks at opening, 30 s later, then every 60 s, none while not shown or main's hooks are off.
- [ ] **Step 3:** implement. The row under This Mac: "1 chat started before the session hooks. Quit it and continue it to see it here." / "2 chats
  started before the session hooks. Quit them and continue them to see them here."
- [ ] **Step 4:** measure one look with 400 processes; it stays off the main actor. Run `UnseenChatsTests ClaudeProcessesTests ChatContinuerTests
  ControlRoomControllerTests`. Commit `feat(app): tell of chats that started before the hooks`.

### Task 7 (B): Set up Control Room

**Files:** Create `Workdeck/Features/ControlRoom/Dialogs/SetupModel.swift`, `Dialogs/SetupFacts.swift`, `Views/ControlRoomSetupCard.swift`,
`Views/ControlRoomSetupLine.swift`, `WorkdeckTests/ControlRoom/SetupModelTests.swift`, `SetupFactsTests.swift`, `ControlRoomSetupCardTests.swift`.
Replace and delete `WelcomeModel.swift`, `ControlRoomWelcomeCard.swift` and their tests, moving what still holds. Modify `ControlRoomDialogs.swift`,
`Grid/ControlRoomGridController.swift`, `Grid/ControlRoomGridStore.swift`, `App/AppDelegate.swift`, `App/SettingsView.swift`, the window's view under the list.

**Interfaces — Produces:**

```swift
nonisolated enum RemoteLoginAccess: Equatable, Sendable { case off, notAllowed, allowed, unknown }
nonisolated protocol SetupFactsReading: Sendable {
    /// `isOn` as `VisitorsController` knows it.
    func remoteLogin(isOn: Bool?) async -> RemoteLoginAccess
    func brew() -> String?
    func hasCodex() -> Bool
}
nonisolated enum SetupItem: Hashable, Sendable { case hooks(account: String), codexHooks, tmux, remoteLogin, launchAtLogin }
nonisolated enum SetupStep: Equatable, Sendable { case done, connect, installTmux, needsBrew, installing, turnOn, openSharing(notAllowed: Bool), unknown }
@MainActor @Observable final class SetupModel {
    var rows: [(item: SetupItem, step: SetupStep)] { get }
    var firstMissing: SetupItem? { get }   // what the line names; the second half counts only with a visitor let in
    func refresh() async
    func act(on item: SetupItem)
}
```
- `ControlRoomGridController.openSetup()`; `ControlRoomGridStore` keeps `controlRoom.setup.hidden` (item names without account names).

- [ ] **Step 1: check by reading** what `dseditgroup -o checkmember` answers for a group that does not exist and for a user not in one (made-up
  names, nothing is changed); note exit codes in the report. When every user is let in macOS has no `com.apple.access_ssh`.
- [ ] **Step 2: failing tests** `SetupFactsTests` (a fake runner): member → `.allowed`; not a member → `.notAllowed`; no such group → `.allowed`; a
  timeout (5 s) or anything else → `.unknown`; `isOn` false → `.off` with nothing run, nil → `.unknown`. The user's name is an array argument.
  `brew()` looks at `/opt/homebrew/bin/brew` and `/usr/local/bin/brew` only.
- [ ] **Step 3: failing tests** `SetupModelTests`: each row's step for each state of the spec's §6; "2 of 5 left" counts rows not `.done`, `.unknown` not
  counted as left; Codex's row only with `~/.codex`; `installing` from Install until tmux is there or 15 minutes; `firstMissing` is hooks, then
  tmux, then run in tmux, and Remote Login or Launch at login only with a visitor; hidden by × → `nil`, until something else is missing,
  and again once the hidden item was fixed and broke anew.
- [ ] **Step 4:** implement. Connect… keeps `reviewHooksInSettings()`, Codex's its own review. `act(on: .tmux)` opens Terminal through
  `TerminalLaunching` with the found `brew` and `install tmux`; without brew it opens `https://brew.sh`. The settings and tmux are looked at as
  the card opens, as the window becomes key, and every 2 s while installing; nothing runs while neither card nor line shows.
- [ ] **Step 5: the card, the line, the way in.** First run: its introduction and counts stay above the sections, shown once as now
  (`welcomeShown`). ⌘N on the card opens New chat as now. The line sits under the list, orange, "Session hooks are off · Set up… · ×", not on the
  collapsed list. Settings → General: "Control Room" with **Set Up…**, which opens the window and the card.
- [ ] **Step 6: failing, then passing card tests:** every row whole at the card's width with a long account name; Turn On is never shown without tmux; a
  tick only after the hooks are written; VoiceOver reads a row's name, state and button. Tests give fakes for all of it: none sees the card
  by itself. Render both looks and compare.
- [ ] **Step 7:** run `SetupModelTests SetupFactsTests ControlRoomSetupCardTests ControlRoomGridControllerTests ControlRoomDialogCardTests` and the
  settings suites. Commit `feat(app): turn first run into a setup check`.

### Task 8 (B): Add a Mac tells the way

**Files:** Modify `Dialogs/AddMacModel.swift`, `Views/ControlRoomAddMacCard.swift`, `Core/Macs/MacAdder.swift` (`MacAddError.message`),
`AgentCore/AppLink/AppLinkMessages.swift`, `CLIKit/CLIMacs.swift`, `CLIKit/Interactive/MacsFlow.swift`, `CLIKit/Screens/MacsScreen.swift`, `App/AppDelegate.swift`.
Tests: `AddMacModelTests`, `ControlRoomAddMacCardTests`, `MacAdderTests`, the CLI's Macs suites.

**Interfaces — Consumes:** `MacShortName` (Task 1 is merged into line B before this task). **Produces:** `AddMacModel.Step { case form, added(AddedMac) }`,
`AddMacModel.userProblem: String?`, `MacAddError.wrongPassword(user: String)`.

- [ ] **Step 1: failing tests** in `AddMacModelTests`: `user` is "" at first and after another Mac is picked; "sam@10.0.0.7" and a configuration's `User`
  fill it; `canAdd` is false without a name or password; "Sam Rivers" → `userProblem == "A user name has no spaces. It is the short one, like “sam”."` and
  nothing is sent; after a refusal both fields stay, a changed name clears the error only, and one press signs in once.
- [ ] **Step 2: failing tests** for the words: "Mac mini did not let “sam” in." with the two reasons under it: "Check the name: `whoami` in Terminal there
  prints it." and "System Settings → General → Sharing → Remote Login → ⓘ: this user is allowed." The name is shown, never logged or in a
  description. The command and `/macs` say the same and prefill nothing.
- [ ] **Step 3:** implement. `AppLink.wrongPassword` is what the command knows a refusal by (`hasSuffix`): replace that with a mark of its own in the
  answer that an older command still reads as plain text; a test for both.
- [ ] **Step 4: Before.** The card's first lines: "On the other Mac: 1. Open Workdeck. 2. Turn on Remote Login: System Settings → General → Sharing.",
  as drawn; placeholder "sam", under the field "The short one. `whoami` in Terminal there prints it."
- [ ] **Step 5: Added.** After success the card stays: "Mac mini is added", the short name's field (suggestion in it, saved by Done and by
  closing), and once its first state came "Session hooks are off there" / "No tmux there" with what to do, else "Its chats are in the list." No
  state within 10 s: nothing is claimed. The New chat card it took the place of comes back after Done. Tests for each.
- [ ] **Step 6:** run the suites above; render the four steps and compare. Commit `feat(accounts): tell how to sign in to another Mac`.

### Task 9: Together

**Files:** `docs/control-room.md`, `docs/install.md`, `docs/cli.md`, `docs/testing.md`, `CHANGELOG.md`, `CLAUDE.md`, `TODO.md`; tests where the merge needs them.

- [ ] **Step 1:** merge both lines; the setup line and the list's bottom ("Add a Mac…") do not cover each other at the window's least height (a test).
- [ ] **Step 2:** `CHANGELOG.md` under Unreleased: New: Set up Control Room; short names for Macs. Improved: the list by Mac, the notch, alerts, `@`, the steps
  of adding a Mac. Fixed: the user name of this Mac filled in for another; Settings… in another Mac's menu, which opened this Mac's. The docs, and hand checks in `docs/testing.md` (the spec's last part).
- [ ] **Step 3:** the full suite; `make verify-macs`; `make build`. No failures.
- [ ] **Step 4:** the whole-branch review with the Review Focus above; its fixes in one pass with the minors kept from the tasks; the touched suites.
- [ ] **Step 5:** `make screenshots`: no image but `notch-expanded.png` may change. Commit `docs: describe setup and other Macs' names`.

### Task 10: What the first look at 1.5.2 asked for (spec §8)

- [x] **Step 1:** ellipses out of the labels, tests and docs.
- [x] **Step 2: folding.** `ControlRoomGridController.foldedMacs: Set<String>` (a part's `id`, stored under `controlRoom.list.folded`), `toggleFold(_:)`;
  `ControlRoomSidebar.picks(parts:ended:showsEnded:folded:)`; `ControlRoomMacHeading` with the chevron, the dots and the context menu. Tests: folded
  rows are gone and the arrows pass them, the rail keeps all, a restart keeps it, a removed Mac is forgotten, `pickToReveal` unfolds.
- [x] **Step 3: the click.** `ControlRoomGridController.clicked(_ session: String)`, called by the row's `onPick`. Tests: zoomed and in no pane,
  zoomed and in another, in the grid, in no pane, a kept pane, another Mac's, ended, ↑↓.
- [x] **Step 4:** docs, `CHANGELOG.md`, hand checks; `make screenshots`; the full suite; a review of this task; `make build`.

After it: asking the user before an install, and again before releasing 1.5.2.
