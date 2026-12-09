# Command Line Tool, Part 1: Foundation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `workdeck` command inside `Workdeck.app` that prints the chats of every Claude Code account, the live sessions and the plan limits, linked into `~/.local/bin` by `install.sh` and by Settings → General.

**Architecture:** The Foundation-only code the command needs moves from the app target into a new folder, `AgentCore/`, compiled into the app and the new `WorkdeckCLI` target, as `ClaudeHooks/` and `ClaudeUsage/` are. Both targets use `MainActor` default isolation, so moved files keep their exact semantics. The command's own logic lives in `CLIKit/`, compiled into the app too (only so the tests, hosted in the app, can reach it, as `HookRunner` in `ClaudeHooks/` is tested); `WorkdeckCLI/` holds only `main.swift`.

**Tech Stack:** Swift 6, Foundation, Swift Testing, bash, Python `unittest`.

**Spec:** `specs/2026-12-09-cli-design.md`

**Release and landing:** `.github/workflows/release.yml` needs no change (Task 4, Step 4 checks why). README and `site/index.html` are updated in Task 9; `install.sh` is served from `site/` by the Pages workflow, so its new link reaches people when the next release moves `main`.

**This is part 1 of 4.** Later parts each get their own plan once the part before has landed: 2, the terminal interface (Home, `/chats`, `/limits`, pickers, continuing in this terminal with `--here`); 3, tmux and the app socket (`/lid`, the app-owned tmux server, attach, the tmux install offer); 4, the app's side (notch and Chats window Attach, **Run Terminal chats in tmux**).

## Global Constraints

- Swift 6 language mode, strict concurrency. The app and `WorkdeckCLI` use `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`; `ClaudeHooks/`, `ClaudeUsage/` and `Shared/` stay explicitly `nonisolated` as now.
- No third-party dependencies.
- English only in code, UI strings, comments, docs, commits.
- The CLI never changes or deletes a transcript, never deletes or trims a session event file, never reads `~/.codex/auth.json`.
- Chat titles are display-only: printed only when `stdout` is a terminal, never logged, never in files Workdeck writes.
- The app's settings are read from its domain, `HelperConstants.appIdentifier` (`com.appcreators.workdeck`); tests pass `makeTestDefaults()`.
- Exit codes: 0 done, 1 failed, 2 wrong usage.
- Moving a file is `git mv` with no edits in the same step, so history follows it. Source files are picked up by the synchronized folders; `project.pbxproj` changes only to add folders and the target.
- Commits: Conventional Commits, scope `cli` for the command, header at most 72 characters; no `Co-Authored-By` and no mention of AI tools (CLAUDE.md).
- Test command: `xcodebuild -scheme Workdeck -destination 'platform=macOS' test 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`; one suite: add `-only-testing:WorkdeckTests/<Suite>` after `test`. Build only: `xcodebuild -scheme Workdeck -destination 'platform=macOS' build-for-testing -quiet`.
- **Test cadence (decided with the user, to save time):** a task runs only its own suites (`-only-testing`). The full suite runs three times: at the end of Task 3 (after all the moves), at the end of Task 8, and in the final review of the branch. No "watch it fail" run when the failure can only be a missing type or argument (a compile error); write the tests, implement, then run them once. Reviewers between tasks read the diff and the implementer's test output and do not run the suite again.

## Review Focus

1. A chat title or project folder name holding escape sequences or control characters (a crafted `ai-title`, a folder named with `\e]0;`) → printed with those characters removed, never interpreted by the terminal. Pinned in Task 5 (`CLITextTests.sanitizedDropsControlCharacters`) and Task 6 (`chatsDropControlCharactersFromTitles`).
2. A Mac where the app never ran or hooks were never connected: no `claudeInstances.list`, no `sessions/` folder, no `~/.claude/projects` → each command prints its empty line and exits 0, and no folder is created. Pinned in Task 5 (`missingSessionsFolderIsNotCreated`) and Task 6 (`noChatsPrintsEmptyLine`).
3. Output piped into another program (`workdeck chats | grep`) → no titles, no ANSI codes, one tab-separated record per line. Pinned in Task 6 (`pipedChatsHaveNoTitles`).
4. A limits snapshot tagged with another account than the instance is signed in to, or one whose windows have all ended → that account shows `no data yet` or `starts with your next message`, never the stale figures. Pinned in Task 7 (`anotherAccountsSnapshotIsHidden`, `endedWindowsStartWithNextMessage`).
5. `~/.local/bin/workdeck` already exists as someone else's file → `install.sh` and Settings leave it alone and say so. Pinned in Task 8 (`test_install_keeps_a_file_it_did_not_link`, `foreignFileIsNeverReplaced`).

