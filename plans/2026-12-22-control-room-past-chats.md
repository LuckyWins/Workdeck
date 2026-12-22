# Control Room: Past Chats, Even Cards, Folder or Worktree — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Control Room continues chats that ended, and the New chat card asks plainly whether a chat works in the project
folder or in a worktree, on a new branch or one that exists.

**Architecture:** one service, `ChatContinuer`, resumes a chat in Workdeck's tmux for three ways in (the pane's picker,
the Ended list, the ended chat's feed) on the pieces part 4 made: `ChatMoving`, `ChatTerminalStart`, the grid's kept
panes. `PastChats` reads the Chats window's index for the picker. git gains one read, `branches(in:)`, and
`addWorktree` takes a `ChatWorktree`; `NewChatModel` holds the two choices.

**Tech Stack:** Swift 6, SwiftUI and AppKit (macOS 26), git through `Process`, tmux, Swift Testing.

**Spec:** `specs/2026-12-22-control-room-past-chats-design.md`

## Global Constraints

- Every text, order and rule is the spec's §3–§5; copy verbatim. Colors and sizes: the metrics part 4 has
  (`ControlRoomChoiceMetrics`, `ControlRoomPickerMetrics`, `ControlRoomDialogCardMetrics`) and the values in each task.
- Never two `claude` processes for one transcript: a doubt starts nothing.
- Titles, chats' names, branches, folders: never logged, stored, in `description`/`customMirror`, or in tmux's arguments.
- No transcript is changed or removed. git runs only in `SystemGitCheckouts`, arguments as an array, no shell.
- Tests use temporary folders and repositories, fakes for tmux, `makeTestDefaults()`, `OffscreenWindow`; never the real
  tmux socket, home folder, `claude` or `codex`. Made-up names in fixtures.
- Targeted suites per task with `-skipPackagePluginValidation`; the full suite once, at the end. New build warnings: none.
- Commits per `CLAUDE.md`, scope `app`, without trailers. Nothing is pushed or installed.

## Review Focus

1. Continue pressed twice, or a double click and then Return: one start (Task 5, `aSecondContinueIsRefused`).
2. The person types in the message field while the chat starts: its pane does not take the keyboard (Task 5,
   `theKeyboardThatMovedStaysThere`).
3. The chat came to run after the list was read (resumed in Terminal): it is opened, not started (Task 6,
   `aChatThatRunsByNowIsOpened`).
4. The branch was deleted, or its worktree's folder, between the list and Start: a sentence in the card, no chat, nothing
   left behind (Task 2, `anExistingBranchThatIsGoneMakesNothing`).
5. Esc with the branch list open closes the list, and a typed first message is still there (Task 4, `escClosesTheListOnly`).

---

### Task 1: Even cards, and the build warning

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomNewChatCard.swift` (`ControlRoomNewChatCardColumns`, `section`,
  `agents`), `Views/ControlRoomCardChoices.swift` (`ControlRoomChoiceRow`), `Views/ControlRoomMarkdownView.swift:360`
- Test: `WorkdeckTests/ControlRoom/ControlRoomNewChatCardTests.swift`

**Interfaces — Produces:** `ControlRoomChoiceRow` fills a taller proposed height when all its cards are in one row, each
card as tall as the row; without a height it is as today (the Mac row, the limit card). The columns propose the taller
side's height to both while they are beside each other.

- [ ] **Step 1: Failing test** `agentsAreAsTallAsAccounts`: the card at 700 pt with three accounts with bars; the frames of
  "Claude Code", "Codex" and every account have one `minY` and one `height`. `underEachOtherTheyKeepTheirHeights` at 420 pt.
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/ControlRoomNewChatCardTests`: the first fails on the height.
- [ ] **Step 3: Implement.** In the Markdown view, `nonisolated(unsafe) let texts = texts` before the geometry closure, with
  a comment that SwiftUI runs it on the main thread during layout.
- [ ] **Step 4: Run** it with `ControlRoomLimitCardTests` and `ControlRoomMarkdownViewTests`: pass; the build has no
  warning in either file.
- [ ] **Step 5: Commit** `fix(app): make the agents' cards as tall as the accounts'`

