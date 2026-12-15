# Control Room Part 1 — The Window and the Feed Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Control Room window that lists every live chat on this Mac (and those ended in the last 7 days) and shows what the agents did and said as a read-only feed.

**Architecture:** The session store gains a tap that hands every raw hook event to a listener, and archives an ended session's event file for 7 days instead of deleting it. A pure feed builder turns events and agents' words into messages; a words reader takes the agent's last text of a turn from the end of its transcript, for display only. A `MainActor` controller joins them for a SwiftUI `Window` scene, opened from the Claude Code row's menu and as an application (reopen, a launch by hand).

**Tech Stack:** Swift 6, SwiftUI, AppKit (activation policy, reopen), Swift Testing.

**Spec:** `specs/2026-12-15-control-room-1-window-design.md`

## Global Constraints

- Agents' words are display-only: never written to `UserDefaults`, a file, a log, Copy Diagnostics, the feedback attachment, `recap.json`, the CLI's output or a process argument; types holding them leave the text out of `description` and `customMirror` (spec §6).
- `~/.codex/auth.json` is never read. Prompt text is never read or shown ("You" markers only).
- Archived event files keep exactly what live ones hold; they live 7 days; the notch and the live list never read them (spec §5).
- Copy (exact): window title `Control Room`; menu row `Control Room…`; sidebar row `Everyone`; section `Ended`; filter `Needs you`; empty list `No agents are running.`; empty feed `Nothing in the last 7 days.`; day headers `Today`, `Yesterday`, then the weekday and date.
- Long words: up to 6 lines, the rest behind a click; Markdown shown as plain text.
- Native look: split view with a sidebar, system fonts and colors, light and dark; status ring colors from the notch (`SessionsNotchViews.swift`), agent marks as `AgentIcon` / `AgentKind.color`.
- `CLAUDE.md` conventions: Swift 6 strict concurrency, `nonisolated` pure types, wrap system services behind protocols (activation policy, launch detection), Swift Testing with `makeTestDefaults()` and temporary folders, English only; Conventional Commits ≤ 72 characters, no `Co-Authored-By`, no mention of Claude or AI tools; a user-visible change adds a `CHANGELOG.md` line in the same commit.
- Single tests need their parentheses in `-only-testing` (`…/<Suite>/<test>()`); "Test run with 0 tests" means the filter matched nothing.

## Review Focus

- A long session whose event file was trimmed (the store keeps the newest ~500 KB): the feed must show what remains without inventing turns; Task 2's `aTrimmedFileStartsMidTurn` pins it.
- A transcript being written while it is read (a half line at the end): the words reader skips it; Task 3's `aHalfWrittenLastLineIsSkipped` pins it.
- The same event arriving through the history load and then the tap (the window opens while a session writes): no duplicate messages; Task 4's `anEventLoadedAndTappedShowsOnce` pins it.
- Midnight while the window is open: today's messages move under `Yesterday`; Task 2's `dayHeadersFollowTheCalendar` pins it with a fixed calendar.
- A chat that ends while picked: it stays picked and moves to Ended; Task 4's `aPickedChatThatEndsStaysPicked` pins it.

---

### Task 1: The store's event tap and the 7-day archive

**Files:**
- Modify: `AgentCore/Sessions/ClaudeSessionStore.swift` (init, `reload()` around L125 and the synthetic interrupt around L139, `remove(_:)` around L258)
- Test: `WorkdeckTests/` — the existing `ClaudeSessionStoreTests` (with `makeTemporaryDirectory()`, `FakeLiveness`, `writeSessionEvent`, `hookEvent`)

**Interfaces:**
- Produces: `ClaudeSessionStore.onEvents: (([HookEvent]) -> Void)?` (`@ObservationIgnored`, a slot of its own beside `onChange`), called on the main actor with each batch of raw events in file order as `reload()` reads them, and with the synthetic `.interrupt` event when the store adds one.
- Produces: init parameter `archiveDirectory: URL? = nil`; when set and `ownsFiles` is true, `remove(_:)` moves the session's event file into it (replacing a file of the same name) instead of deleting it; `nil` keeps today's delete.
- Produces: `static let archiveLifetime: TimeInterval = 7 * 86_400` and `func removeExpiredArchives(now: Date)`, which deletes archived files whose modification date is older than `archiveLifetime`; called at start and on the store's existing timer at most once an hour.
- Produces: `static func archiveDirectory(for directory: URL) -> URL` = the sibling `<directory name>-ended` (`sessions-ended`, `sessions-codex-ended`).

