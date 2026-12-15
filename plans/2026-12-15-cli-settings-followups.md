# CLI Settings Follow-ups Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close what the CLI settings whole-branch review left open: small doc and test fixes, steadier timing tests, and the link rule's check-then-use window.

**Architecture:** Tasks 1 and 2 change tests and docs only (production code only if a test exposes a real bug). Task 3, the link rule's race, is added to this plan after its design is approved.

**Tech Stack:** Swift 6, Swift Testing, xcodebuild.

**Spec:** `specs/2026-12-14-cli-settings-design.md` (§6.3, the link rule). Findings: the whole-branch review of `8b16fd8..f45ef8f` and its fix-wave re-review; `TODO.md` ("Steadier timing tests", "Close the check-then-use window of the app link's link rule").

## Global Constraints

- `CLAUDE.md` binds: Swift 6 strict concurrency, `MainActor` default isolation in the app, Swift Testing, `makeTestDefaults()` for test defaults, English only, no third-party dependencies.
- Commits: Conventional Commits, header at most 72 characters, no `Co-Authored-By`, no mention of Claude or AI tools.
- Tests: targeted suites per task with `-only-testing:WorkdeckTests/<Suite>`; the full suite only where a step says so.
- Never weaken what a test proves to make it pass: a deadline test still proves the deadline cuts a slow peer off; only how long it waits for that to happen may grow.

## Review Focus

- A timing test that passes under load because its assertion no longer checks anything (an upper bound so wide the deadline could be missing).
- A condition-based wait that never times out and hangs the suite when the condition never holds.

---

### Task 1: Small fixes from the review

**Files:**
- Modify: `docs/testing.md` (row G4 of "Settings, Accounts and Updates From the Terminal Checklist")
- Modify: `WorkdeckCLI/CLIKit/` file that declares `CLISettings.olderApp`; tests in `WorkdeckTests/CLI/` that use it
- Test: `WorkdeckTests/CommandLineTool/LinkedFileRuleTests.swift`

- [ ] **Step 1: G4's setup.** In row G4's Steps, Homebrew's tmux is moved aside in both places it can be: `mv /opt/homebrew/bin/tmux /opt/homebrew/bin/tmux.off` and, if it exists, `mv /usr/local/bin/tmux /usr/local/bin/tmux.off`, both moved back afterwards. Keep the sentence that a `PATH` without tmux hides nothing.
- [ ] **Step 2: One name for the older-app text.** Remove `CLISettings.olderApp` (an alias of `AppLinkError.olderApp` that only tests use); the tests use `AppLinkError.olderApp`. The text stays `This Workdeck is older than the workdeck command. Restart Workdeck, then try again.` and one test still pins it.
- [ ] **Step 3: Two link rule tests**, in a temporary home folder like the file's other tests:
  - `aProtectedFolderThatIsALinkIsRefusedByAnotherSpelling`: `~/Documents` is itself a symbolic link (to a folder inside the temporary home); `~/.claude/settings.json` links to `~/Documentſ/settings.json` (U+017F). `refusal(for:home:)` names `~/Documents`.
  - `aRelativeTargetByAnotherSpellingIsRefused`: `~/.claude/settings.json` links to the relative `../Documentſ/settings.json`. Refused, naming `~/Documents`.
  If either fails, fix `LinkedFileRule` and keep the fix minimal.
- [ ] **Step 4: Run** `LinkedFileRuleTests`, `CLISettingsTests`, `SettingsScreenTests`, `EffectRunnerTests`, `TmuxRunnerTests`. Expected: all pass.
- [ ] **Step 5: Commit** (for example `test(app): pin the link rule for odd spellings of linked folders`, plus a `docs:` commit for G4 if kept apart).

### Task 2: Steadier timing tests

**Files:** the tests named below; production code only if a test exposes a real bug (report it first).

Known flaky under a loaded full run, passing alone: the `SecurityCLI` tests, `AppLinkServerTests`' deadline tests (`slowClientTimesOut` and any other that measures the server's 2 s read timeout or 5 s write deadline), `HelperClientTests`' timing tests, `NotchPresenterTests.aHoveredRecapRestartsItsCountdown`.

- [ ] **Step 1: Reproduce under load.** Saturate the CPU (one `yes > /dev/null` per core, started in the background, their PIDs recorded) and run those suites; record which tests fail and how. Stop exactly the PIDs you started.
- [ ] **Step 2: Fix each failing test.** Replace a fixed sleep with a wait for the condition (poll with a short interval and a generous overall limit that fails the test with a clear message, never an unbounded wait), or widen a bound that measures the scheduler rather than the code. A deadline test keeps proving the deadline: the peer is still cut off, and not before the deadline.
- [ ] **Step 3: Verify under load.** The same suites pass three times in a row under the same load. Then one full-suite run without load passes.
- [ ] **Step 4: Commit** (for example `test: wait for conditions in timing tests instead of fixed sleeps`).
- [ ] **Step 5: TODO.** Remove the "Steadier timing tests" entry from `TODO.md` in the same commit or a `docs:` commit after it.

### Task 3: Close the two channels of the link rule's check-then-use window

