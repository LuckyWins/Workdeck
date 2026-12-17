# Workdeck — The Notch Names Each Chat

**Status:** Approved, 2026-12-17. Branch `feature/control-room` (done before Control Room part 3; the merge into
`develop` is the user's call).

## 1. Intent

The notch's session rows and its session alerts name only the project, so two chats in one project look alike and an
alert does not say which chat finished or waits. The user (2026-12-17): "it is not clear which session it is by the
project's name; the session's name is needed, and the project somewhere beside it", everywhere the notch names a
session: the expanded notch's list and the alerts.

A chat's name is the title Claude Code gives it (its own `ai-title` after the first answer, or the user's
`/rename`, `custom-title`), the one the Chats window and Control Room already show; for Codex, the thread's name.

**Non-goals:** the CLI's `sessions` and `chats` output, the popover's summary line, Control Room (it already shows
titles), the compact notch (it shows counts only).

**Anti-goals:** a title stored, logged or sent anywhere. Titles are display-only, as in Chats (`CLAUDE.md`): in memory
only, never in `UserDefaults` (fired-alert keys included), logs (`SessionAlertPolicy`'s notes included),
`description`, `customMirror`, Copy Diagnostics, the feedback attachment, `recap.json` or a process argument.

**Reference:** the design canvas (kept out of the repository), artboard **0J** "The notch names each chat", column
**C · Grouped by project**, picked by the user for the list and the alerts ("Variant C, I like its alerts too").

## 2. Approaches

- **A. A title cache in the session controllers (chosen).** `ClaudeSessionsController` and the Codex sessions
  controller each keep the title of every listed session in memory, read off the main actor, again when the session's
  events arrive (at most once every few seconds per session). The rows and the alerts take the title from there.
- **B. Reuse Control Room's reader** (`TranscriptWordsSource`, which already finds a chat's transcript and its title).
  Not taken: it reads only while the Control Room window is open and drops everything when it closes, while the notch
  runs all the time; its lifecycle would have to change for another feature's sake.

Variants A (one line, the name first, the state in the dot) and B (two lines) on 0J were not picked.

## 3. The List (0J, C)

- The expanded notch's single `— sessions ——— N —` line is replaced by one line per project in the same style
  (`TerminalHeader`): `— orbit-app ——— 2 —`, the project's name and how many of the shown chats are in it.
- Under it, its chats, each in today's row with the **title** in place of the project's name: the agent's mark (or the
  status dot), the title (semibold, cut at the end), the account in purple when shown today, then the state or the
  action, the line counts and the time, as today. The focused chat's step ticker, the subagents, the turn line and the
  idle dimming stay as they are.
- (changed in the final review, user 2026-12-17): the title keeps at least 14 characters; a working row's action gives
  way to `working` when it does not fit.
- **Counts and size:** the count on a project's line is of the shown chats; a project with one chat still has its line,
  as 0J draws it, so the expanded notch grows by up to two lines (three groups at most, with today's single line
  gone). The notch sizes itself to its content.
- **Order** *(my call)*: the same three sessions as today (`SessionsPresentation.maxSessions`, in
  `ClaudeSessionStore.displayOrder`: waiting, working, idle, newest first). A project's group takes the place of its
  first chat in that order; the chats inside keep it. So a waiting chat's group is first.
- `+N more` stays under the last group, counting the chats not shown, as today.
- **A chat with no title yet** (a new chat before its first answer, a Codex thread with no name) shows `new chat` in
  the dim color in place of the title.
