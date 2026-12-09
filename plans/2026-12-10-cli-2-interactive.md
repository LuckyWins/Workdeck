# Command Line Tool, Part 2: Interactive View Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `workdeck` with no arguments opens an interactive view in the terminal, drawn like Claude Code's: Home (limits, live sessions, recent chats), `/chats`, `/limits`, `/new`, the account picker, and continuing a chat or starting one in this terminal; plus `workdeck resume` and `workdeck new`.

**Architecture:** A small terminal layer of Workdeck's own in `CLIKit/Terminal/` (styled lines, ANSI encoding, key decoding, inline frame diffing, raw mode with guaranteed restore). The view is a pure state machine (`CLIKit/Interactive/InteractiveModel`) whose screens are pure functions from state to lines (`CLIKit/Screens/`), so all behavior is unit-tested without a terminal; a thin MainActor loop wires stdin, timers and effects. Chat grouping, Default Account, host names and limit levels move to `AgentCore/` so the Chats window, the notch and the command cannot drift apart. `claude` runs as a child in this terminal; tmux comes in part 3.

**Tech Stack:** Swift 6, Foundation, Darwin (termios, posix_spawn, signals), Swift Testing.

**Spec:** `specs/2026-12-09-cli-design.md` (§3.2, §5.1–§5.4, §5.6, §5.7, §5.9, §7, §8). Part 1's plan: `plans/2026-12-09-cli-1-foundation.md`. The look was chosen from mockups on 2026-12-10 (spec §1, §8; https://claude.ai/artifact/Cis8Sg8TFckJJQ9gCR1K3K, row "Выбранные варианты: больше цвета"): Home A, Chats A, every question as a numbered box (B), Limits A, and the color rules of spec §8.

**Branch:** all work on `feature/cli` (the user's choice, 2026-12-10); nothing is pushed without asking.

**Part 2 of 4.** Part 3 adds tmux (§5.5), the app socket and `/lid`, attaching from Live; part 4 the app's side. Where a part-2 screen has a tmux variant in the spec, part 2 draws the no-tmux variant and runs `claude` here without the "Run here?" question (§5.5's question arrives with tmux in part 3).

## Global Constraints

- Everything from part 1's Global Constraints still holds: Swift 6 strict concurrency, `MainActor` default isolation in the app and `WorkdeckCLI`, pure types explicitly `nonisolated`, no third-party dependencies, English only, Conventional Commits with scope `cli`, no `Co-Authored-By` or AI mentions, stage only the task's files.
- Titles are display-only: drawn in the frame, never in a log, a file, the terminal's window title or a process argument other than `claude --resume <id>`.
- The command writes only these: links through `ChatLinker` plus the app's `claudeChats.links` (through `ChatLinkStore`). Default Account is read, never written. Session files and transcripts are never changed.
- The terminal is never left in raw mode or with a hidden cursor: normal quit, Ctrl-C, `SIGTERM`, `SIGHUP` (SSH drops), and crash signals (`SIGSEGV`, `SIGBUS`, `SIGILL`, `SIGABRT`, `SIGTRAP`, `SIGFPE`) all restore it.
- Rendering is inline below the prompt (no alternate screen), never taller than the terminal minus one row, every line cut to the terminal width by display width (`CLIText.displayWidth`), erased on quit. `NO_COLOR` turns colors off; `COLORTERM=truecolor`/`24bit` gives true color, otherwise 256 colors; `TERM=dumb` gives no colors.
- Keys (spec §5): ↑↓ move, ⏎ acts, Esc goes back or clears a filter, Ctrl-C quits from anywhere, Tab picks the account, `/` opens commands, typing filters; in a question box a digit picks its choice.
- Colors exactly as spec §8 lists them (hex for true color, the number for 256 colors): accent `#D97757`/173; levels normal `#4FD08B`/78, warning `#FF9F0A`/214, critical `#FF6B5E`/203 (bold), empty bar cells `#3E3E44`/238; accounts by instance order `#7AA2F7`/111, `#BB9AF7`/141, `#7DCFFF`/117, `#F5A3D0`/218, `#D7C49E`/187 repeating, Codex `#4FC3A1`/79; waiting and `open` `#FF9F0A`/214, `split` `#FF6B5E`/203, agents `#7DCFFF`/117, dim `#8B8B90`/245, project names `#B4B4BA`/250, keys bold default color.
- Test cadence (user-decided): targeted suites per task with `-only-testing`; the full suite at the end of Task 1, the end of Task 8 and in the final review. No "watch it fail" run when the failure can only be a compile error. Reviewers do not re-run suites.
- Test command: `xcodebuild -scheme Workdeck -destination 'platform=macOS' test 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`, one suite with `-only-testing:WorkdeckTests/<Suite>` after `test`.

## Review Focus

