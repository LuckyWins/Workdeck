# Control Room Part 1 — Manual-Pass Changes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Apply the user's first manual pass over Control Room: every launch but a login launch opens the window, the popover header opens it, the list keeps a gray selection, the call that needs you is shown with its question or command and not repeated as a step, steps sit on the agent's side with kinds, and "You" shows the prompt.

**Architecture:** The feed builder (pure) gains step kinds, the waiting call's ID and the pending-step rule. Two new pure readers read a turn's prompt and a waiting call's input from the transcript's tail, sharing one backward line scanner with the words reader. `TranscriptWordsSource` and `ControlRoomReader` read and hold them like the words (memory only, while the window is open). The views draw them; the sidebar draws its own gray pick.

**Tech Stack:** Swift 6, SwiftUI (macOS), Swift Testing.

**Spec:** `specs/2026-12-15-control-room-1-window-design.md`, §12 (amendments after the manual pass), which wins over the earlier sections.

## Global Constraints

- English only in code, comments, UI strings, docs and commits; Conventional Commits, header ≤ 72 characters, no `Co-Authored-By`, no mention of AI tools.
- Swift 6 strict concurrency; app target is `MainActor` by default; pure value types and pure enums are explicitly `nonisolated`.
- Prompts, agents' words and a waiting call's input are display-only: held in memory while the window is open, dropped when it closes; never written to `UserDefaults`, a file, a log, Copy Diagnostics, the feedback attachment, `recap.json`, the CLI's output or a process argument; every type holding them leaves the text out of `description` and `customMirror`.
- `HookPayloadFilter` does not change: the hook still never stores prompts, answers or tool input beyond what it keeps today.
- Transcripts are only read, in a bounded window from the end (8 MB as the words reader); never modified.
- No new dependencies. Do not edit `project.pbxproj` (synchronized groups pick up new files).
- Tests: Swift Testing, fixtures in temporary folders, `makeTestDefaults()` for defaults. Run a suite with `xcodebuild -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/<Suite> 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`; "Test run with 0 tests" means the filter matched nothing.
- One `xcodebuild` at a time on this Mac.
- A change to how the popover looks ends with `make screenshots` and the changed `docs/media/screenshots/popover-*.png` in the same commit; commit `notch-expanded.png` only if the notch really changed.

## Review Focus

1. **A slash command's output, a meta line or an interrupt line shown as a prompt.** Only real prompts fill "You"; the rest leave "You" as it is. (Task 3 tests.)
2. **Two prompts seconds apart.** Each "You" gets its own text, never its neighbor's. (Task 3 test `twoPromptsSecondsApartKeepTheirOwnText`.)
3. **A subagent's permission prompt.** Its call is in the subagent's own transcript, which is not read: the card shows the hook's summary, never a main-agent call. (Task 2 test `aSubagentsRequestCarriesItsOwnCall`, Task 4 test `aCallNotFoundKeepsTheSummary`.)
4. **A denied permission.** No `PostToolUse` comes: the step never shows, the card is marked answered when the wait ends. (Task 2 test `aDeniedCallNeverBecomesAStep`.)
5. **Keyboard on the list after the selection change.** ↑↓ move the pick across Everyone, the projects' chats and an expanded Ended; Return and double-click open a live chat only. (Task 6 tests.)

---

### Task 1: Launch rule and the popover header

**Files:**
- Modify: `Workdeck/Features/ControlRoom/AppPresence.swift`
- Modify: `Workdeck/App/PopoverView.swift` (header, beside Statistics and Settings)
- Modify: `Workdeck/Features/ClaudeCode/ClaudeCodeRow.swift` (drop the Control Room link)
- Test: `WorkdeckTests/ControlRoom/AppPresenceTests.swift`
- Screenshots: `docs/media/screenshots/popover-light.png`, `popover-dark.png`

**Interfaces:**
- Produces: `ControlRoomPresence.shouldOpenAtLaunch(_:)` returns `kind != .login`.

