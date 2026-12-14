# Settings, Accounts and Updates From the Command Line Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `/settings` in the interactive `workdeck` changes the settings, connections and accounts of spec §3 through the running app, `/chats` sets a project's Default Account, and `/update` / `workdeck update` install the newest Workdeck the way `install.sh` does.

**Architecture:** The app link grows from four word requests to JSON requests with fields (`AppLinkCall`), answered by `AppLinkHandler` through a `SettingsControlling` protocol whose app implementation (`AppSettingsLink`) calls the controllers behind the Settings window; the three review planners gain a non-UI path (`planReview` / `applyReview`) and a digest ties a confirmation to the diff shown. The CLI adds screens and effects to its state machine, and runs the bundled `install.sh` for updates.

**Tech Stack:** Swift 6, SwiftUI (no new views in the app), Foundation, CryptoKit (SHA-256), ServiceManagement (`SMAppService`), bash (`install.sh`), Python `unittest` (`test_install.py`), Swift Testing.

**Spec:** `specs/2026-12-14-cli-settings-design.md` (binding), on top of `specs/2026-12-09-cli-design.md` (its §5 screen rules, §7.3 app link, §5.5 tmux).

**Branch:** `feature/cli`; push only when asked.

**Probe P1 passed (2026-12-14):** a `/login` in Workdeck's tmux over `ssh localhost` saved the login to the Keychain (`Claude Code-credentials-<hash>` created, no `.credentials.json`), so Task 7 signs in over SSH through tmux as the spec says.

## Global Constraints