Decided by the user on 2026-12-15 (spec §6.3, "Check, then use"): close only the places where a file's content goes back to the command; the rest is accepted and recorded in `TODO.md`. Inventory of the accesses: `.superpowers/sdd/2026-12-15-cli-settings-followups/task-3-inventory.md` (git-ignored; read §3.1, §3.3, §3.5 and §5).

**Files:**
- Modify: `Workdeck/Core/CommandLineTool/LinkedFileRule.swift` (expose the resolved path)
- Create: `Workdeck/Core/CommandLineTool/LinkSafeRead.swift`
- Modify: `Workdeck/Core/CommandLineTool/AppSettingsLink.swift` (`review`'s answer, `report()`'s emails, `addAccount`'s folder)
- Modify: `Workdeck/Features/ClaudeCode/Instances/InstanceAccountReader.swift` (decode from bytes as well as from a file, one decoder)
- Test: `WorkdeckTests/CommandLineTool/LinkSafeReadTests.swift`, the `AppSettingsLink` tests, `LinkedFileRuleTests`
- Modify: `TODO.md`, `CLAUDE.md` (the `LinkedFileRule` sentence of the architecture section)

**Interfaces:**
- `LinkedFileRule.resolve(_ url: URL, home: URL) -> Resolution` where `enum Resolution { case allowed(realPath: String); case refused(String) }`: the same walk and texts as `refusal(for:home:)`, which becomes `resolve`'s refused text (no second walk); `realPath` is the walk's `.reached` path, every link replaced by its target.
- `LinkSafeRead.data(at url: URL, home: URL) -> LinkSafeRead.Outcome` where `enum Outcome: Equatable { case bytes(Data); case missing; case refused(String) }`: resolves with the rule, then opens `realPath` with `O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC` and reads it whole. `ENOENT` → `.missing`; a link met by the open (`ELOOP`) or any other failure → `.refused` with the changed text below. `nonisolated`.
- Changed text: `"\(LinkedFileRule.displayPath(path, home: home)) changed while Workdeck read it. Try again."`

- [ ] **Step 1: Tests for `LinkSafeRead`** (temporary home, like `LinkedFileRuleTests`): a plain file → `.bytes`; a missing file → `.missing`; a link inside home → `.bytes` of the target; a link into `~/Documents` → `.refused` with the rule's text; the open step refuses a path that contains a link (call the open on a path whose folder is a link, as a race would leave it: expect the changed text, not the target's bytes).
- [ ] **Step 2: Implement** `resolve` and `LinkSafeRead`. `LinkedFileRuleTests` keep passing unchanged.
- [ ] **Step 3: `review` answers only what it can read again.** After `planReview` returns changes and before the answer is built, each change's file is read with `LinkSafeRead` (`change.url`); the answer is built only when every read gives exactly `change.original` (`.missing` matches `nil`). Otherwise the answer is the failure with the changed text (or the rule's text when the read is `.refused` by the rule) and no diff block leaves the app. Tests: a planner fake whose `original` differs from the file on disk → the changed text, no blocks; equal → the diff as today; a file that became a link into `~/Documents` after planning → refused, no blocks.
- [ ] **Step 4: `settings` reads the emails when it answers.** `report()` takes each account's email from a `LinkSafeRead` of its `accountFile`, decoded by `InstanceAccountReader` from those bytes, not from `instances.accounts`; `.missing` or `.refused` → no email (not signed in), as `unreadAccounts` does today. Keep `unreadAccounts` where `account-add` and the skip sets use it. Tests: the cached email differs from the file's → the file's is answered; `.claude.json` linked into `~/Documents` → no email.
- [ ] **Step 5: `account-add`'s folder.** Before `addWithoutSignIn`, `AppSettingsLink.addAccount` makes sure `~/.claude-<name>` is a real folder: when nothing is there, create it with `mkdir(path, 0o700)` (which never follows a link at the last component); when something is there, `lstat` must show a directory (a link was already refused by `accountFolderRefusal`; anything else is refused with that same text). The window's Add is unchanged. Tests: missing → a real folder; an existing folder → accepted; an existing file → refused.
- [ ] **Step 6: Docs.** `CLAUDE.md`: in the `LinkedFileRule` sentence, add that `review` reads the planned files again without following links (`LinkSafeRead`) and answers only the bytes the plan was made from, and `settings` reads emails that way. `TODO.md`: replace "Close the check-then-use window of the app link's link rule" by an entry for what is left: the other reads and writes of the command's requests still follow links between check and use (inventory: `ClaudeSettingsFile`, `ShellAliasFile`, `.claude.json` readers, `ChatIndex`, `StatusLineConfig`, instance folders), and Workdeck's own connects at launch and when an account is added follow links for every account (and back the target up beside the link), which any process of the user can trigger by restarting Workdeck; decide whether automatic connects should skip a `settings.json` that links into protected folders.
- [ ] **Step 7: Run** `LinkSafeReadTests`, `LinkedFileRuleTests`, the `AppSettingsLink` and `AppLinkHandler` suites, `InstanceAccountReader` tests if any. Expected: all pass.
- [ ] **Step 8: Commit** (`fix(app): read the review's files again without following links`, and the docs).