1. The terminal left broken after a crash, `kill`, or a dropped SSH connection while the view is open → raw mode and the cursor restored, the shell usable. Pinned in Task 2 (`restoreIsIdempotentAndShowsTheCursor`, `rawModeFlags`) and Task 9's manual steps C9–C10.
2. A terminal resized smaller than the frame, or very short (10 rows) or narrow (50 columns) → the frame shrinks to fit, lists scroll inside it, no line wraps. Pinned in Task 3 (`homeFitsTenRows`, `narrowDropsAgeThenProject`) and Task 2 (`linesAreCutToWidth`).
3. Wide, combining, emoji and right-to-left titles in the selected row and in truncation → columns stay aligned and no control character reaches the terminal. Pinned in Task 2 (`wideTitleIsCutByDisplayWidth`) and Task 4 (`chatsRowsWithWideTitlesAlign`).
4. A chat whose transcript or project folder vanished between the list loading and ⏎, or a link that conflicts → a message line, nothing launched, the view still usable. Pinned in Task 7 (`missingFolderShowsMessageAndLaunchesNothing`, `linkConflictShowsTheWindowsMessage`).
5. Keys typed while `claude` runs, or a fast double ⏎ → typeahead goes to `claude`, not to the view afterwards; one launch per ⏎. Pinned in Task 7 (`inputIsFlushedAfterClaudeReturns`) and Task 3 (`enterWhileLaunchingIsIgnored`).

---

### Task 1: Shared pieces in `AgentCore/`

**Files:**
- Create: `AgentCore/Chats/ChatGroups.swift`, `AgentCore/Chats/ChatDefaultAccounts.swift`, `AgentCore/Sessions/SessionHost.swift`, `AgentCore/Limits/LimitsLevel.swift`
- Modify: `Workdeck/Features/ClaudeCode/Chats/ChatsController.swift` (`Group`, `groups`, `projectTitles`, `projectFolder(of:)`, `defaultAccountsKey`), `Workdeck/Features/ClaudeCode/Chats/ChatsText.swift` (`hostName`), `Workdeck/Features/Notch/LimitsPresentation.swift` (`LimitsLevel`, `level(of:thresholds:)`), `Workdeck/Features/Notch/NotchSettings.swift` (threshold keys and normalization)
- Test: `WorkdeckTests/ClaudeCode/Chats/ChatGroupsTests.swift`, `WorkdeckTests/ClaudeCode/Limits/LimitsLevelTests.swift`