---

### Task 2: git's branches and worktrees by choice

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Dialogs/GitCheckout.swift`, `WorkdeckTests/Fakes/FakeGitCheckouts.swift`
- Test: `WorkdeckTests/ControlRoom/GitCheckoutTests.swift`

**Interfaces — Produces:**
- `nonisolated struct GitBranch: Equatable, Sendable, Identifiable { let name: String; let committedAt: Date; let worktree: URL?; let isWorktreeMissing: Bool }`,
  `id` the name; descriptions leave name and path out. `worktree` is the checkout that has the branch, the main one too.
- `nonisolated enum ChatWorktree: Equatable, Sendable { case new(branch: String, from: String?), existing(branch: String) }`;
  `from` `nil` is the folder's `HEAD`. Descriptions give the case only.
- `GitCheckouts.branches(in folder: URL) async -> [GitBranch]?`, newest commit first, `nil` when git cannot list them.
- `GitCheckouts.addWorktree(_ worktree: ChatWorktree, in folder: URL) async -> Result<URL, GitError>`. The old
  `addWorktree(branch:in:)` stays as an extension that picks the case, until Task 3 removes it.

**Settled:** `for-each-ref --sort=-committerdate --format=%(refname)%00%(committerdate:unix)%00%(worktreepath) refs/heads`
(checked on git 2.54: a worktree whose folder was removed by hand is still named, and `worktree add` refuses the branch).
`.new` with a name that exists, in any case, fails with "A branch named '<it>' already exists."; "from" is resolved with
`commit("refs/heads/" + from)`, and one that is gone fails with "The branch '<from>' is gone.". `.existing`: on the
`adding` queue the branch is looked up again; with a worktree whose folder is there, that folder is the answer and nothing
is made; without one it is checked out as today; gone, "The branch '<name>' is gone.".

- [ ] **Step 1: Failing tests**, in temporary repositories: `branchesComeNewestFirstWithTheirWorktrees` (dates from
  `GIT_COMMITTER_DATE`; the main checkout's own branch has its root as `worktree`), `aWorktreeRemovedByHandIsMissing`,
  `aNewBranchStartsFromTheOneNamed` (`rev-parse` of both agree, and `HEAD` differs), `aNewBranchThatExistsIsRefused`
  (nothing made), `anExistingBranchsWorktreeIsUsed` (same URL, `worktree list` unchanged),
  `anExistingBranchGetsAWorktree`, `anExistingBranchThatIsGoneMakesNothing`, `aStartThatIsGoneMakesNothing`,
  `descriptionsNameNoBranch`.
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/GitCheckoutTests`: build errors.
- [ ] **Step 3: Implement.** The fake: `branchList: [GitBranch]?` beside `branches`, and `added` records `<folder> new
  <branch> from <from or HEAD>` or `<folder> existing <branch>`.
- [ ] **Step 4: Run** it with `NewChatModelTests` and `ChatStarterTests`: pass.
- [ ] **Step 5: Commit** `feat(app): list a repository's branches and their worktrees`

---

### Task 3: Project folder or worktree

**Files:**
- Modify: `Dialogs/NewChatModel.swift`, `Dialogs/ChatStarter.swift`, `Views/ControlRoomNewChatCard.swift`,
  `Views/ControlRoomText.swift`, `ControlRoomController.swift` (`liveFolders`), `Workdeck/App/AppDelegate.swift`
- Test: `NewChatModelTests.swift`, `ChatStarterTests.swift`, `ControlRoomNewChatCardTests.swift`

**Interfaces — Consumes:** Task 2's types. **Produces:**
- `nonisolated enum ChatPlace { case folder, worktree }`, `nonisolated enum BranchPick: Equatable, Sendable { case new, existing(String) }`
  in place of `BranchChoice`.
- `NewChatModel`: `var place: ChatPlace` (first `.folder`, whoever else works there), `var branchPick: BranchPick` (first
  `.new`), `var branchName: String`, `var baseBranch: String?` (`nil`: the current one), `private(set) var branches: [GitBranch]`,
  `func readBranches()`, `var folderWarning: String?`, `var branchNote: (text: String, isWarning: Bool)?`.