- [ ] **Step 1: Change the tests.** Rename `anUnknownLaunchOpensNothing` to `anUnknownLaunchOpensTheWindow`: `.unknown` still detected for a missing flag and a nil event; `presence.launched(.unknown)` opens once. Rewrite the doc comment of `aLaunchWithAFlagOtherThanLoginOpensTheWindow`: Spotlight (through CoreServicesUIAgent) and `open` launch with no flag and log `unknown` (manual pass, 2026-12-15), which opens the window. `aLoginLaunchOpensNothing` stays.
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/AppPresenceTests`. Expected: `anUnknownLaunchOpensTheWindow` fails.
- [ ] **Step 3: Implement.** `shouldOpenAtLaunch` is `kind != .login`; the doc comments of `LaunchKind.unknown` ("macOS gave no flag: Spotlight, Finder and `open` launch this way; the window opens") and of `ControlRoomPresence` follow (spec §12.1).
- [ ] **Step 4: The header button.** In `PopoverView`'s header, before the Statistics button, a borderless icon button with the same gray style, `.help("Control Room")` and an accessibility label "Control Room", that runs what the Claude Code row's link ran (`openWindow(id: ControlRoomWindow.id)` then `NSApp.activate()`). Symbol: `bubble.left.and.text.bubble.right` (your call if it reads badly beside `chart.bar` and `gearshape` at this size). Remove the `Button(ControlRoomText.menuRow)` from `ClaudeCodeRow`; remove `ControlRoomText.menuRow` if nothing else uses it.
- [ ] **Step 5: Run** `AppPresenceTests`, then `make build`. Expected: pass, `** BUILD SUCCEEDED **`.
- [ ] **Step 6: Screenshots.** `make screenshots`; look at `popover-dark.png`: three header icons, the Claude Code row shows `Chats…` and `Instances…` only (if the fixture has extra instances). Stage only the popover images (and any other image that really changed).
- [ ] **Step 7: Commit** `feat(app): open control room on every launch but login` — or two commits, the second `feat(popover): open control room from the header`.

### Task 2: Feed builder — step kinds, the waiting call, the pending step

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Feed/FeedModel.swift`
- Modify: `Workdeck/Features/ControlRoom/Feed/FeedBuilder.swift`
- Modify (compile only): every `switch` / `case .needsYou(` site (`ControlRoomReader.swift`, `ControlRoomMessageViews.swift`, `ControlRoomFeedView.swift`, `ControlRoomHistory.swift` if it matches items, tests)
- Test: `WorkdeckTests/ControlRoom/FeedBuilderTests.swift`

