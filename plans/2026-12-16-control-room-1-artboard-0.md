# Control Room Part 1 — The Look of Artboard 0 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Control Room's list and feed look and read like the design canvas's artboard 0 (with 1F's one-chat panel), and show prompts the user sent while the agent was busy.

**Architecture:** One pure change in the prompt reader (Claude Code's queued prompts are `attachment` lines). The feed model gains each step's time and the builder leaves chat-only rows out of Everyone. The views are reshaped: messages without avatars under a header line with a status tag, event rows instead of centered lines and the "N steps" line, a header with a tile and an `All` capsule; the list gets repository tiles, stripes, the orange waiting line and the time.

**Tech Stack:** Swift 6, SwiftUI (macOS), Swift Testing.

**Spec:** `specs/2026-12-15-control-room-1-window-design.md` §12.7 and §12.8 (binding; §12.2 keeps the pick gray), §12.4's Look bullet, §12.5.

## Global Constraints

- English only in code, comments, UI strings, docs and commits; Conventional Commits, header ≤ 72 characters, no `Co-Authored-By`, no mention of AI tools.
- Swift 6 strict concurrency; pure value types and enums explicitly `nonisolated`.
- Prompts, words and call inputs are display-only (memory while the window is open; never logged, stored, in `description`/`customMirror`). `HookPayloadFilter` unchanged. Transcripts only read, bounded at 8 MB.
- Native SwiftUI, system fonts and colors, SF Symbols, light and dark; no new dependencies; do not edit `project.pbxproj`.
- Tests: Swift Testing; run suites with `xcodebuild -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/<Suite> 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`; one `xcodebuild` at a time; no full suite inside tasks.
- Renders for a look: the gated render test in `ControlRoomViewsTests` (`TEST_RUNNER_WORKDECK_CONTROL_ROOM_RENDER=<folder>`, run alone), into the session scratchpad, light and dark, Everyone and one chat; look at every image.

## Review Focus

1. A prompt typed while the agent works shows its text in "You" (Task 1 test `aQueuedPromptIsAPrompt`).
2. A queued line that is not the user's (a task notification, a non-human origin) stays out of "You" (Task 1 test `aQueuedNonHumanCommandIsNotAPrompt`).
3. Everyone stays readable with many chats: messages only, plus limit, interrupted and failed rows (Task 2 test `everyoneLeavesChatOnlyRowsOut`).
4. A waiting chat's orange line says what it asks, never another chat's request (Task 4 test `theWaitingLineIsTheChatsOwnNewestRequest`).
5. The repository color is stable for a name across launches and never a status color (Task 4 test `repositoryColorsAreStableAndNotStatusColors`).

---

### Task 1: Queued prompts

**Files:** Modify `Workdeck/Features/ControlRoom/Words/PromptReader.swift`; Test `WorkdeckTests/ControlRoom/PromptReaderTests.swift`.

Facts (count-only survey of this Mac, 2026-12-16): a prompt sent while the agent works is a line `{"type":"attachment","attachment":{"type":"queued_command","prompt":<string>,"origin":{"kind":"human"},"commandMode":…,"timestamp":…},"timestamp":…}` (4,719 such lines); its `timestamp` equals the hook's `UserPromptSubmit` time; such lines can appear in the file after newer lines.

- [ ] **Step 1: Failing tests:** `aQueuedPromptIsAPrompt` (a `queued_command` attachment with `origin.kind` `human`, prompt "Also run the linter", stamped at S → `[S: "Also run the linter"]`); `aQueuedNonHumanCommandIsNotAPrompt` (`origin.kind` `task-notification` → none); `aQueuedPromptKeepsTheFilters` (a queued prompt starting `<task-notification>` → none; one whose `prompt` is an array of text and image blocks → text and `[image]` as for user lines).
- [ ] **Step 2: Run** `PromptReaderTests`; expected failures.
- [ ] **Step 3: Implement:** in `claudePrompts`, also accept `type == "attachment"` lines whose `attachment.type == "queued_command"`, `attachment.origin.kind` absent or `human`; the text is `attachment.prompt` (string, or an array of blocks handled like a user line's content), through the same not-a-prompt markers and leading-context stripping; the line's time is the line's `timestamp`. Prefilter: the line contains `"queued_command"`.
- [ ] **Step 4: Run** `PromptReaderTests` and `AgentWordsReaderTests`; pass.
- [ ] **Step 5: Commit** `fix(app): show prompts sent while the agent works in control room`.

### Task 2: Feed model for event rows

**Files:** Modify `Workdeck/Features/ControlRoom/Feed/FeedModel.swift`, `Feed/FeedBuilder.swift`; Test `WorkdeckTests/ControlRoom/FeedBuilderTests.swift`.

**Interfaces — Produces:** `FeedStep` gains `let at: Date` (its `PreToolUse` or `SubagentStart` time; a deferred step keeps its `PreToolUse` time); `FeedBuilder.items(…)` with `filter.chat == nil` (Everyone) leaves out `.steps` and `.system` items of `.compacting` and `.ended`; it keeps `.you`, `.words`, `.needsYou`, `.system(.finished…)` (the view folds it into the words' tag), `.system(.interrupted)`, `.system(.failed)`, `.system(.limit)`.

- [ ] **Step 1: Failing tests:** `stepsKeepTheirOwnTimes` (three calls at 1, 2, 3 s → steps' `at` are those times); `everyoneLeavesChatOnlyRowsOut` (a turn with steps, a compaction, a `Stop` and the session ended, built for Everyone → no `.steps`, no compacting or ended line; the same events for that chat → all present); `everyoneKeepsInterruptedAndFailed`.
- [ ] **Step 2: Run** `FeedBuilderTests`; failures.
- [ ] **Step 3: Implement** the two changes; update existing tests' `FeedStep`s.
- [ ] **Step 4: Run** `FeedBuilderTests`, `ControlRoomControllerTests`, `ControlRoomViewsTests`; pass.
- [ ] **Step 5: Commit** `feat(app): time each step and keep everyone to messages`.

### Task 3: The feed as in artboard 0

**Files:** Modify `Workdeck/Features/ControlRoom/Views/ControlRoomMessageViews.swift`, `ControlRoomFeedView.swift`, `ControlRoomText.swift`, `ControlRoomWindow.swift` (header); Test `WorkdeckTests/ControlRoom/ControlRoomViewsTests.swift`.

Spec §12.7 "The feed", every bullet. Pure pieces to test (names are the implementer's): the header line's text for a message in Everyone and in a chat (`project › title · tag · time` / `tag · time`), the tag for words (`finished in 50m`, green), needs you (orange) and answered (gray); the You caption (`you → project › title · time` / `you · time`); an event row's parts (time `HH:mm` monospaced, symbol, text) for a steps group (`<latest step> · N steps · +A −R`), each expanded step (its own time and kind symbol), compacting, interrupted, failed, ended and a limit; the header's subtitle (`N chats · N waiting`; `project · agent · account · status`).

- [ ] **Step 1: Failing tests** for those pure pieces, plus layout tests: no avatar in an Everyone message; the words bubble has no "Finished in" footer; an event row's time column is monospaced and leading-aligned with the messages; the `All` capsule shows in a chat and picks Everyone.
- [ ] **Step 2: Run** `ControlRoomViewsTests`; failures.
- [ ] **Step 3: Implement** per §12.7: header lines with tags; bubbles (radius 14, 4 pt corner, 13 pt text); You caption and bubble (≤ 85 %); event rows (one expandable row per steps group, rows for system lines); the header's tile, subtitle, `All` and Open. Keep the needs-you message from the 1F restyle (tag in the header line, capsules under the bubble).
- [ ] **Step 4: Run** `ControlRoomViewsTests` three times; pass.
- [ ] **Step 5: Render** Everyone and a chat, light and dark, with a question, a command, a long prompt, a steps group expanded, a compaction, an interruption and a limit; look and fix.
- [ ] **Step 6: Commit** `feat(app): draw control room's feed as in the design`.

### Task 4: The list as in artboard 0

**Files:** Modify `Workdeck/Features/ControlRoom/Views/ControlRoomSidebar.swift`, `ControlRoomText.swift`, `ControlRoomChat.swift` or `ControlRoomController.swift` (the waiting line); Test `ControlRoomViewsTests`, `ControlRoomControllerTests`.

**Interfaces — Produces:** `nonisolated enum RepositoryColor { static func color(for project: String) -> Color }` from a fixed palette of system colors other than blue, orange, green and red, chosen by a stable hash of the name (not `hashValue`, which changes per launch); `ControlRoomController.waitingLine(for sessionID: String) -> String?` — while the chat waits, the first question of its newest unanswered needs-you call when read, else that needs-you's request summary, else nil; `ControlRoomController.everyoneLine: String?` — the newest waiting chat's `project: <its waiting line>`, else the newest words' preview, else nil; a relative time label for a date (`now` under a minute, `4m`, `2h`, `yest.`, then a short date).

- [ ] **Step 1: Failing tests:** `repositoryColorsAreStableAndNotStatusColors`; `theWaitingLineIsTheChatsOwnNewestRequest` (two waiting chats, each its own; an answered request gives nil); `everyoneLineNamesTheNewestWaitingChat`; `relativeTimeLabels`; layout: a chat row has the stripe on its leading edge and no account text; the Everyone row has the `#` tile, its line and the badge; a repository header has its tile, name and count.
- [ ] **Step 2: Run** the suites; failures.
- [ ] **Step 3: Implement** per §12.7 "The list": Everyone row, repository headers, chat rows (indent, stripe, avatar 24 with ring, bold title while waiting, orange waiting line or gray preview, time trailing, refreshed each minute with a `TimelineView`, tmux mark, account in the help tag), Ended rows dimmed; keep the gray pick, keyboard, clicks, context menu, rail mode and accessibility from before.
- [ ] **Step 4: Run** `ControlRoomViewsTests` three times and `ControlRoomControllerTests`; pass.
- [ ] **Step 5: Render** the list with three repositories, a waiting, a working, an idle and an ended chat, picked and not, light and dark, and the rail; look and fix.
- [ ] **Step 6: Commit** `feat(app): draw control room's list as in the design`.

### Task 5: Motion

**Files:** Modify `Workdeck/Features/ControlRoom/Views/ControlRoomFeedView.swift`, `ControlRoomMessageViews.swift`, `ControlRoomSidebar.swift`, `ControlRoomText.swift`; the scroll-follow reducer if the `↓ N new` count lives there; Test `ControlRoomViewsTests`.

Spec §12.8, every bullet. Pure pieces to test: which items count as new while scrolled up (messages only, live arrivals only) and the capsule's text; which chats the working line names and its text (one, two, `and N more`); whether an item animates (live arrival yes, history load no); the Reduce Motion switch (`accessibilityReduceMotion`) turning every animation off.

- [ ] **Step 1: Failing tests** for those pure pieces.
- [ ] **Step 2: Run** `ControlRoomViewsTests`; failures.
- [ ] **Step 3: Implement** the six behaviors with SwiftUI transitions and `phaseAnimator`/`TimelineView` where they fit; no timers that run while the window is closed; the ring animations reuse the notch spinner's look if there is a shared view.
- [ ] **Step 4: Run** `ControlRoomViewsTests` three times; pass. Check the scroll-follow tests still pass (the arrival animation must not break following the bottom).
- [ ] **Step 5: Look:** render still frames (a working line, a pulsing step, a ring mid-arc, the `↓ 3 new` capsule) light and dark; describe in the report what moves and how long.
- [ ] **Step 6: Commit** `feat(app): make control room's feed feel alive`.

### Task 6: Docs and manual cases

**Files:** `docs/control-room.md`, `CLAUDE.md` (Control Room entry: new names), `docs/testing.md` (CR6 describes the list's look; CR16 adds a prompt sent while the agent works; a new CR18 for the motion with and without Reduce Motion), `CHANGELOG.md` only if its Control Room line no longer fits.

- [ ] **Step 1:** Update the docs to what Tasks 1–5 built.
- [ ] **Step 2: Commit** `docs: describe control room's new look`.