---

### Task 1: `AgentCore/` with the chat and instance code

**Files:**
- Create folder: `AgentCore/Chats/`, `AgentCore/Instances/`
- Move: `Workdeck/Features/ClaudeCode/Chats/{ChatIndex,ChatLinker,ChatLinkStore,TranscriptPeek}.swift` → `AgentCore/Chats/`
- Move: `Workdeck/Features/ClaudeCode/Instances/{ClaudeInstance,ClaudeInstanceStore,ShellCommand}.swift` → `AgentCore/Instances/`
- Modify: `Workdeck.xcodeproj/project.pbxproj` (new `PBXFileSystemSynchronizedRootGroup` `AgentCore`, id `000000000000000000000019`; in the main group's children; in the `Workdeck` target's `fileSystemSynchronizedGroups`)
- Modify: `Workdeck/Features/ClaudeCode/Chats/ChatsController.swift:43` (`recentPeriod` moves)

**Interfaces:**
- Produces: every moved type unchanged; `ChatIndex.recentPeriod: TimeInterval` (30 days, was `ChatsController.recentPeriod`; `ChatsController` uses it).

- [ ] **Step 1: Move the files with `git mv`** (no edits).
- [ ] **Step 2: Add the `AgentCore` synchronized group to the project and to the `Workdeck` target.**
- [ ] **Step 3: Move `recentPeriod` to `ChatIndex`** and point `ChatsController`'s two uses at it.
- [ ] **Step 4: Build for testing.** Expected: `** TEST BUILD SUCCEEDED **` (the full suite runs at the end of Task 3).
- [ ] **Step 5: Commit** `refactor: move chat and instance code to AgentCore`.

### Task 2: Session code in `AgentCore/`, and a store that leaves files alone