- `NewChatRequest.worktree: ChatWorktree?` in place of `worktreeBranch` and `madeWorktree`.
- `NewChatSources.liveChats: () -> [LiveChatPlace]` in place of `liveFolders`;
  `nonisolated struct LiveChatPlace { var folder: FolderCandidate; var name: String? }`, the name out of the descriptions;
  `ControlRoomController.liveChatPlaces` fills it, `ControlRoomText.chatName`'s rule for the title.

**Settled:** picking another project forgets `place`, `branchPick` and `baseBranch`, as `pickedBranch` today. Branches are read when
`place` becomes `.worktree`. A chat is in a checkout when git names that checkout as its root (today's `checkout(of:live:git:)`
rule), for the folder and for a branch's worktree alike. A start that fails with `madeWorktree` sets
`branchPick = .existing(branch)` and reads the branches again; `keptWorktree` goes.
Texts: `WORKS IN`; `Project folder`, `on <branch>, the files as they are`, `on a detached HEAD, the files as they are`;
`Worktree`, `on another branch, with files of its own`; `Use a worktree`; the rest from the spec's §5.

- [ ] **Step 1: Failing tests** in the model: `theProjectFolderIsPickedThoughAnotherChatWorksThere` (replaces
  `anotherLiveChatInTheCheckoutPicksTheWorktree`; asserts the warning for one named, one unnamed and three chats),
  `aNewBranchStartsFromTheCurrentOneOrAnother` (the request's `.new(branch:from:)`, and the note with and without its second
  sentence), `anExistingBranchIsAskedFor` (`.existing`, the three notes), `aTypedNameThatExistsCannotStart` (orange note,
  `canStart` false; typed on, true), `aSuggestedNameIsNumberedAtStart`, `aMadeWorktreesBranchIsPicked` (replaces the
  `keptWorktree` pair). In the starter: `anExistingWorktreeIsWhereTheChatStarts` (the subfolder rule too). In the card:
  `theFolderHasNoBranchRow`, `useAWorktreePicksIt`, `aWorktreeShowsItsBranch`.
- [ ] **Step 2: Run** the three suites: build errors.
- [ ] **Step 3: Implement.** The two cards are `ControlRoomChoiceCard`s in a `ControlRoomChoiceRow`, the branch name in SF
  Mono; the warning 12 pt `#FFB340` (light: `ControlRoomTint.orange`) with the link as "Choose a folder…" is drawn, a stop
  of Tab. BRANCH here: the field with `branchName` and "from" as text; its two buttons come in Task 4. Remove
  `addWorktree(branch:in:)`, `branchExists` if nothing uses it, and part 4's unused texts.
- [ ] **Step 4: Run** the three suites with `ControlRoomGridControllerTests`: pass.
- [ ] **Step 5: Commit** `feat(app): ask whether a new chat works in the folder or a worktree`

---

### Task 4: The list of branches

**Files:**
- Create: `Views/ControlRoomBranchList.swift`
- Modify: `Views/ControlRoomNewChatCard.swift`, `Views/ControlRoomDialogCard.swift`, `Views/ControlRoomText.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomBranchListTests.swift`

**Interfaces — Consumes:** `NewChatModel.branches`, `branchPick`, `baseBranch`, `readBranches()`. **Produces:**
- `nonisolated enum BranchListRows { static func rows(_ branches: [GitBranch], current: String?, kind: Kind, query: String, now: Date) -> [Row] }`,
  `Kind` `.pick` or `.base`; `Row` has `name`, `note`, `isOffered`, `isPicked`, and `.newBranch` as the pick list's first.
- `ControlRoomDialogCard` takes an `over: Content?` drawn over the whole card at an anchor's frame, with its outside click.
- `ControlRoomText.age(_:now:calendar:)`: "now", "40 min", "2 h", "yesterday", "Dec 9" (Task 6 uses it too).