**Interfaces:**
- Produces:
  - `nonisolated struct ChatGroup: Identifiable, Equatable, Sendable { var id: String /* project directory name */; var title: String; var chats: [ChatSummary] }`; `ChatsController.Group` becomes `typealias Group = ChatGroup`.
  - `nonisolated enum ChatGroups { static func titles(_ chats: [ChatSummary]) -> [String: String]; static func grouped(_ chats: [ChatSummary], query: String) -> [ChatGroup]; static func folder(of group: ChatGroup) -> URL? }` — the bodies of today's `projectTitles`, `groups` (minus the period and project filters, which stay in the controller) and `projectFolder(of:)`, moved unchanged.
  - `nonisolated enum ChatDefaultAccounts { static let key = "claudeChats.defaultAccounts"; static func all(in defaults: UserDefaults) -> [String: String] }`; `ChatsController.defaultAccountsKey` uses the key.
  - `extension ClaudeSession { var hostName: String }` (today's `ChatsText.hostName(of:)` body; `ChatsText.hostName(of:)` calls it).
  - `LimitsLevel` (moved unchanged) with `static func of(_ window: UsageWindow?, thresholds: [Int]) -> LimitsLevel` (today's `LimitsPresentation.level(of:thresholds:)`, which now calls it); `nonisolated enum LimitsThresholds { static let firstKey = "claudeLimits.firstThreshold"; static let secondKey = "claudeLimits.secondThreshold"; static func normalizedFirst(_:) -> Int; static func normalizedSecond(_:above:) -> Int; static func read(from defaults: UserDefaults) -> [Int] }` (defaults 80 and 95, normalization moved from `NotchSettings`, which uses it).

- [ ] **Step 1: Move the code** as listed; the app's behavior and texts do not change.
- [ ] **Step 2: Write the tests.** `ChatGroupsTests`: groups newest project first with its chats newest first; a query matches title or project title, case-insensitively; two projects sharing a folder name are titled `parent/folder`; `folder(of:)` is the newest chat's `cwd` with an existing folder, else `nil`. `LimitsLevelTests`: 79 → normal, 80 → warning, 95 → critical with `[80, 95]`; `nil` → noData; `read(from:)` with nothing stored → `[80, 95]`, with 70/90 stored → `[70, 90]`, with 97/50 stored → normalized like Settings.
- [ ] **Step 3: Run the full suite** (checkpoint 1 of 3). Expected: `** TEST SUCCEEDED **`, the existing `ChatsControllerTests`, `ChatsTextTests` and notch tests unchanged and green.
- [ ] **Step 4: Commit** `refactor: share chat groups, default accounts, hosts and limit levels`.

### Task 2: The terminal layer

**Files:**
- Create: `CLIKit/Terminal/TerminalStyle.swift`, `CLIKit/Terminal/KeyDecoder.swift`, `CLIKit/Terminal/FrameRenderer.swift`, `CLIKit/Terminal/TerminalDevice.swift`
- Test: `WorkdeckTests/CLI/TerminalStyleTests.swift`, `WorkdeckTests/CLI/KeyDecoderTests.swift`, `WorkdeckTests/CLI/FrameRendererTests.swift`, `WorkdeckTests/CLI/TerminalDeviceTests.swift`

**Interfaces:**
- Produces (all `nonisolated` except `SystemTerminal`):
  - `enum ColorMode: Equatable { case trueColor, ansi256, none; static func from(_ variables: [String: String]) -> ColorMode }`
  - `enum StyleRole: Equatable, Sendable { case plain, dim, secondary, bold, key, accent, selected, working, waiting, agents, emptyBar, level(LimitsLevel), account(Int), codex, split, error }` (`account(n)` takes palette entry `n % 5`; `level(.noData)` draws dim)
  - `struct Span: Equatable, Sendable { var text: String; var role: StyleRole }`, `struct Line: Equatable, Sendable { var spans: [Span]; var plainText: String; func cut(to width: Int) -> Line }` (`Line("text", .dim)` convenience; `cut` keeps whole spans, truncates the last with `…` by display width, sanitizes nothing — screens pass sanitized text)
  - `enum ANSI { static func encode(_ line: Line, mode: ColorMode) -> String; static let hideCursor = "\u{1B}[?25l"; static let showCursor = "\u{1B}[?25h" }`
  - `enum Key: Equatable, Sendable { case character(Character), enter, escape, tab, shiftTab, backspace, up, down, left, right, pageUp, pageDown, home, end, controlA, controlC, controlD }`
  - `struct KeyDecoder { mutating func feed(_ bytes: [UInt8]) -> [Key]; mutating func flushPendingEscape() -> [Key]; var hasPendingEscape: Bool }`
  - `struct FrameRenderer { mutating func draw(_ lines: [Line], width: Int, mode: ColorMode) -> String; mutating func erase() -> String }`
  - `protocol TerminalDevice: AnyObject { func enterRawMode() throws; func restore(); func flushInput(); func write(_ text: String); var size: (columns: Int, rows: Int) { get } }`, `final class SystemTerminal: TerminalDevice`, `enum TerminalRestore { static func install(); static func restoreNow() }`

- [ ] **Step 1: Write the tests.**
  - `colorModeFromEnvironment`: `NO_COLOR` set (any value) → `.none`; `TERM=dumb` → `.none`; `COLORTERM=truecolor` or `24bit` → `.trueColor`; otherwise `.ansi256`.
  - `encodesRolesInEachMode`: `.none` emits plain text only; `.ansi256` and `.trueColor` wrap a styled span in its SGR and end with `\u{1B}[0m`; `.plain` spans carry no codes; `.account(0)` is `38;2;122;162;247` / `38;5;111`, `.account(5)` wraps to entry 0, `.codex` is `38;2;79;195;161` / `38;5;79`, `.level(.critical)` is bold `38;2;255;107;94` / `38;5;203`, `.key` is bold without a color.
  - `linesAreCutToWidth` / `wideTitleIsCutByDisplayWidth`: `Line([Span("日本語のタイトル", .plain)]).cut(to: 9).plainText == "日本語の…"` (display width 9); a line exactly the width is untouched.
  - `decodesKeys`: `[0x1B, 0x5B, 0x41]` → `.up`, `B` `.down`, `C` `.right`, `D` `.left`, `[0x1B, 0x5B, 0x5A]` → `.shiftTab`, `[0x1B, 0x4F, 0x41]` → `.up`, `[0x1B, 0x5B, 0x35, 0x7E]` → `.pageUp`, `6~` `.pageDown`, `H`/`F` home/end, `0x0D` and `0x0A` → `.enter`, `0x09` → `.tab`, `0x7F` and `0x08` → `.backspace`, `0x01` → `.controlA`, `0x03` → `.controlC`, `0x04` → `.controlD`; UTF-8 `"é"` split across two `feed` calls → one `.character("é")`; a lone `0x1B` stays pending until `flushPendingEscape()` → `.escape`; unknown CSI sequences are dropped, not turned into characters.
  - `firstDrawWritesLinesAndLeavesCursorAtLastLine`: lines `["a", "b"]` → `"a\r\n" … "b"` with each line preceded by `\u{1B}[2K`; `redrawRewritesOnlyChangedLines`: from `["a", "b", "c"]` to `["a", "x", "c"]` the output moves up 2 (`\u{1B}[2A`), `\r`, skips the unchanged first line with `\u{1B}[1B`, rewrites `x`, and does not rewrite `c`; `shorterFrameClearsTheRest`: from 3 lines to 1 ends with `\u{1B}[J`; `eraseClearsTheFrame` returns to the first line and clears with `\u{1B}[J`; every drawn line is cut to `width - 1` columns, so the terminal never autowraps.
  - `rawModeFlags`: `SystemTerminal.rawAttributes(from:)` (a pure helper) clears `ICANON`, `ECHO`, `ISIG`, `IEXTEN`, `IXON`, `ICRNL`, keeps `OPOST`, sets `VMIN = 1`, `VTIME = 0`.
  - `restoreIsIdempotentAndShowsTheCursor`: with a fake writer, `restore()` twice writes `showCursor` once and restores the saved attributes once.
- [ ] **Step 2: Implement.**
  - Colors: the table in Global Constraints (spec §8). `working`, `accent` and `selected` (bold) use the accent; `error` is `#FF6B5E`/203; bold is SGR 1.
  - `FrameRenderer` keeps the previously drawn plain-text lines and the cursor on the frame's last line after each draw (algorithm above). It never writes `\n` on the last line.
  - `SystemTerminal` works on `STDIN_FILENO`/`STDOUT_FILENO` with `tcgetattr`/`tcsetattr`, `ioctl(TIOCGWINSZ)` (fallback 80×24), `tcflush(TCIFLUSH)` for `flushInput`, writes with `write(2)` in a loop.
  - `TerminalRestore.install()` saves the attributes in a global, registers `atexit`, and installs `sigaction` handlers for `SIGTERM`, `SIGHUP`, `SIGSEGV`, `SIGBUS`, `SIGILL`, `SIGABRT`, `SIGTRAP`, `SIGFPE` that call only async-signal-safe functions (`tcsetattr`, `write` of `showCursor`), reset the handler to `SIG_DFL` and `raise` the signal again.
- [ ] **Step 3: Run** `-only-testing:WorkdeckTests/TerminalStyleTests -only-testing:WorkdeckTests/KeyDecoderTests -only-testing:WorkdeckTests/FrameRendererTests -only-testing:WorkdeckTests/TerminalDeviceTests`. Expected: PASS.
- [ ] **Step 4: Commit** `feat(cli): add a small terminal layer`.

### Task 3: The view's state, model and Home

**Files:**
- Create: `CLIKit/Interactive/InteractiveData.swift`, `CLIKit/Interactive/InteractiveState.swift`, `CLIKit/Interactive/InteractiveModel.swift`, `CLIKit/Screens/HomeScreen.swift`, `CLIKit/Screens/ScreenParts.swift`
- Test: `WorkdeckTests/CLI/InteractiveModelTests.swift`, `WorkdeckTests/CLI/HomeScreenTests.swift`, `WorkdeckTests/CLI/InteractiveFixtures.swift`

**Interfaces:**
- Consumes: `ChatSummary`, `ClaudeSession`, `CLILimitsBlock`, `ClaudeInstance`, `ChatGroups`, `ChatDefaultAccounts`, `LimitsLevel`, `CLIText`, `Line`, `Key`.
- Produces:
  - `nonisolated struct InteractiveData: Equatable, Sendable { var macName: String; var instances: [ClaudeInstance]; var chats: [ChatSummary]; var sessions: [ClaudeSession]; var limits: [CLILimitsBlock]; var defaultAccounts: [String: String]; var thresholds: [Int] }`
  - `nonisolated enum Screen: Equatable, Sendable { case home, chats, limits, help, newChat, accountPicker(AccountPicker), confirm(Confirmation), note(String), actions(ChatSummary) }` with `AccountPicker { var purpose: Purpose /* continueChat(ChatSummary), newChat(URL, String), link(ChatSummary), unlink(ChatSummary) */; var choices: [String] }` and `Confirmation { var chat: ChatSummary; var target: String; var host: String }`
  - `nonisolated struct InteractiveState: Equatable, Sendable { var data: InteractiveData; var stack: [Screen]; var filter: String; var selection: Int; var commandMenu: String? /* the typed text after "/", nil when closed */; var chatsAccount: String?; var chatsAll: Bool; var message: Line?; var spinnerFrame: Int; var isLaunching: Bool }`
  - `nonisolated enum InteractiveEffect: Equatable, Sendable { case quit, continueChat(ChatSummary, String), newChat(URL, String), link(ChatSummary, String), unlink(ChatSummary, String), reloadChats }` (account names, resolved to instances where effects run)
  - `nonisolated enum InteractiveModel { static func handle(_ key: Key, _ state: inout InteractiveState, now: Date) -> [InteractiveEffect]; static func replaceData(_ data: InteractiveData, _ state: inout InteractiveState) /* keeps the selection on the same item by identity */; static func lines(_ state: InteractiveState, width: Int, height: Int, now: Date) -> [Line] }`
  - `nonisolated enum HomeScreen { static func lines(_ state: InteractiveState, width: Int, height: Int, now: Date) -> [Line] }`, shared helpers in `ScreenParts` (box drawing, hint line, limit bar with level role, chat row, session row, scroll window)

- [ ] **Step 1: Write the tests.**
  - `HomeScreenTests.homeMatchesTheSpecMock`: with fixtures matching spec §5.1 (instances main, work; Codex; two live sessions and one Codex; four chats) at width 64, the plain text equals the spec's mock line for line (box `╭─ Workdeck · mac-mini ─…╮`, account lines `│ main    5h ████████░░░░ 62%  ↺ 1h 20m   week 41%  …│`, `Live` and `Recent chats` sections, the `›` marker on the selection, the hint line `↑↓ select · ⏎ open · tab account · / commands · type to filter`). Write the expected text in the test from the spec's mock with the box width at 64.
  - `homeColorsFollowLevels`: a 5h window at 86 % with thresholds `[80, 95]` draws its filled cells and percent with `.level(.warning)` and its empty cells `.emptyBar`; at 97 % `.level(.critical)`; under 80 % `.level(.normal)`; the waiting session's mark and status `.waiting`; `✦2` `.agents`; project names `.secondary`; ages and resets `.dim`; the `open` tag `.waiting`.
  - `accountsKeepTheirColor`: `main` is `.account(0)` and `work` `.account(1)` in the box, in Live and in chat rows; `main+work` draws `main` `.account(0)`, `+` `.dim`, `work` `.account(1)`; Codex is `.codex`.
  - `hintKeysAreBright`: in the hint line `↑↓`, `⏎`, `tab`, `/` are `.key` and their words `.dim`.
  - `staleAndMissingLimits`: an account whose snapshot is older than its 5-hour window draws its line `.dim` with ` · 3h ago`; no snapshot → `no data yet` dim; Codex rows only for its reported kinds.
  - `homeFitsTenRows`: at height 10 the frame has at most 9 lines, Live and Recent keep the selection visible and drop rows from the end.
  - `narrowDropsAgeThenProject`: at width 60 recent chat rows drop the age column; at width 50 the project too; no line exceeds `width - 1`.
  - `liveHiddenWithoutSessions`; `spinnerAdvances` (a working session's mark cycles `·✢✳✶✻✽` with `spinnerFrame`).
  - `InteractiveModelTests`: ↑/↓ move through Live then Recent rows and stop at the ends; typing `au` filters recent chats by title or project; Backspace removes; Esc clears the filter, then does nothing on Home; `/` with an empty filter opens the command menu, with a filter it is a character; Ctrl-C → `[.quit]` from any screen; ⏎ on a Live row pushes `.note` with `"<project> runs in <host> on this Mac and can't be attached from here."`; `replaceData` keeps the selected chat when it moved to another row; `enterWhileLaunchingIsIgnored` (`isLaunching` true → no effect).
- [ ] **Step 2: Implement** the data, state, model (Home and the screens' navigation skeleton; other screens' contents come in Tasks 4–6) and `HomeScreen`.
  - Box: width `min(width, 64)`, border `.accent`; account line `│ ` + name padded to 7 + ` 5h ` + 12-cell bar + ` ` + percent right-aligned to 3 + `%  ↺ ` + `LimitsText.shortResetText` padded to 7 + `  week ` + percent + `%`, padded to the box; a window not running shows its bar empty and `  –` without a reset; Codex's line is named `codex` and shows only the kinds its block reports (`CLILimitsBlock.kinds`).
  - Live rows reuse part 1's session row layout (mark, project 13, account 6, status, `✦N`), the mark animated while working.
  - Recent chats: the eight newest after the filter; columns marker (`› `/`  `), title (the rest of the width), project 12, account 10, age 4, tags (`open`, `split`, `no folder`), two spaces apart; titles and names through `CLIText.sanitized`.
  - Message line (`state.message`) under the hints, cleared by the next key.
- [ ] **Step 3: Run** `-only-testing:WorkdeckTests/InteractiveModelTests -only-testing:WorkdeckTests/HomeScreenTests`. Expected: PASS.
- [ ] **Step 4: Commit** `feat(cli): model the interactive view and draw Home`.

### Task 4: `/chats` and the chat actions

**Files:**
- Create: `CLIKit/Screens/ChatsScreen.swift`, `CLIKit/Screens/ActionsScreen.swift`
- Modify: `CLIKit/Interactive/InteractiveModel.swift`
- Test: `WorkdeckTests/CLI/ChatsScreenTests.swift`

**Interfaces:**
- Consumes: `ChatGroups.grouped(_:query:)`, `CLIChats.filtered(_:all:account:now:)`, `ChatDefaultAccounts`.
- Produces: `nonisolated enum ChatsScreen { static func rows(_ state: InteractiveState, now: Date) -> [ChatsRow] /* .header(ChatGroup, defaultAccount: String?), .chat(ChatSummary) */; static func lines(_ state: InteractiveState, width: Int, height: Int, now: Date) -> [Line] }`, `nonisolated enum ActionsScreen { static func items(for chat: ChatSummary, instances: [ClaudeInstance]) -> [ActionItem] /* continueWith, linkInto, unlinkFrom */; static func lines(...) -> [Line] }`

- [ ] **Step 1: Write the tests.**
  - `chatsMatchTheSpecMock`: the plain text matches spec §5.3's mock (header `Chats · all accounts · last 30 days`, `filter: auth▏` on the right when filtering, project headers with `default: work` right-aligned when the app has one, chats indented with the marker, the hint line `↑↓ select · ⏎ open · tab account · → actions · ⇧⇥ accounts · esc back`), with each project header starting with an `.accent` `▍`, accounts in their colors (`default: work` names `work` in `.account(1)`), `open` `.waiting`, `split` `.split`, ages `.dim`, the filter text `.accent`.
  - Shift-Tab cycles the account filter `nil → main → work → nil` and the header reads `main` / `all accounts`; Ctrl-A toggles `last 30 days` / `all time`; typing filters title and project title; Esc clears the filter, then goes back to Home.
  - ⏎ on a header with an existing folder → the new-chat flow for that folder (Default Account → `[.newChat(folder, "work")]`; none → picker); ⏎ on a header whose folder is gone → message `This project's folder no longer exists.`
  - → on a chat pushes `.actions`; items: `Continue with…` always, `Link into…` only when an instance can take a link (not the owner, not linked), `Unlink from…` only when linked; each opens the picker with the right choices; Esc back.
  - `chatsRowsWithWideTitlesAlign`: a CJK title and an emoji title keep the project column at the same display column as an ASCII title.
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Run** `-only-testing:WorkdeckTests/ChatsScreenTests -only-testing:WorkdeckTests/InteractiveModelTests`. Expected: PASS.
- [ ] **Step 4: Commit** `feat(cli): browse chats by project`.

### Task 5: Choosing the account, the open-chat warning and `/new`

**Files:**
- Create: `CLIKit/Screens/QuestionBox.swift`, `CLIKit/Screens/AccountPickerScreen.swift`, `CLIKit/Screens/DialogScreens.swift` (confirmation, note), `CLIKit/Screens/NewChatScreen.swift`
- Modify: `CLIKit/Interactive/InteractiveModel.swift`
- Test: `WorkdeckTests/CLI/ContinueFlowTests.swift`

**Interfaces:**
- Produces: `nonisolated enum ContinueFlow { static func defaultTarget(for chat: ChatSummary, data: InteractiveData) -> String /* Default Account if it is a known instance, else the owner */; static func start(_ chat: ChatSummary, target: String, state: inout InteractiveState) -> [InteractiveEffect] /* confirmation when a live session has the chat's ID, else the effect */ }`; picker and dialog `lines` functions.

- [ ] **Step 1: Write the tests.**
  - ⏎ on a chat with Default Account `work` → `[.continueChat(chat, "work")]`; without → the owner; with a Default Account naming a removed instance → the owner.
  - Tab → the question box of spec §5.4: `.accent` rounded border 52 columns wide (narrower terminals: the terminal width), the question `Continue "Fix due date colors" with which account?` wrapped inside, rows `❯ 1. main   5h 92% · wk 61%   owner` and `  2. work   5h 12% · wk  8%   links it in` (`linked` for an instance already linked), percents in level colors, names in account colors, the hint `1–2 or ↑↓ ⏎ choose · esc cancel` with keys `.key`; ⏎ on a row or its digit → the effect at once; Esc → back without effect; a digit with no choice does nothing.
  - A chat with a live session → the warning box of §5.4's no-tmux variant: `.waiting` border, `! "Migrate auth tokens" is open in Terminal on this Mac. Writing to it from two places corrupts it.` wrapped inside (the last sentence `.waiting`), `❯ 1. Continue anyway`, `  2. Cancel`; the host is `ClaudeSession.hostName`; 1 or ⏎ on it → the effect; 2, Esc or ⏎ on Cancel → nothing.
  - `QuestionBox` (`CLIKit/Screens/QuestionBox.swift`, used by every question here and in part 3): `static func lines(title: [Span], choices: [[Span]], selected: Int, hint: [Span], border: StyleRole, width: Int) -> [Line]` wraps the title by display width inside the border and numbers the choices; test the wrap and that every line has the same display width.
  - `/new` lists projects from `ChatGroups` whose folder exists, newest first, with a filter; ⏎ → Default Account or picker titled `Start a new chat in <project> with`; the effect carries `ChatGroups.folder(of:)`.
  - A chat with `projectExists == false` or no `cwd` → message `This chat's project folder no longer exists.` and no effect.
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Run** `-only-testing:WorkdeckTests/ContinueFlowTests -only-testing:WorkdeckTests/InteractiveModelTests`. Expected: PASS.
- [ ] **Step 4: Commit** `feat(cli): pick the account and warn about open chats`.

### Task 6: `/limits`, the command menu and help

**Files:**
- Create: `CLIKit/Screens/LimitsScreen.swift`, `CLIKit/Screens/CommandMenu.swift`, `CLIKit/Screens/HelpScreen.swift`
- Modify: `CLIKit/Interactive/InteractiveModel.swift`
- Test: `WorkdeckTests/CLI/CommandMenuTests.swift`, `WorkdeckTests/CLI/LimitsScreenTests.swift`

**Interfaces:**
- Produces: `nonisolated enum CommandMenu { static let commands: [(name: String, summary: String)] /* /chats Browse chats by project, /limits Plan limits of every account, /new Start a chat in a project, /help Keys and commands, /quit Leave Workdeck */; static func matches(_ typed: String) -> [(name: String, summary: String)] }`; `LimitsScreen.lines`, `HelpScreen.lines`.

- [ ] **Step 1: Write the tests.** `/li` lists `/limits` (and nothing that does not start with `/li`), matching spec §5.2's mock; ⏎ runs the selected command (`/quit` → `[.quit]`, `/chats` pushes `.chats`); Esc, or Backspace on an empty menu, closes it; an unknown typed command shows `No command "/xyz".`. `/limits` matches spec §5.7 (part 1's `CLILimits.lines` text with the header `Limits`, then the legend line `■ under 80%   ■ 80–95%   ■ 95% and over      esc back` built from the thresholds read in Settings, each `■` in its level color); account names in their colors, filled cells and percents in level colors, empty cells `.emptyBar`, resets and `updated …` `.dim`; scrolls with ↑↓ when taller than the terminal. Help lists the keys of spec §5.
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Run** `-only-testing:WorkdeckTests/CommandMenuTests -only-testing:WorkdeckTests/LimitsScreenTests`. Expected: PASS.
- [ ] **Step 4: Commit** `feat(cli): add the command menu, limits and help`.

### Task 7: Running `claude` here, links, and the loop

**Files:**
- Create: `CLIKit/Interactive/ClaudeLauncher.swift`, `CLIKit/Interactive/EffectRunner.swift`, `CLIKit/Interactive/InteractiveLoop.swift`, `CLIKit/Interactive/InteractiveDataSource.swift`
- Modify: `AgentCore/Instances/ShellCommand.swift` (shared login-shell arguments), `CLIKit/CLIEnvironment.swift` (`variables: [String: String]`, `macName: String`), `CLIKit/CLIRunner.swift` (`.interactive` on a terminal runs the loop)
- Test: `WorkdeckTests/CLI/EffectRunnerTests.swift`, `WorkdeckTests/ClaudeCode/Instances/ShellCommandTests.swift`

**Interfaces:**
- Produces:
  - `ShellCommand.loginShellArguments(running command: String) -> [String]` = `["/bin/zsh", "-c", "unset -m 'CLAUDE*'\nexec /bin/zsh -il -c " + quoted(command)]`; `script(running:)` builds its last lines from the same text, so Terminal and the CLI start `claude` alike.
  - `protocol ClaudeLaunching { func run(_ arguments: [String]) -> Int32 }`, `struct HereLauncher: ClaudeLaunching` (`posix_spawn` in the same process group, inheriting stdin/stdout/stderr and the environment; while waiting the parent sets `SIGINT` and `SIGQUIT` to `SIG_IGN`, then restores them; returns the child's exit status).
  - `@MainActor final class EffectRunner { init(environment: CLIEnvironment, terminal: TerminalDevice, launcher: ClaudeLaunching, linkStore: ChatLinkStore); func perform(_ effect: InteractiveEffect, state: inout InteractiveState, renderer: inout FrameRenderer) async }`
  - `@MainActor final class InteractiveLoop { init(environment: CLIEnvironment, terminal: TerminalDevice, launcher: ClaudeLaunching); func run() async -> Int32 }`
  - `@MainActor struct InteractiveDataSource { func load(_ environment: CLIEnvironment) async -> InteractiveData; func sessions(_:) -> [ClaudeSession]; func limits(_:) -> [CLILimitsBlock] }` (part 1's `CLISessions.live`, `CLILimits.blocks`, `ChatIndex.scan`, `ClaudeInstanceStore`, `ChatDefaultAccounts.all`, `LimitsThresholds.read`)

- [ ] **Step 1: Write the tests.** `EffectRunnerTests` with a fake terminal, a fake launcher recording arguments, a temporary home with instances and transcripts, `makeTestDefaults()`:
  - Continuing with the owner launches `loginShellArguments(running: ShellCommand.claude(owner, in: cwd, resuming: id))`, after `renderer.erase()`, `terminal.restore()`; afterwards `terminal.enterRawMode()`, `terminal.flushInput()` (`inputIsFlushedAfterClaudeReturns`), chats reloaded, `isLaunching` false.
  - Continuing with another account links first (the transcript in the target's `projects/` is the same file; `claudeChats.links` gains `"work/<id>"`), then launches with that instance's `CLAUDE_CONFIG_DIR`.
  - `linkConflictShowsTheWindowsMessage`: the target has its own transcript with that ID → message `work already has its own chat with this ID.`, nothing launched; other link failures → `Could not link the chat into work.`
  - `missingFolderShowsMessageAndLaunchesNothing`: the chat's `cwd` vanished since the list loaded → `This chat's project folder no longer exists.`
  - An unsafe session ID (`ShellCommand.claude` returns `nil`) → `This chat can't be continued from here.`
  - `.link` / `.unlink` change the links and reload without launching; `.newChat` launches `claude` in the folder with the instance.
  - `ShellCommandTests`: `loginShellArguments` quotes a command with `'` inside; `script(running:)` still ends with the same `exec /bin/zsh -il -c …` line.
- [ ] **Step 2: Implement.**
  - `InteractiveLoop.run()`: `TerminalRestore.install()`, raw mode, hide the cursor; a `DispatchSourceRead` on stdin and a `DispatchSourceSignal` for `SIGWINCH` on the main queue; a 50 ms timer that flushes a pending Escape; a 120 ms tick while a session is working (spinner), else 1 s; sessions reloaded every 2 s, limits every 10 s, chats every 30 s and after `claude` returns; redraws only when the lines change. Quit erases the frame, shows the cursor, restores the terminal and returns 0. The function suspends on a continuation resumed at quit.
  - `CLIRunner`: `.interactive` with `isTerminal` → `await InteractiveLoop(environment:terminal: SystemTerminal(), launcher: HereLauncher()).run()`; without a terminal unchanged (help, exit 2). `main.swift` needs no change beyond what the runner returns.
- [ ] **Step 3: Run** `-only-testing:WorkdeckTests/EffectRunnerTests -only-testing:WorkdeckTests/ShellCommandTests`. Expected: PASS.
- [ ] **Step 4: Try it in a pseudo-terminal.** `make build`, then drive `build/Build/Products/Release/Workdeck.app/Contents/Helpers/workdeck` with `/usr/bin/expect` (it gives the command a real pty): wait for `Recent chats`, send ↓, `/li`, ⏎, Esc, Ctrl-C; expect the limits screen to appear and the process to exit 0; afterwards `stty -a` in the same pty shows `icanon` and `echo`. Report the captured screens (strip escape codes) and the exit status.
- [ ] **Step 5: Commit** `feat(cli): open the interactive view and continue chats here`.

### Task 8: `workdeck resume` and `workdeck new`

**Files:**
- Create: `CLIKit/CLIResume.swift`
- Modify: `CLIKit/CLICommand.swift`, `CLIKit/CLIHelp.swift`, `CLIKit/CLIRunner.swift`
- Test: `WorkdeckTests/CLI/CLIResumeTests.swift`, `WorkdeckTests/CLI/CLICommandTests.swift`

**Interfaces:**
- Produces: `CLICommand.resume(id: String, account: String?, force: Bool)`, `.new(folder: String, account: String?)` (`--here` accepted and ignored until part 3); `enum CLIResume { static func resume(id:account:force:environment:launcher:) async -> CLIResult; static func new(folder:account:environment:launcher:) async -> CLIResult }`.

- [ ] **Step 1: Write the tests.**
  - Parsing: `resume ID`, `resume ID --as work --here --force`, `new ~/p --as work`; `resume` without an ID → `resume needs a chat ID.` (exit 2); `new` without a folder → `new needs a folder.`.
  - `resume` with an unknown ID → `No chat with ID "x".` (1); `--as nope` → the unknown-account message from part 1 (1); a chat open in a live session without `--force` → `"<title>" is open in Terminal on this Mac. Writing to it from two places corrupts it. Use --force to continue anyway.` on stderr (1) — the title only when stderr is a terminal, else the ID; with `--force` it launches; the account defaults like the view (`ContinueFlow.defaultTarget`); linking errors print the window's messages (1); the exit code is `claude`'s.
  - `new` with a missing folder → `No folder at "<path>".` (1); the account defaults to the Default Account of the project whose newest chat's `cwd` is that folder, else `main`.
  - `CLIHelp.text` gains, after `workdeck limits`: `  workdeck resume ID [--as NAME] [--here] [--force]`, `  workdeck new FOLDER [--as NAME] [--here]`, then an empty line and `  --here   run in this terminal instead of tmux` (spec §5.9).
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Run** `-only-testing:WorkdeckTests/CLIResumeTests -only-testing:WorkdeckTests/CLICommandTests`, then the full suite (checkpoint 2 of 3). Expected: PASS, `** TEST SUCCEEDED **`.
- [ ] **Step 4: Commit** `feat(cli): resume and start chats from the command line`.

### Task 9: Docs, changelog and a check over SSH

**Files:**
- Modify: `docs/cli.md`, `README.md` (the Features line), `CHANGELOG.md` (the existing Unreleased → New line), `CLAUDE.md` (the `WorkdeckCLI/` entry: `CLIKit/Terminal/`, `CLIKit/Interactive/`, `CLIKit/Screens/`, `ClaudeLauncher`, the new commands; the `AgentCore/` entry: `ChatGroups`, `ChatDefaultAccounts`, `hostName`, `LimitsLevel`, `LimitsThresholds`), `docs/testing.md` (Command Line Checklist rows C9 onward)

- [ ] **Step 1: Docs.** `docs/cli.md`: the interactive view (each screen with a short text sample, the keys, continuing in this terminal and what happens on SSH disconnect until tmux arrives), `resume`/`new`; "coming later" keeps tmux, `/lid`, attach. README Features line: `` `workdeck` in a terminal shows your chats, sessions and limits and continues a chat on any account, also over SSH.`` (the landing page stays without it, see `TODO.md`). CHANGELOG: replace the existing New line with `The workdeck command shows your Claude Code chats, live sessions and plan limits in a terminal, also over SSH, and continues a chat on any account. The installer links it into ~/.local/bin; Settings → General installs it for other setups.`
- [ ] **Step 2: Checklist rows** in `docs/testing.md`, then run them locally in a pseudo-terminal with `/usr/bin/expect` (the user turned Remote Login off and asked for local checks; `kill -HUP` stands in for a dropped SSH connection) and record the results there: C9 Ctrl-C and `/quit` leave a clean prompt; C10 `kill -TERM` and `kill -HUP` while the view is open leave the pty usable (`stty -a` shows `icanon echo`); C11 a smaller window size (`stty rows 12 cols 50` before starting) draws without wrapping; C12 continue a chat with another account, and Home comes back when `claude` exits; C13 `/new` in a project; C14 `workdeck resume <id> --as <name>` and the open-chat refusal. For C12–C14 never touch real chats or start the real `claude`: run with `HOME` set to a temporary folder holding fixture transcripts for `main` and for an extra instance named like one in the app's settings, and a `.zshrc` that puts a stub `claude` first on `PATH` (it prints its arguments and `CLAUDE_CONFIG_DIR` and exits 0). Linking writes the app's real `claudeChats.links`: note its value before (`defaults read com.appcreators.workdeck claudeChats.links`) and write it back afterwards. Over real SSH it is checked again on the Mac mini with the finished build.
- [ ] **Step 3: Run** `python3 -I scripts/release/test_install.py`. Expected: OK.
- [ ] **Step 4: Commit** `docs(cli): document the interactive view`.