**Files:**
- Move: `Workdeck/Features/ClaudeCode/Sessions/{ClaudeSession,SessionReducer,ProcessLiveness,AgentModel,SessionChangeLog,SessionFileTrimmer,TranscriptInterrupts,ClaudeSessionStore}.swift` → `AgentCore/Sessions/`
- Move: `Workdeck/Core/WorkdeckLog.swift` → `AgentCore/WorkdeckLog.swift`
- Create: `AgentCore/AgentKind.swift` (the `AgentKind` enum, lines 5–33 of `Workdeck/Features/Notch/AgentSource.swift`, `import Foundation` only; the `Color` extension stays in `AgentSource.swift`)
- Modify: `AgentCore/Sessions/ClaudeSessionStore.swift` (`init`, `remove(_:)`, `reload()`'s trim)
- Test: `WorkdeckTests/ClaudeCode/Sessions/ClaudeSessionStoreTests.swift`

**Interfaces:**
- Produces: `ClaudeSessionStore.init(directory:liveness:maxFileSize:keptFileSize:agent:oneSessionPerProcess:interrupts:ownsFiles: Bool = true, clock:)`. With `ownsFiles: false` an ended or dead session is dropped from memory but its file stays, and no file is trimmed.

- [ ] **Step 1: Move the files with `git mv`, then split `AgentKind` out of `AgentSource.swift`.** Build for testing: `** TEST BUILD SUCCEEDED **`.
- [ ] **Step 2: Write the tests**

```swift
@Test func storeThatDoesNotOwnFilesKeepsThemForEndedAndDeadSessions() {
    start("s1", pid: 9)
    start("s2", pid: 10)
    writeSessionEvent(hookEvent(.sessionEnd, at: 5, session: "s2"), to: directory)
    let store = ClaudeSessionStore(directory: directory, liveness: liveness, ownsFiles: false, clock: { fixedNow })
    store.reload()
    liveness.startTimes[9] = nil
    store.reload()
    #expect(store.sessions.isEmpty)
    #expect(fileExists("s1"))
    #expect(fileExists("s2"))
}

@Test func storeThatDoesNotOwnFilesNeverTrims() throws {
    start("s1")
    for second in 1...40 {
        writeSessionEvent(hookEvent(.postToolUse, at: TimeInterval(second)) { $0.action = String(repeating: "x", count: 50) }, to: directory)
    }
    let url = HookEventFile.url(for: "s1", in: directory)
    let before = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int
    let store = ClaudeSessionStore(directory: directory, liveness: liveness, maxFileSize: 512, keptFileSize: 256, ownsFiles: false, clock: { fixedNow })
    store.reload()
    let after = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int
    #expect(before == after)
}
```

- [ ] **Step 3: Add `ownsFiles`.** `remove(_:)` deletes the file only when it is `true`; the `trimIfLarge` loop in `reload()` runs only when it is `true`.
- [ ] **Step 4: Run `-only-testing:WorkdeckTests/ClaudeSessionStoreTests`.** Expected: PASS, including the existing `deadProcessRemovesSessionAndFile`.
- [ ] **Step 5: Commit** `refactor(sessions): move session code to AgentCore` and `feat(sessions): let a session store leave event files alone` (two commits: the move, then the flag).

### Task 3: Limits code in `AgentCore/`

**Files:**
- Move: `Workdeck/Features/ClaudeCode/Limits/ClaudeUsageStore.swift` → `AgentCore/Limits/`
- Move: `Workdeck/Features/Codex/Limits/{CodexRateLimits,CodexSessionFiles}.swift` → `AgentCore/Codex/`
- Move: `Workdeck/Features/ClaudeCode/Limits/LimitsText.swift` → `AgentCore/Limits/LimitsText.swift`, then split it
- Create: `Workdeck/Features/ClaudeCode/Limits/LimitsText+App.swift`

**Interfaces:**
- Produces: `LimitsText` in `AgentCore` keeps `resetText`, `shortResetText`, `notStartedText`, `windowResetLabel`, `forecastText`, `resetClockText`, `clockText` (private), `shortAge`, and `formatted(_:_:calendar:)` (now `static`, internal, so the extension can use it). Everything else (`waitingHelp`, `refreshHelp`, `notchAgeText`, the alert texts, `rowSubtitle`, `pollerStatusText`) moves unchanged into `extension LimitsText` in `LimitsText+App.swift`.

- [ ] **Step 1: Move the files with `git mv`.**
- [ ] **Step 2: Split `LimitsText`** as above, without changing any text or signature apart from `formatted`'s access level.
- [ ] **Step 3: Run the full suite** (checkpoint 1 of 3, covering Tasks 1–3). Expected: `** TEST SUCCEEDED **` with the same test count as before Task 1 plus Task 2's two tests.
- [ ] **Step 4: Commit** `refactor(limits): move limits code to AgentCore`.

### Task 4: The `workdeck` target, its arguments and its help

**Files:**
- Create: `WorkdeckCLI/main.swift`
- Create: `CLIKit/CLICommand.swift`, `CLIKit/CLIHelp.swift`, `CLIKit/CLIEnvironment.swift`, `CLIKit/CLIRunner.swift`
- Modify: `Workdeck.xcodeproj/project.pbxproj`: target `WorkdeckCLI` (tool; `PRODUCT_NAME = workdeck`; `PRODUCT_BUNDLE_IDENTIFIER = com.appcreators.workdeck.cli`; `ENABLE_HARDENED_RUNTIME`, `CREATE_INFOPLIST_SECTION_IN_BINARY`, `GENERATE_INFOPLIST_FILE`, `SKIP_INSTALL = YES`; `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`; groups `WorkdeckCLI`, `CLIKit`, `AgentCore`, `ClaudeHooks`, `ClaudeUsage`, `Shared`). The `Workdeck` target gets the `CLIKit` group, a dependency on `WorkdeckCLI` and `workdeck` in its **Embed Status Line** phase (`Contents/Helpers`), next to `workdeck-hook`.
- Test: `WorkdeckTests/CLI/CLICommandTests.swift`

**Interfaces:**
- Produces:
  - `enum CLICommand: Equatable { case interactive, help, sessions, limits; case chats(all: Bool, account: String?) }`
  - `struct CLIUsageError: Error, Equatable { let message: String }`
  - `static func CLICommand.parse(_ arguments: [String]) -> Result<CLICommand, CLIUsageError>` (arguments without the program name)
  - `enum CLIHelp { static let text: String }`
  - `struct CLIEnvironment { var home: URL; var appDefaults: UserDefaults; var paths: WorkdeckPaths; var sessionsDirectory: URL; var codexSessionsDirectory: URL; var codexRoot: URL; var liveness: any ProcessLiveness; var now: () -> Date; var isTerminal: Bool }` with `static func standard() -> CLIEnvironment` (`UserDefaults(suiteName: HelperConstants.appIdentifier)`, `isatty(STDOUT_FILENO) == 1`)
  - `struct CLIResult: Equatable { var out: String; var err: String; var code: Int32 }`
  - `enum CLIRunner { static func run(_ arguments: [String], environment: CLIEnvironment) async -> CLIResult }`

- [ ] **Step 1: Write the tests**

```swift
@Test func noArgumentsIsInteractive() { #expect(CLICommand.parse([]) == .success(.interactive)) }
@Test func helpFlags() { for flag in ["--help", "-h", "help"] { #expect(CLICommand.parse([flag]) == .success(.help)) } }
@Test func chatsWithOptions() {
    #expect(CLICommand.parse(["chats"]) == .success(.chats(all: false, account: nil)))
    #expect(CLICommand.parse(["chats", "--all", "--account", "work"]) == .success(.chats(all: true, account: "work")))
}
@Test func accountNeedsAName() {
    #expect(CLICommand.parse(["chats", "--account"]) == .failure(CLIUsageError(message: "--account needs an account name.")))
}
@Test func unknownCommand() {
    #expect(CLICommand.parse(["frobnicate"]) == .failure(CLIUsageError(message: "Unknown command \"frobnicate\". See workdeck --help.")))
}
@Test func unknownOption() {
    #expect(CLICommand.parse(["limits", "--json"]) == .failure(CLIUsageError(message: "Unknown option \"--json\" for limits. See workdeck --help.")))
}
@Test func wrongUsageExitsTwoWithTheMessage() async {
    let result = await CLIRunner.run(["frobnicate"], environment: .test())
    #expect(result.code == 2)
    #expect(result.err == "Unknown command \"frobnicate\". See workdeck --help.\n")
}
@Test func interactiveWithoutTerminalPrintsHelpAndExitsTwo() async {
    var environment = CLIEnvironment.test()
    environment.isTerminal = false
    let result = await CLIRunner.run([], environment: environment)
    #expect(result.code == 2)
    #expect(result.out == CLIHelp.text)
}
@Test func interactiveOnTerminalPrintsHelpForNow() async {
    let result = await CLIRunner.run([], environment: .test())
    #expect(result.code == 0)
    #expect(result.out == CLIHelp.text)
}
```

  `CLIEnvironment.test()` is a test-only extension in `WorkdeckTests/CLI/CLITestEnvironment.swift`: a temporary home, `makeTestDefaults()`, every folder inside the temporary home, `FakeLiveness()`, `fixedNow`, `isTerminal: true`.

- [ ] **Step 2: Implement `CLICommand.parse`, `CLIHelp.text`, `CLIEnvironment`, `CLIResult` and `CLIRunner.run`** (interactive prints the help until part 2; `sessions`, `chats` and `limits` return code 1 with `Not implemented yet.` until their tasks). `CLIHelp.text`, exactly:

```
Workdeck in the terminal: chats, sessions and limits of your agents.

Usage:
  workdeck                       Open the interactive view
  workdeck chats [--all] [--account NAME]
  workdeck sessions
  workdeck limits
```

  `main.swift`: `let result = await CLIRunner.run(Array(CommandLine.arguments.dropFirst()), environment: .standard())`, write `out` to stdout and `err` to stderr, `exit(result.code)`.
- [ ] **Step 3: Add the target to the project** as listed under Files.
- [ ] **Step 4: Run `-only-testing:WorkdeckTests/CLICommandTests`, then build and try it.** `make build`, then `./build/Build/Products/Release/Workdeck.app/Contents/Helpers/workdeck --help`. Expected: the help text; `codesign -dv` on the file shows `Identifier=com.appcreators.workdeck.cli`; `scripts/release/check-signatures.sh build/Build/Products/Release/Workdeck.app J55BY69CVU` prints `all code signed by J55BY69CVU` (the Release workflow runs the same check on its archive, so it needs no change: archiving the app builds and signs every embedded target).
- [ ] **Step 5: Commit** `feat(cli): add the workdeck command with its help`.

### Task 5: `workdeck sessions`

**Files:**
- Create: `CLIKit/CLIText.swift`, `CLIKit/CLISessions.swift`
- Modify: `CLIKit/CLIRunner.swift`
- Test: `WorkdeckTests/CLI/CLITextTests.swift`, `WorkdeckTests/CLI/CLISessionsTests.swift`

**Interfaces:**
- Consumes: `ClaudeSessionStore(…, ownsFiles: false)`, `ClaudeSessionStore.displayOrder`, `TranscriptInterruptReader.standard(home:)`.
- Produces:
  - `enum CLIText` with `static func sanitized(_ text: String) -> String` (drops U+0000–U+001F, U+007F, U+0080–U+009F; a tab or newline becomes a space), `static func displayWidth(_ text: String) -> Int` (`wcwidth` per scalar, negative counted as 0), `static func truncated(_ text: String, to width: Int) -> String` (ends in `…` when cut), `static func padded(_ text: String, to width: Int) -> String`, `static func age(_ interval: TimeInterval) -> String` (`now` under a minute, then `12m`, `3h`, `6d`).
  - `enum CLISessions { static func live(in environment: CLIEnvironment) -> [ClaudeSession]; static func lines(_ sessions: [ClaudeSession], now: Date) -> [String] }`

- [ ] **Step 1: Write the tests**

```swift
// CLITextTests
@Test func sanitizedDropsControlCharacters() {
    #expect(CLIText.sanitized("Fix\u{1B}]0;pwned\u{07} bug\nnow\u{9B}2J") == "Fix]0;pwned bug now2J")
}
@Test func widthCountsWideCharacters() { #expect(CLIText.displayWidth("日本") == 4); #expect(CLIText.displayWidth("é") == 1) }
@Test func truncatedFitsTheWidth() { #expect(CLIText.truncated("Migrate auth tokens", to: 10) == "Migrate a…") }
@Test func ages() {
    #expect(CLIText.age(30) == "now"); #expect(CLIText.age(12 * 60) == "12m")
    #expect(CLIText.age(3 * 3600) == "3h"); #expect(CLIText.age(6 * 86400) == "6d")
}

// CLISessionsTests
@Test func linesShowStatusProjectAccountAndAgents() {
    let lines = CLISessions.lines([
        session("a", cwd: "/p/Workdeck", status: .working, action: "Edit NotesPanel.swift", agents: 2),
        session("b", cwd: "/p/api-server", status: .waiting, instance: "work"),
        session("c", cwd: "/p/landing", status: .idle, since: fixedNow.addingTimeInterval(-12 * 60), agent: .codex),
    ], now: fixedNow)
    #expect(lines == [
        "✻ Workdeck      main   working · Edit NotesPanel.swift  ✦2",
        "◐ api-server    work   waiting for you",
        "· landing       codex  idle · 12m",
    ])
}
@Test func noSessionsPrintsEmptyLine() { #expect(CLISessions.lines([], now: fixedNow) == ["No live sessions."]) }
@Test func missingSessionsFolderIsNotCreated() async {
    let environment = CLIEnvironment.test()
    let result = await CLIRunner.run(["sessions"], environment: environment)
    #expect(result.out == "No live sessions.\n")
    #expect(!FileManager.default.fileExists(atPath: environment.sessionsDirectory.path))
}
@Test func liveReadsBothAgentsWithoutDeletingFiles() async { /* a live Claude session and a dead one, a live Codex session; expect both live ones in display order and the dead one's file still there */ }
```

  Columns, one space apart: mark, project padded to 13, account padded to 6, status; `✦N` two spaces after the status when agents run. Marks: `✻` working or compacting, `◐` waiting, `·` idle. Status: `working` (plus ` · <action>` when there is one), `waiting for you`, `idle · <age since>`, `compacting`. Account: `codex` for Codex, else the session's `instance` or `main`. Project and action go through `CLIText.sanitized`.
- [ ] **Step 2: Implement `CLIText` and `CLISessions`.** `live(in:)` builds two stores with `ownsFiles: false` (Claude Code with `TranscriptInterruptReader.standard(home:)`; Codex with `agent: .codex, oneSessionPerProcess: false`), calls `reload()` once each (never `startWatching()`, which creates the folder), and merges `sessions` by `ClaudeSessionStore.displayOrder`. Wire `sessions` in `CLIRunner`.
- [ ] **Step 3: Run `-only-testing:WorkdeckTests/CLITextTests -only-testing:WorkdeckTests/CLISessionsTests`.** Expected: PASS.
- [ ] **Step 4: Commit** `feat(cli): list live sessions`.

### Task 6: `workdeck chats`

**Files:**
- Create: `CLIKit/CLIChats.swift`
- Modify: `CLIKit/CLIRunner.swift`
- Test: `WorkdeckTests/CLI/CLIChatsTests.swift`

**Interfaces:**
- Consumes: `ClaudeInstanceStore(defaults:home:)`, `ChatLinkStore(defaults:)`, `ChatIndex().scan(_:links:)`, `ChatIndex.recentPeriod`, `CLISessions.live(in:)`, `CLIText`.
- Produces: `enum CLIChats { static func filtered(_ chats: [ChatSummary], all: Bool, account: String?, now: Date) -> [ChatSummary]; static func lines(_ chats: [ChatSummary], live: Set<String>, now: Date, showTitles: Bool) -> [String]; static func run(all: Bool, account: String?, environment: CLIEnvironment) async -> CLIResult }`

- [ ] **Step 1: Write the tests**

```swift
@Test func terminalLinesShowTitleProjectAccountAgeAndTags() {
    let lines = CLIChats.lines([
        chat("c1", title: "Fix due date colors", project: "Workdeck", owner: "main", age: 120),
        chat("c2", title: "Migrate auth tokens", project: "api-server", owner: "main", linkedInto: ["work"], age: 86400),
        chat("c3", title: "Auth for usage API", project: "Workdeck", owner: "main", age: 12 * 86400, isSplit: true, projectExists: false),
    ], live: ["c2"], now: fixedNow, showTitles: true)
    #expect(lines == [
        "Fix due date colors                       Workdeck          main        2m",
        "Migrate auth tokens                       api-server        main+work   1d   open",
        "Auth for usage API                        Workdeck          main        12d  split · no folder",
    ])
}
@Test func pipedChatsHaveNoTitles() {
    let lines = CLIChats.lines([chat("c1", title: "Secret plan", project: "Workdeck", owner: "main", age: 120)], live: [], now: fixedNow, showTitles: false)
    #expect(lines == ["c1\tWorkdeck\tmain\t2m\t"])
}
@Test func chatsDropControlCharactersFromTitles() {
    let lines = CLIChats.lines([chat("c1", title: "Hi\u{1B}[2J", project: "W", owner: "main", age: 1)], live: [], now: fixedNow, showTitles: true)
    #expect(!lines[0].contains("\u{1B}"))
}
@Test func lastThirtyDaysUnlessAll() { /* chats at 29 and 31 days; filtered(all: false) keeps one, all: true keeps both */ }
@Test func accountFilterKeepsOwnAndLinkedChats() { /* owner work, linked into work, other: account "work" keeps the first two */ }
@Test func unknownAccountFails() async {
    let result = await CLIChats.run(all: false, account: "nope", environment: .test())
    #expect(result.code == 1)
    #expect(result.err == "No account named \"nope\". Accounts: main.\n")
}
@Test func noChatsPrintsEmptyLine() async {
    let result = await CLIChats.run(all: false, account: nil, environment: .test())
    #expect(result == CLIResult(out: "No chats in the last 30 days.\n", err: "", code: 0))
}
@Test func instancesComeFromTheAppsSettings() async { /* appDefaults with claudeInstances.list ["work"] and a chat in ~/.claude-work: listed with owner work */ }
```

  Terminal columns, two spaces apart: title truncated and padded to 40, project padded to 16, account (owner, then `+` and each linked instance) padded to 10, age padded to 3, then tags joined with ` · `: `open` (a live session has the chat's ID), `split`, `no folder`. Trailing spaces are trimmed. Piped: `id`, project, account, age, tags, tab-separated, no title. `--all` with nothing prints `No chats.`.
- [ ] **Step 2: Implement `CLIChats`** and wire `chats` in `CLIRunner`; `showTitles` is `environment.isTerminal`.
- [ ] **Step 3: Run `-only-testing:WorkdeckTests/CLIChatsTests`.** Expected: PASS.
- [ ] **Step 4: Commit** `feat(cli): list chats of every account`.

### Task 7: `workdeck limits`

**Files:**
- Create: `CLIKit/CLILimits.swift`
- Modify: `CLIKit/CLIRunner.swift`
- Test: `WorkdeckTests/CLI/CLILimitsTests.swift`

**Interfaces:**
- Consumes: `ClaudeUsageStore(fileURL:accountFile:clock:)` (`reload()`, `snapshot`, `currentWindows`, `age`), `WorkdeckPaths.snapshotURL(for:)`, `CodexSessionFiles.latestLimits(in:files:)`, `LimitsText.resetText`, `LimitsText.notStartedText`, `LimitsText.shortAge`.
- Produces: `struct CLILimitsBlock: Equatable { var name: String; var age: TimeInterval?; var windows: [UsageWindow]?  /* nil: no data yet */ }`; `enum CLILimits { static func blocks(in environment: CLIEnvironment) -> [CLILimitsBlock]; static func lines(_ blocks: [CLILimitsBlock], now: Date) -> [String] }`

- [ ] **Step 1: Write the tests**

```swift
@Test func blockShowsBarsPercentAndReset() {
    let lines = CLILimits.lines([CLILimitsBlock(name: "main", age: 120, windows: [
        UsageWindow(kind: .fiveHour, usedPercent: 62, resetsAt: fixedNow.addingTimeInterval(80 * 60)),
        UsageWindow(kind: .sevenDay, usedPercent: 41, resetsAt: thursdayNine),
    ])], now: fixedNow)
    #expect(lines == [
        "main                                       updated 2m ago",
        "  5h    ██████████░░░░░░  62%   resets in 1h 20m",
        "  week  ███████░░░░░░░░░  41%   resets Thu 09:00",
    ])
}
@Test func endedWindowsStartWithNextMessage() { /* snapshot with only a 7d window: the 5h line reads "  5h    starts with your next message" */ }
@Test func accountWithoutDataSaysSo() { #expect(CLILimits.lines([CLILimitsBlock(name: "work", age: nil, windows: nil)], now: fixedNow) == ["work", "  no data yet"]) }
@Test func anotherAccountsSnapshotIsHidden() { /* snapshot tagged "acc-2", the instance's .claude.json says "acc-1": blocks(in:) gives windows nil */ }
@Test func codexBlockOnlyWhenCodexIsThere() { /* no codexRoot folder: no Codex block; a session file with a token_count line: a "Codex" block */ }
```

  Header: the name padded to 43, then `updated <LimitsText.shortAge>`; just the name without data. Window line: two spaces, label (`5h`, `week`) padded to 6, the bar (16 cells, `round(percent / 100 * 16)` filled `█`, the rest `░`), a space, percent right-aligned to 3, `%`, three spaces, `LimitsText.resetText`. A blank line between blocks. One block per instance from `ClaudeInstanceStore`, then `Codex` when `codexRoot` exists.
- [ ] **Step 2: Implement `CLILimits`** and wire `limits` in `CLIRunner`.
- [ ] **Step 3: Run `-only-testing:WorkdeckTests/CLILimitsTests`.** Expected: PASS.
- [ ] **Step 4: Commit** `feat(cli): show plan limits of every account`.

### Task 8: The link in `~/.local/bin`

**Files:**
- Modify: `site/install.sh` (new `link_command` after `swap_app`, before opening the app)
- Modify: `scripts/release/test_install.py`
- Create: `Workdeck/Core/CommandLineTool/CommandLineToolLink.swift`, `Workdeck/Core/CommandLineTool/CommandLineToolController.swift`, `Workdeck/Core/CommandLineTool/CommandLineToolRow.swift`
- Modify: `Workdeck/App/SettingsView.swift` (the General section, after **Launch at login**), `Workdeck/App/AppDelegate.swift` (create the controller)
- Test: `WorkdeckTests/CommandLineToolTests.swift`

**Interfaces:**
- Consumes: `ProcessRunning` / `SystemProcessRunner` (for the login shell's `PATH`).
- Produces:
  - `enum CommandLineToolLinkStatus: Equatable { case installed, missing, otherCopy(String), foreignFile }`
  - `struct CommandLineToolLink { let linkURL: URL; let toolURL: URL; func status() -> CommandLineToolLinkStatus; func install() throws }`, `static func standard(home: URL, bundle: Bundle) -> CommandLineToolLink` (`~/.local/bin/workdeck` → `<bundle>/Contents/Helpers/workdeck`)
  - `@Observable final class CommandLineToolController { private(set) var status: CommandLineToolLinkStatus; private(set) var pathHint: Bool; func refresh() async; func install() async }`

- [ ] **Step 1: Write the Swift tests**

```swift
@Test func missingLinkIsMissing() { #expect(link().status() == .missing) }
@Test func installCreatesFolderAndLink() throws { let l = link(); try l.install(); #expect(l.status() == .installed) }
@Test func linkIntoAnotherCopyIsOtherCopyAndInstallFixesIt() throws {
    /* symlink to /Volumes/X/Workdeck.app/Contents/Helpers/workdeck: .otherCopy(that path); install() re-points it: .installed */
}
@Test func foreignFileIsNeverReplaced() throws {
    /* a regular file at the link path: .foreignFile; install() throws; the file is unchanged */
}
@Test func pathHintWhenLoginPathLacksTheFolder() async { /* fake runner prints "WORKDECK_PATH=/usr/bin:/bin": pathHint true; with the folder in it: false */ }
```

  The login shell is `/bin/zsh -ilc 'print -r -- "WORKDECK_PATH=$PATH"'` with a 5-second timeout; the line starting `WORKDECK_PATH=` is read, anything else the user's startup files print is ignored; no answer means no hint.
- [ ] **Step 2: Implement the link, the controller and the row.** The row, under **Launch at login** (spec §4):
  - installed: `LabeledContent("Command Line Tool")` with `~/.local/bin/workdeck` and `✓ Installed`; with the PATH hint a secondary line `~/.local/bin is not on your PATH. Add export PATH="$HOME/.local/bin:$PATH" to ~/.zshrc.`
  - missing: `Run Workdeck from a terminal, also over SSH.` and **Install**
  - other copy: `Points to another copy of Workdeck.` and **Fix**
  - foreign file: `~/.local/bin/workdeck is another program; Workdeck leaves it alone.`, no button
  `refresh()` runs when Settings opens.
- [ ] **Step 3: Run `-only-testing:WorkdeckTests/CommandLineToolTests`.** Expected: PASS.
- [ ] **Step 4: Write the script tests.** `run_script` gets `bin_dir` (default `self.tmp / "bin"`, passed as `WORKDECK_BIN_DIR`) and `path` (default `"/usr/bin:/bin:/usr/sbin:/sbin"`, passed as `PATH`). New tests, skipped like the others without a team-signed build:
  - `test_install_links_the_command`: after install, `bin/workdeck` is a symlink to `<install_dir>/Workdeck.app/Contents/Helpers/workdeck`; stdout has `==> Linked the workdeck command: <bin>/workdeck`.
  - `test_install_keeps_a_file_it_did_not_link`: a regular file there stays byte for byte; stderr has `Warning: <bin>/workdeck exists and is not Workdeck's; left as it is.`
  - `test_path_hint_when_bin_dir_is_not_on_path`: stdout has `    <bin> is not on your PATH. Add this line to ~/.zshrc:` and `      export PATH="$HOME/.local/bin:$PATH"`; with `bin` on `path`, neither.
  - `test_tmux_hint_when_tmux_is_missing`: stdout has `==> Chats you start from workdeck keep running after SSH disconnects` and `    only with tmux. Install it with: brew install tmux`; with a fake executable `tmux` in a folder on `path`, neither.
  - `test_team_signed_release_installs`: its expected lines gain the link line and both hints, after `==> Installing to …`.
- [ ] **Step 5: Implement `link_command` in `install.sh`.** `BIN_DIR="${WORKDECK_BIN_DIR:-$HOME/.local/bin}"`; nothing when the installed app has no `Contents/Helpers/workdeck` (an older release); a regular file at the link stays, with the warning; otherwise `mkdir -p` and `ln -sfn`. The displayed path replaces `$HOME` with `~`. Update the comment at the top ("What it does") with step 6 and `WORKDECK_BIN_DIR` under "For testing".
- [ ] **Step 6: Run `make build`, then `python3 -I scripts/release/test_install.py`.** Expected: PASS, the link tests included (they skip without a team-signed build).
- [ ] **Step 7: Run the full suite** (checkpoint 2 of 3). Expected: `** TEST SUCCEEDED **`.
- [ ] **Step 8: Commit** `feat(cli): link the workdeck command into ~/.local/bin`.

### Task 9: Docs, changelog and a check over SSH

**Files:**
- Create: `docs/cli.md`
- Modify: `docs/install.md`, `README.md` (Features), `site/index.html` (matching text), `CHANGELOG.md`, `CLAUDE.md` (Architecture: `AgentCore/`, `CLIKit/`, `WorkdeckCLI/`, the moved files' new homes; Build and Test unchanged), `docs/testing.md`

- [ ] **Step 1: Write `docs/cli.md`**: what `workdeck` is, the three commands with sample output, titles only on a terminal, where its data comes from (spec §7.1), the link and `PATH`, troubleshooting (no data yet: connect the status line in the app; no sessions: connect Session hooks). The interactive view, tmux and `/lid` are marked as coming.
- [ ] **Step 2: Update the other docs.** `docs/install.md`: the link, the PATH line, removing `~/.local/bin/workdeck` when uninstalling. README Features: one line, `workdeck` in a terminal lists your chats, sessions and limits, also over SSH; the same sentence in `site/index.html`. `CHANGELOG.md`, `### New` under Unreleased: `The workdeck command lists your Claude Code chats, live sessions and plan limits in a terminal, also over SSH. The installer links it into ~/.local/bin; Settings → General installs it for other setups.` `docs/testing.md`: a "Command line" section with the steps below.
- [ ] **Step 3: Run `python3 -I scripts/release/test_install.py`.** Expected: `test_page_and_readme_share_the_command` and the rest pass.
- [ ] **Step 4: Check over SSH on this Mac.** Remote Login on (System Settings → General → Sharing, only this user), `make install`, Settings → General → **Install**, then `ssh localhost` and in that shell `workdeck chats`, `workdeck sessions`, `workdeck limits`, `workdeck chats | cat`. Expected: the same figures as the popover and the Chats window; titles in `workdeck chats`, none through `cat`; no folder created under `~/Library/Application Support/Workdeck` by the commands. Note in the report whether `UserDefaults(suiteName:)` read the instance list over SSH (spec §11 probe 3). Turn Remote Login off afterwards if it was off before.
- [ ] **Step 5: Commit** `docs(cli): document the workdeck command`. (The full suite runs once more in the final review, checkpoint 3 of 3.)