**Settled:** drawn over the card, not in its scroll view, which would cut it. The base list's current branch is offered,
its note "current". The query matches the name anywhere, case aside; "New branch" shows only without one. Values (0N): fill
`#2A2B31`, line `#48484E`, radius 12, padding 8, 5 pt from the row; rows 12.5 pt SF Mono, a 12 pt column with a blue `✓`,
notes 11 pt; picked `ControlRoomPickerMetrics.selection`; not offered 50 %. The buttons: `#26272D`, line `#3A3B42`, radius
8, padding 7 × 10, the branch symbol (`arrow.triangle.branch`) and a chevron; "from" at most 200 pt, cut in the middle.

- [ ] **Step 1: Failing tests:** `theCurrentBranchIsFirstAndNotOffered`, `notesNameTheWorktreeAndTheAge`,
  `aMissingWorktreeIsNotOffered`, `theBaseListOffersTheCurrentBranch`, `typingNarrowsAndLeavesNewBranchOut`,
  `arrowsPassWhatIsNotOffered`, `returnPicksAndGivesTheKeyboardBack`, `escClosesTheListOnly`, `aClickElsewhereClosesTheListOnly`,
  `theListStaysInsideTheWindow` (a 700 × 560 window: over the row when there is more room).
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/ControlRoomBranchListTests`: build errors.
- [ ] **Step 3: Implement.** The search is `ControlRoomPlainLineField`, as the project's. ⌘↩ with the list open starts the
  chat with what is picked.
- [ ] **Step 4: Run** it with `ControlRoomNewChatCardTests` and `ControlRoomDialogCardTests`: pass.
- [ ] **Step 5: Commit** `feat(app): pick a worktree's branch from the ones you have`

---

### Task 5: Continuing a chat

**Files:**
- Create: `Dialogs/ChatStartGuard.swift`, `Dialogs/ChatContinuer.swift`, `WorkdeckTests/Fakes/FakeChatContinuer.swift`
- Modify: `Dialogs/AccountSwitcher.swift` (`release` and its tasks move to the guard), `Grid/ControlRoomGridController.swift`,
  `Views/ControlRoomWindowKeys.swift`, `Views/ControlRoomWindow.swift`
- Test: `WorkdeckTests/ControlRoom/ChatContinuerTests.swift`, `AccountSwitcherTests.swift`, `ControlRoomGridControllerTests.swift`

**Interfaces — Produces:**
- `@MainActor final class ChatStartGuard { func isStarting(_ id: String) -> Bool; func begin(_ id: String, takesOver: Bool) -> Bool; func cancel(_ id: String); func finish(_ id: String, whenGone isListed: @escaping () -> Bool) }`:
  the one holder of `ChatMoving.beginMoving`/`finishMoving`. `begin` is `false` while another start of the chat is under way or
  the Chats window opens it, and, unless `takesOver` (a move, which checked the process), while one has not reported yet.
- `nonisolated struct ChatToContinue: Equatable, Sendable { var sessionID: String; var account: String }`
- `nonisolated enum ChatContinueError: Error, Equatable, Sendable { case tmuxMissing, accountMissing(String), chatMissing, beingOpened, notPrepared(ChatLaunchError), notStarted, startUnknown }`
  with `message`; descriptions give the case only.
- `@MainActor protocol ChatContinuing: AnyObject { func continueChat(_ chat: ChatToContinue, in target: PaneTarget, takesKeyboard: Bool) async -> Result<Void, ChatContinueError> }`
- `PaneTarget.picked(Int)`: as `.slot`, and `arrive` pins it. `PaneReserving.reserve(_:for:takesKeyboard:)`, `false` by an
  extension. `ControlRoomGridController.keyboardOwner: () -> ObjectIdentifier?`, the window's first responder.

**Settled:** the order is the spec's §3 "Continuing", steps 2–5; the pane is reserved before the disk is read. The chat is
found with `ChatMoving.chat(_:on:)`; `prepare` links nothing when the account owns it or has the link. After a start,
`controlRoom.chatMoved(_:to:)`. `.startUnknown` ends the guard with `finish`, any other failure with `cancel`. The run is a
`Task.immediate` of its own, as a move's. With `takesKeyboard`, `arrive` focuses the pane only when `isKeyWindow()` and
`keyboardOwner()` is the one noted at `reserve`. Messages: `chatMissing` "This chat's transcript was not found.",
`beingOpened` "This chat is being opened already.", `notStarted` "The chat did not start in Workdeck's tmux.",
`startUnknown` "Workdeck does not know whether the chat started. Look for it in the list before you continue it again.";
the others are the ones the New chat card and `ChatLaunchError` have. The Chats window's line for a chat held by the guard
(`ChatsText.isMoving`) must be true of both: "Control Room is opening this chat."

