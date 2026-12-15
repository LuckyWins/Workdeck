# Workdeck — Settings and Accounts From the Command Line

**Date:** 2026-12-14
**Status:** Approved
**Builds on:** `specs/2026-12-09-cli-design.md` (the CLI spec; its screens, the app link in §7.3, tmux in §5.5). `TODO.md` item 21.

## 1. Intent

The user works on a Mac mini over SSH from a MacBook (CLI spec §1). Part of Workdeck can be changed only in its Settings window today: whether the status line and session hooks are connected, the extra Claude Code accounts (instances), whether Terminal chats run in tmux, the Closed-Lid battery floor, and which account a project opens on. Over SSH none of that is reachable, so adding an account or reconnecting hooks means walking to the Mac. The user wants those settings in the interactive `workdeck`, and wants to update Workdeck from it the way `claude update` updates Claude Code.

Decided with the user (2026-12-14):

- **Interactive:** a `/settings` screen in the `workdeck` view, like the Settings window. No scripting commands for settings (`workdeck update` is the one command, §5.6).
- **The list (§3), approved item by item.** Everything tied only to the app's interface stays out: the notch, quick notes, Reminders.
- **Updates in the CLI**, as in Claude Code: a line on Home when one is available, `/update`, and `workdeck update`.
- **Default Account** of a project can be set from `/chats`.
- **Every change goes through the running app** (§4, approach A); **updates install the way `install.sh` does** (§4, approach U2).
- **Screens as played back on 2026-12-14** (§5).

Calls made while writing this down, not asked of the user, are marked **(my call)**.

## 2. Goals, Non-Goals, Anti-Goals

**Goals**

- Change every setting of §3 from `workdeck`, over SSH or at the Mac, with the same effect as the Settings window: the window shows the change at once, the same checks and texts apply.
- Add, sign in and remove Claude Code accounts, signing in over SSH too.
- Connect and disconnect the status line and session hooks after reviewing the same diff the app shows.
- See when an update is available and install it from the terminal.

**Non-Goals**

- The notch, quick notes and Reminders settings, the demo, Copy Diagnostics, Send Feedback, the Instances window (compare, copy), VS Code setup for an account, the release notes, links that open Finder or a browser.
- Commands for scripts (`workdeck set …`, `--json`).
- Settings with Workdeck not running: the CLI starts it (§5.7).
- Installing a version other than the newest, or going back to an older one.

**Anti-Goals**

- A second implementation of what the app does. The CLI asks; the app's controllers do it.
- A setting changed behind the app's back: the window must never show a stale value.
- Secrets in the terminal: the diff is masked in the app before it is sent, exactly as in the window.
- The app link becoming a way to run commands, or to reach files the client names or points at (§6.3).

## 3. What Is In