- **Every change goes through the running app**; the CLI never writes the app's settings, `settings.json`, `hooks.json`, `~/.zshrc` or account folders itself (spec §4 A).
- **Request:** one JSON object on one line, `{"request":"<name>", …fields}`, at most 1 KB (`AppLink.maxRequestBytes = 1024`); field names `request`, `setting`, `value`, `kind`, `action`, `digest`, `name`, `project`, `account`. The four existing requests are sent as JSON with no fields; the app reads only JSON.
- **Request names:** `lid-status`, `lid-on`, `lid-off`, `start-tmux`, `settings`, `set`, `review`, `apply`, `account-add`, `account-remove`, `default-account`. `setting`: `launch-at-login`, `battery-floor`, `fetch-usage`, `tmux-chats`. `kind`: `status-line`, `claude-hooks`, `codex-hooks`. `action`: `connect`, `disconnect`.
- **Answer:** one JSON line; the CLI's cap is 1 MB (`AppLinkClient.maxAnswerBytes = 1024 * 1024`); the app writes the whole answer, waiting on `POLLOUT` until it is out or 5 s pass (then closes). The 2 s timeout stays on reading the request; working out the answer is not cut off by the server (Closed-Lid's settle wait is 10 s), the client's per-request timeouts bound it. Client timeouts: `settings`, `set`, `review`, `apply` 10 s; `account-add`, `account-remove` 15 s; `default-account` 30 s (a first scan of every chat).
- **Digest:** lowercase hex SHA-256 over each planned change's account, path (`url.path`), original bytes (empty when the file does not exist) and `after`, in the review's order.
- **No deputy (spec §6.3, Ruling R7):** for app-link requests only, a symbolic link in the home folder, at any part of a path, is followed only when its target is inside the home folder and outside `~/Desktop`, `~/Documents`, `~/Downloads`, `~/Pictures`, `~/Movies`, `~/Music` and all of `~/Library`; checked before anything is read. Texts: `~/.claude-<name> is a link; add this account in Settings on this Mac.`, `<path> links into <folder>, which macOS protects. Change it in Settings on this Mac.` (a protected folder) and `<path> links outside your home folder. Change it in Settings on this Mac.` (outside home, a loop, or more than 32 links) (`<path>` and `<folder>` with `~`). The window keeps following links as today.
- **Masking stays in the app:** the CLI only ever receives `SettingsChange.blocks` (masked); `before`/`after` and the original bytes never leave the app.
- **Texts (spec §5, verbatim):** menu rows `/settings    Workdeck settings and accounts` (between `/lid` and `/new`) and `/update    Install the newest Workdeck`; `Asking Workdeck…`; `Starting Workdeck on this Mac…`; helper `✓ approved`, `needs approval`, `installed on first use`, or the app's unavailable text, and under `needs approval` `Approve Workdeck's helper in System Settings › General › Login Items on this Mac.`; `not signed in`; Codex `not found`; `Needs tmux: brew install tmux`; Launch at login refusals `Approve Workdeck in System Settings › General › Login Items on this Mac.`, `macOS didn't allow it: <the error's description>.`, `macOS didn't turn it on.` and `macOS didn't turn it off.`; review screen titles `Connect the status line`, `Disconnect the status line`, `Connect session hooks`, `Disconnect session hooks`, `Connect Codex session hooks`, `Disconnect Codex session hooks`, and the box titles are the same with `?`, choices `SettingsReviewText.confirmTitle` and `Cancel`; the older-app line `This Workdeck is older than the workdeck command. Restart Workdeck, then try again.`; SSH refusal `Signing in over SSH needs tmux on this Mac: brew install tmux` / `A login made in an SSH session can't be saved to the Keychain.`; update texts `Workdeck X is available · /update`, `Update Workdeck A → B?`, `Workdeck on this Mac restarts. Chats in Workdeck's tmux keep running, and Closed-Lid Mode stays as it is.`, `1. Update` / `2. Cancel`, `Workdeck A is up to date.`, `Couldn't check for updates: <reason>.`, `Updating Workdeck A → B…`, `This workdeck belongs to <path>. Update the copy in /Applications, or build this one again.`, help line `  workdeck update                   Install the newest Workdeck`. Hints: `↑↓ move · ⏎ change · esc back`; review `↑↓ scroll · ⏎ connect · esc cancel` (`disconnect` for Disconnect). Every window text the spec reuses comes from the window's own constant, never a copy.
- **Printing:** every string from an answer (names, emails, notes, errors, diff lines) has control characters removed before it is drawn (`CLIText`'s existing sanitizer).
- Swift 6, `MainActor` default isolation; new shared types in `AgentCore/` are `nonisolated` and `Codable, Equatable, Sendable`; CLIKit is compiled into the app too, so no CLIKit type may reuse an app type's name (`SettingsView` exists in the app).
- System services behind protocols: `SMAppService.mainApp` behind a `LoginItemControlling` protocol; the update script behind `UpdateScriptRunning`; tests never start the real app socket, tmux, Terminal, `claude` or `install.sh` against the real feed.
- English; Conventional Commits (scopes `cli`, `app`, `settings`, `instances`, `chats`, `limits`, `sessions`, `build`); no `Co-Authored-By` or AI mentions; stage only the task's files; `CHANGELOG.md` line in Task 10.
- Test cadence: targeted suites per task; the full suite at the end of Task 4, Task 8 and in the final review.

## Review Focus

1. A `settings.json` large enough that its diff is over 16 KB → the CLI gets the whole review (the socket buffers 8 KB each way). Pinned in Task 1 (`aLargeAnswerArrivesWhole`, a 300 KB answer to a reader that reads in 1 KB steps) and Task 6 (`aLargeReviewDecodes`).
2. The Settings window shows its own review while the CLI connects → the window's review stays open and, on its confirm, reports the file changed since. Pinned in Task 2 (`planReviewLeavesTheWindowsReviewAlone`).
3. An account name with capitals, spaces, `/`, `..` or non-ASCII typed in the CLI → the window's message under the line and nothing sent; the same name sent straight to the socket → the check's message and no folder, no alias. Pinned in Task 7 (`theNameBoxShowsTheWindowsMessages`) and Task 4 (`accountAddRefusesABadNameWithoutTouchingDisk`).
4. Signing in over SSH: tmux installed → runs in Workdeck's tmux; tmux missing → the two-line refusal and no `claude`. Pinned in Task 7 (`signingInOverSSHRunsInTmux`, `signingInOverSSHWithoutTmuxIsRefused`).
5. An installed build newer than the feed's (a `make install` build) → `Workdeck A is up to date.`, nothing installed. Pinned in Task 9 (`aNewerInstalledBuildIsUpToDate`).

---

### Task 1: The app link speaks JSON and writes whole answers

**Files:**
- Modify: `AgentCore/AppLink/AppLinkMessages.swift`, `Workdeck/Core/CommandLineTool/AppLinkServer.swift`, `Workdeck/Core/CommandLineTool/AppLinkHandler.swift` (parse `AppLinkCall`; the four requests as before), `CLIKit/AppLinkClient.swift`, `CLIKit/TmuxRunner.swift` (`AppLinking`), `CLIKit/CLILid.swift` (callers)
- Test: `AppLinkServerTests`, `AppLinkHandlerTests`, `AppLinkClientTests`, `AppLinkMessagesTests` (new)

**Interfaces:**
- Produces (`nonisolated`, `Codable, Equatable, Sendable`): `AppLinkRequest` gains `settings`, `set`, `review`, `apply`, `accountAdd = "account-add"`, `accountRemove = "account-remove"`, `defaultAccount = "default-account"`; `enum LinkSetting: String { case launchAtLogin = "launch-at-login", batteryFloor = "battery-floor", fetchUsage = "fetch-usage", tmuxChats = "tmux-chats" }`; `enum LinkValue { case bool(Bool), int(Int) }` (a single JSON bool or number); `enum LinkReviewKind: String { case statusLine = "status-line", claudeHooks = "claude-hooks", codexHooks = "codex-hooks" }`; `enum SettingsReviewAction: String { case connect, disconnect }`; `struct AppLinkCall { var request: AppLinkRequest; var setting: LinkSetting?; var value: LinkValue?; var kind: LinkReviewKind?; var action: SettingsReviewAction?; var digest: String?; var name: String?; var project: String?; var account: String? }` (nils omitted when encoded; `init(_ request:)` for field-less ones). `AppLink.maxRequestBytes = 1024`.
- `AppLinking.send(_ call: AppLinkCall, timeout: Duration)` replaces `send(_ request: AppLinkRequest, …)`; `AppLinkClient.maxAnswerBytes = 1024 * 1024`.
- `AppLinkHandler.answer(_ line: String)` decodes an `AppLinkCall`; anything that does not decode, or a one-word line, answers `Unknown request.`. The new request names answer `Unknown request.` until Task 3.

- [ ] **Step 1: Tests.** `AppLinkMessagesTests`: `aCallEncodesWithoutNils` (`AppLinkCall(.lidStatus)` → `{"request":"lid-status"}`), `aValueIsABareBoolOrNumber` (`{"request":"set","setting":"battery-floor","value":25}` round-trips), `anUnknownNameDoesNotDecode`. `AppLinkHandlerTests`: the four requests answer as before when sent as JSON; `aBareWordIsUnknown` (`lid-status` → `Unknown request.`); `aRequestOverTheCapIsRefused` (1025 bytes). `AppLinkServerTests`: `aLargeAnswerArrivesWhole` (a fake answer of 300 KB to a client reading 1 KB at a time arrives byte-for-byte), `anAnswerNobodyReadsIsDroppedAfterItsDeadline` (the connection closes within 5 s + margin), `aSlowHandlerIsNotCutOff` (a handler that answers after 3 s still gets its answer out). `AppLinkClientTests`: an answer of 900 KB is read; one over 1 MB is `Workdeck's answer was too long.`
- [ ] **Step 2: Implement.** The server's `finish` keeps writing on `EAGAIN` after `poll(POLLOUT)` with the 5 s deadline; `beginAnswering` keeps a deadline instead of cancelling the timer.
- [ ] **Step 3: Run** the four suites plus `CLILidTests`, `TmuxRunnerTests`, `EffectRunnerTests`. Expected: pass.
- [ ] **Step 4: Commit** `feat(cli): speak JSON over the app link and write whole answers`.

### Task 2: Review planners without the window, and the shared review pieces

**Files:**
- Move to `AgentCore/SettingsReview/`: `LineDiff.swift` (`DiffBlock`, `DiffLine`, `DiffLineKind` gain `Codable`), and the pure texts of `SettingsReviewText` used in §5.3 (`reformatted`, `tooLarge`, `unchanged(_:)`, `prefix(_:)`, `confirmTitle(_:)`, `changedSinceShown(fileName:)`); the window keeps calling them.
- Create: `Workdeck/Features/ClaudeCode/SettingsReview/ReviewPlan.swift`, `SettingsReviewDigest.swift`
- Modify: `ClaudeLimitsController.swift`, `ClaudeSessionsController.swift`, `CodexSessionsController.swift` (their `makeReview`/`makeHooksReview` built on the new method)
- Test: `ReviewPlanTests` (new), `SettingsReviewDigestTests` (new), the three controllers' existing suites

**Interfaces:**
- Produces: `enum ReviewPlan: Equatable { case changes([SettingsChange]), nothingToWrite, failed(String) }`; on each of the three controllers `func planReview(_ action: SettingsReviewAction) -> ReviewPlan` (failed = main's file, or Codex's, could not be planned for Connect — the text the window shows), `func settleNothingToWrite(_ action: SettingsReviewAction)` (what `review…` does today when the plan is empty), `func applyReview(_ action: SettingsReviewAction, reviewed: [SettingsChange])` (today's `connect(reviewed:)`/`disconnect(reviewed:)` path), `var reviewFiles: [URL]` (every file `planReview` would read, for Task 4's link rule); `enum SettingsReviewDigest { static func digest(_ changes: [SettingsChange]) -> String }` (Global Constraints).
- None of these touch `review` / `hooksReview` (the window's).

- [ ] **Step 1: Tests.** `ReviewPlanTests`, for each controller with its existing fakes and temporary folders: `aPlanListsTheChanges`, `anUnchangedFileIsNothingToWrite`, `anUnreadableMainFileFailsConnect` (invalid JSON → `.failed` with the window's text), `disconnectGoesOnPastABadExtra`, `planReviewLeavesTheWindowsReviewAlone` (window review open → `planReview` + `applyReview` → window `review` unchanged; its confirm then shows `changedSinceShown`). `SettingsReviewDigestTests`: same changes → same digest; any change in account, path, original or after → different; a known vector.
- [ ] **Step 2: Implement**; move files with `git mv` so history follows.
- [ ] **Step 3: Run** `ReviewPlanTests`, `SettingsReviewDigestTests`, `ClaudeLimitsControllerTests`, `ClaudeSessionsControllerTests`, `CodexSessionsControllerTests`, `SettingsChangeTests`, `LineDiffTests`. Expected: pass.
- [ ] **Step 4: Commit** `refactor(settings): plan and apply reviews without the window`.

### Task 3: The handler answers the settings requests

**Files:**
- Create: `AgentCore/AppLink/SettingsReport.swift`, `Workdeck/Core/CommandLineTool/SettingsControlling.swift`
- Modify: `AgentCore/AppLink/AppLinkMessages.swift` (`AppLinkResponse` gains `settings: SettingsReport?`, `review: LinkReview?`, `note: String?`), `AppLinkHandler.swift`
- Test: `AppLinkHandlerTests`, `WorkdeckTests/Fakes/FakeSettingsControl.swift`

**Interfaces:**
- Produces (`AgentCore`, `nonisolated`, Codable): `struct SettingsReport { var launchAtLogin: Bool; var batteryFloor: Int; var helper: HelperReport; var statusLine: ConnectionReport; var claudeHooks: ConnectionReport; var fetchUsage: Bool; var tmuxChats: Bool; var tmuxInstalled: Bool; var accounts: [AccountReport]; var codexFound: Bool; var codexHooks: ConnectionReport; var version: String; var build: Int }`; `struct HelperReport { enum State: String { case approved, needsApproval = "needs-approval", notRegistered = "not-registered", unavailable }; var state: State; var message: String? }`; `struct ConnectionReport { var connected: Bool; var error: String? }`; `struct AccountReport { var name: String; var email: String?; var summary: String?; var note: String? }` (main first); `struct LinkReview { var kind: LinkReviewKind; var action: SettingsReviewAction; var files: [LinkReviewFile]; var explanation: String?; var digest: String; var changedSinceShown: Bool }`; `struct LinkReviewFile { var account: String; var path: String /* with ~ */; var blocks: [DiffBlock]? /* nil = too large */; var reformatted: Bool }`.
- Produces (app): `@MainActor protocol SettingsControlling: AnyObject { func report() async -> SettingsReport; func set(_ setting: LinkSetting, to value: LinkValue) async -> String?; func review(_ kind: LinkReviewKind, _ action: SettingsReviewAction) -> LinkReviewOutcome; func apply(_ kind: LinkReviewKind, _ action: SettingsReviewAction, digest: String) -> LinkReviewOutcome; func addAccount(named name: String) async -> Result<String?, LinkRefusal>; func removeAccount(named name: String) -> Result<String?, LinkRefusal>; func setDefaultAccount(_ account: String?, forProject project: String) async -> LinkRefusal? }`; `enum LinkReviewOutcome: Equatable { case review(LinkReview), done, failed(String) }`; `struct LinkRefusal: Error, Equatable { var text: String }`. `AppLinkHandler.init(lid:tmux:settings:)`.
- Answers: `settings` → `settings`; `set`/`account-add`/`account-remove`/`default-account` → `error` (refusal or nil), `note` (alias note or left-behind line) and a fresh `settings`; `review`/`apply` → `review`, or `settings` when `.done`, or `error` when `.failed`. A missing or wrong-typed field → `error: "Bad request."` (**my call**; the spec names none), nothing called. Logs name the request and its fixed fields only, never `name`, `project` or `account`.

- [ ] **Step 1: Tests** against `FakeSettingsControl` (records calls): each request routes with its fields; `setWithAStringValueIsABadRequest`; `reviewWithoutKindIsABadRequest`; `aBadRequestCallsNothing`; `doneAnswersWithAFreshReport`; `failedAnswersWithTheText`; `anAccountNameNeverReachesTheLog` (log text through a fake logger, or by inspecting the message builder).
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Run** `AppLinkHandlerTests`, `AppLinkMessagesTests`. Expected: pass.
- [ ] **Step 4: Commit** `feat(app): answer settings, review and account requests over the app link`.

### Task 4: `AppSettingsLink`, the app's side

**Files:**
- Create: `Workdeck/Core/CommandLineTool/AppSettingsLink.swift`, `Workdeck/Core/CommandLineTool/LinkedFileRule.swift`, `Workdeck/Core/LoginItem.swift`
- Modify: `Workdeck/Core/AppSettings.swift` (`setLaunchAtLogin` returns the refusal text; `LoginItemControlling` injected), `ClaudeInstancesController.swift` (`add(named:signIn:)`), `ChatsController.swift` (`knowsProject(_:)`), `AppDelegate.swift` (wiring), `CLAUDE.md` (the app link rule)
- Test: `AppSettingsLinkTests`, `LinkedFileRuleTests`, `AppSettingsTests`, `ClaudeInstancesControllerTests`

**Interfaces:**
- Consumes: Tasks 2–3.
- Produces: `final class AppSettingsLink: SettingsControlling` over `AppSettings`, `LidSleepController` (`helperStatus`, `scheduleSafeguardCheck()`), `ClaudeCodeController` (`limits`, `sessions`, `settings`, `connectionSummary(for:)`), `ClaudeInstancesController`, `CodexController` (`limits.isInstalled`, `sessions`), `ChatsController`, `WorkdeckTmuxing.isAvailable`, the app's version and build; `protocol LoginItemControlling { var status: SMAppService.Status { get }; func register() throws; func unregister() throws }` with `SMAppService.mainApp` conforming; `@discardableResult func setLaunchAtLogin(_ enabled: Bool) -> String?` (spec §5.2 texts; `requiresApproval` after registering is a refusal); `func add(named: String, signIn: Bool = true) async -> Bool`; `func knowsProject(_ directoryName: String) async -> Bool` (scans `ChatIndex` over all chats, cached); `enum LinkedFileRule { static func refusal(for url: URL, home: URL) -> String? }` (Global Constraints).
- Behaviour: `report()` awaits `instances.refreshAccounts()` first; `set(.batteryFloor)` accepts only `AppSettings.thresholdOptions` and calls `scheduleSafeguardCheck()`; `set(.tmuxChats, true)` without tmux is refused with `Needs tmux: brew install tmux`; `review`/`apply` check `LinkedFileRule` on every `reviewFiles` URL before planning, build `LinkReview` from the plan (masked `blocks`, `isReformatted`, `explanation(for:)`, digest), and `apply` writes only when the new plan's digest equals the one sent, else answers `.review` with `changedSinceShown = true`; `.nothingToWrite` → `settleNothingToWrite` → `.done`; `addAccount` checks `InstanceNameError.check`, then `LinkedFileRule` on `~/.claude-<name>` and its `settings.json`, then `add(named:signIn: false)`; `removeAccount` refuses main and unknown names; `setDefaultAccount` needs `knowsProject` and an instance name or nil.

- [ ] **Step 1: Tests.** `LinkedFileRuleTests` (temporary home): a plain file → nil; a link to a file in home → nil; to `~/Documents/x.json`, `~/Library/CloudStorage/a/x.json`, `/tmp/x.json` → the text with `~`; a link to a link into Documents → refused; a folder link `~/.claude-x` → its text. `AppSettingsLinkTests` with the controllers' existing fakes in temporary folders: `reportReadsEveryRow`, `batteryFloorOutsideTheOptionsIsRefused`, `batteryFloorSchedulesTheSafeguardCheck`, `tmuxChatsWithoutTmuxIsRefused`, `launchAtLoginNeedingApprovalSaysSo`, `launchAtLoginThrowingSaysWhy`, `reviewRefusesALinkIntoDocumentsBeforeReading`, `applyWithAnOldDigestWritesNothing`, `applyWithTheShownDigestWrites`, `accountAddRefusesABadNameWithoutTouchingDisk` (`"../x"`, `"Work"`, `"wörk"`), `accountAddNeverOpensTerminal`, `removingMainIsRefused`, `defaultAccountForAnUnknownProjectIsRefused`.
- [ ] **Step 2: Implement**; wire `AppSettingsLink` into `AppLinkHandler` in `AppDelegate`; change `CLAUDE.md`'s "never add a fifth request without a security review" to the request list of spec §6.2 with "a new request still needs its own security review".
- [ ] **Step 3: Run** the suites above plus `AppLinkHandlerTests`; then the **full suite** (checkpoint). Expected: pass.
- [ ] **Step 4: Commit** `feat(app): change settings and accounts for the command line`.

### Task 5: `/settings` in the CLI: rows, switches, the battery floor

**Files:**
- Create: `CLIKit/CLISettings.swift` (requests), `CLIKit/Screens/SettingsScreen.swift`
- Modify: `InteractiveState.swift`, `InteractiveModel.swift`, `InteractiveData.swift`, `EffectRunner.swift`, `InteractiveLoop.swift`, `CommandMenu.swift`, `HelpScreen.swift`
- Test: `SettingsScreenTests`, `InteractiveModelTests`, `EffectRunnerTests`, `CLISettingsTests`

**Interfaces:**
- Consumes: Task 1 (`AppLinking.send(_:timeout:)`), Task 3's report types.
- Produces: `enum SettingsLoad: Equatable, Sendable { case report(SettingsReport), unreachable(String) }` (`InteractiveData.settings: SettingsLoad?`, `nil` = asking); `extension AppLinking { func settingsReport() async -> SettingsLoad; func set(_:to:) async -> (SettingsLoad, String?) }` (`ensureApp` first; `Unknown request.` → the older-app text); `Screen.settings`, `Screen.batteryFloor`, `Screen.fetchUsageWarning`; `InteractiveEffect.loadSettings`, `.setSetting(LinkSetting, LinkValue)`; `InteractiveState.settingsNote: SettingsNote?` (`row: SettingsRow`, `text: String`; cleared by the next change); `enum SettingsRow: Hashable { case launchAtLogin, batteryFloor, helper, statusLine, claudeHooks, fetchUsage, tmuxChats, account(String), addAccount, codexHooks, version }` (`helper`, `version` not selectable).
- Layout as spec §5.1; the version line is added in Task 9. While `ensureApp` starts the app the screen shows `Starting Workdeck on this Mac…` (as the tmux path does), then `Asking Workdeck…`; `AppLinkError` texts when it fails. Fetch usage on → `Screen.fetchUsageWarning` with `ClaudeLimitsSettingsSection.apiDisclaimer`'s text (moved to `AgentCore` as a shared constant), `1. Turn on` / `2. Cancel`.

- [ ] **Step 1: Tests.** `SettingsScreenTests` (pure): `asking`, `everyRowAsInTheSpec` (the §5.1 mockup with a fixture report), `mainHasNoConnectionLine`, `theFourHelperStates` (and the approval line under `needs approval`), `codexNotFound`, `tmuxWithoutTmuxIsDimmedWithItsCaption`, `controlCharactersAreRemoved` (email `"a\u{1b}[31mb@x"`), `anUnreachableApp`. `InteractiveModelTests`: `slashSettingsOpensIt` and loads, `upAndDownSkipTheShowOnlyRows`, `enterFlipsLaunchAtLogin`, `enterOnTmuxWithoutTmuxDoesNothing`, `fetchUsageOnAsksFirst`, `fetchUsageOffDoesNot`, `batteryFloorOffersTheNineValues` (`10%`…`50%` in steps of 5, current marked). `CLISettingsTests` with a fake `AppLinking`: `anOlderAppSaysRestart`, `aRefusalComesBackAsANote`.
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Run** `SettingsScreenTests`, `InteractiveModelTests`, `EffectRunnerTests`, `CLISettingsTests`, `CommandMenuTests`. Expected: pass.
- [ ] **Step 4: Commit** `feat(cli): show and change settings in /settings`.

### Task 6: Connecting and disconnecting from the CLI

**Files:**
- Create: `CLIKit/Screens/ReviewScreen.swift`
- Modify: `CLISettings.swift` (`review`, `apply`), `InteractiveState.swift`, `InteractiveModel.swift`, `EffectRunner.swift`
- Test: `ReviewScreenTests`, `InteractiveModelTests`, `CLISettingsTests`

**Interfaces:**
- Consumes: Task 3's `LinkReview`, Task 2's shared texts.
- Produces: `enum ReviewResult: Equatable { case review(LinkReview), done(SettingsLoad), failed(String) }`; `extension AppLinking { func review(_:_:) async -> ReviewResult; func apply(_ review: LinkReview) async -> ReviewResult }`; `Screen.review(LinkReview)` (scrolls with ↑↓ through `state.selection` as its first line), `Screen.confirmReview(LinkReview)`; `InteractiveEffect.review(LinkReviewKind, SettingsReviewAction)`, `.applyReview(LinkReview)`.
- ⏎ on Status line / Session hooks / Codex hooks sends `review` with `connect` when not connected, else `disconnect`. `.failed` → `settingsNote` on that row; `.done` → the rows update; `.review` → the screen. `apply` answering `.review` (changed) replaces the screen with `SettingsReviewText.changedSinceShown` on top.

- [ ] **Step 1: Tests.** `ReviewScreenTests`: `onePartPerFileMainFirst`, `prefixesAndFoldedRuns` (the window's prefixes and `unchanged(_:)`), `noLineNumbers`, `perFileNotes` (`reformatted`, `tooLarge` when `blocks == nil`), `theExplanationOnceAtTheEnd`, `titlesAndHints` (six titles; `⏎ disconnect` for Disconnect), `changedSinceShownOnTop`. `CLISettingsTests`: `aLargeReviewDecodes` (a 300 KB `LinkReview` through the fake), `applySendsTheDigest`. `InteractiveModelTests`: `enterOnAConnectedRowReviewsDisconnect`, `confirmAsksTheBoxThenApplies`, `escCancelsWithoutSending`, `aFailedPlanIsANoteUnderTheRow`.
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Run** the suites above. Expected: pass.
- [ ] **Step 4: Commit** `feat(cli): connect and disconnect after the window's diff`.

### Task 7: Accounts from the CLI

**Files:**
- Create: `CLIKit/Screens/AccountScreens.swift`
- Modify: `CLISettings.swift` (`addAccount`, `removeAccount`), `InteractiveState.swift`, `InteractiveModel.swift`, `EffectRunner.swift` (sign in), `CLIKit/TmuxRunner.swift` (`openSignIn`)
- Test: `AccountScreensTests`, `InteractiveModelTests`, `EffectRunnerTests`, `TmuxRunnerTests`

**Interfaces:**
- Consumes: Task 5; `InstanceNameError.check(_:existing:)`, `ShellCommand.claude(_:in:)`, `ShellCommand.loginShellArguments(running:)`, `TmuxRunner.open(chatID:directory:command:)`, `CLIEnvironment.isSSH`.
- Produces: `Screen.accountActions(String)`, `Screen.addAccount` (the typed name is `state.filter`), `Screen.confirmRemove(String)`; `InteractiveEffect.addAccount(String)`, `.signIn(String)`, `.removeAccount(String)`; `TmuxRunner.openSignIn(_ instance: ClaudeInstance, home: URL) -> Result<String, TmuxRunError>` (a fresh lowercased UUID as the session's name, `ShellCommand.claude(instance, in: home)` through `loginShellArguments`).
- Actions: Sign In only for an extra account with no email; Remove… for every extra; main has none. Add: the box with `Name` and the dimmed prompt `work`; messages live from `InstanceNameError.check` against the report's names; ⏎ sends `account-add`, then `.signIn` unless the answer's report has an email for it; alias notes under the account (`settingsNote`). Sign in: tmux installed → `openSignIn` + attach as chats do; no tmux and not SSH → here (`runHere`); SSH and no tmux → the two refusal lines as the message, nothing run. After `claude` exits or detaches → back on `/settings` with `.loadSettings`. Remove box with the window's title and text (shared constants from `InstancesSettingsSection`'s strings, moved to `AgentCore`), `1. Remove` / `2. Cancel`; a left-behind alias → the window's text and the line.

- [ ] **Step 1: Tests.** `AccountScreensTests`: `actionsForASignedOutExtra`, `actionsForASignedInExtraAreRemoveOnly`, `mainHasNoActions`, `theNameBoxShowsTheWindowsMessages` (`""`, `"Work"`, `"a b"`, `"../x"`, `"main"`, an existing name, 21 characters), `theRemoveBoxIsTheWindowsText`. `EffectRunnerTests`: `signingInRunsInTmuxWhenInstalled`, `signingInOverSSHRunsInTmux`, `signingInOverSSHWithoutTmuxIsRefused` (launcher never called), `signingInHereWithoutTmuxAtTheMac`, `addThenSignInUnlessSignedIn`, `afterSignInSettingsReloads`. `TmuxRunnerTests`: `openSignInUsesAFreshNameAndTheAccountsCommand`.
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Run** the suites above plus `InteractiveModelTests`. Expected: pass.
- [ ] **Step 4: Commit** `feat(cli): add, sign in and remove accounts`.

### Task 8: Default Account from `/chats`

**Files:**
- Modify: `CLISettings.swift` (`setDefaultAccount`), `InteractiveState.swift` (`AccountPicker.Purpose.defaultAccount(String)`, `Screen.projectActions(String)`), `InteractiveModel.swift`, `EffectRunner.swift`, `CLIKit/Screens/ActionsScreen.swift`, `AccountPickerScreen.swift`, `ChatsScreen.swift` (hint)
- Test: `InteractiveModelTests`, `AccountPickerScreenTests`, `EffectRunnerTests`

**Interfaces:**
- Produces: `InteractiveEffect.setDefaultAccount(project: String, account: String?)`; → on a project header opens `Screen.projectActions` only with more than one account (`Default account…` with the current default dimmed at the right); the picker for `.defaultAccount` lists `None` first, then every account, the current marked; picking sends `default-account` and reloads the data so the header's `default: <name>` follows.

- [ ] **Step 1: Tests.** `rightOnAHeaderOpensProjectActions`, `withOneAccountRightOnAHeaderDoesNothing`, `thePickerListsNoneFirstAndMarksTheCurrent`, `pickingNoneClearsIt`, `theHeaderFollowsAfterTheAnswer`, `anUnknownProjectRefusalIsTheMessage`.
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Run** the suites above; then the **full suite** (checkpoint). Expected: pass.
- [ ] **Step 4: Commit** `feat(cli): set a project's default account`.

### Task 9: Updates

**Files:**
- Modify: `site/install.sh` (`--check`; the update ending), `scripts/release/test_install.py`, `Workdeck.xcodeproj/project.pbxproj` (a "Copy install.sh" shell phase next to "Copy CHANGELOG": input `$(SRCROOT)/site/install.sh`, output `$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/install.sh`), `Workdeck/Core/Updates/Updating.swift` (`AvailableUpdate` moves to `AgentCore/Updates/AvailableUpdate.swift`), `CLIKit/CLICommand.swift` (`.update`), `CLIHelp.swift`, `CLIRunner.swift`, `CLIEnvironment.swift` (`appVersion`, `appBuild` from the bundle's `Info.plist`), `InteractiveData.swift` (`availableUpdate`), `InteractiveDataSource.swift`, `HomeScreen.swift`, `SettingsScreen.swift` (version line), `CommandMenu.swift`, `InteractiveModel.swift`, `EffectRunner.swift`, `InteractiveLoop.swift`
- Create: `CLIKit/CLIUpdate.swift`, `WorkdeckTests/CLI/CLIUpdateTests.swift`, `WorkdeckTests/Updates/BundledInstallScriptTests.swift`

**Interfaces:**
- Produces: `install.sh --check` prints `<version> <build>` (build = the feed's `sparkle:version`) and exits 0 when the release fits this Mac, else prints `check_release_fits`'s refusal and exits 1, changing nothing; an install over an existing app ends with `Workdeck $VERSION is installed.` only. `protocol UpdateScriptRunning { func check(_ script: URL) -> UpdateCheck; func install(_ script: URL) -> Int32 }` (real one: `/bin/bash`, `WORKDECK_*` removed, output passed through); `enum UpdateCheck: Equatable { case newest(version: String, build: Int), doesNotFit(String), failed(String) }`; `enum UpdateDecision: Equatable { case upToDate(String), offer(from: String, to: String), refused(String) }`; `enum CLIUpdate { static func decide(_ check: UpdateCheck, installedVersion: String, installedBuild: Int) -> UpdateDecision; static func script(in appBundle: URL?) -> Result<URL, String> /* only /Applications/Workdeck.app, symlinks resolved; else the belongs-to text */; static func run(_ environment: CLIEnvironment, runner: UpdateScriptRunning) -> (out: String, err: String, code: Int32) }`; `InteractiveData.availableUpdate: AvailableUpdate?` (from the app's `updates.available`, kept only when its build is newer than `appBuild`); `Screen.confirmUpdate(from: String, to: String)`; `InteractiveEffect.checkUpdate`, `.installUpdate` (its `Outcome` quits the view, then the loop's caller runs `CLIUpdate.run`).

- [ ] **Step 1: Script tests** (`test_install.py`): `test_check_prints_the_newest_version_and_build`, `test_check_refuses_a_release_for_a_newer_macos`, `test_check_changes_nothing` (no download, no install folder written), `test_an_update_ends_without_first_install_lines`, `test_a_first_install_keeps_its_next_steps`. Run `python3 -I scripts/release/test_install.py`; expected FAIL, then implement, then OK.
- [ ] **Step 2: Swift tests.** `BundledInstallScriptTests.theBundledScriptIsTheSitesScript` (bytes of `Bundle.main`'s `install.sh` equal `site/install.sh` found from `#filePath`). `CLIUpdateTests`: `aNewerFeedBuildOffersIt`, `aNewerInstalledBuildIsUpToDate`, `theSameBuildIsUpToDate`, `doesNotFitIsRefusedWithTheScriptsText`, `aFeedFailureIsCouldntCheck`, `onlyTheApplicationsCopyUpdates`, `updateCommandExitCodes` (0 up to date, 0 installed, 1 failed or does not fit), `helpListsUpdate`. `HomeScreenTests`: `aNewerRememberedUpdateShowsItsLine`, `anOlderOrEqualOneShowsNothing`. `InteractiveModelTests`: `slashUpdateChecksThenAsks`, `upToDateStaysWithTheLine`, `confirmingLeavesTheView`.
- [ ] **Step 3: Implement**; add the build phase by hand in `project.pbxproj` (a new `PBXShellScriptBuildPhase` with a fresh ID in the app target's `buildPhases`, copying the file as "Copy CHANGELOG" does).
- [ ] **Step 4: Run** the Swift suites above plus `CLICommandTests`, `CLIHelpTests`, and `test_install.py`. Expected: pass.
- [ ] **Step 5: Commit** `feat(cli): install the newest Workdeck from the terminal`.

### Task 10: Docs, install, and the checks with the user

**Files:**
- Modify: `docs/cli.md` (`/settings`, accounts, Default Account, `/update`, `workdeck update`), `docs/install.md` (updating from the terminal), `CHANGELOG.md` (Unreleased → New: one line for colleagues, e.g. "`workdeck` changes Workdeck's settings, adds and removes accounts, and installs updates, also over SSH."), `CLAUDE.md` (`CLIKit` commands and screens; the bundled `install.sh`), `docs/testing.md` (G1–G8 rows from spec §8, no results), `TODO.md` (item 21 marked done with its commit)

- [ ] **Step 1: Docs** as above; `python3 -I scripts/release/test_install.py` OK. Commit `docs(cli): document settings, accounts and updates from the terminal`.
- [ ] **Step 2: `make install`.**
- [ ] **Step 3: With the user at the Mac** (Remote Login on; the temporary `authorized_keys` entry only with their consent, removed afterwards): G1–G8; record results in `docs/testing.md`. G7 needs an older build installed first (the user's call how).