- [ ] **Step 1: Failing tests:** `itResumesWithoutAPromptOnItsAccount` (the script's command; tmux's arguments hold no title
  or folder of a worktree), `itsPaneIsKeptFirstAndPinned`, `aSecondContinueIsRefused` (during, and after until the process
  reported), `aMoveTakesOverAStartThatHasNotReported`, `aGoneFolderStartsNothing`, `anUnknownStartKeepsTheChatHeld`,
  `itIsListedBeforeItsFirstPrompt`, `itsPaneTakesTheKeyboard`, `theKeyboardThatMovedStaysThere`,
  `withTheWindowClosedItWaitsInItsPane`, `logsNameTheAccountOnly`.
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/ChatContinuerTests`: build errors.
- [ ] **Step 3: Implement**, moving the release loop as it is.
- [ ] **Step 4: Run** it with `AccountSwitcherTests`, `ChatStarterTests`, `ControlRoomGridControllerTests`: pass, the
  switcher's tests unchanged but for its initializer.
- [ ] **Step 5: Commit** `feat(app): continue a chat that ended in a pane`

---

### Task 6: Past chats in the pane's picker

**Files:**
- Create: `Workdeck/Features/ControlRoom/PastChats.swift`
- Modify: `Grid/ControlRoomPicker.swift`, `Grid/ControlRoomPanePickerView.swift`, `Grid/ControlRoomGridController.swift`,
  `Grid/ControlRoomPaneView.swift`, `Views/ControlRoomCloseCard.swift`, `Views/ControlRoomWindow.swift`,
  `Views/ControlRoomText.swift`, `Workdeck/App/AppDelegate.swift`
- Test: `WorkdeckTests/ControlRoom/PastChatsTests.swift`, `ControlRoomPickerTests.swift`, `ControlRoomGridViewsTests.swift`

**Interfaces — Consumes:** Task 5's `ChatContinuing`, `ChatToContinue`, `PaneTarget.picked`; Task 4's `age`. **Produces:**
- `nonisolated struct PastChatRow: Identifiable, Equatable, Sendable { let id: String; let sessionID, project, title, account: String; let isAtLimit: Bool; let lastChange: Date }`;
  `id` is `ChatSummary.rowID`; the title is out of the descriptions.
- `nonisolated enum PastChatList`: `static let latest = 5`, `static let mostMatches = 30`,
  `static func rows(_ chats: [ChatSummary], busy: Set<String>, lastAccounts: [String: String], accounts: [AccountChoice], query: String) -> (rows: [PastChatRow], more: Int)`,
  `static func account(of chat: ChatSummary, last: String?, on: [String]) -> String?`.
- `@MainActor @Observable final class PastChats`: `rows(query:)`, `isReading`, `refresh()`, `forget()`,
  `account(ofEnded: ControlRoomChat) -> String?`; built from closures (scan, live IDs, starting IDs, last accounts, accounts).
- `ControlRoomPickerSection.past`, third in `allCases`; `ControlRoomPickerItem.past(String)`.
- Grid: `var pastChats: PastChats?`, `var continuer: (any ChatContinuing)?`,
  `func continueChat(_ chat: ChatToContinue, in target: PaneTarget, takesKeyboard: Bool)`, `func isContinuing(_ sessionID: String) -> Bool`,
  `func isContinuing(in slot: Int) -> Bool`, `private(set) var continueFailure: ChatContinueError?`.

**Settled:** `busy` holds every live session, blank ones too, and those `ChatStartGuard.isStarting`. `continueChat` first asks
`controlRoom` whether the chat runs by now and then opens it. `continueFailure` shows and is dismissed exactly as
`closeFailed` (one card at a time, a question first, dropped with the window). `forget()` as the window closes. The account
and the age are 11 pt secondary text, `limit` orange. Sources are set in `AppDelegate` after its test guard.

- [ ] **Step 1: Failing tests:** `theLatestFiveAndHowManyMore`, `searchFindsOlderOnesByProjectAndTitle`,
  `searchShowsThirtyAtMost`, `whatCannotGoOnIsLeftOut` (live, blank, starting, folder gone, every account off),
  `theAccountItLastRanOnComesFirst` (then the owner, then a linked one), `aWorktreesChatIsItsRepositorys`,
  `oneAccountIsNotNamed`, `returnAloneNeverContinues`, `typingPicksTheFirstMatch`, `aPickClosesThePickerAndPinsThePane`,
  `aChatThatRunsByNowIsOpened`, `anEmptyPaneSaysContinuing`, `aFailureShowsItsCard`, `closingTheWindowForgetsTheTitles`,
  `withoutTmuxThereIsNoSection`.
- [ ] **Step 2: Run** the three suites: build errors.
- [ ] **Step 3: Implement.** A title goes through `ControlRoomText.oneLine`.
- [ ] **Step 4: Run** them with `ControlRoomCloseCardTests`, `ControlRoomGridControllerTests`: pass.
- [ ] **Step 5: Commit** `feat(app): continue past chats from a pane's picker`

