# Control Room Part 3: Writing to Agents Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A message field at the foot of Control Room's chat panel (`@all` / `@chat` in Everyone) and quick answers with one Submit on needs-you messages, delivered into the chats' terminals through Workdeck's tmux after a check of each chat's screen.

**Architecture:** Pure pieces decide (screen recognizers, answer key plans, the composer's addresses and states, the feed's fold of sent messages); a `ControlRoomWriter` runs them against tmux through a small `ChatTerminal` layer that captures a pane, pastes text from standard input and sends keys. Text never reaches a process argument.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing; tmux (`capture-pane`, `load-buffer -`, `paste-buffer -p -d`, `send-keys`); Control Room's feed (`Workdeck/Features/ControlRoom/`), `AgentCore/Tmux/`.

**Spec:** `specs/2026-12-17-control-room-3-writing-design.md` (artboards 0 and 0K).

## Global Constraints

- Text of a message or an answer: in memory while the window is open, on tmux's standard input, briefly in a tmux paste buffer deleted by the paste; never in a log line, `UserDefaults`, a process argument (tmux's included), `description`, `customMirror`, Copy Diagnostics, the feedback attachment or `recap.json`. Logs name the action and counts only (`sent to 3 chats, 1 skipped`).
- A chat's screen read for the check: in memory for the check (and capsule 2's rule) only, then dropped; never logged, stored, in a process argument or a description.
- Nothing is sent unless the screen check recognizes the expected screen; an unknown screen sends nothing (fail closed).
- Only Workdeck's tmux socket is written to, with `-N` (`WorkdeckTmux.clientArguments`); the app never changes the server's settings, kills a session or detaches a client. Tests use a private socket, never `workdeck`.
- Texts (exact): placeholders `Message this chat…`, `Message @all, or @chat…`, `Answer the question above first`, `Not in Workdeck's tmux`, `This chat ended`, `Tell Claude what to do instead…`; help `Write @all or @chat`, `Commands go to one chat at a time`; picker notes `waits for you, won't get it`, `not in Workdeck's tmux`; `Not sent:` reasons `waiting for you`, `not in Workdeck's tmux`, `ended`, `could not be reached`, `busy in its terminal`, `something is typed in its terminal`; quick-answer failure `Couldn't answer from here — answer in the terminal`; link `Answer in the terminal`; bubble `you → @all · N chats`.
- A message starting with `/` or `!` goes to one chat only. `@all` and explicit `@chat` skip a chat waiting for an answer.
- Quick answers: a click marks (blue with a check), Submit sends every question's marks in order; Submit disabled until every question has a mark and every marked "Other" has text; options dimmed while sending, at most 10 s.
- English only; Conventional Commits, header ≤ 72 characters, no `Co-Authored-By` / `Claude-Session` lines, no mention of Claude or AI in commits.
- Tests: `xcodebuild -skipPackagePluginValidation -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/<Suite> 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`; `makeTestDefaults()`; temporary folders; `OffscreenWindow`; no timing that depends on a free main actor; never a test that takes the keyboard or activates the app.

## Review Focus

- A hook says the chat waits, but the answer was already given in its terminal: the screen check finds the prompt box, the quick answer sends nothing and says so (Task 4, Task 7).
- Text typed in a chat's own terminal when a message is sent: that chat is `Not sent: … something is typed in its terminal`, its draft untouched (Task 1, Task 4).
- A chat ends or leaves tmux between picking it and sending: listed `ended` / `not in Workdeck's tmux`, the others still get the message (Task 4).
- `@all` over Claude Code and Codex chats at once, one of them waiting: Codex gets it, the waiting one is listed (Task 4, Task 5).
- A message of spaces only, or `/clear` with `@all`: `↑` disabled with its reason (Task 5).

## Rulings made while planning

- The screens are verified on a scratch Claude Code chat and a scratch Codex chat that Task 1 starts on a private tmux socket in a temporary folder, with the user's go-ahead (it uses their account for a few short prompts); never the user's own chats' screens.

---

### Task 1: Verify the chats' screens; the screen recognizers

**Files:**
- Create: `Workdeck/Features/ControlRoom/Writing/ChatScreen.swift`
- Test: `WorkdeckTests/ControlRoom/ChatScreenTests.swift` (fixtures: made-up screens with the real structure)

