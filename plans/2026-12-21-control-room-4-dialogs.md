# Control Room, Part 4: New Chat, a Reached Limit, First Run — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Control Room starts chats (with an optional git worktree), carries a chat at its limit over to another
account in its own pane, and greets a first run.

**Architecture:** the close card's shell becomes `ControlRoomDialogCard`, shared by every card; `ControlRoomDialogs`
holds the one open. Pure models decide (`NewChatModel`, `ChatLimit`, `LimitSwitchModel`), small services act
(`GitCheckout`, `ChatStarter`, `AccountSwitcher`) over the existing `WorkdeckTmuxing`, `ChatLaunch` and grid controller.

**Tech Stack:** Swift 6, SwiftUI and AppKit (macOS 26), git through `Process`, tmux, Swift Testing.

**Spec:** `specs/2026-12-21-control-room-4-dialogs-design.md`

## Global Constraints

- Every size, color, text and order is the spec's §3–§6 and the artboards' values quoted in each task; copy verbatim.
- One card at a time; no key reaches a pane or the composer while one shows; the keyboard goes back as §3 says.
- No card opens by itself but first run (Task 8).
- A chat's old process is confirmed gone before `claude --resume` runs elsewhere.
- First messages, titles and branches: never logged, stored, in `description`/`customMirror`, or in tmux's arguments.
- git runs only through `GitCheckout`: `/usr/bin/git -C <folder>`, arguments as an array, no shell, `GIT_TERMINAL_PROMPT=0`,
  10 s timeout (120 s for `worktree add`), Homebrew's folders on its `PATH` for `git-lfs`; it changes nothing but a new worktree, its branch and one line of the common `.git/info/exclude`.
- Tests use temporary folders and repositories, fakes for tmux, `makeTestDefaults()`, `OffscreenWindow`; never the real
  tmux socket, home folder, `claude` or `codex`.
- Targeted suites per task with `-skipPackagePluginValidation`; the full suite once, at the end.

## Review Focus

1. "Continue on work" clicked twice, or × pressed meanwhile: one end, one resume (Task 6, `aSecondContinueDoesNothing`).
2. The old session does not end: nothing is started on the other account (Task 6, `aSessionThatStaysStartsNothing`).
3. Esc or a slip on the dim with a first message typed: the text is not lost by the slip (Task 1,
   `aClickOnTheDimKeepsTypedText`).
4. A branch name with a space, `..`, a leading `-`, or one checked out elsewhere: git's reason in the card, no chat, no
   folder left behind (Task 2, `aBadBranchLeavesNothing`).
5. A project folder deleted or unmounted since it was listed: an error in the card, no crash (Task 3,
   `aGoneFolderIsSaidInTheCard`).

---

### Task 1: One shell for every card

**Files:**
- Create: `Workdeck/Features/ControlRoom/Views/ControlRoomDialogCard.swift`, `Workdeck/Features/ControlRoom/ControlRoomDialogs.swift`
- Modify: `Views/ControlRoomCloseCard.swift`, `Views/ControlRoomWindowKeys.swift`, `Views/ControlRoomWindow.swift`, `Grid/ControlRoomGridController.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomDialogCardTests.swift`; the close card's suites keep passing unchanged

**Interfaces — Produces:**
- `@Observable final class ControlRoomDialogs { private(set) var open: Kind?; func show(_:) -> Bool; func close() }`,
  `enum Kind { case newChat(NewChatModel), limit(LimitSwitchModel), welcome(WelcomeModel) }` (each case is
  added by its own task; Task 1 has `welcome` alone, with an empty model). `show` is false while any card,
  the close card included, is up.
- `struct ControlRoomDialogCard<Content, Buttons>: View` — `init(width:top:canDismiss:onCancel:onConfirm:content:buttons:)`.
- The key rule in `ControlRoomWindowKeys`: a card with fields passes a key when the first responder is inside the card.

**Settled (builder check):** the close card's `Holder` takes the keyboard back from everything
(`ControlRoomCloseCard.swift:386`): for a card with fields it leaves alone a first responder inside the card, field
editors included. `take` drops auto-repeats and swallows keys without ⌘: a card with fields gets repeats, and Return and
Esc while an input method composes. ⌘↩ gets its own match. Whatever reads `showsCloseCard` (dims, the picker, focus
requests) must hold for an open dialog too.