- [ ] **Step 1: Tests** in `ClaudeSessionStoreTests`:
  - `theTapGetsEveryEventInOrder`: three events written in two reloads → `onEvents` received them in order, each once.
  - `theTapGetsTheAddedInterrupt`: a session whose transcript reader reports an interrupt (the existing fake) → the tap receives the `.interrupt` event.
  - `anEndedSessionsFileMovesToTheArchive`: with `archiveDirectory` set, a session whose process died → its file is in the archive with the same bytes, not in `directory`, and `sessions` no longer lists it.
  - `withoutAnArchiveTheFileIsDeleted`: `archiveDirectory: nil` → the file is gone (today's behavior).
  - `aStoreNeverReadsItsArchive`: a file placed in the archive → `sessions` stays empty and the tap gets nothing.
  - `expiredArchivesAreRemoved`: archived files dated 8 days and 6 days ago → after `removeExpiredArchives(now:)` only the 6-day one remains.
  - `theCLIStoreNeverArchives`: `ownsFiles: false` with an archive set → the file stays where it is.
- [ ] **Step 2: Run** `xcodebuild -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/ClaudeSessionStoreTests 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`. Expected: compile failure (new members missing).
- [ ] **Step 3: Implement** the interfaces. Pass `archiveDirectory: ClaudeSessionStore.archiveDirectory(for: directory)` where the app creates its two stores (`AppDelegate` around L67 and L87, inside `ClaudeSessionsController` / `CodexSessionsController`); the CLI's store stays without one.
- [ ] **Step 4: Run** `ClaudeSessionStoreTests`, `ClaudeSessionsControllerTests` and the Codex sessions controller's tests. Expected: pass, counts not 0.
- [ ] **Step 5: Commit** `feat(sessions): hand raw events to a listener and archive ended files`.

### Task 2: The feed builder

**Files:**
- Create: `Workdeck/Features/ControlRoom/Feed/FeedModel.swift`, `Workdeck/Features/ControlRoom/Feed/FeedBuilder.swift`
- Test: `WorkdeckTests/ControlRoom/FeedBuilderTests.swift`

**Interfaces:**
- Produces (all `nonisolated`, `Equatable`, `Sendable`):
  - `struct FeedChat: Hashable { let sessionID: String; let agent: AgentKind; let project: String; let account: String? }` — `project` is the last path component of the session's `cwd`.
  - `struct TurnKey: Hashable { let sessionID: String; let end: Date }`.
  - `struct FeedStep { let summary: String; let file: String?; let added: Int?; let removed: Int? }` (from `HookEvent.action`, `editedFile`, `linesAdded`, `linesRemoved`; a subagent's start as its name).
  - `enum FeedItem: Identifiable` with cases `.you(FeedChat, at: Date)`, `.steps(FeedChat, steps: [FeedStep], at: Date)`, `.words(FeedChat, key: TurnKey)`, `.needsYou(FeedChat, request: String, key: TurnKey, answered: Bool)`, `.system(FeedChat?, FeedSystemLine, at: Date)`, `.day(Date)`; `enum FeedSystemLine { case finished(duration: TimeInterval), interrupted, failed, compacting, ended, limit(String) }`. Words are not in the items: the view looks them up by `TurnKey` (Task 4), so items never hold agent text.
  - `struct FeedFilter { var chat: String?; var needsYouOnly: Bool }`.
  - `enum FeedBuilder`: `static func items(events: [String: [HookEvent]], chats: [String: FeedChat], limits: [(Date, String)], filter: FeedFilter, now: Date, calendar: Calendar) -> [FeedItem]`.
- Turn rules (spec §7a): a turn runs from `UserPromptSubmit` (or the first event after the previous turn ended) to `Stop`, `StopFailure` or `.interrupt`; steps between become one `.steps` item placed before the turn's end; subagent steps fold in, named; a `Notification` (permission or idle prompt) or `PermissionRequest` becomes `.needsYou`, `answered` once a later event of that chat exists; `PreCompact` is `.system(.compacting)`; a session absent from the live set and with no more events gets `.system(.ended)`. `.words` follows each `Stop` with the turn's `TurnKey`. Limits (`limits`) appear only when `filter.chat == nil`. Items older than 7 days are dropped; `.day` headers are inserted where the calendar day changes. `needsYouOnly` keeps `.needsYou` items still unanswered and the `.day` headers they need.

- [ ] **Step 1: Tests** in `FeedBuilderTests` (fixed `now`, UTC calendar, events built with the existing `hookEvent` helper):
  - `aTurnBecomesYouStepsAndWords`: `UserPromptSubmit`, three `PostToolUse` (one an edit `+12 −3` of `RateLimiter.swift`), `Stop` → `[.day, .you, .steps(3 steps), .words(key with the Stop's time)]`.
  - `aPermissionPromptIsNeedsYouUntilAnswered`: a `Notification` (permission prompt) then nothing → `answered == false`; with a later `PostToolUse` → `answered == true`.
  - `subagentStepsFoldIntoTheParent`: `SubagentStart` and its steps → one `.steps` item naming the subagent.
  - `aTurnWithoutPromptStartsAfterThePreviousEnd`: a `Stop`, then steps and another `Stop` with no `UserPromptSubmit` → two turns, no second `.you`.
  - `interruptAndFailureEndTurns`: `.interrupt` → `.system(.interrupted)`; `StopFailure` → `.system(.failed)`; neither has `.words`.
  - `aTrimmedFileStartsMidTurn`: events beginning with steps and a `Stop` (no prompt) → one turn, no invented `.you`.
  - `everyoneShowsLimitsAChatDoesNot`: limits present → in `filter.chat == nil`, absent with a chat picked.
  - `needsYouOnlyKeepsUnansweredRequests`.
  - `dayHeadersFollowTheCalendar`: events at 23:50 and 00:10 → two `.day` items in order.
  - `olderThanSevenDaysIsDropped`.
  - `itemsCarryNoAgentText`: for items built from fixture events, every string found by `Mirror(reflecting:)` in every item is one of the fixtures' step summaries, file names, requests, project names, account labels or limit labels.
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/FeedBuilderTests`. Expected: compile failure.
- [ ] **Step 3: Implement** the types and `FeedBuilder.items`.
- [ ] **Step 4: Run** `FeedBuilderTests`. Expected: pass.
- [ ] **Step 5: Commit** `feat(sessions): build control room's feed from hook events`.

### Task 3: The agent's words

**Files:**
- Create: `Workdeck/Features/ControlRoom/Words/AgentWords.swift`, `Workdeck/Features/ControlRoom/Words/AgentWordsReader.swift`
- Test: `WorkdeckTests/ControlRoom/AgentWordsReaderTests.swift` (fixture transcripts in temporary folders)

**Interfaces:**
- Produces: `struct AgentWords: Equatable, Sendable, CustomStringConvertible, CustomReflectable` — `let text: String`; `description` is `"AgentWords(\(text.count) characters)"`; `customMirror` has no children. `nonisolated`.
- Produces: `enum AgentWordsReader` (`nonisolated`):
  - `static func claudeTranscript(sessionID: String, configDirectory: URL) -> URL?` — the first `<configDirectory>/projects/*/<sessionID>.jsonl` (as `TranscriptInterruptReader.transcript(of:)` finds it; move that lookup into a shared `nonisolated` helper both use rather than copying it).
  - `static func codexSessionFile(sessionID: String, sessionsDirectory: URL) -> URL?` — the `rollout-*-<sessionID>.jsonl` under `~/.codex/sessions/YYYY/MM/DD/`, newest day folders first.
  - `static func claudeWords(in transcript: URL, turnEnds: [Date], maxBytes: Int = 8 << 20) -> [Date: AgentWords]` — reads backwards from the end in chunks until it passes the earliest needed turn end or `maxBytes`; for each turn end, the text of the last `type == "assistant"` line at or before it (text blocks of `message.content`, joined with a blank line), and not before the previous turn end.
  - `static func codexWords(in file: URL, turnEnds: [Date], maxBytes: Int = 8 << 20) -> [Date: AgentWords]` — same, from `response_item` lines of type `message` with `role` `assistant` (or `event_msg` `task_complete`'s `last_agent_message` when present).
  - Lines are matched by their `timestamp`; a line that does not decode is skipped; nothing but the needed keys is decoded.
- Spec §7a's Codex probe: if a manual check later shows the hook's `session_id` is not the rollout's UUID, `codexSessionFile` returns `nil` for those chats and the feed shows steps only.

- [ ] **Step 1: Tests:**
  - `theLastAssistantTextOfEachTurn`: a transcript with two turns (user, assistant text, tool use, assistant text, end; then a second turn) and the two `Stop` times → each key maps to that turn's last text.
  - `textBlocksAreJoined`: an assistant line with two text blocks and a `tool_use` → the two texts joined.
  - `aTurnWithoutTextHasNoWords`.
  - `aHalfWrittenLastLineIsSkipped`: the file ends mid-line → the previous complete line's text.
  - `onlyTheTailIsReadWithinTheCap`: a 2 MB transcript and `maxBytes: 256 << 10` → turns inside the tail have words, an older turn has none.
  - `codexAssistantMessages`: a rollout fixture with `response_item` messages and `task_complete` → the turn's final answer.
  - `findsTheClaudeTranscriptInAnyProject` and `findsTheCodexFileByID`.
  - `wordsStayOutOfDescriptions`: `String(describing: words)` and `Mirror(reflecting: words).children` contain no part of the text.
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/AgentWordsReaderTests`. Expected: compile failure.
- [ ] **Step 3: Implement.** Move `TranscriptInterruptReader`'s transcript lookup into the shared helper; its tests keep passing.
- [ ] **Step 4: Run** `AgentWordsReaderTests` and the `TranscriptInterrupts` tests. Expected: pass.
- [ ] **Step 5: Commit** `feat(sessions): read an agent's last words for display`.

### Task 4: The Control Room controller

**Files:**
- Create: `Workdeck/Features/ControlRoom/ControlRoomController.swift`, `Workdeck/Features/ControlRoom/ControlRoomHistory.swift`
- Modify: `Workdeck/App/AppDelegate.swift` (create the controller, connect both stores' `onEvents`), `Workdeck/Features/Notch/NotchComposer.swift` (an `onAlert: ((LimitsAlert, Date) -> Void)?` called where alerts are shown, `refresh(alerts:)` and `flash(_:)`)
- Test: `WorkdeckTests/ControlRoom/ControlRoomControllerTests.swift`

**Interfaces:**
- Consumes: Task 1's `onEvents`, `archiveDirectory(for:)`; Task 2's `FeedBuilder`, `FeedChat`, `FeedItem`, `FeedFilter`, `TurnKey`; Task 3's `AgentWordsReader`, `AgentWords`; `ClaudeSessionStore.sessions` of both stores; `WorkdeckTmuxController.refresh()` and `sessionName(for:)`; `TranscriptPeek.peek(_:)` for Claude titles; `claudeCode.sessions.activateSession(id:)` and `codex.sessions.activateSession(id:)`.
- Produces: `protocol AgentWordsSource: Sendable { func words(for chat: FeedChat, turnEnds: [Date]) async -> [Date: AgentWords] }` and `struct TranscriptWordsSource: AgentWordsSource` (finds the transcript with Task 3's lookups from the chat's account and agent, reads with `claudeWords` / `codexWords` off the main actor).
- Produces: `@MainActor @Observable final class ControlRoomController` (init takes the two stores' sessions providers, an `AgentWordsSource`, a tmux matcher and the two `activateSession` closures) with:
  - `var isOpen: Bool` — set by the window (Task 5); opening loads history, closing drops words and the loaded history (limits since start are kept).
  - `private(set) var live: [ControlRoomChat]`, `private(set) var ended: [ControlRoomChat]` where `struct ControlRoomChat: Identifiable { let chat: FeedChat; var title: String?; var status: SessionStatus?; var inTmux: Bool; var lastActivity: Date; var preview: TurnKey? }` (`title` and `preview` display-only).
  - `var filter: FeedFilter`, `private(set) var items: [FeedItem]`.
  - `func words(for key: TurnKey) -> AgentWords?`.
  - `func open(_ sessionID: String)` — calls the owning controller's `activateSession(id:)`.
  - `func loadEarlierDays()` — extends the shown range by a day, up to 7.
- `ControlRoomHistory` (`nonisolated`): `static func load(directories: [URL], since: Date) -> [String: [HookEvent]]` — decodes live and archived files with `HookEventFile.read(from:offset: 0)` once, when the window opens.
- Behavior: while open, tapped events append to the loaded ones (events at or before a session's last loaded time are ignored, so nothing shows twice); words are read off the main actor for `Stop` and "needs you" turns (one retry about 1 s later for "needs you" when the transcript has no newer text) and for loaded turns of the days shown; live chats come from both stores' `sessions` grouped by `FeedChat.project`, ordered by latest activity; ended chats from the archive's sessions within 7 days; titles read once per chat while open; `inTmux` from `sessionName(for:)` after `refresh()`; limits fired since start come from `onAlert`.

- [ ] **Step 1: Tests** (fake stores fed through `onEvents`, temporary directories, a fake words source behind a protocol `AgentWordsSource` the controller takes in its init, a fake tmux matcher, `makeTestDefaults()` where defaults are touched):
  - `openingLoadsHistoryFromLiveAndArchivedFiles`.
  - `anEventLoadedAndTappedShowsOnce`.
  - `closingDropsWordsAndHistory`: after `isOpen = false`, `words(for:)` is `nil` for every key and `items` is empty.
  - `aStopReadsTheTurnsWords` and `needsYouRetriesOnce`.
  - `liveChatsAreGroupedAndOrdered`, `endedChatsComeFromTheArchive`.
  - `aPickedChatThatEndsStaysPicked`: `filter.chat` set, its session ends → `filter.chat` unchanged, the chat moves from `live` to `ended`.
  - `limitsSinceStartShowInEveryone`.
  - `openCallsTheOwningController`: a Claude and a Codex session → each `activateSession(id:)` on its own controller (fakes).
  - `nothingIsReadWhileClosed`: tapped events while closed do not read words or titles.
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/ControlRoomControllerTests`. Expected: compile failure.
- [ ] **Step 3: Implement**; wire it in `AppDelegate` (one controller for the app's life; the stores' `onEvents` forward to it; `NotchComposer.onAlert` too).
- [ ] **Step 4: Run** `ControlRoomControllerTests`, `ClaudeSessionStoreTests`, `NotchComposerTests` (or the notch suites that cover `refresh(alerts:)`). Expected: pass.
- [ ] **Step 5: Commit** `feat(app): add the control room controller`.

### Task 5: The window

**Files:**
- Create: `Workdeck/Features/ControlRoom/ControlRoomWindow.swift` (the split view), `ControlRoomSidebar.swift`, `ControlRoomFeedView.swift`, `ControlRoomMessageViews.swift` in `Workdeck/Features/ControlRoom/Views/`
- Modify: `Workdeck/App/WorkdeckApp.swift` (a `Window("Control Room", id: "control-room")` scene), `Workdeck/Features/ClaudeCode/ClaudeCodeRow.swift` (the `Control Room…` row beside `Chats…`)
- Test: `WorkdeckTests/ControlRoom/ControlRoomViewsTests.swift`

**Interfaces:**
- Consumes: Task 4's `ControlRoomController` (all of it).
- Produces: `ControlRoomWindow.id = "control-room"`; the window sets `controller.isOpen` on appear/disappear.

Layout (spec §4, §5, §8): a `NavigationSplitView`; sidebar: `Everyone`, the live chats grouped by project (avatar with a status ring in the notch's colors, the agent's mark, the title or the project, the account, a one-line preview from `words(for:)`, a tmux mark), a collapsed `Ended` section, the empty line `No agents are running.`; collapsing the sidebar leaves a rail of avatars. Detail: the feed — `.day` headers, `.you` on the trailing side, `.words` as bubbles on the leading side (6 lines, then "Show more"), `.steps` as a small centered line "N steps · <latest> · +A −R in F files" that expands to the steps, `.needsYou` highlighted with its request and words, `.system` lines small and centered; Everyone shows each message's avatar and title; the toolbar has the `Needs you` toggle; an **Open** button on hovered rows, in the feed header, and on double-click calls `controller.open(_:)`; the view follows the bottom unless scrolled up; scrolling to the top calls `loadEarlierDays()`; `Nothing in the last 7 days.` when empty.

- [ ] **Step 1: Tests** (view logic kept in small pure helpers the views call, tested directly; one hosting-view smoke test like `SettingsDiffViewTests`): `stepsLineReadsAsSpecified` (`3 steps · Edit RateLimiter.swift · +12 −3 in 1 file`), `longWordsAreCutAtSixLines`, `markdownShowsAsPlainText`, `sidebarRowShowsProjectWithoutTitle`, `theWindowRendersEmptyAndFull` (hosting view with a controller fed from fixtures; no crash, the empty texts present).
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/ControlRoomViewsTests`. Expected: compile failure.
- [ ] **Step 3: Implement** the views, the scene and the menu row.
- [ ] **Step 4: Run** `ControlRoomViewsTests`, then `make build`. Expected: pass, build succeeds. Then `make install` and look: open it from the menu row with a few live chats (screenshots of the window into the scratchpad for the report).
- [ ] **Step 5: Commit** `feat(app): add the control room window`.

### Task 6: Opening like an application

**Files:**
- Create: `Workdeck/Features/ControlRoom/AppPresence.swift` (`ActivationPolicySetting` protocol + `SystemActivationPolicy`; `LaunchKind` detection)
- Modify: `Workdeck/App/AppDelegate.swift` (`applicationShouldHandleReopen(_:hasVisibleWindows:)`, the launch check in `applicationDidFinishLaunching`), `Workdeck/App/WindowOpener.swift` (or where `WindowOpener` lives: queue an open requested before `openWindow` is set and run it when it is)
- Test: `WorkdeckTests/ControlRoom/AppPresenceTests.swift`

**Interfaces:**
- Produces: `enum LaunchKind { case login, byHand, unknown }` with `static func detect(event: NSAppleEventDescriptor?) -> LaunchKind` (the launch event's `keyAEPropData` / login-item flag); `protocol ActivationPolicySetting { func set(_ policy: NSApplication.ActivationPolicy) }`; `final class ControlRoomPresence` that sets `.regular` when the window opens and `.accessory` when it closes, and decides `shouldOpenAtLaunch(_ kind: LaunchKind) -> Bool` (`true` only for `.byHand`).

- [ ] **Step 1: Tests:** `aLoginLaunchOpensNothing`, `aLaunchByHandOpensTheWindow`, `anUnknownLaunchOpensNothing`, `reopenOpensTheWindow`, `thePolicyFollowsTheWindow` (fake `ActivationPolicySetting`: open → `.regular`, close → `.accessory`), `anOpenBeforeTheMenuBarIsReadyRunsLater` (`WindowOpener` with `openWindow` nil, then set).
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/AppPresenceTests`. Expected: compile failure.
- [ ] **Step 3: Implement.** A probe for the login flag: log at launch, with `WorkdeckLog`, only which `LaunchKind` was detected (no other data); check it after a real login during the manual pass (Task 7). If macOS gives no flag for `SMAppService.mainApp` launches, `detect` returns `.unknown` for them and nothing opens.
- [ ] **Step 4: Run** `AppPresenceTests`; `make install`; check by hand: Spotlight "Workdeck" while it runs opens Control Room; the Dock shows Workdeck while the window is open and not after it closes.
- [ ] **Step 5: Commit** `feat(app): open control room like an application`.

### Task 7: Docs and the manual pass

**Files:**
- Create: `docs/control-room.md`
- Modify: `CLAUDE.md` (architecture entry for `Workdeck/Features/ControlRoom/`; the privacy rules: agents' last words display-only, ended sessions' event files archived 7 days), `docs/claude-code.md` (the `## Sessions` privacy sentence "deleted when the session ends" → archived 7 days), `docs/codex.md` (session files: the assistant's last message read for display), `CHANGELOG.md` (Unreleased → New), `docs/testing.md` (a Control Room checklist from spec §10's manual list)

- [ ] **Step 1: Write** the docs. `docs/control-room.md`: what the window shows, how to open it, the 7-day history, the privacy line (words read from transcripts for the screen, never stored). `CHANGELOG.md` line: `Control Room: one window that lists every live chat with what its agent did and said, and keeps the last 7 days.` (short, for colleagues).
- [ ] **Step 2: Check** `python3 -I scripts/release/test_install.py` and `make test` (full suite, the plan's checkpoint). Expected: pass.
- [ ] **Step 3: Manual pass with the user** (spec §10): the rows of `docs/testing.md`'s new checklist, including the Codex session-ID probe and the login-launch probe; record results.
- [ ] **Step 4: Commit** `docs: describe control room`.