**Interfaces:**
- Produces:
  - `nonisolated enum FeedStepKind: Hashable, Sendable { case command, edit, read, web, subagent, other }` with `init(tool: String?)`: `Bash`, `BashOutput`, `KillShell`, `shell`, `exec_command`, `local_shell`, `shell_command` → `.command`; `Edit`, `MultiEdit`, `Write`, `NotebookEdit`, `apply_patch` → `.edit`; `Read`, `Grep`, `Glob`, `LS` → `.read`; `WebFetch`, `WebSearch`, `web_search` → `.web`; `nil` (a subagent's start) → `.subagent`; anything else → `.other`.
  - `FeedStep` gains `let kind: FeedStepKind` (memberwise init order: `summary, kind, files, added, removed`).
  - `FeedItem.needsYou(FeedChat, request: String, key: TurnKey, call: String?, answered: Bool)`; `call` is the waiting call's tool-use ID. Its `id` does not change.

- [ ] **Step 1: Write the failing tests** (use the suite's `event`, `step`, `build`, `withoutDays` helpers; give `PreToolUse` events `tool` and `toolUseID`):
  - `stepsCarryTheirKind`: `Bash`, `Edit`, `Grep`, `WebFetch`, `TodoWrite` calls and a `SubagentStart` → kinds `.command, .edit, .read, .web, .other, .subagent` in order.
  - `theWaitingCallIsNotRepeatedAsAStep`: prompt; `Read` (id `a`) with its post; `Bash` (id `b`); `PermissionRequest` → items `.you`, `.steps` with one step (the `Read`), `.needsYou(call: "b")`. No steps line ends with the `Bash`.
  - `aStepsLineWithOnlyTheWaitingCallIsNotShown`: prompt; `Bash` (id `b`); `Notification` `permission_prompt` → no `.steps` item before `.needsYou(call: "b")`.
  - `aCallThatRunsAfterTheAnswerIsAStepAfterTheCard`: as above, then `PostToolUse` (id `b`, `linesAdded` 3 for an `Edit` instead of `Bash`) and `Stop` → after `.needsYou` comes `.steps` with that one step carrying `added == 3`.
  - `aDeniedCallNeverBecomesAStep`: prompt; `Bash` (id `b`); `PermissionRequest`; `Stop` with no `PostToolUse` → no `.steps` item anywhere; the `.needsYou` is answered.
  - `askUserQuestionIsNeverAStep`: prompt; `AskUserQuestion` (id `q`); `PermissionRequest`; `PostToolUse` (id `q`); `Stop` → no `.steps` item; `.needsYou(call: "q")`.
  - `aSubagentsRequestCarriesItsOwnCall`: prompt; main `Read` (id `m`, no post); a subagent's `PreToolUse` `Bash` (agentID `x`, id `s`); `PermissionRequest` with agentID `x` → `.needsYou(call: "s")`; the main `Read` stays a step (it is not the waiting call).
  - Update the existing tests' expected `FeedStep`s and `.needsYou` patterns to the new shapes.
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/FeedBuilderTests`. Expected: compile errors, then failures in the new tests.
- [ ] **Step 3: Implement in `FeedBuilder.turnEntries`.** Keep, per agent (`nil` for the main agent), its latest `PreToolUse` ID that has no `PostToolUse` yet (`openCall: [String?: String]`, cleared by the matching post). At a "needs you": `call` = the asking agent's open call; if that call is the main agent's and is a step of the current group, remove that step (and its entries in the index and tools arrays, keeping the indexes right) before `flush()`, and remember it as deferred (`deferred: [String: FeedStep]` by ID). A later `PostToolUse` with a deferred ID appends that step, with the post's counts and files, to the current group at the post's time. `AskUserQuestion` calls never become steps (still tracked as open calls). Steps get `FeedStepKind(tool:)`; a subagent's start gets `.subagent`.
- [ ] **Step 4: Fix the other `.needsYou` sites** so the app and tests compile (pattern positions only; the views use `call` in Task 5).
- [ ] **Step 5: Run** `FeedBuilderTests`, then `ControlRoomControllerTests` and `ControlRoomViewsTests`. Expected: all pass.
- [ ] **Step 6: Commit** `feat(app): show the waiting call once and give steps a kind`.

### Task 3: Transcript readers for prompts and the waiting call

**Files:**
- Create: `Workdeck/Features/ControlRoom/Words/TranscriptTail.swift`
- Create: `Workdeck/Features/ControlRoom/Words/PromptReader.swift`
- Create: `Workdeck/Features/ControlRoom/Words/PendingCall.swift`
- Create: `Workdeck/Features/ControlRoom/Words/PendingCallReader.swift`
- Modify: `Workdeck/Features/ControlRoom/Words/AgentWordsReader.swift` (scan through `TranscriptTail`)
- Test: `WorkdeckTests/ControlRoom/PromptReaderTests.swift`, `WorkdeckTests/ControlRoom/PendingCallReaderTests.swift`; `AgentWordsReaderTests` must stay green unchanged.

**Interfaces:**
- Produces:
  - `nonisolated enum TranscriptTail { static func scan(_ url: URL, maxBytes: Int, chunkBytes: Int = 256 << 10, visit: (Data) -> Bool) }` — calls `visit` with each complete line from the end backwards, skipping empty ones; stops when `visit` returns `false`, at the file's start, or after `maxBytes`. The words reader's current loop moves here unchanged in behavior.
  - `nonisolated enum PromptReader`:
    - `static let earlyGrace: TimeInterval = 10`
    - `static func claudePrompts(in transcript: URL, starts: [Date], maxBytes: Int = 8 << 20) -> [Date: AgentWords]`
    - `static func codexPrompts(in file: URL, starts: [Date], maxBytes: Int = 8 << 20) -> [Date: AgentWords]`
    - `static func claudePromptText(_ line: [String: Any]) -> String?` (nil: not a prompt)
  - `PendingCall.swift`:
    - `nonisolated enum PendingCall: Equatable, Sendable, CustomStringConvertible, CustomReflectable { case questions([AskedQuestion]); case command(String) }` — `description` gives only counts (`PendingCall.questions(2)`, `PendingCall.command(42 characters)`), `customMirror` has no children.
    - `nonisolated struct AskedQuestion: Equatable, Sendable, CustomStringConvertible, CustomReflectable { let header: String?; let question: String; let options: [AskedOption]; let allowsSeveral: Bool }`
    - `nonisolated struct AskedOption: Equatable, Sendable, CustomStringConvertible, CustomReflectable { let label: String; let detail: String? }`
  - `nonisolated enum PendingCallReader`:
    - `static func claudeCall(in transcript: URL, id: String, maxBytes: Int = 8 << 20) -> PendingCall?`
    - `static func codexCall(in file: URL, id: String, maxBytes: Int = 8 << 20) -> PendingCall?`
    - `static func call(tool: String, input: [String: Any]) -> PendingCall?`

**Matching and parsing rules (spec §12.4, §12.5):**
- A prompt line matches the start `S` nearest to it, within `[S − earlyGrace, S + AgentWordsReader.lateGrace]`; a line is used for one start only; when two starts compete for a line, the nearer wins. (Measured: Claude Code stamps the prompt 15–30 ms before the hook's `UserPromptSubmit`.) The scan stops once a line is older than the earliest start minus `earlyGrace`.
- Claude Code prompt: `type == "user"`, `isMeta != true`, `isCompactSummary != true`, `isVisibleInTranscriptOnly != true`; `message.content` a string, or an array of `text` and `image` blocks with no `tool_result` (each `image` → `[image]`, blocks joined with `"\n\n"`). A string starting `<command-name>` → `"/name args"` from `<command-name>` (it holds the slash) and `<command-args>` (omitted when empty). Strings starting `<local-command-stdout>`, `<local-command-stderr>`, `<bash-stdout>`, `<bash-stderr>` or `[Request interrupted by user` are not prompts. Raw-byte prefilter before parsing: the line contains `"type":"user"` and does not contain `"type":"tool_result"`.
- Codex prompt: `type == "event_msg"`, `payload.type == "user_message"`, text `payload.message`, plus `[image]` per entry of `payload.images` if present. Prefilter: the line contains `"user_message"`.
- Claude Code call: the `assistant` line whose `message.content` has a `tool_use` block with `id == id`; `call(tool: name, input: input)`. Prefilter: the line contains `"id":"<id>"`.
- Codex call: a `response_item` whose payload is a `function_call` with `call_id == id` (`arguments` is a JSON string: `cmd` string, or `command` array — `[shell, "-lc", script]` shows `script`, any other array joined with spaces — or `command` string), or a `local_shell_call` with that `call_id` (`action.command` array as above). Prefilter: the line contains `"call_id":"<id>"`.
- `call(tool:input:)`: `AskUserQuestion` → `.questions` from `input.questions` (`header`, `question`, `options[].label`, `options[].description`, `multiSelect`), nil when no question has text; `Bash` → `.command(input.command)`; anything else → nil.

- [ ] **Step 1: Extract `TranscriptTail`** and make `AgentWordsReader.words(in:…)` use it. Run `-only-testing:WorkdeckTests/AgentWordsReaderTests`. Expected: all pass unchanged. Commit `refactor(app): share the transcript tail scan`.
- [ ] **Step 2: Write the failing prompt tests** (`PromptReaderTests`, fixtures written to a temporary folder as in `AgentWordsReaderTests`):
  - `aStringPromptMatchesItsStart`: a user line at `S − 0.03 s` with "Fix the limiter" → `[S: "Fix the limiter"]`.
  - `textBlocksAndImagesJoin`: content `[text "Look", image, image]` → `"Look\n\n[image]\n\n[image]"`.
  - `aSlashCommandShowsAsTyped`: `<command-name>/rename</command-name>\n<command-message>rename</command-message>\n<command-args>control room</command-args>` → `"/rename control room"`; with empty args → `"/rename"`.
  - `nonPromptUserLinesAreSkipped`: an `isMeta` line, an `isCompactSummary` line, a `tool_result` line, a `<local-command-stdout>` line and a `[Request interrupted by user]` line, all within the window → no prompt for `S`.
  - `twoPromptsSecondsApartKeepTheirOwnText`: lines at `S1 − 0.02` "one" and `S2 − 0.02` "two", `S2 = S1 + 3` → `[S1: "one", S2: "two"]`.
  - `aPromptFarFromAnyStartIsIgnored`: a line at `S − 30 s` → none.
  - `codexUserMessage`: an `event_msg` `user_message` with `message` "Run the tests" and one image, plus a `response_item` user line with environment context → `[S: "Run the tests\n\n[image]"]`.
  - `theReadIsBounded`: a prompt older than `maxBytes` from the end is not found.
- [ ] **Step 3: Run** `-only-testing:WorkdeckTests/PromptReaderTests`. Expected: fails (types missing).
- [ ] **Step 4: Implement `PromptReader`.**
- [ ] **Step 5: Run** it. Expected: pass.
- [ ] **Step 6: Write the failing call tests** (`PendingCallReaderTests`):
  - `askUserQuestionByID`: an assistant line with text and a `tool_use` `AskUserQuestion` (`id` `toolu_1`, two questions, the second `multiSelect: true`, options with and without `description`) → `.questions` with headers, questions, options (`detail` nil when absent) and `allowsSeveral` `[false, true]`.
  - `bashCommandByID`: `tool_use` `Bash` with `command` "make test" → `.command("make test")`.
  - `anotherCallsIDIsNotTaken`: the file has `toolu_1` only; asking `toolu_2` → nil.
  - `otherToolsGiveNothing`: `tool_use` `Read` → nil.
  - `codexFunctionCall`: `function_call` `exec_command`, `call_id` `call_1`, `arguments` `{"cmd":"ls -la"}` → `.command("ls -la")`; `shell` with `{"command":["bash","-lc","make test"]}` → `.command("make test")`; `local_shell_call` with `action.command` `["git","status"]` → `.command("git status")`.
  - `pendingCallKeepsTextOutOfDescriptions`: `String(describing:)` and `Mirror(reflecting:).children.count` of a `.questions` and a `.command` value, an `AskedQuestion` and an `AskedOption` contain none of the fixture's text.
- [ ] **Step 7: Run** `-only-testing:WorkdeckTests/PendingCallReaderTests`. Expected: fails.
- [ ] **Step 8: Implement `PendingCall` and `PendingCallReader`.**
- [ ] **Step 9: Run** `PromptReaderTests`, `PendingCallReaderTests`, `AgentWordsReaderTests`. Expected: pass.
- [ ] **Step 10: Commit** `feat(app): read prompts and waiting calls from transcripts`.

### Task 4: Source, reader and controller hold prompts and calls

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Words/TranscriptWordsSource.swift`
- Modify: `Workdeck/Features/ControlRoom/ControlRoomReader.swift`
- Modify: `Workdeck/Features/ControlRoom/ControlRoomController.swift`
- Modify: `Workdeck/Features/ControlRoom/Feed/FeedModel.swift` (`PromptKey`)
- Test: `WorkdeckTests/ControlRoom/ControlRoomControllerTests.swift` (its fake source), `WorkdeckTests/ControlRoom/TranscriptWordsSourceTests.swift`

**Interfaces:**
- Consumes: Task 2's `FeedItem.needsYou(…, call:, …)`; Task 3's readers and `PendingCall`.
- Produces:
  - `nonisolated struct PromptKey: Hashable, Sendable { let sessionID: String; let at: Date }` (the `UserPromptSubmit` time).
  - `AgentWordsSource` gains `func prompts(for chat: FeedChat, starts: [Date], activeAt: Date) async -> [Date: AgentWords]` and `func call(for chat: FeedChat, id: String, activeAt: Date) async -> PendingCall?`; `TranscriptWordsSource` implements both with the finder's file (Claude Code: `PromptReader.claudePrompts` / `PendingCallReader.claudeCall`; Codex: the Codex ones).
  - `ControlRoomReader`: `private(set) var prompts: [PromptKey: AgentWords]`, `private(set) var calls: [TurnKey: PendingCall]` (keyed by the needs-you item's `key`).
  - `ControlRoomController`: `func prompt(for key: PromptKey) -> AgentWords?`, `func call(for key: TurnKey) -> PendingCall?`.

- [ ] **Step 1: Write the failing tests** (extend the fake source with scripted prompts and calls and call counters):
  - `shownPromptsAreReadOnce`: a turn's `.you` shown → its prompt read once, `controller.prompt(for:)` returns it; a refresh does not read it again.
  - `aNeedsYouCallIsRead`: a `PreToolUse` (id `b`) and a `PermissionRequest` → `controller.call(for: key)` returns the scripted `.command`.
  - `aFreshCallIsReadOnceMoreLater`: the call scripted only from the second attempt, the event fresh → found after the retry (use the suite's controllable sleep).
  - `aCallNotFoundKeepsTheSummary`: no call scripted → `call(for:)` is nil and the item's `request` is the hook's summary.
  - `closingDropsPromptsAndCalls`: after the window closes, `prompt(for:)` and `call(for:)` return nil.
  - `pruningDropsOldPromptsAndCalls`: past the kept days they are dropped, as words are.
  - In `TranscriptWordsSourceTests`: `promptsAndCallsComeFromTheFoundTranscript` with a Claude Code fixture under a temporary `projects/<dir>/<id>.jsonl`.
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/ControlRoomControllerTests -only-testing:WorkdeckTests/TranscriptWordsSourceTests`. Expected: fails.
- [ ] **Step 3: Implement.** `ControlRoomReader.request` also wants the prompt of each shown `.you` and the call of each shown `.needsYou` with a `call`; `Read` gains `.prompts(FeedChat, keys: [PromptKey], isRetry: Bool)` and `.call(FeedChat, key: TurnKey, id: String, isRetry: Bool)`, each asked once (`askedPrompts`, `askedCalls`) and queued like words; a fresh needs-you (already noted by `noteFresh`) and a fresh prompt (a `UserPromptSubmit` within `freshTurnEnd`, noted the same way into a `freshPrompts` set) are read once more after `retryDelay` when not found. `prune` drops prompts with `at < cutoff` and calls with `end < cutoff`; `reset` clears all of it. `onRead` fires when something new lands.
- [ ] **Step 4: Run** the two suites and `FeedBuilderTests`. Expected: pass.
- [ ] **Step 5: Commit** `feat(app): hold prompts and waiting calls while control room is open`.

### Task 5: Feed views — "You", the waiting call, the steps line

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomMessageViews.swift`
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomText.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomViewsTests.swift`

**Interfaces:**
- Consumes: `controller.prompt(for:)`, `controller.call(for:)`, `FeedStep.kind`.
- Produces: `FeedStepKind.symbol: String` (in `ControlRoomText` or an extension in the views): `.command` `terminal`, `.edit` `pencil`, `.read` `doc.text.magnifyingglass`, `.web` `globe`, `.subagent` `person.2`, `.other` `circle.dashed` (your call if one reads badly).

- [ ] **Step 1: Write the failing tests** (lay views out as the suite does, by layout, not by drawing):
  - `youShowsThePrompt`: a `.you` with a prompt held → the bubble's text is the prompt; without one → "You".
  - `aLongPromptIsCutWithShowMore`: a 20-line prompt → cut at six lines with "Show more", as the words are.
  - `aQuestionShowsItsOptions`: a needs-you with `.questions` → its header, question, each option's label and description, and "Choose any" for `allowsSeveral`; no "AskUserQuestion" text.
  - `aCommandShowsMonospaced`: a needs-you with `.command` → the hook's summary line and the command; a long command is cut with "Show more".
  - `stepsLineSitsOnTheAgentsSide`: the steps line's frame starts at the messages' leading edge (with the avatar's inset in Everyone), not centered.
  - `expandedStepsShowKindsAndCounts`: an expanded line has one symbol per step and `+3` / `−1` for an edit with counts.
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/ControlRoomViewsTests`. Expected: fails.
- [ ] **Step 3: Implement.**
  - "You": the prompt in the blue bubble, white text, Markdown as plain text, the six-line cut and "Show more" of the agent's words (a variant of `ControlRoomWords` whose link reads on blue: white, underlined); the bubble's width up to the agent bubbles' 620 pt.
  - Needs you: `ControlRoomNeedsYou` takes `call: PendingCall?`. `.questions`: for each question its header (caption, secondary), the question (medium weight), its options as a list (label; description secondary), "Choose any" when several may be picked; the request line is not shown. `.command`: the request line, then the command in `.system(.body, design: .monospaced)` with the six-line cut. `nil`: as today.
  - Steps: the line and its list on the agent's side (leading, the same column and inset as `leading(_:)` uses), the expanded list as wide as the messages, each step with its kind's symbol, `+A` in green and `−R` in red.
- [ ] **Step 4: Run** `ControlRoomViewsTests` three times. Expected: pass each time.
- [ ] **Step 5: Look at it.** Render the feed with a question, a command, a long prompt and expanded steps in light and dark into the scratchpad (as Task 5 of the part-1 plan did); fix overlaps and clipping.
- [ ] **Step 6: Commit** `feat(app): show prompts, questions and commands in control room`.

### Task 6: The list's gray selection

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomSidebar.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomViewsTests.swift`

**Interfaces:**
- Produces: `static func ControlRoomSidebar.picks(live: [ControlRoomChat], ended: [ControlRoomChat], showsEnded: Bool) -> [ControlRoomPick]` (the order ↑↓ walk: Everyone, the live chats in their groups' order, then Ended when shown) and `static func ControlRoomSidebar.step(from: ControlRoomPick, by: Int, in: [ControlRoomPick]) -> ControlRoomPick` (clamped at both ends).

- [ ] **Step 1: Write the failing tests:**
  - `arrowOrderFollowsTheList`: two projects' chats and two ended chats → `picks(…, showsEnded: false)` is Everyone then the live chats in group order; with `showsEnded: true` the ended ones follow.
  - `stepIsClamped`: `step(from: .everyone, by: -1, …)` is `.everyone`; from the last by `+1` stays.
  - `thePickedRowIsMarkedSelected`: the picked row carries the `.isSelected` accessibility trait and the others do not (as the suite inspects accessibility).
- [ ] **Step 2: Run** `ControlRoomViewsTests`. Expected: fails.
- [ ] **Step 3: Implement.** The list keeps `List` with `.listStyle(.sidebar)` but without a `selection:` binding, so the system's accent highlight never draws. The pick (`controller.filter.chat`, Everyone for `nil`) draws a neutral highlight on its row: `.listRowBackground` with a rounded rectangle in a system gray fill (e.g. `.quaternary` or `Color.secondary.opacity(0.18)`, chosen by looking at light and dark), whatever the accent. A click picks (`onTapGesture`), a double-click on a live chat opens it (`onTapGesture(count: 2)` before the single one); the list is focusable and handles ↑↓ through `step(from:by:in:)` and Return (opens the picked live chat) with `.onKeyPress`; the context menu "Open" stays for live chats (`.contextMenu` per row). Rows keep their colors on the pick. Rail mode keeps working the same way.
- [ ] **Step 4: Run** `ControlRoomViewsTests` three times. Expected: pass.
- [ ] **Step 5: Look at it.** Render the sidebar with a picked waiting chat in light and dark with a red accent into the scratchpad (set the accent for the render the way `ActiveAppearance` pins blue, or render the row's background directly); the ring, the agent mark and the purple account read as on unpicked rows.
- [ ] **Step 6: Commit** `feat(app): give control room's list a gray selection`.

### Task 7: Docs and manual cases

**Files:**
- Modify: `docs/control-room.md`, `CLAUDE.md`, `docs/install.md` (privacy list), `docs/testing.md` (Control Room checklist), `CHANGELOG.md`

- [ ] **Step 1: `docs/control-room.md`:** opening (every launch but a login launch; the popover's header icon), "You" shows the prompt, needs you shows the question and its options or the command (answering comes with writing to agents), steps on the agent's side, and the privacy paragraph: prompts, words and a waiting call's input are read from transcripts for display only, in memory while the window is open.
- [ ] **Step 2: `CLAUDE.md`:** the Control Room architecture entry (new files `TranscriptTail`, `PromptReader`, `PendingCall`, `PendingCallReader`; "prompt text is never read" becomes "prompts and a waiting call's input are read for display only, like the words"; the launch rule; the header icon instead of the row's `Control Room…`). Keep the hook rule: `HookPayloadFilter` never stores prompts.
- [ ] **Step 3: `docs/install.md`:** the privacy list's Control Room line names prompts and the waiting call's input as read for display only.
- [ ] **Step 4: `docs/testing.md`:** CR1 opens from the popover's header icon; CR4 "Launch from Spotlight: `launch kind: unknown` is logged and the window opens"; CR5 "Launch at login: `launch kind: login` and no window (record `unknown` and whether the window opened)"; CR8 shows the question with its options (AskUserQuestion) or the command (Bash) and no steps line repeating it; new CR16 "Prompt in You: send a prompt, a slash command and a pasted image → the bubble shows the text, `/name args` and `[image]`"; new CR17 "Selection with a non-blue accent: pick a waiting chat → a gray highlight, the ring and marks keep their colors; ↑↓, Return and double-click work".
- [ ] **Step 5: `CHANGELOG.md`:** the Unreleased Control Room line becomes "Control Room: one window that lists every live chat with what you asked and what its agent did and said, including the question it waits on, and keeps the last 7 days."
- [ ] **Step 6: Commit** `docs: describe control room after the manual pass`.
