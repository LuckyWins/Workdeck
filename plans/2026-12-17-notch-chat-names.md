# The Notch Names Each Chat Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The expanded notch groups its sessions under project lines and names each chat by its title; session alerts
carry the title and open that very chat.

**Architecture:** Two readers fetch titles off the main actor (Claude Code: `TranscriptPeek.title` on the session's
transcript; Codex: `~/.codex/session_index.jsonl`). A `SessionTitles` cache in each sessions controller holds them in
memory and hands them to the notch through `AgentNotchPart.sessionTitles`; `SessionsPresentation` puts them on the rows
and groups the rows by project. Session alerts get the session's ID from the policy and the title from the cache.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing; Workdeck's notch (`Workdeck/Features/Notch/`), sessions
(`Workdeck/Features/ClaudeCode/Sessions/`, `Workdeck/Features/Codex/Sessions/`), `AgentCore/Chats/TranscriptPeek`.

**Spec:** `specs/2026-12-17-notch-chat-names-design.md` (artboard 0J, variant C).

## Global Constraints

- Titles are display-only: in memory only, never in `UserDefaults` (fired-alert keys included), logs (`SessionAlertPolicy`'s notes, `SessionChangeLog` lines), `description`, `customMirror`, Copy Diagnostics, the feedback attachment, `recap.json` or a process argument.
- Codex: only `id` and `thread_name` of `~/.codex/session_index.jsonl` are used; nothing else in `~/.codex` is read for this, never `auth.json`.
- A chat with no title shows `new chat` in the dim color (`Terminal.dim`).
- Project lines use the notch's `TerminalHeader` style: `— <project> ——— <count> —`, the count of the shown chats in that project.
- Order: the three shown sessions as today (`SessionsPresentation.maxSessions`, `ClaudeSessionStore.displayOrder`); a group takes its first chat's place, the chats inside keep the order.
- A title is read when a session is first listed and again after its events arrive, at most once every 5 seconds per session (`SessionTitles.minimumInterval = 5`).
- An alert whose session has no title cached waits for that read at most 0.5 s (`SessionTitles.alertWait = .milliseconds(500)`).
- Alert texts: one alert — headline unchanged (`orbit-app finished`, `api-server needs you`); the line under it `<title> · 13m` (finished) or `<title> · <account>` / `<title>` (needs you; the account only when rows show accounts); without a title, today's line. Several alerts — header unchanged, each line `<project>  <title>`, without a title today's line.
- English only in code, comments, docs, commits; Conventional Commits, no `Co-Authored-By` or AI mentions.
- A change to how the notch looks ends with `make screenshots` and the updated images in the same commit (`CLAUDE.md`).
- Tests: `xcodebuild -skipPackagePluginValidation -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/<Suite> 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`; a test window is an `OffscreenWindow`; test defaults come from `makeTestDefaults()`.

## Review Focus

- A chat renamed with `/rename` after its `ai-title`: the newer title shows after the chat's next events (Task 1, Task 2).
- A transcript of tens of megabytes, or one with no title line: the read stays bounded and returns `nil` without stalling the notch (Task 1).
- A title carrying a newline, a tab or other control characters: one line, those characters gone; a title of spaces only counts as none (Task 1).
- Two chats in one project among the three shown, and a waiting chat in a second project: the waiting chat's group comes first, each group lists its own chats (Task 3).
- No title in a log line: the policy's notes and `SessionChangeLog` keep the project only, also once alerts carry titles (Task 4).

---

### Task 1: Title readers

**Files:**
- Create: `Workdeck/Features/ClaudeCode/Sessions/SessionTitleReading.swift`
- Test: `WorkdeckTests/ClaudeCode/Sessions/SessionTitleReadingTests.swift`

**Interfaces:**
- Consumes: `TranscriptLocator.claudeTranscript(sessionID:projectsDirectory:) -> URL?` (`AgentCore/Sessions/TranscriptLocator`), `TranscriptPeek.title(_:) -> String?` (`AgentCore/Chats/TranscriptPeek`).
- Produces:
  - `nonisolated enum SessionTitleText { static func clean(_ title: String?) -> String? }`: control characters (Unicode general category Cc, newlines and tabs included) become spaces, runs of spaces collapse, the ends are trimmed, an empty result is `nil`.
  - `nonisolated enum ClaudeSessionTitle { static func read(sessionID: String, projectsDirectory: URL) -> String? }`: finds the transcript with `TranscriptLocator`, returns `SessionTitleText.clean(TranscriptPeek.title(url))`.
  - `nonisolated final class CodexThreadNames: Sendable { init(indexFile: URL, readFile: @escaping @Sendable (URL) -> Data? = { try? Data(contentsOf: $0) }); static let standardIndex: (URL) -> URL /* home → ~/.codex/session_index.jsonl */; func name(of sessionID: String) -> String? }`: reads the whole file again only when its modification date changed (state in a `Mutex` from `Synchronization`); each line decoded with `JSONSerialization`, only `id` and `thread_name` taken; for one `id` the last line wins; malformed lines skipped; the name passes through `SessionTitleText.clean`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func cleanMakesOneLineAndDropsEmptyTitles() {
    #expect(SessionTitleText.clean("Fix the\nnotch\tflash") == "Fix the notch flash")
    #expect(SessionTitleText.clean("  \u{7}  ") == nil)
    #expect(SessionTitleText.clean(nil) == nil)
}
@Test func claudeTitleIsTheNewestTitleLine() throws  // projects/<dir>/<id>.jsonl with an ai-title line, then a custom-title line → the custom title
@Test func claudeTitleIsNilWithoutTranscriptOrTitle() throws  // missing file → nil; a transcript of user lines only → nil
@Test func claudeTitleReadStaysBoundedOnAHugeTranscript() throws  // 20 MB of non-title lines then a title line at the end → the title; a counting `decode` sees only title-typed lines (as TranscriptPeekTests do)
@Test func codexNameIsTheLastLineForItsID() throws  // lines: {id:a, thread_name:"One"}, {id:b,…}, garbage, {id:a, thread_name:"Two"} → name(of:"a") == "Two"; name(of:"c") == nil
@Test func codexIndexIsReadAgainOnlyWhenItChanges() throws  // counting readFile: two lookups, unchanged modification date → 1 read; touch the file with a later date → 2 reads
@Test func codexMissingIndexGivesNoName()
```

- [ ] **Step 2: Run them to verify they fail**

Run: the suite `SessionTitleReadingTests`. Expected: build fails, `SessionTitleText` not found.

- [ ] **Step 3: Implement the three types in `SessionTitleReading.swift`** as the Interfaces block says.

- [ ] **Step 4: Run them to verify they pass**

Run: `SessionTitleReadingTests` and `TranscriptPeekTests`. Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add Workdeck/Features/ClaudeCode/Sessions/SessionTitleReading.swift WorkdeckTests/ClaudeCode/Sessions/SessionTitleReadingTests.swift
git commit -m "feat(sessions): read chat titles for the notch"
```

### Task 2: The title cache and its way to the rows

**Files:**
- Create: `Workdeck/Features/ClaudeCode/Sessions/SessionTitles.swift`
- Modify: `Workdeck/Features/ClaudeCode/Sessions/ClaudeSessionsController.swift` (own a `SessionTitles`, update it in `sessionsChanged()`), `Workdeck/Features/Codex/Sessions/CodexSessionsController.swift` (the same, Codex reader), `Workdeck/Features/Notch/AgentSource.swift` (`AgentNotchPart.sessionTitles`), `Workdeck/Features/ClaudeCode/ClaudeCodeController.swift` and `Workdeck/Features/Codex/CodexController.swift` (`notchPart` fills it), `Workdeck/Features/Notch/NotchComposer.swift` (merges and passes it), `Workdeck/Features/ClaudeCode/Sessions/SessionsPresentation.swift` (`SessionRow.title`, `viewState(…titles:)`)
- Test: `WorkdeckTests/ClaudeCode/Sessions/SessionTitlesTests.swift`, `WorkdeckTests/ClaudeCode/Sessions/SessionsPresentationTests.swift`, `WorkdeckTests/Notch/NotchComposerTests.swift`

**Interfaces:**
- Consumes: Task 1's `ClaudeSessionTitle.read`, `CodexThreadNames`.
- Produces:
  - `@MainActor final class SessionTitles { static let minimumInterval: TimeInterval = 5; static let alertWait: Duration = .milliseconds(500); init(clock: @escaping () -> Date = Date.init, read: @escaping @Sendable (ClaudeSession) -> String?); var onChange: (() -> Void)?; private(set) var titles: [String: String]; func update(_ sessions: [ClaudeSession]); func title(waitingFor session: ClaudeSession, upTo limit: Duration = alertWait) async -> String? }`.
    - `update` drops the titles of sessions not given; starts a read (in a detached task, one at a time per session) for a session never read, or whose `lastEventAt` is after its last read and whose last read is at least `minimumInterval` ago; a read's result replaces the title (`nil` removes it) and calls `onChange` when it changed.
    - `title(waitingFor:)` returns the cached title, else waits for the read in flight (or starts one) up to `limit`, then returns what is cached.
  - `ClaudeSessionsController.titles: SessionTitles` (read: `ClaudeSessionTitle.read(sessionID:projectsDirectory:)` with the projects folder mapped as `TranscriptInterruptReader.standard` maps an instance name: `nil` → `ClaudeInstance.main(home:)`, a name → `.extra(named:home:)`); `CodexSessionsController.titles: SessionTitles` (read: `CodexThreadNames(indexFile: CodexThreadNames.standardIndex(home)).name(of: session.id)`). Each calls `titles.update(listedSessions)` in `sessionsChanged()` and its `onChange` redraws as a session change does.
  - `AgentNotchPart.sessionTitles: [String: String] = [:]` (by session ID); `NotchComposer` merges the shown parts' dictionaries and passes them to `SessionsPresentation.viewState(sessions:now:showsAccounts:titles:)`.
  - `SessionRow.title: String?`; `viewState(sessions:now:showsAccounts:titles: [String: String] = [:])` sets it from `titles[session.id]`.

- [ ] **Step 1: Write the failing tests**

```swift
// SessionTitlesTests (fake clock, a read closure that counts calls and returns from a dictionary)
@Test func aNewSessionIsReadOnce()                 // update([s]) twice without new events → 1 read; titles["s"] == "One"
@Test func newEventsReadAgainAfterTheInterval()    // lastEventAt moves 2 s later → no read; at 5 s → a second read; the new title replaces the old, onChange fires once
@Test func aMissIsRetriedWithTheNextEvents()       // first read nil → no title; events 5 s later → read again → title
@Test func aSessionThatLeavesDropsItsTitle()       // update([]) → titles empty
@Test func anAlertWaitsForTheReadAtMostHalfASecond() async // read blocks 2 s → title(waitingFor:) returns nil after ≈0.5 s; read returns at once → the title
// SessionsPresentationTests
@Test func rowsCarryTheirTitles()                  // viewState(…titles: ["a": "Fix flash"]) → row a's title "Fix flash", row b's nil
// NotchComposerTests
@Test func theComposerPassesEveryAgentsTitles()    // a Claude part and a Codex part each with sessionTitles → the merged rows carry both
```

- [ ] **Step 2: Run them to verify they fail**

Run: `SessionTitlesTests`, `SessionsPresentationTests`, `NotchComposerTests`. Expected: build fails, `SessionTitles` not found.

- [ ] **Step 3: Implement `SessionTitles`, the row field, the part field, the composer pass-through and the controllers' wiring** as the Interfaces block says.

- [ ] **Step 4: Run them to verify they pass**

Run: the three suites plus `CodexControllerTests` and `ClaudeSessionsControllerTests` if present (`grep -l` under `WorkdeckTests/`). Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git commit -am "feat(sessions): keep listed chats' titles for the notch"
```
(add `SessionTitles.swift` and `SessionTitlesTests.swift` first)

### Task 3: Groups by project in the expanded notch

**Files:**
- Modify: `Workdeck/Features/ClaudeCode/Sessions/SessionsPresentation.swift` (`SessionGroup`, `SessionsViewState.groups`), `Workdeck/Features/Notch/SessionsNotchViews.swift` (`SessionsList` draws groups, the title, `new chat`, the help text), `Workdeck/Features/Notch/LimitsNotchViews.swift:446` (the single `sessions` header goes; the list draws its own project lines), `Workdeck/Features/ClaudeCode/Sessions/SessionsText.swift` (`static let newChat = "new chat"`)
- Test: `WorkdeckTests/ClaudeCode/Sessions/SessionsPresentationTests.swift`, `WorkdeckTests/Notch/SessionsNotchViewsTests.swift`

**Interfaces:**
- Consumes: Task 2's `SessionRow.title`.
- Produces: `nonisolated struct SessionGroup: Equatable, Sendable, Identifiable { var id: String /* project name */; var rows: [SessionRow] }`; `SessionsViewState.groups: [SessionGroup]` (computed from `rows`: a group per `projectName` in order of first appearance, rows in their order).

- [ ] **Step 1: Write the failing tests**

```swift
@Test func groupsFollowTheirFirstChat() {
    // sessions in display order: api-server (waiting), orbit-app (working), orbit-app (idle)
    let state = SessionsPresentation.viewState(sessions: [api, orbitWorking, orbitIdle], now: now)
    #expect(state.groups.map(\.id) == ["api-server", "orbit-app"])
    #expect(state.groups[1].rows.map(\.id) == [orbitWorking.id, orbitIdle.id])
}
@Test func onlyTheShownChatsAreGrouped()   // 5 sessions → 3 rows in groups, hiddenSessionCount == 2
@Test func twoProjectsWithOneNameShareAGroup()
// SessionsNotchViewsTests (render as the suite renders today)
@Test func aGroupHasItsProjectLineAndItsChatsByTitle()   // the list shows "orbit-app", "2", "Fix flash"; no "sessions" header
@Test func aChatWithoutATitleSaysNewChat()               // "new chat" in Terminal.dim
@Test func aRowsHelpNamesItsTitle()                       // .help "Open Fix flash"; without a title "Open orbit-app"
```

- [ ] **Step 2: Run them to verify they fail** — `SessionsPresentationTests`, `SessionsNotchViewsTests`; expected: build fails, `groups` not found.

- [ ] **Step 3: Implement** the groups and the views: each group draws `TerminalHeader(title: group.id, trailing: "\(group.rows.count)")`, then its rows as today with `row.title ?? SessionsText.newChat` in the project's place (`new chat` in `Terminal.dim`, not semibold), `+N more` once after the last group; the step ticker, subagents, turn line, flash glow (still keyed by `row.projectName`), hover and click unchanged.

- [ ] **Step 4: Run them to verify they pass** — the same suites plus `NotchComposerTests` and `AgentIdentityTests`.

- [ ] **Step 5: Commit** — `feat(notch): group sessions by project and name each chat`

### Task 4: Alerts with the chat's title

**Files:**
- Modify: `Workdeck/Features/ClaudeCode/Limits/LimitsAlertPolicy.swift` (`LimitsAlert` session cases), `Workdeck/Features/ClaudeCode/Sessions/SessionAlertPolicy.swift` (sets `sessionID`), `Workdeck/Features/ClaudeCode/Limits/LimitsText+App.swift` (`alertDetail`, `batchLine`), `Workdeck/Features/Notch/LimitsNotchViews.swift` (the detail line, the click), `Workdeck/Features/Notch/AgentSource.swift` (`activateProject(named:sessionID:)`), `Workdeck/Features/Notch/NotchComposer.swift`, `Workdeck/Features/Notch/NotchPresenter.swift`, `Workdeck/Features/ClaudeCode/Sessions/ClaudeSessionsController.swift` and `Workdeck/Features/Codex/Sessions/CodexSessionsController.swift` (add title and account before `onAlerts`), the controllers' `activateProject`, every `case … .sessionFinished` / `.sessionNeedsYou` pattern (18 today: `grep -rn "sessionFinished\|sessionNeedsYou" Workdeck`)
- Test: `WorkdeckTests/ClaudeCode/Limits/LimitsTextTests.swift`, `WorkdeckTests/ClaudeCode/Sessions/SessionAlertPolicyTests.swift`, `WorkdeckTests/Notch/NotchComposerTests.swift`

**Interfaces:**
- Consumes: Task 2's `SessionTitles.title(waitingFor:)` and `titles`.
- Produces:
  - `case sessionFinished(project: String, worked: TimeInterval, agent: AgentKind = .claudeCode, sessionID: String? = nil, title: String? = nil)` and `case sessionNeedsYou(project: String, agent: AgentKind = .claudeCode, sessionID: String? = nil, title: String? = nil, account: String? = nil)`.
  - `SessionAlertPolicy.evaluate` sets `sessionID` (an ID, never a title: the spec's "policy stays project only" is about titles; the alert needs the ID to open that chat). Its notes stay as today.
  - The controllers, before `onAlerts`: for each session alert, `title` from `titles.titles[id]`, else `await titles.title(waitingFor:)` (all alerts of one change wait together, at most `SessionTitles.alertWait`); `account` for needs-you = the session's `instance` when `showsAccounts`. Alerts with every title cached go out at once, as today.
  - `LimitsText.alertDetail(_ alert: LimitsAlert, now: Date) -> (title: String?, rest: String)?`: finished `(title, duration)` or `(nil, "worked <duration>")`; needs you `(title, account ?? "")` or `(nil, "permission prompt")`; other alerts keep `alertSubtitle` (return `nil`). The view draws `title` (cut at the end) then ` · rest` when `rest` is not empty (never cut).
  - `LimitsText.batchLine`: with a title `"<project>  <title>"`; without, today's.
  - `AgentSource.activateProject(named: String, sessionID: String?)` replaces `activateProject(named:)`: the session with that ID while listed, else the project's first session as today. The notch's alert click passes the alert's `sessionID`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func aFinishedAlertsDetailIsItsTitleAndTime()   // alertDetail(.sessionFinished(project: "orbit-app", worked: 780, sessionID: "s", title: "Fix flash"), now:) == ("Fix flash", "13m"); without title == (nil, "worked 13m")
@Test func aNeedsYouAlertsDetailNamesTheAccountWhenShown() // ("Add last_seen", "personal"); account nil → ("Add last_seen", ""); no title → (nil, "permission prompt")
@Test func theHeadlineStaysTheProjects()             // alertTitle(...) == "orbit-app finished" with a title too
@Test func aBatchLineNamesTheChat()                   // "orbit-app  Fix flash"; without title "orbit-app  worked 13m"
@Test func thePolicyGivesTheSessionsID()              // SessionAlertPolicyTests: a finish → .sessionFinished(…, sessionID: "s") ; notes unchanged and carry no title
@Test func anAlertOpensItsOwnChat()                   // NotchComposerTests (fake sources): clicking an alert with sessionID "b" in a project with sessions a and b activates b; with an unknown ID, the project's first
@Test func noTitleInTheNotes()                        // a session whose title is cached: outcome.notes and SessionChangeLog.lines contain no title text
```

- [ ] **Step 2: Run them to verify they fail** — `LimitsTextTests`, `SessionAlertPolicyTests`, `NotchComposerTests`; expected: build fails on the new arguments.

- [ ] **Step 3: Implement** as the Interfaces block says; update every pattern on the two cases.

- [ ] **Step 4: Run them to verify they pass** — those suites plus `UpdateAlertTests`, `AlertAccountTests`, `CodexControllerTests`, `ClaudeCodeDemoScriptTests`, `RecapControllerTests`.

- [ ] **Step 5: Commit** — `feat(notch): name the chat in session alerts and open it`

### Task 5: Demo, screenshots and docs

**Files:**
- Modify: `Workdeck/Features/ClaudeCode/Demo/ClaudeCodeDemoScript.swift` (titles for its chats, a second chat in one project; its alerts carry titles), whatever the demo uses to show titles in the notch (the demo builds the notch from its script: give its part `sessionTitles`), `docs/media/screenshots/*` (regenerated), `docs/claude-code.md`, `docs/codex.md`, `docs/install.md` (privacy: Codex's `session_index.jsonl` read for thread names, display only), `docs/testing.md` (a manual check), `CHANGELOG.md` (Unreleased → Improved: `The notch names each chat and groups chats by project; session alerts say which chat finished or needs you.`), `CLAUDE.md` (the notch's titles: readers, `SessionTitles`, `AgentNotchPart.sessionTitles`, the privacy line), `README.md` and `site/index.html` (the notch tab's line, the same words in both, if they change)
- Test: `WorkdeckTests/ClaudeCode/Demo/ClaudeCodeDemoScriptTests.swift`

- [ ] **Step 1: Write the failing test** — `@Test func theDemoNamesItsChats()`: the demo's notch part at a time with three sessions has `sessionTitles` for its Claude chats, two of them in one project, and none for its Codex chat.
- [ ] **Step 2: Run it to verify it fails** — `ClaudeCodeDemoScriptTests`.
- [ ] **Step 3: Implement** the demo's titles.
- [ ] **Step 4: Run it to verify it passes**; then `make screenshots`; look at `notch-expanded.png`, `notch-alert.png` and a frame of `alert-session-animated.png`: the groups and titles show, and the alert scene's pointer click still lands on the alert (`AlertSessionAnimation.alertMiddle`); fix the scene if not.
- [ ] **Step 5: Docs** as listed; `docs/testing.md` gains a row: rename a chat with `/rename` and open the notch: its group, its new title after the agent's next step; an alert names the chat and its click opens it.
- [ ] **Step 6: Commit** — `docs(notch): show chat names in the notch's images and docs` (images, demo, docs together)