---

### Task 7: The Ended list and the ended chat's feed

**Files:**
- Create: `Views/ControlRoomEndedBar.swift`
- Modify: `Views/ControlRoomSidebar.swift`, `Views/ControlRoomFeedView.swift`, `Views/ControlRoomWindow.swift`, `Views/ControlRoomText.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomEndedBarTests.swift`, `ControlRoomViewsTests.swift`

**Interfaces — Consumes:** Task 6's grid functions and `PastChats.account(ofEnded:)`. **Produces:**
`ControlRoomGridController.continueEnded(_ chat: ControlRoomChat)` (target `.open`, takes the keyboard; nothing for Codex),
`endedBar(for chat: ControlRoomChat) -> ControlRoomEndedBar.Content?` (note, `isStarting`, `isEnabled`), and
`EnvironmentValues.controlRoomEndedChats` that carries both to the feed.

**Settled:** the row's named action and menu item read "Continue" for an ended chat. The bar takes the composer's place
only for an ended Claude Code chat; its draft stays in `ComposerModel`. Values (0M): 8 pt over it, 10 at its sides and
under; fill `#26272D`, line `#3A3B42`, radius 14, padding 8, 13 before the text; 13 pt and 11 pt `#98989D`; a main
`ControlRoomCardButton` with its progress while the chat starts. The bar goes as the chat is live again.

- [ ] **Step 1: Failing tests:** `returnAndADoubleClickContinueAnEndedChat`, `anEndedCodexChatDoesNothing`,
  `theBarNamesThePaneAndTheAccount` (pane, Terminal, one account), `withoutTmuxTheBarSaysHowToInstallIt`,
  `theButtonShowsProgressAndStartsOnce`, `aLiveChatHasItsFieldAndItsDraftBack`.
- [ ] **Step 2: Run** the two suites: build errors.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them with `ControlRoomComposerViewTests`: pass.
- [ ] **Step 5: Commit** `feat(app): continue an ended chat from the list and its feed`

---

### Task 8: Words, checks, the whole suite

**Files:** `docs/control-room.md`, `docs/testing.md` (CR59, new CR63–CR65), `CLAUDE.md`, `CHANGELOG.md`, `TODO.md`, the
status lines of this spec and of part 4's §4

- [ ] **Step 1:** Write them. `CHANGELOG.md`: past chats under New; the card's folder-or-worktree choice in the line that
  announces the card, which is not released yet.
- [ ] **Step 2: Look at it:** render the picker, the ended feed, the New chat card with both choices and an open list, light
  and dark, in an offscreen window; compare with 0L–0N′.
- [ ] **Step 3: Run the full suite** (`make test`): all pass; `python3 -I scripts/release/test_release.py` too, for the
  changelog.
- [ ] **Step 4: Commit** `docs: past chats and a new chat's folder or worktree`, then the whole-branch review of this plan's
  range and its one round of fixes.