- The project's name comes from where it does today (`ClaudeSession.projectName`). Two projects with the same name
  share a group *(my call: today's rows cannot tell them apart either)*.
- Hover, the `↗ open` hint, the click (opens that session) and the alert's flash glow on the status dots are unchanged;
  the help text becomes `Open <title>` (or `Open <project>` without a title).

## 4. The Alerts (0J, C)

- **One alert:** the headline stays the project's, as today: `orbit-app finished`, `api-server needs you`. The line
  under it, today `worked 13m` / `permission prompt`, becomes the title, then what fits of today's detail *(my call)*:
  `Planet orbits drift after resize · 13m` for a finished chat, `Add last_seen and migrate · personal` for one that
  needs you (the account only when the rows show accounts). The title is cut at the end so the rest shows; without a
  title, today's line.
- **Several alerts at once:** the header stays (`2 sessions finished`, `2 sessions need you`, `3 alerts`); each line
  becomes `orbit-app  <title>` (today `orbit-app  worked 13m` / `orbit-app  needs you`) *(my call: the header already
  says what happened)*. Without a title, today's line.
- **A click** opens that very chat *(my call, beyond "the click is unchanged" said in the conversation: with names shown,
  opening another chat of the same project would contradict what the alert says)*: a session alert carries its
  session's ID besides the project, and the click activates the session by ID as a row click does; if the session is
  gone, by project as today.
- The title is the one known when the alert fires. A session alert's title and ID live only in the alert value shown;
  the fired-alert keys and the policy's notes (logged) keep the project only.
- **Who adds them** *(my call)*: `SessionAlertPolicy` stays as it is (pure, project only); the controller that runs it
  adds the session's ID and its cached title to each session alert it returns. `LimitsAlert`'s session cases gain
  `title: String? = nil` and `sessionID: String? = nil`, so existing call sites (the demo script, tests) still build.
- **A chat's first alert** *(my call)*: the events that make a chat finish or wait are also a moment to read its title
  again (§5). When a session alert's session has no title cached, the controller waits for that read, at most half a
  second, then shows the alert with the title or, still without one, with today's line.

## 5. Where Titles Come From

- **Claude Code:** `TranscriptPeek.title` (`AgentCore/Chats/`), which decodes only `ai-title` and `custom-title` lines
  (the last one wins) from the session's transcript. The transcript is found the way `TranscriptInterruptReader`
  finds it for interrupts *(my call: one way, not a second)*; the account folder comes from the session's account
  label matched against the known accounts (`ClaudeInstance`: `~/.claude` for main, `~/.claude-<name>` for the
  others), never from the label as a path, and not from Control Room's `TranscriptWordsSource`.
- **Codex:** `~/.codex/session_index.jsonl`, which Codex writes: one JSON object per line with `id`, `thread_name` and
  `updated_at` (checked on the user's Mac, keys only). The last line for a session's ID wins. Only `id` and
  `thread_name` are read; nothing else in `~/.codex` is read for this (never `auth.json`). The file holds one line per
  named thread and stays small: it is read whole, again only when its modification date changes *(my call)*.
- **Codex IDs (checked 2026-12-17, IDs and counts only):** every `id` in the user's `session_index.jsonl` (12) is the
  UUID in a rollout file's name, and Workdeck already finds a Codex session's rollout by that UUID from the hook's
  session ID (`AgentWordsReader.codexSessionFile`): the index's `id` is the session ID.
- **When:** a session's title is read when it is first listed and again after its events arrive, at most once every
  few seconds per session *(the builder picks the interval; a rename shows with the agent's next step)*, off the main
  actor; a session that leaves the list drops its title. A miss (no transcript yet, no line) is retried with the next
  events.
- **Size:** the read must stay cheap on long transcripts: title lines are prefiltered by bytes as `TranscriptPeek`
  does; the builder decides whether to read the whole file or only new bytes since the last read.

## 6. Demo, Screenshots and the Landing Page

- `ClaudeCodeDemoScript` gives its chats titles, with two chats in one project so the grouping shows; the Codex demo
  chat keeps no name (`new chat`).
- `make screenshots` renders the notch images and the landing animations from the real views (`notch-expanded.png`,
  `notch-hover-animated.png`, `notch-alert-animated.png`, `alert-session-animated.png`); commit them with the change
  (`CLAUDE.md`). `AlertSessionAnimation` clicks the alert's middle: check that the click still lands on it.
- `site/index.html` and `README.md`: the notch tab's line ("every session with its agents and changed lines") may say
  that sessions show by name *(builder's call, the same words in both)*.

## 7. Edge Cases

- A title with control characters or newlines shows on one line, those characters dropped.
- A title longer than the row is cut at the end; the state and time on the right never are.
- Account labels and the agent's mark behave as today when only one agent or one account is in use.
- With the Codex hook connected and `session_index.jsonl` missing or unreadable, Codex chats show `new chat`.

## 8. Testing

- Pure: grouping and order (a waiting chat in a second project moves its group first; `+N more` counts), the alert
  lines with and without a title, cutting, control characters.
- The title readers: Claude Code transcripts with `ai-title` then `custom-title` (the latter wins), none, a huge file;
  Codex index lines with several names for one ID; never decoding other lines (as `TranscriptPeek`'s tests do).
- That no title reaches `UserDefaults`, the policy's notes or a log line.
- The notch's view tests and `make screenshots`.

## 9. Docs

`docs/claude-code.md` and `docs/codex.md` (the notch's sessions and alerts), `CHANGELOG.md` under Unreleased
(Improved: the notch names each chat), the privacy list in `docs/install.md` (Codex's `session_index.jsonl` is read
for thread names, display only), `CLAUDE.md` (where titles are read, the cache), `docs/testing.md` (a manual check).