| Setting (the window's label) | Section | In the CLI |
|---|---|---|
| Launch at login | General | change |
| Closed-Lid Mode: Turn off below | Closed-Lid Mode | change (10–50 %, steps of 5) |
| Helper | Closed-Lid Mode | show |
| Status line: Connect… / Disconnect… | Claude Code · Limits | change, after the diff |
| Fetch usage from Anthropic (unofficial) | Claude Code · Limits | change |
| Session hooks: Connect… / Disconnect… | Claude Code · Sessions | change, after the diff |
| Run Terminal chats in tmux | Claude Code · Sessions | change (disabled without tmux, as in the window) |
| Instances: Add Instance…, Sign In…, Remove… | Instances | change (called accounts in the CLI, as in `/chats`) |
| An instance's account and connection line | Instances | show |
| Session hooks: Connect… / Disconnect… | Codex | change, after the diff |
| Version, Check for Updates / Install | About | show; install through §5.6 |
| Default Account of a project | Chats window | change, in `/chats` |

Everything else in Settings stays out (§2).

## 4. Approaches

**Settings.** Considered:

- **A. Everything through the app (chosen).** The CLI sends a request over the app's socket; the app does it with the controllers behind the Settings window. One place for the logic; the window updates at once. Costs a larger app link (§6), with a security review, and needs the app running (the CLI starts it).
- **B. The CLI writes, the app watches.** Works without the app, but connecting hooks, the `~/.zshrc` alias and the reviewed diff would run in two processes writing the same files, and Launch at login can only be changed by the app anyway. The app keeps its settings in memory today and would have to learn to watch for outside changes.
- **C. Mixed:** plain values written by the CLI plus a "reload" signal, actions over the socket. Two mechanisms to save a few requests.

**Updates.** Considered:

- **U1. Sparkle in the app, without its window.** Needs a custom Sparkle user driver, and works only while the app is running and responsive.
- **U2. The way `install.sh` does it (chosen).** The CLI runs the same script the site serves, bundled in the app: the newest version from the same feed, the team-signature check, the restart that keeps Closed-Lid Mode. Works even when the app hangs or is not running (SIGTERM still quits a hung app: `RestartSignal`), which is when an update over SSH matters most; the script is tested already; no new app link request.

## 5. Screens

The CLI spec's general rules hold (§5 there): inline frame, ↑↓ move, ⏎ acts, Esc back, Ctrl-C quits; questions are the numbered boxes of its §5.4.

### 5.1 Settings

`/settings`, a new command in the menu: `/settings    Workdeck settings and accounts`, between `/lid` and `/new`.

```
 Settings

 General
 › Launch at login                              ● on
   Closed-Lid Mode: turn off below               20%
   Helper                                  ✓ approved

 Claude Code
   Status line                             connected
   Session hooks                           connected
   Fetch usage from Anthropic (unofficial)     ○ off
   Run Terminal chats in tmux                   ● on

 Accounts
   main   me@example.com
   dev    dev@example.com     Limits ✓ · Sessions ✓
   + Add account…

 Codex
   Session hooks                       not connected

 Workdeck 1.8.0 · 1.9.0 is available · /update

 ↑↓ move · ⏎ change · esc back
```

- The screen asks the app for its state on opening, after every change and when it comes back from a sign-in (§5.4); it shows `Asking Workdeck…` until the first answer, like `/lid`.
- **Rows that only show** (Helper, the version line) are skipped by ↑↓.
- **Helper**, the four states of the window's row: `✓ approved`; `needs approval`; `installed on first use` (not registered yet); or the app's unavailable text. With `needs approval` the `/lid` line appears under it: `Approve Workdeck's helper in System Settings › General › Login Items on this Mac.`
- **Accounts:** the instance name, the signed-in email (`not signed in`, dimmed, otherwise) and, for the extra accounts only, the app's connection line (`connectionSummary`: `Limits ✓ · Sessions ✓`, `Not connected` or its error), as in the window. Emails, names and every text from the app have control characters removed before printing.
- **Codex:** always shown, as the window's section is: with Codex not found the row reads `not found` next to the hooks state, and Connect and Disconnect stay possible, as there.
- **The version line:** Workdeck's version and, when the app remembers an available update newer than this build (§5.6), `· X is available · /update`.

### 5.2 Switches and Choices

- **Launch at login, Run Terminal chats in tmux:** ⏎ flips the switch at once; no question.
- **Fetch usage from Anthropic (unofficial):** turning it off is at once. Turning it on first shows the window's text next to that switch (terms of service, the Keychain token) in a numbered box, `1. Turn on` / `2. Cancel` **(my call: the window always shows that text beside the switch, so the CLI shows it before the switch turns on)**.
- **Launch at login refused:** the app answers with a text, shown under the row **(my call: the app has no text for it today)**: when macOS wants approval (`SMAppService.Status.requiresApproval`), `Approve Workdeck in System Settings › General › Login Items on this Mac.`; when registering or unregistering throws, `macOS didn't allow it: <the error's description>.`; when it returns without an error and the switch is still not as asked, `macOS didn't turn it on.` or `macOS didn't turn it off.` The window's own row is unchanged.
- **Run Terminal chats in tmux without tmux:** the row is dimmed with `Needs tmux: brew install tmux`, and ⏎ does nothing, as the disabled switch in the window.
- **Closed-Lid Mode: turn off below:** ⏎ opens a numbered box with the window's values (`10%` … `50%`), the current one marked; ⏎ picks, Esc keeps it.

### 5.3 Connecting and Disconnecting

⏎ on Status line or Session hooks (Claude Code or Codex) asks the app for the diff of Connect (when not connected) or Disconnect (when connected), and shows it:

```
 Connect the status line

 main · ~/.claude/settings.json
     "model": "opus",
 +   "statusLine": {
 +     "command": "'/Applications/Workdeck.app/Contents/Helpers/workdeck-statusline'",
 +     "type": "command"
 +   },
     ⋯ 3 unchanged lines
 dev · ~/.claude-dev/settings.json
 + {
 ⋯

 Your own status line keeps running: Workdeck chains it.

 ↑↓ scroll · ⏎ connect · esc cancel
```

- One part per file, main first, then the accounts by name (the window's tabs, in its order). Lines carry the window's prefixes (`SettingsReviewText.prefix`) and unchanged runs fold with its `unchanged(_:)` text; no line numbers, as in the window. `+` lines green, `-` red when colour is on.
- Per file, under its header, the window's per-file notes: `SettingsReviewText.reformatted` and `tooLarge`. Once, below the last file, the window's review explanation (`SettingsReviewText.explanation(for:)`, about the user's own status line).
- **⏎** asks a numbered box whose title is new text: `Connect the status line?`, `Disconnect the status line?`, `Connect session hooks?`, `Disconnect session hooks?`, `Connect Codex session hooks?`, `Disconnect Codex session hooks?`; the choices are the window's button title (`SettingsReviewText.confirmTitle`: `Connect` or `Disconnect`) and `Cancel`.
- **Confirming** sends the app what was shown (§6.2). If a file changed since, the app does not write: the screen shows the new diff with the window's line on top (`SettingsReviewText.changedSinceShown(for:)`: `<file> changed since this preview…`).
- **Nothing to write** (the files already say so): the app does what the window does in that case and the row simply changes; no diff is shown.
- **Planning failed** (a `settings.json` that is not valid JSON, a missing hook binary, a refusal of §6.3): no diff; the app's error text shows under the row, as the window shows it under its own.
- The window and the CLI each have their own review: a CLI request never opens, replaces or closes the window's. An error the planner records (an account's report, the hooks error) shows in the window too, since it is true of the file.

### 5.4 Accounts

⏎ on an account opens its actions, like a chat's (CLI spec §5.3):

```
 dev · not signed in
 › Sign In
   Remove…
 esc back
```

As in the window, **Sign In** is offered only for an extra account that is not signed in, and main has no actions (⏎ on it does nothing).

**+ Add account…** asks for the name in a question box with a text line (`Name`, the window's prompt `work` dimmed). Typing checks the name as the window does and shows its messages under the line (`Use lowercase letters, digits and hyphens, starting with a letter or digit.`, `An instance with this name exists.`, …). ⏎ with a valid name asks the app to add it: the folder `~/.claude-<name>` (an existing one is used as it is, within §6.3's rule), the `claude-<name>` alias in `~/.zshrc` with its backup, the account in the list, and the connections the app makes for a new account. The app does **not** open Terminal for the sign-in, as its own Add does: the CLI signs in, unless the folder is signed in already. Alias problems come back as the window's notes and show under the account (`Uses your existing claude-dev alias.`, `Could not update ~/.zshrc. Add this line yourself: …`).

**Signing in** (after Add, or Sign In) runs `claude` for that account, as the window's sign-in script does (`ShellCommand.claude(instance, in:)`), where the CLI runs chats (CLI spec §5.5): in a new session of Workdeck's tmux (a fresh UUID as its name) when tmux is installed, otherwise in this terminal. Claude Code asks to log in on its first start; otherwise the user types `/login`. When `claude` exits (or the user detaches), the CLI returns to `/settings`, which asks the app again and shows the email.

Over SSH without tmux (`SSH_CONNECTION` set and no tmux) the CLI does not start `claude` and says instead:

```
 Signing in over SSH needs tmux on this Mac: brew install tmux
 A login made in an SSH session can't be saved to the Keychain.
```

(An SSH login has no login Keychain; Workdeck's tmux server runs in the Mac's login session, where it has one: CLI spec §3.3.)

**Remove…** asks the window's question as a numbered box: `Remove dev?`, then `Workdeck removes the claude-dev alias and forgets this instance. The folder ~/.claude-dev and its login stay; to remove them, run claude-dev /logout and delete the folder.`, `1. Remove` / `2. Cancel`. If the alias could not be removed, the screen shows the window's text with the line to delete (`Workdeck could not edit ~/.zshrc. Delete this line from it:` and the line).

### 5.5 Default Account

In `/chats`, **→** on a project header opens the project's actions when there is more than one account (the window shows its picker only then):

```
 api-server
 › Default account…        work
 esc back
```

`Default account…` opens the account picker (CLI spec §5.4) with `None` first, then every account, the current one marked. Picking one asks the app to set it; the header's `default: work` follows. The window's picker shows the change at once.

### 5.6 Updates

**Home.** When the app remembers an available update (`UpdateController`'s `updates.available`; it has one after an automatic check, when the user turned automatic checks on, or after Check for Updates) and its build is newer than this command's app, Home shows one dim line above the hint line:

```
 Workdeck 1.9.0 is available · /update
```

The CLI reads that remembered value from the app's defaults (`AvailableUpdate` moves to `AgentCore/` so both decode it); it does not go to the network for it. A remembered update not newer than this build (it is cleared only at launch, on "not found" or on skip) shows nothing.

**`/update`** (in the command menu: `/update    Install the newest Workdeck`) checks the feed itself (§7), then:

- Newer version: a numbered box `Update Workdeck 1.8.0 → 1.9.0?`, `Workdeck on this Mac restarts. Chats in Workdeck's tmux keep running, and Closed-Lid Mode stays as it is.`, `1. Update` / `2. Cancel`. Confirming leaves the view and runs as `workdeck update` below; the view does not come back, since its own code has just been replaced.
- No newer version: `Workdeck 1.8.0 is up to date.` under the command line; the view stays.
- The newest version needs a newer macOS: the script's own refusal text (§7); the view stays.
- The feed cannot be read: `Couldn't check for updates: <reason>.`; the view stays.

**`workdeck update`** (a command without the interface, CLI spec §5.9): checks the feed, prints `Workdeck 1.8.0 is up to date.` and exits 0, or prints `Updating Workdeck 1.8.0 → 1.9.0…` and runs the install (§7), whose own lines follow; exit 0 when it installed, 1 when it failed or the release does not fit this Mac (the script's message stays on screen). It asks nothing, as `claude update` does: typing it is the decision. `workdeck --help` lists it: `  workdeck update                Install the newest Workdeck`.

### 5.7 When Workdeck Is Not Running

`/settings`, the Default Account picker and their requests need the app; they start it the way the tmux path does (`AppLinkClient.ensureApp`), showing `Starting Workdeck on this Mac…`. When it does not come up, the existing errors and texts apply (`.appDidNotStart`: `Workdeck didn't start…`, and the others of `AppLinkError`). `/update` and `workdeck update` do not need the app.

A running app older than the command answers a new request with `Unknown request.`; the CLI then says `This Workdeck is older than the workdeck command. Restart Workdeck, then try again.`

## 6. The App Link

### 6.1 Format

- Today a request is one word on one line (at most 64 bytes) and an answer one JSON line. A request becomes one JSON object on one line, `{"request":"<name>", …fields}`, of at most 1 KB. The four existing requests are sent as JSON with no fields; the CLI and the app ship together, so the app reads only the JSON form (an older running app is §5.7's case).
- Answers stay one JSON line; the CLI's cap on an answer grows from 16 KB to 1 MB, for diffs.
- **The app writes the whole answer.** Today it stops at the first short write on its non-blocking socket, and local sockets here buffer 8 KB each way, so any answer over about 16 KB would arrive cut off. The server keeps writing as the socket drains, until the answer is out or a deadline of 5 s passes (then it closes the connection); the connection's timeout covers the answering phase too.
- Every string the CLI prints from an answer has control characters removed, as today.

### 6.2 Requests

The existing four (`lid-status`, `lid-on`, `lid-off`, `start-tmux`), plus:

| Request | Fields | What the app does |
|---|---|---|
| `settings` | — | Refreshes the accounts' emails as the Instances section does when it appears, then answers with the state §5.1 shows: Launch at login, battery floor, the helper's state (four, §5.1), status line and session hooks connected and their errors, fetch usage, the tmux setting and whether tmux is installed, accounts (name, email, connection line, alias note), Codex found and its hooks, version and build. |
| `set` | `setting`: `launch-at-login`, `battery-floor`, `fetch-usage`, `tmux-chats`; `value`: Bool, or Int for the floor (one of `AppSettings.thresholdOptions`) | Does what the window's control does: `setLaunchAtLogin` (now answering §5.2's refusal text), `batteryThreshold` followed by `scheduleSafeguardCheck()` (what the window's `.onChange` adds), `setFetchFromAPI`, the tmux setting. Answers with the new state or the refusal. `tmux-chats` on without tmux is refused. |
| `review` | `kind`: `status-line`, `claude-hooks`, `codex-hooks`; `action`: `connect`, `disconnect` | Plans with the window's planners (`makeReview` for the status line, `makeHooksReview` for Claude's hooks, Codex's own), without opening, replacing or closing the window's review. Three answers: the files (account, display path, masked diff blocks, per-file notes), the explanation and a digest of the plan; "nothing to write", after doing what the window does then; or the error text when planning failed (the planners return `nil` for both today, so they report which). |
| `apply` | `kind`, `action`, `digest` | Plans again; when the digest matches, writes exactly that plan through `connect(reviewed:)` / `disconnect(reviewed:)` (which refuse a file that changed since); otherwise writes nothing and answers with the new review, marked as changed since shown. |
| `account-add` | `name` | Checks the name with `InstanceNameError.check`; adds the account as the window's Add does, without opening Terminal; answers with the account or the check's message. |
| `account-remove` | `name` | Removes it as the window's Remove does (never main); answers with the left-behind alias line, if any. |
| `default-account` | `project` (a project directory name), `account` (an instance name, or none) | Checks that `ChatIndex` lists the project among all chats (its cached scan, any age), then sets or clears it as the window's picker does. |

The digest is a SHA-256 over each planned file's account, path, original bytes and planned text, in order: it ties a confirmation to what was shown without sending the files back.

### 6.3 Security Review

The boundary is unchanged: the socket's folder is `0700`, the socket `0600`, the peer's uid must be the user's (`LOCAL_PEERCRED`), and the signed-`workdeck` check stays as defense in depth (CLI spec §7.3). What is new is that requests carry arguments and can change files. The review:

- **Nothing more than the user's own power.** Every new request changes only what the same user could change by hand: their app's settings in `UserDefaults`, `~/.zshrc`, `~/.claude*/settings.json`, `~/.codex/hooks.json`, a new `~/.claude-<name>` folder, their own login item. Nothing reaches the privileged helper, which is not changed.
- **No deputy for protected folders.** The app may hold privacy grants (TCC) that other processes of the user do not, and the settings files may be symbolic links, which the app follows (it reads and writes a link's target and backs it up next to the link). A process of the same user could plant `~/.claude-x/settings.json` pointing into `~/Documents` and ask `account-add x`, and the app would copy and change a file there. So, for requests from the app link only **(my call)**:
  - **The rule:** a symbolic link in the home folder, at any part of a path, is followed only when its target is inside the home folder and outside `~/Desktop`, `~/Documents`, `~/Downloads`, `~/Pictures`, `~/Movies`, `~/Music` and all of `~/Library` (iCloud Drive, cloud storage, other apps' containers, Mail, Messages, Safari) (Ruling R7). A target in one of those folders fails with `<path> links into <folder>, which macOS protects. Change it in Settings on this Mac.`; a target outside the home folder, a loop, or more links than macOS follows (32) fails with `<path> links outside your home folder. Change it in Settings on this Mac.` (`<path>` and `<folder>` with `~`). It is checked before anything is read. Only where a link leads is checked: the app's own files in `~/Library/Application Support/Workdeck` are fine.
  - `account-add` refuses an existing `~/.claude-<name>` that is a symbolic link: `~/.claude-x is a link; add this account in Settings on this Mac.` It checks the account's `settings.json` and `.claude.json` and `~/.zshrc` with the rule.
  - `review` and `apply` check every file they would read or write with the rule; `account-remove` checks the account's `settings.json`, its chained status line and `~/.zshrc`.
  - `settings` does not read an account's `.claude.json` that fails the rule: that account shows as not signed in. `default-account` does not look in an account whose `projects` folder fails the rule, and passes over transcripts that are links.
  - The window keeps following links as it does today.
  - **Check, then use (follow-up, 2026-12-15).** The rule checks a path, then the app's ordinary code opens it and follows links again, so a process of the same user could retarget a link in between. The two places where a file's content goes back to the command are closed: `review` reads every planned file again without following any link along the checked path (`O_NOFOLLOW_ANY` on the path the rule resolved) and answers only when those bytes equal what the plan was made from, else `<path> changed while Workdeck read it. Try again.`; `settings` reads each account's email the same way when it answers, not from what the app read earlier. `account-add` creates a missing `~/.claude-<name>` without following links, and refuses an existing one that is not a real folder: a link with the text above, anything else with `~/.claude-x is a file, not a folder. Remove it or choose another name.` Left as accepted (the user, 2026-12-15): the other reads and writes still follow links between check and use, and Workdeck's own connects at launch and when an account is added follow links for every account; any process of the user can restart Workdeck, so a full rework of the command's requests would not close that (`TODO.md`).
- **No command or path from the client.** The only client strings are an instance name (checked by `InstanceNameError.check`: lowercase ASCII letters, digits, hyphens, length-limited, so the folder and alias are built safely), a project directory name (must be one `ChatIndex` lists; stored in `UserDefaults` only), a fixed setting name, a value from a fixed set, a digest. Paths are derived by the app as the window derives them.
- **Writes are the reviewed ones.** `apply` writes only a plan whose digest the client saw, through the existing "still as reviewed" check; the diff the client sees is masked before it leaves the app.
- **Size and rate.** Requests are capped at 1 KB and answered one at a time per connection, with the existing connection limit and timeout (now covering the answer, §6.1).
- `CLAUDE.md`'s rule changes from "never add a fifth request" to the list above: a new request still needs its own security review.

## 7. Installing an Update

- `site/install.sh` is copied into `Workdeck.app/Contents/Resources/install.sh` by a build phase, so the app carries the very script the site serves (a test checks the two are the same bytes).
- The script gains `--check`: it reads the feed and, when the newest release fits this Mac (`check_release_fits`), prints its version and build on one line (`1.9.0 142`) and exits 0; when it does not fit, it prints its refusal and exits 1. It changes nothing. `test_install.py` covers both.
- **When an app is already in place** the script ends with `Workdeck $VERSION is installed.` only, without the first-install lines (`Next: click the Workdeck icon…`, `Updates install themselves from now on.`) **(my call: this changes the site's script for reinstalls through `curl … | bash` too, which is right for them as well)**; `test_install.py` covers it.
- The CLI compares the build `--check` printed with its own app's `CFBundleVersion` (the bundle that holds `Contents/Helpers/workdeck`). Newer: run the script with `/bin/bash` and no arguments, with `WORKDECK_*` variables removed from its environment, its output passed through. The script does the rest as for a first install: download, team-signature check, quit with SIGTERM (Workdeck's restart, so Closed-Lid Mode carries over), swap, link `~/.local/bin/workdeck`, open the app.
- The app must be `/Applications/Workdeck.app`, where the script installs. Run from any other copy, the CLI says `This workdeck belongs to <path>. Update the copy in /Applications, or build this one again.` and does nothing.
- Chats in Workdeck's tmux keep running: the tmux server is its own process (CLI spec §3.3). Plain Terminal chats are not touched.

## 8. Tests

- **Unit (Swift Testing, fakes):** request parsing and validation (every field, sizes, unknown names); the server writing a large answer through partial writes, and its deadline; the handler for each request against fake controllers, including the three `review` outcomes and the symbolic-link refusals of §6.3; the digest (same plan → same digest; any change → different); `apply` with a changed file; `set battery-floor` scheduling the safeguard check; `default-account` with an unknown project; the screens as pure functions (each state of §5.1–§5.6, the four helper states, Codex not found); the account name box's messages; the SSH-without-tmux refusal; `/update`'s four outcomes; `workdeck update`'s exit codes with a fake script runner; the Home line from a remembered update, newer and not newer.
- **Script:** `test_install.py` for `--check` (fits, does not fit) and the update ending; the bundled copy equals `site/install.sh`.
- **Manual, `docs/testing.md` (G1–G8):** G1 every switch from the CLI shows in the open Settings window; G2 Connect with the window's diff, and a file edited between diff and confirm; G3 Add an account over SSH and sign in through tmux; G4 the SSH-without-tmux refusal; G5 Remove, alias gone, folder kept; G6 Default Account from `/chats` shows in the window; G7 `workdeck update` from an older build over SSH (chats in tmux survive, Closed-Lid Mode stays on); G8 a running app older than the command (§5.7).

## 9. Docs and Changelog

- `docs/cli.md`: `/settings`, accounts, Default Account, `/update` and `workdeck update`.
- `CHANGELOG.md`, Unreleased → New: one line for colleagues (settings, accounts and updates from `workdeck`).
- `CLAUDE.md`: the app link's requests (§6.3's rule), the bundled `install.sh`.
- `docs/install.md`: updating from the terminal.

## 10. Risks and Probes

- **P1. A `/login` in Workdeck's tmux, attached over SSH, saves the login.** Expected, since chats there read the Keychain (CLI spec §11), but writing a new item has not been tried. **Passed on 2026-12-14:** a throwaway `CLAUDE_CONFIG_DIR` logged in inside Workdeck's tmux over `ssh localhost`, and Claude Code saved its Keychain item (`Claude Code-credentials-<hash>`), with no `.credentials.json` fallback.
- **P2. Launch at login from an app with no window in front.** Whether `SMAppService.mainApp.register()` shows a notification or reports `requiresApproval` there; §5.2's texts cover both.
- **P3. The CLI binary is replaced while it runs** (`workdeck update`): macOS keeps the running file open, so the process finishes; the check is that its last lines still print.

## 11. Left to the Builder

- Names of the new types, and where the shared pieces live: the review's diff blocks and texts must be readable by the CLI, so the pure parts of `SettingsReview/` (`LineDiff`, `DiffBlock`, `SettingsReviewText`) move to `AgentCore/`; the masking stays in the app.
- How the planners report "failed" apart from "nothing to write".
- The exact layout widths and the colours (the CLI spec's palette).
- How the settings state is cached between redraws.

## 12. Later

- Commands for scripts (`workdeck set …`) and `--json`.
- The Instances window's compare and copy.
- Running `/update` without leaving the view.
- A text in the window's own Launch at login row when macOS refuses it.
