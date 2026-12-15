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