- [ ] **Step 1: Failing tests:** `aCardWithFieldsTakesTypingAndThePaneNone` (a field in the card gets "a", ⌘V and Tab;
  the pane's echo client nothing), `escCancelsAndCommandReturnConfirms`, `returnInAMultiLineFieldIsALineBreak`,
  `oneCardAtATime` (a close question waits for an open dialog and shows after it), `openingACardClosesThePicker`,
  `aClickOnTheDimCancels`, `aClickOnTheDimKeepsTypedText`, `aTallCardScrollsAndKeepsItsButtons` (at 500 pt),
  `theKeyboardReturnsToItsPane`.
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/ControlRoomDialogCardTests` — build errors.
- [ ] **Step 3: Implement**, moving the close card onto the shell with no change of its look or rules.
- [ ] **Step 4: Run** it with `ControlRoomCloseCardTests`, `ControlRoomGridViewsTests`, `ControlRoomGridControllerTests`,
  `ControlRoomComposerViewTests`. All pass; no close-card assertion changed.
- [ ] **Step 5: Commit** `refactor(app): share one card shell across control room's dialogs`

### Task 2: git facts and worktrees

**Files:** Create `Workdeck/Features/ControlRoom/Dialogs/GitCheckout.swift`; Test `WorkdeckTests/ControlRoom/GitCheckoutTests.swift`

**Interfaces — Produces:** `protocol GitCheckouts: Sendable { func state(of: URL) async -> GitState?; func addWorktree(branch: String, in: URL) async -> Result<URL, GitError> }`;
`struct GitState { root: URL; branch: String? }` (`nil` state: no repository; `nil` branch: detached); `struct GitError: Error { message: String }`
(git's stderr, first 300 characters); `static func suggestedBranch(from message: String) -> String`;
`static func folderName(for branch: String) -> String`; `struct SystemGitCheckouts: GitCheckouts`.

- [ ] **Step 1: Failing tests** on real temporary repositories (`git init`, one commit, identity set by `-c`):
  `stateReadsRootAndBranch` (from a subfolder; detached; no repository), `aNewBranchGetsAWorktree` (at
  `.claude/worktrees/review-screen`, from HEAD, uncommitted changes left behind), `anExistingBranchIsCheckedOut`,
  `aBadBranchLeavesNothing` (`a b`, `a..b`, `-x`, one checked out elsewhere: an error, no folder, no branch),
  `theFolderIsExcludedOnce` (two worktrees, one line in the common `info/exclude`; also from inside a worktree),
  `aRepositoryWithoutCommitsSaysSo`, `suggestedBranches` (`"Build the review screen for /settings"` →
  `build-the-review-screen-for-settings`; Cyrillic and emoji only → `""`; 40 characters at most, no trailing dash),
  `folderNames` (`feature/a-b` → `feature-a-b`).
- [ ] **Step 2: Run**, build errors. **Step 3: Implement.** A folder name already taken gets `-2`, `-3`…

**Settled (builder check):** from inside a worktree, the new one goes under the main repository's root. A failure or a
timeout removes only what this call made. A suggested branch name that exists gets `-2`, `-3`…, since checking out an
old branch would not start from the commit the card promises; for a typed name that exists `state`'s companion
`func branchExists(_:in:)` lets the card say "Uses the existing branch `<name>`." Add `suggestedNamesAvoidExistingBranches`,
`aWorktreeFromAWorktreeGoesUnderTheMainRepository`, `aTimeoutRemovesWhatItMade`.
- [ ] **Step 4: Run**, pass. **Step 5: Commit** `feat(app): make git worktrees for new chats`

### Task 3: The new chat's model and its start

**Files:** Create `Dialogs/NewChatModel.swift`, `Dialogs/AccountChoice.swift`, `Dialogs/ChatStarter.swift`; Modify
`AgentCore/Instances/ShellCommand.swift` (a new ID with a prompt; `--resume` with a prompt), `App/AppDelegate.swift`
(wiring), `Grid/ControlRoomGridController.swift` (a reserved pane), `Core/CommandLineTool/WorkdeckTmuxController.swift`,
`WorkdeckTests/Fakes/FakeWorkdeckTmux.swift`, `Workdeck/Features/Notes/NotesFolderSource.swift` if sharing it needs it;
Test `NewChatModelTests.swift`, `ChatStarterTests.swift`, the ShellCommand and grid suites

**Interfaces — Consumes:** Task 2. **Produces:**
- `struct AccountChoice { name; usedPercent: Double?; resetsAt: Date?; isMostLeft: Bool; level: normal|high|full }`,
  `static func all(accounts:now:) -> [AccountChoice]` (the fuller unreset window; high from 80, full at 100).
- `@Observable final class NewChatModel` — query, projects, `project`, `agent`, `account`, `branch: BranchChoice`,
  `message`, `target: PaneTarget`, `error`, `isStarting`, `canStart`, `func start() async -> Bool`.
- `protocol ChatStarting { func start(_ request: NewChatRequest) async -> Result<String, ChatStartError> }` (the tmux
  session's name); `struct NewChatRequest { folder; agent; account; message; worktreeBranch: String? }`.

- [ ] **Step 1: Failing tests:** choices (`mostLeftIsTheLowestFullerWindow`, `aResetWindowCountsNothing`,
  `noDataHasNoBar`); the model (`theProjectItWasOpenedFromIsPicked`, `searchNarrowsByNameAndPath`,
  `theDefaultAccountElseMostLeftIsPicked`, `theBranchFollowsTheMessageUntilEdited`,
  `anotherLiveChatInTheCheckoutPicksTheWorktree`, `codexHasNoAccountRow`, `withoutTmuxItCannotStart`, `footers` for a
  free pane, a displaced chat and Terminal); the start (`aStartedChatIsNamedByItsID`, `theMessageIsNotInTmuxsArguments`,
  `aWorktreeComesFirstAndItsFailureStartsNothing`, `aFailedStartKeepsTheWorktreeAndSaysWhere`,
  `aGoneFolderIsSaidInTheCard`, `twoStartsAreOne`, `logsNameNoMessageOrBranch`).
- [ ] **Step 2: Run**, build errors. **Step 3: Implement.** The chat goes to the pane through the grid controller:
  a given slot is placed there and keeps its pin; else `paneForNew`, else `paneForOpen`.

**Settled (builder check):**
- `WorkdeckTmuxController.run` asks `showsInControlRoom(name, true)` itself, which places by `paneForNew` and otherwise
  opens Terminal. So the grid reserves the target before `run`, by the session's base name:
  `ControlRoomGridController.reserve(_ target: PaneTarget, for baseName: String)` / `release(_:)`; `show(isNew:)`
  honours a reservation for `<base>` or `<base>-N`, then `paneForNew`, then `paneForOpen`. A failed start releases it.
  `FakeWorkdeckTmux.run` calls the hook as the real one does.
- Projects: a repository header knows only its name, so `+` uses its newest live chat's folder. The folder source's first
  answer holds live folders only: the model awaits its scan. The Default Account is found by `CLIResume.defaultAccount`'s
  rule (the project directory's name).
- A path under `<repo>/.claude/worktrees/<x>` belongs to its repository in Control Room: list, feed, pane headers and the
  project rows (one pure helper; the notch, Chats and Statistics are left as they are). Test `aWorktreesChatIsUnderItsRepository`.
- "this Mac · N chats" counts live chats. `ShellCommand.codex` gets a form without a prompt.
- [ ] **Step 4: Run** with `ControlRoomGridControllerTests`, the Notes and Chats controllers' suites. Pass.
- [ ] **Step 5: Commit** `feat(app): start chats from control room`

### Task 4: The new chat card and its ways in

**Files:** Create `Views/ControlRoomNewChatCard.swift`; Modify `ControlRoomWindow.swift` (⌘N), `ControlRoomSidebar.swift`
(`+` on hover), `Grid/ControlRoomPaneView.swift` (empty pane), `Grid/ControlRoomPanePickerView.swift` and
`ControlRoomGridController.swift` (`ControlRoomPickerItem.newChat`), `ControlRoomText.swift`; Test
`ControlRoomNewChatCardTests.swift`, the picker's suites; Docs

- [ ] **Step 1: Failing tests:** `theCardShowsTheArtboardsFieldsInOrder`, `theMacRowHasThisMacAndComingSoon`,
  `commandNOpensItAndTypingGoesToItsSearch`, `thePlusOpensItOnItsRepository`, `anEmptyPaneOffersANewChatHere` (also a
  pinned one and when no chat runs in tmux), `thePickerOffersANewChatForItsPane` (reached by ↑↓ and Return),
  `startPutsTheChatInItsPaneWithTheKeyboard`, `anErrorShowsAndTheFieldsStay`, `aNarrowWindowFitsTheCard`; a rendering in
  dark and light checked by pixels for the picked cards (`rgba(10,132,255,.16)` over `#1F2025`, border `#2F4F7A`).
- [ ] **Step 2: Run**, fail. **Step 3: Implement.** **Step 4: Run** with the grid, sidebar and picker suites. Pass.
- [ ] **Step 5: Docs** (`docs/control-room.md`, CR58 new chat, CR59 worktree, `CLAUDE.md`, `CHANGELOG.md`).
- [ ] **Step 6: Commit** `feat(app): add control room's new chat card`

### Task 5: Knowing that a chat is at its limit

**Files:** Modify `ClaudeHooks/HookEvent.swift`, `ClaudeHooks/HookPayloadFilter.swift` (`errorKind`), `AgentCore/Sessions/ClaudeSession.swift`,
`SessionReducer.swift`; Create `Workdeck/Features/ControlRoom/ChatLimit.swift`, `Writing/UsageLimitLine.swift`; Modify
`ControlRoomController.swift`; Test the hook, reducer and controller suites, `ChatLimitTests.swift`, `UsageLimitLineTests.swift`

**Interfaces — Produces:** `struct ChatLimit { account: String; window: UsageWindowKind?; resetsAt: Date?; stoppedMidTask: Bool }`;
`ControlRoomController.limit(of sessionID: String) -> ChatLimit?`; `UsageLimitLine.isShown(in lines: [String]) -> Bool`
(the last 8 non-blank lines, SGR marks removed, one beginning "Usage limit reached").

- [ ] **Step 1: Failing tests:** `onlyDocumentedErrorKindsAreKept` (an unknown value, `error_details` and
  `last_assistant_message` never reach the event), `aFullWindowPutsItsAccountsChatsAtTheLimit`, `aResetEndsIt`,
  `aRateLimitFailureMarksItsChat`, `aPromptOrAnEventAfterItEndsTheMark`, `workingMeansStoppedMidTask`,
  `theScreenIsReadOnlyWhenSilentAndNearlyFull` (30 s, 90 %, tmux, working), `codexAndOutsideTmuxAreLeftOut`,
  `theLineIsFoundUnderColorsAndNotInAReplyAbove`.

**Settled (builder check):**
- `errorKind` is an optional `String` holding `rate_limit` or nothing: an unknown enum value would drop the whole event
  line, and old lines must decode.
- `StopFailure` sets the chat idle, so a `rate_limit` failure always counts as stopped mid-task.
- Only a prompt, a main agent's tool call, `Stop` or `SessionStart` ends the mark, never a notification (`idle_prompt`
  comes about a minute after). Test `anIdlePromptKeepsTheMark`.
- The controller has no usage and refreshes on events only: inject `usage: (String?) -> [UsageWindow]`, check every 30 s
  while the window is open, and give `ControlRoomWriter` `func showsUsageLimit(sessionID:) async -> Bool` (never lines).
  `AppDelegate.swift` and `Writing/ControlRoomWriter.swift` are part of this task.
- [ ] **Step 2: Run**, fail. **Step 3: Implement.** **Step 4: Run**, pass.
- [ ] **Step 5: Commit** `feat(app): tell which chats a plan limit stopped`

### Task 6: Continuing on another account

**Files:** Create `Dialogs/AccountSwitcher.swift`, `Dialogs/LimitSwitchModel.swift`; Modify `ControlRoomGridController.swift`
(end and refill a pane as one move), `ChatsController.swift` or `ChatLaunch` use as needed, `AppDelegate.swift`; Test
`AccountSwitcherTests.swift`, `LimitSwitchModelTests.swift`, `ControlRoomGridControllerTests.swift`

**Interfaces — Consumes:** Tasks 3, 5; the × path's end and its checks. **Produces:**
`protocol AccountSwitching { func move(_ chat: ChatToMove, to account: String) async -> Result<Void, SwitchError> }`,
`enum SwitchError { case notLinked(String), notEnded, stillRunning(command: String), notStarted(command: String) }`; `LimitSwitchModel` (choices, `picked`,
`setsDefault`, `error`, `isMoving`, `caution: ControlRoomPaneClose.Reason?`, `continue() async -> Bool`).

- [ ] **Step 1: Failing tests:** `theOrderIsLinkEndResume` (recorded calls), `aFailedLinkEndsNothing`,
  `aSessionThatStaysStartsNothing`, `theChatReturnsToItsPaneAndPin`, `theFillLeavesThePaneAlone`,
  `midTaskSaysContinueAndIdleSaysNothing`, `anAlreadyLinkedChatIsNotLinkedAgain`, `aFailedResumeOffersTheCommand`,
  `aSecondContinueDoesNothing`, `aFullAccountCannotBePicked`, `theCheckboxSetsTheProjectsDefault`,
  `aDraftOrASharedTerminalIsSaidFirst`.

**Settled (builder check):**
- **Gone means the process, not the session:** `kill-session` answers before `claude` has left. A chat without a known
  PID cannot be moved. After the end, poll `ProcessLiveness` for that PID and its start time up to 10 s; still alive:
  start nothing, `stillRunning` with the command to copy. Never SIGKILL. Tests `aProcessThatOutlivesItsSessionStartsNothing`,
  `aChatWithoutAProcessCannotBeMoved`.
- The × path's `end` is private, returns nothing, raises the failure card and refills the pane: split out a version that
  returns its result and shows no card. The slot stays in `closing` until the new session is placed (that blocks the
  fill); then the slot is cleared and the session placed with `pins: false`, which keeps a pin. Task 3's reservation
  covers the slot for `run`.
- The chat may have no pane (offered from the list or the feed): `ChatToMove.slot` is optional; without one it ends
  through `controlRoom.endTmuxSession` and is placed as Open would, and the card names that pane.
- Finding the chat: a `ChatsController` method scans every instance with the recorded links and gives the summary whose
  owner or `linkedInto` holds `session.instance ?? "main"`. `ChatLaunch.prepare` runs first for its folder, ID and
  transcript checks and the link (its arguments are dropped, `run` takes a command); the summary's `cwd` is used, never
  the session's, since resume looks under the project directory's name. The default goes through `setDefaultAccount`.
- A resumed chat is blank until its first prompt and would leave the list: a moved chat stays listed under its title.
  Test `aMovedIdleChatStaysListed`.
- [ ] **Step 2: Run**, fail. **Step 3: Implement.** **Step 4: Run** with the Chats, tmux and grid suites. Pass.
- [ ] **Step 5: Commit** `feat(app): move a chat to another account in its pane`

### Task 7: The limit's marks and card

**Files:** Create `Views/ControlRoomLimitCard.swift`; Modify `ControlRoomPaneView.swift`, `ControlRoomSidebar.swift`,
`ControlRoomMessageViews.swift`, `Feed/FeedBuilder.swift` (the chat's own limit row), `ControlRoomText.swift`; Test
`ControlRoomLimitCardTests.swift`, the feed's and header's suites; Docs

- [ ] **Step 1: Failing tests:** `noCardOpensByItself`, `thePaneTheRowAndTheFeedShowTheLimit`,
  `oneAccountShowsWordsOnly`, `theCardsWords` (mid-task, idle, no reset time, weekly), `theChatsOwnAccountIsLastAndOff`,
  `waitClosesTheCard`, `continueShowsProgressThenThePane`, `anErrorStays`; the header's width tests with the new button.
- [ ] **Step 2: Run**, fail. **Step 3: Implement.** **Step 4: Run**, pass.
- [ ] **Step 5: Docs** (`docs/control-room.md`, CR60 limit, CR61 continue; `docs/install.md`'s privacy list; `CLAUDE.md`,
  `CHANGELOG.md`). **Step 6: Commit** `feat(app): offer another account when a chat reaches its limit`

### Task 8: First run

**Files:** Create `Views/ControlRoomWelcomeCard.swift`, `Dialogs/WelcomeModel.swift`; Modify `ControlRoomController.swift`
or the window (when it shows), `AppDelegate.swift`; Test `WelcomeModelTests.swift`, `ControlRoomWelcomeCardTests.swift`; Docs

- [ ] **Step 1: Failing tests:** `itShowsOnceAndNeverAgain`, `aLoginLaunchDoesNotSpendIt`, `itWaitsForAnotherCard`,
  `theCountsAreThisMacs`, `turnOnTurnsTheSettingOnAndChecksTheRow`, `withoutTmuxItSaysHowToInstall`,
  `hooksShowOnlyWhenNotConnected`, `theRunsCardIsComingSoon`, `hostedTestsNeverSeeIt` (the default is off outside the app).

**Settled (builder check):** whether to greet is injected, off by default, and turned on by `AppDelegate` after its test
guard. "9 chats found in 5 repositories" counts live and ended chats once they are loaded.
- [ ] **Step 2: Run**, fail. **Step 3: Implement.** **Step 4: Run** with every ControlRoom suite. Pass.
- [ ] **Step 5: Docs** (CR62; `TODO.md` item 22: part 4 done, `.worktreeinclude` and removing worktrees noted; the
  spec's status). **Step 6: Commit** `feat(app): greet control room's first run`

## The controller's own checks (not a task)

Before Task 3: on a scratch haiku chat in a private tmux and a temporary repository, whether `claude --session-id <id>
"prompt"` keeps the ID, and whether a new worktree under a trusted repository asks for trust. Either answer goes to the
ledger and into Task 3's dispatch. After Task 8: the whole-change review, one fix round, the full suite. No install.
