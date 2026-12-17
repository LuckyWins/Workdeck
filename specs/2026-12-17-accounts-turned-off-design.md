# Workdeck — Turning a Claude Code Account Off

**Status:** Implemented, 2026-12-17. Branch `feature/control-room` (done before Control Room part 3, after the notch's chat
names, `specs/2026-12-17-notch-chat-names-design.md`; the merge into `develop` is the user's call).

## 1. Intent

The user (2026-12-17) wants to turn a Claude Code account off for a while instead of removing it: it disappears from
the statistics and from every choice of an account to start or open a chat in, and comes back as it was when turned
on. Today the only way is Remove, which takes away the `claude-<name>` alias and makes Workdeck forget the account
(its folder and login stay), and Add brings it back.

**Goals:**
- One switch per account, in Settings → Claude Code (the accounts' list) and in `workdeck /settings`.
- Any account can be off, `main` too; at least one stays on (the user: "there must be at least one live account in
  the list"). `main` is always in the list, so the list is never empty.
- Off hides the account in Workdeck; turning it on shows everything again at once, with no sign-in and no review.

**Non-goals:** Codex (one account); changing what Remove does.

**Anti-goals:** turning an account off touching `~/.zshrc`, the account's `settings.json`, its status line, hooks,
folder or login. Off only hides.

## 2. Approaches

- **A. A set of names that are off, beside the list (chosen).** `UserDefaults` gains `claudeInstances.off`, an array of
  account names, next to `claudeInstances.list`. `ClaudeInstanceStore` keeps `instances` (all, `main` first) and gains
  `enabledInstances` and `isOn(_:)`; each place that shows or offers an account switches to the enabled ones, the
  places that recognize an account (a session's or a transcript's owner) keep all. The command reads the set from the
  app's defaults domain as it reads the list; it changes it through a new app-link request.
- **B. A flag inside each list entry.** Not taken: `claudeInstances.list` changes format, needs a migration, and an
  older `workdeck` reading the new list would break; nothing is gained.
- **C. Off as a Remove that can be undone.** Not taken: every switch would edit `~/.zshrc` and `settings.json` behind a
  review, and turning back on could fail half way; the user wants off to only hide.

## 3. What Off Does

An account that is off:

- **Limits:** no block in the expanded notch or the popover; the compact notch never shows it (if it was the one
  shown, the first account on is). No limit alerts (threshold, reset, the 95 % switch suggestion). The usage API is
  not asked for it; its status-line snapshot is still written by Claude Code if it runs, and ignored.
- **Statistics** (the window and the weekly recap card): its days are no longer recorded (`RecapRecorder` skips it).
  In a period's summary it shows only while it has something there: a 5-hour hit or a weekly peak above 0 %
  (the user: "keep it if it has data for the period, not zeros"). An account that is on shows as today, zeros
  included *(my call: the user's rule was for an account that is off)*.
- **Chats window:**
  - A chat whose transcript lives only in accounts that are off is not listed.
  - A chat linked into an account that is on stays, with the same tags as today (`→ main`); opening it (Open, a
    double-click, Return) resumes it in that account on *(my call; with several, the first on in the list's order)*.
  - A chat whose owner is on stays as today, its tags naming accounts that are off too (the user: "the same marks as
    now").
  - The account filter, "Open in", "New chat" and every account chooser list only the accounts that are on; with one
    account on, the window hides the account choice as it does today with one account.
  - A project's Default Account that is off counts as unset: the window asks as it does with no default; the command
    uses the first account on *(ruling A3)*.
- **Instances window:** no column for it (the user: "Instances too"); with one account on it shows one column, and
  copy and install offer only accounts that are on as targets *(my call)*.
- **Quick notes:** a list whose saved Claude Code account is off hands off to the first account on
  (`NotesSettings.resolve`); the account menu lists only accounts that are on.
- **Command line:** `chats` lists what the Chats window lists; `chats --account <off>`, `resume --as <off>` and
  `new --as <off>` fail with `<name> is turned off. Turn it on in Workdeck's Settings or workdeck /settings.` (exit 1)
  *(my call)*; the interactive view's account pickers and limits list only accounts that are on; `resume ID` of a
  chat living only in accounts that are off fails the same way.
- **Unchanged:** the alias and everything set up in the account; its live sessions still show in the notch and
  Control Room if it is started by hand; Settings' accounts list still shows it (to turn it back on), dimmed, with
  "Off".

## 4. The Switch

- **Settings → Claude Code, the accounts' list:** each row (main's too) gets a switch at its trailing edge, after its buttons, so every row's switch lines up (user, 2026-12-17) (`Toggle`,
  labeled for VoiceOver `<name> on`). An account that is off: the row's text dimmed, "Off" in place of its connection
  line. The last account on: the switch is disabled, with help `At least one account stays on.` The texts live in
  `InstanceText`, shared with `/settings`.
- **`workdeck /settings`:** each account row shows `on` / `off`; a key on the row turns it on or off (the builder
  picks the key beside Add and Remove's, shown in the help line); the last account on refuses with the same text.
- **App link:** a new request `account-power` with `name` and `on` (`true` / `false`), answered by the app through
  `AppSettingsLink`: unknown name → error; turning off the last account on → error with the text above; otherwise the
  set changes and the answer is the new settings report (as `default-account` answers). It touches no file, so no
  `LinkedFileRule` check is involved. As every new request, it gets its own security review (`CLAUDE.md`).
- The settings report (`SettingsReport`) carries each account's on/off.
- Turning an account off or on refreshes what shows at once: limits, the notch, Chats, Instances, Statistics if open.

## 5. Storage and Edge Cases

- `claudeInstances.off`: names only, as `claudeInstances.list`; a name not in the list is ignored; Remove drops the
  name from the set; Add of a name that is in the set starts with it on *(my call)*.
- The set read by an older `workdeck` is simply unknown to it: it shows every account, as before.
- If the set would leave no account on (edited by hand), `main` counts as on *(my call)*.
- A session whose account is turned off while it runs keeps showing; its notch row still carries the account's tag.
  The rule for showing account tags on session rows (the notch, Control Room) is unchanged: it counts every account in
  the list, on or off, so a session of an account that is off keeps its tag *(my call)*.

## 6. Testing

- Store: `enabledInstances`, the last-on rule, Remove and Add with the set, a hand-edited set that turns all off.
- Each place in §3 with an account off: limits and alerts, recap recording and the summary's zero rule, Chats rows
  and choosers and Open's account, Default Account, Instances columns, notes' resolve, the command's commands and
  pickers, its error text and exit code.
- The app link: the request's parsing and size, each refusal, the report.
- Settings' view test for the switch and the disabled last switch.

## 7. Docs

`docs/claude-code.md` (accounts: turning one off and what it hides), `docs/cli.md` (`/settings` and the error),
`CHANGELOG.md` under Unreleased (New: turn a Claude Code account off for a while), `CLAUDE.md` (the set, the request),
`docs/testing.md` (manual checks).