**Interfaces:**
- Produces: `nonisolated enum ChatScreen: Equatable, Sendable { case promptEmpty; case promptWithDraft; case question(QuestionMenu); case permission(PermissionMenu); case unknown; static func recognize(_ lines: [String], agent: AgentKind) -> ChatScreen }`; `nonisolated struct QuestionMenu: Equatable, Sendable { var question: String; var options: [String]; var allowsSeveral: Bool; var index: Int /* the question shown, 0-based */; var count: Int }`; `nonisolated struct PermissionMenu: Equatable, Sendable { var yes: Int; var alwaysRule: String?; var always: Int?; var no: Int /* option numbers as the menu shows them */ }`. Descriptions and mirrors carry no screen text.

- [ ] **Step 1: Verify the real screens** — on a private tmux socket (`workdeck-test-<random>`, Workdeck's configuration, as `ControlRoomTerminalTests.RealTmux` starts one) in a temporary folder, start `claude --model haiku` (and later `codex`), capture with `tmux capture-pane -p` the empty prompt box, a draft in it, a permission prompt for Bash and for an edit (ask it to run `echo hi` and to create a file), a question with one choice, one with several choices and a message with two questions (ask it to use AskUserQuestion), and Codex's empty prompt box. Record in the report, as structure only (no transcript content): how each screen is laid out, which keys move between options, toggle a choice, reach "Other", type in it, confirm, move to the next question and submit, and how a permission menu numbers its choices and words "don't ask again". Kill the private server and remove the folder.
- [ ] **Step 2: Write the failing tests** — made-up fixture screens with the verified structure: `anEmptyPromptIsRecognized`, `aDraftIsNotEmpty`, `aBashPermissionShowsItsAlwaysRule`, `anEditPermissionWithoutAlwaysHasNone`, `aSingleChoiceQuestion`, `aSeveralChoiceQuestion`, `theSecondOfTwoQuestions`, `anUnknownMenuIsUnknown` (a `/model`-like menu, a survey), `aHalfDrawnScreenIsUnknown`, `codexEmptyPrompt`; `descriptionsCarryNoScreenText`.
- [ ] **Step 3: Run them to verify they fail.** **Step 4: Implement** `recognize` (pure; unknown on any doubt). **Step 5: Run them to verify they pass.**
- [ ] **Step 6: Commit** — `feat(app): recognize a chat's screen before writing to it`

### Task 2: tmux plumbing — capture, paste from standard input, send keys

**Files:**
- Modify: `AgentCore/Tmux/TmuxSessions.swift` (`runProcess(_:input:)`), `AgentCore/Tmux/WorkdeckTmux.swift` (a pane listing with `#{pane_id}`)
- Create: `Workdeck/Features/ControlRoom/Writing/ChatTerminal.swift`
- Test: `WorkdeckTests/ControlRoom/ChatTerminalTests.swift` (argument builders; a `RealTmux`-style suite on a private socket)

**Interfaces:**
- Produces: `TmuxSessions.runProcess(_ arguments: [String], input: Data? = nil) -> TmuxCallResult?` (stdin written then closed; `nil` input keeps today's null device); `WorkdeckTmux.listPaneTargets = ["list-panes", "-a", "-F", "#{session_name}\t#{pane_pid}\t#{pane_id}"]` and a parser; `protocol ChatTerminal: Sendable { func capture(pane: String) async -> [String]?; func paste(_ text: String, pane: String) async -> Bool /* load-buffer -b <random> - ; paste-buffer -p -d -b <name> -t <pane> ; send-keys -t <pane> Enter */; func send(keys: [String], pane: String) async -> Bool; func pane(forProcess pid: Int32) async -> String? }`; `TmuxChatTerminal` (real) and the pure builders `ChatTerminalCommands.load(name:)`, `.paste(name:pane:)`, `.keys(_:pane:)`, `.capture(pane:)`.

- [ ] **Step 1: Write the failing tests** — `noTextReachesAnArgument` (the builders for a paste carry the pane, the buffer name and `-`, never the text); `theBufferNameIsRandomAndSafe`; RealTmux: `aPastedMessageReachesTheProgram` (a program that records its stdin gets the text and a newline), `keysReachTheProgramInOrder`, `aCaptureReturnsTheScreen`, `theBufferIsGoneAfterThePaste` (`list-buffers` has no such buffer).
- [ ] **Step 2–5:** run to fail, implement, run to pass (also `TmuxSessionsTests`/`WorkdeckTmuxTests` if present).
- [ ] **Step 6: Commit** — `feat(app): paste into and capture a chat's tmux pane`

### Task 3: Answer key plans

**Files:**
- Create: `Workdeck/Features/ControlRoom/Writing/AnswerPlan.swift`
- Test: `WorkdeckTests/ControlRoom/AnswerPlanTests.swift`

**Interfaces:**
- Consumes: Task 1's `QuestionMenu`, `PermissionMenu` and the key facts it verified (in its report).
- Produces: `nonisolated struct AnswerMarks: Equatable, Sendable { var chosen: [[Int]] /* per question */; var other: [Int: String] /* question index → typed text */ ; func isComplete(for questions: [AskedQuestion]) -> Bool; mutating func toggle(question: Int, option: Int, allowsSeveral: Bool) }`; `nonisolated enum ChatStep: Equatable, Sendable { case expect(ScreenExpectation) /* e.g. question index n shown */; case keys([String]); case paste(String) }`; `nonisolated enum AnswerPlan { static func question(_ questions: [AskedQuestion], marks: AnswerMarks) -> [ChatStep]; static func permission(_ menu: PermissionMenu, choice: PermissionChoice /* .yes, .always, .no */) -> [ChatStep] }`. Descriptions without the typed text.

- [ ] **Step 1: Write the failing tests** — per verified behavior: one single-choice question; several choices; two questions; "Other" with text in the first of two questions; a permission yes / always / no; `marksToggleAndMove` (single-choice moves the mark, several-choice gathers, a click on a marked one clears); `submitNeedsEveryQuestionAndEveryOtherText`.
- [ ] **Step 2–5:** run to fail, implement, run to pass.
- [ ] **Step 6: Commit** — `feat(app): plan the keys that answer a chat's menu`

### Task 4: The writer

**Files:**
- Create: `Workdeck/Features/ControlRoom/Writing/ControlRoomWriter.swift`
- Modify: `Workdeck/Features/ControlRoom/ControlRoomController.swift` (owns a writer; exposes the tmux chats' panes), `Workdeck/App/AppDelegate.swift` (wiring)
- Test: `WorkdeckTests/ControlRoom/ControlRoomWriterTests.swift` (a fake `ChatTerminal`)

**Interfaces:**
- Consumes: Tasks 1–3.
- Produces: `nonisolated enum NotSentReason: Equatable, Sendable { case waitingForYou, notInTmux, ended, couldNotBeReached, busy, somethingTyped }`; `nonisolated struct SendResult: Equatable, Sendable { var sent: [String /* session IDs */]; var notSent: [(String, NotSentReason)] }` (Equatable by hand); `@MainActor final class ControlRoomWriter { func send(_ text: String, to sessionIDs: [String]) async -> SendResult; func answer(_ steps: [ChatStep], sessionID: String) async -> Bool }` — `send`: per chat in order, skip by state (waiting, not in tmux, ended), capture → `ChatScreen.recognize` → only `.promptEmpty` gets `paste`; `answer`: runs the steps, each `expect` checked against a fresh capture, stops at the first mismatch and returns false. Logs counts only (`WorkdeckLog`).

- [ ] **Step 1: Write the failing tests** — `skipsWaitingEndedAndNotInTmux`, `sendsOnlyToAnEmptyPrompt` (draft → `somethingTyped`, menu → `busy`, unknown → `busy`), `aFailedPasteIsCouldNotBeReached`, `anAnswerStopsAtTheFirstUnexpectedScreen`, `aStaleHookSendsNothing` (needs-you known but the screen is the prompt), `logsCarryNoText`.
- [ ] **Step 2–5:** run to fail, implement, run to pass.
- [ ] **Step 6: Commit** — `feat(app): send messages and answers into control room's chats`

### Task 5: The composer and the @ picker

**Files:**
- Create: `Workdeck/Features/ControlRoom/Writing/ComposerModel.swift`, `Workdeck/Features/ControlRoom/Views/ControlRoomComposer.swift`
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomFeedView.swift` (the field at the foot, a `safeAreaInset(edge: .bottom)`), `ControlRoomText.swift` (texts)
- Test: `WorkdeckTests/ControlRoom/ComposerModelTests.swift`, a view test of the field's states

**Interfaces:**
- Consumes: Task 4's writer; `ControlRoomController.tmuxChats`, the chats' states.
- Produces: `nonisolated struct ComposerModel` (pure): the picker's entries for a query (`@all` with its count, then live chats newest first; waiting and non-tmux dimmed with their notes, not pickable), the chips, `canSend` and its help (`Write @all or @chat`, `Commands go to one chat at a time`, spaces only), the field's enabled state and placeholder per feed and chat state, the drafts per feed; `ControlRoomComposer` view: Enter sends, ⇧Enter new line, grows to about five lines then scrolls, ↑↓/Return/Esc in the picker, ⌫ removes the last chip; sending calls the writer and hands the result to Task 6's bubble.

- [ ] **Step 1: Write the failing tests** — picker order and filtering by name and project; waiting and non-tmux not pickable; `@all` count; `aCommandGoesToOneChatOnly`; `spacesOnlyCannotBeSent`; placeholders per chat state (waiting, not in tmux, ended, after `No…`/Other); drafts kept per feed.
- [ ] **Step 2–5:** run to fail, implement, run to pass, with the view test.
- [ ] **Step 6: Commit** — `feat(app): write to chats from control room's chat panel`

### Task 6: Sent bubbles and the fold

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Feed/FeedModel.swift`, `FeedBuilder.swift` (a `sent` item; Everyone folds matching `.you` prompts), `Workdeck/Features/ControlRoom/ControlRoomController.swift` (in-memory sent messages while open), `Views/ControlRoomMessageViews.swift` (the bubble and its `Not sent:` line)
- Test: `FeedBuilder`'s suite, the controller's suite

**Interfaces:**
- Produces: `FeedItem.sent(SentMessage)` with `SentMessage { id; text; to: SentAddress /* .all(count) / .chats([sessionIDs]) / .chat */; at: Date; result: SendResult? }` (description without text); Everyone hides `.you` items of the addressed chats whose prompt equals the sent text within 120 s after `at`.

- [ ] **Step 1: Write the failing tests** — `anAllMessageIsOneBubble`, `promptsThatMatchFoldIntoIt`, `aDifferentPromptStillShows`, `aChatsOwnFeedShowsItsYou`, `notSentLineListsReasons`, `closingTheWindowDropsSentMessages`.
- [ ] **Step 2–5:** run to fail, implement, run to pass.
- [ ] **Step 6: Commit** — `feat(app): show messages sent from control room once`

### Task 7: Quick answers

**Files:**
- Modify: `Views/ControlRoomOptionViews.swift` (interactive capsules: marked, Submit, the "Other" line), `Views/ControlRoomMessageViews.swift` (needs-you messages: permission capsules from the screen, the failure line and `Answer in the terminal`), `ControlRoomController.swift` (marks per message in memory; reads the permission menu when a needs-you message of a tmux chat shows), `Grid/ControlRoomGridController.swift` if `Answer in the terminal` needs a new entry (it shows the chat in the grid with the keyboard, as Open does)
- Test: the option views' and controller suites

**Interfaces:**
- Consumes: Task 1 (`PermissionMenu` for capsules 1–3, capsule 2 with `alwaysRule`), Task 3 (`AnswerMarks`, `AnswerPlan`), Task 4 (`answer`).
- Produces: capsules mark on click (blue with a check), Submit at the end of the message, enabled per `isComplete`; marked "Other" opens a one-line field under its question; while sending the options dim for up to 10 s; on false: `Couldn't answer from here — answer in the terminal` with the link; `3 · No…` / "Other" submitted put the keyboard in the composer with `Tell Claude what to do instead…`.

- [ ] **Step 1: Write the failing tests** — `aClickMarksAndSubmitSends`, `submitWaitsForEveryQuestion`, `otherNeedsText`, `permissionCapsulesFollowTheScreen` (with and without an "always" choice; unknown → no capsules, the link), `aFailedAnswerSaysSoAndKeepsTheMarks`, `answeredInTheTerminalDropsTheMarks`, `chatsOutsideTmuxShowOptionsForReadingOnly`.
- [ ] **Step 2–5:** run to fail, implement, run to pass.
- [ ] **Step 6: Commit** — `feat(app): answer a chat's question from control room's feed`

### Task 8: Docs

**Files:**
- Modify: `docs/control-room.md`, `docs/testing.md` (manual checks: `@all` with a waiting chat and a Codex chat, a permission answer with `Always: <rule>`, a question with several choices and "Other", `No…` with words, a draft in a chat's terminal, a `/` command), `CHANGELOG.md` (extend the Control Room line: writing to agents and answering their questions from the chat panel), `CLAUDE.md` (the field, the screen check, delivery through tmux's standard input, the privacy line), `TODO.md` (item 22: part 3 done; Codex approval answers; the suggested message left out and why), the spec's status.

- [ ] **Step 1: Write the docs.** **Step 2: Commit** — `docs: describe writing to agents from control room`
