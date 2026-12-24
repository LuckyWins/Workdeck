# Workdeck 1.5.2 — Clear Which Mac, Clear What Is Missing

**Status:** Approved 2026-12-24. From the first use with a real second Mac (1.5.1, 2026-12-24). The user picked the artboards 0X (variant B),
0X′, 0X″, 0Y and 0Z of the design canvas the same day. Branch `feature/control-room`. *My call* marks what the user did not decide.

## Why

The link works. What it shows does not: a Mac's long name ("Mac mini — sam.rivers") is cut wherever it stands; the sign-in was refused
because the user name was filled with this Mac's; "0 chats" did not say that the session hooks were off there; Turn On was gray without
tmux and offered no way on; Remote Login had to be explained outside the app; and `@` left the other Mac's chats out without a word.

## 1. A short name (0X, 0X′)

- Each added Mac has a short name, 12 characters at most, kept as `AddedMac.givenName`. It shows everywhere in Control Room and the notch;
  the computer's own name is in the tooltip, in VoiceOver, on the cards and in Settings → Macs.
- Suggested from the computer's name *(my call)*: what follows " — ", " - " or " (" goes, so does an owner ("Sam’s "); "Mac mini",
  "Mac Studio" and "Mac Pro" lose "Mac"; the rest is cut to 12. One that is taken gets a number ("mini 2"). A Mac added before 1.5.2 has
  its suggestion at once.
- Changed on the last step of Add a Mac, by **Rename…** in the Mac's menu in the list, and in Settings → Macs. Empty: the suggestion again.
- Each added Mac has an icon too (0X⁗; the user, 2026-12-25): a display, a MacBook, a Mac mini or a Mac Studio, kept as `AddedMac.givenIcon`. At
  first by the computer's own name, else the display *(my call)*. Picked under the name on the Rename card and on the last step of Add a
  Mac. It stands on the heading, the avatars' corners, the badge and in the notch; This Mac keeps the display.
- The badge: that icon and the short name, blue on a blue tint. It is never cut; the project and the title are.

## 2. The list, a part for each Mac (0X, B)

- With no other Mac the list stays as it is, "Add a Mac…" at its bottom.
- With one: Everyone; **This Mac** with its repositories and chats; then each other Mac, in the order added, with its own; Ended, which has
  this Mac's chats only; "Add a Mac…". The Macs section at the bottom goes: the headings say what it said.
- A heading has the name and, at its end, "2 chats", "1 waits" in orange, or the state ("connecting…", "offline · 18:04", gray). A click
  opens a menu: for another Mac Try Now while it is away, Rename… and Remove…; for this Mac **Settings…**. Another Mac's menu has no
  Settings… any more: it opened this Mac's, and read as the other one's (the user, 2026-12-24). Workdeck cannot open those from here.
- A repository on two Macs stands in both parts. Within a part the order is today's: the latest activity first.
- A row of another Mac's chat has its preview line for the chat alone, and a small Mac on its avatar, also on the collapsed list, where
  the short name stands over that Mac's avatars.
- ↑↓ walk the rows in the new order. Clicks, drags and pane numbers stay as they are.

## 3. Why there are no chats (0X, "when something is off")

- Under a heading, one line: "Session hooks are off there, so its chats do not show." when the other Mac says that none of its agents'
  hooks are on, and "No tmux there: its terminals do not open here." **How to…** opens a card with the steps to do on that Mac: Workdeck
  never changes another Mac's settings. 1.5.1 already sends both, so the other Mac need not be updated first.
- **A chat without a message** stands in the list as a dim "new chat", "No message yet", last in its repository, on its own Mac and on the
  others. Never in the notch, alerts or Statistics, as now.
- **A chat that started before the hooks** *(this Mac only, my call)*: when hooks are on and a `claude` with a terminal runs that no store
  knows for over 30 s, a line under This Mac: "1 chat started before the session hooks. Quit it and continue it to see it here."
  Found as the check before continuing a chat finds them, as the window opens and once a minute while it shows. `claude -p` never counts.

## 4. The notch, alerts and panes (0X′)

- The notch: this Mac's groups as now, then for each other Mac a blue line with its badge and "2 chats", its project groups under it. The
  Mac no longer shares a project's line.
- An alert: the badge, then "api-server needs you"; the second line is the chat's title alone. After a break: the badge, "2 chats need
  you", "The Mac is back online".
- A pane's header: the badge before the project, and a quiet blue edge. The orange of "needs you" and the keyboard's ring come before it.

## 5. `@` (0X″)

- Under this Mac's chats, for each connected Mac, its badge with "Write to these in their terminal" and its chats in gray. ↑↓, Tab and
  Return pass over them; typing filters them too. `@all` is this Mac's chats, and its line says so.
- Under the pointer such a row has **Open**, which opens the chat as a click in the list does and gives its pane the keyboard; a chat that
  cannot be opened has none. What was typed in the field stays.

## 6. Set up Control Room (0Y)

- The first-run card becomes **Set up Control Room**: first run shows it once with its introduction, as now; after that it opens from the
  line under the list and from a row in Settings → General *(my call: there is no Control Room section)*.
- *Chats on this Mac:* each Claude Code account that is on, and Codex when `~/.codex` exists: hooks on, or **Connect…**, which starts the
  same review in Settings; the tick comes only once the hooks are written. **tmux:** not installed → **Install tmux…**; installed →
  **Turn On**; else a tick.
- *See this Mac from your others:* **Remote Login**: off → **Open Settings**; on, but this user is not among those it lets in → says so,
  **Open Settings**; on and allowed → a tick; what cannot be found out is not claimed. **Launch at login**: off → **Turn On**.
- Everything is read as it is now: as the card opens, as the window becomes key, and every 2 s while Terminal installs tmux.
- **Install tmux…** opens Terminal with `brew install tmux`, so the user sees what runs; Workdeck installs nothing itself. Without
  Homebrew the row says what it is and opens brew.sh.
- **The line under the list** shows while something for this Mac's chats is missing, naming the first ("Session hooks are off", "tmux is
  not installed", "Chats do not run in tmux") with **Set up…**. The other half counts only while another Mac is let in *(my call)*. ×
  hides it until something else goes missing.

## 7. Add a Mac (0Z)

- The first step says what to do on the other Mac: open Workdeck, turn on Remote Login, and where that is.
- **The user name is empty**, filled only from `name@address` or the SSH configuration. Under it: "The short one. `whoami` in Terminal there
  prints it." Sign In waits for a name and a password. `workdeck macs add` asks for the name in the same way.
- **Refused:** "Mac mini did not let “sam” in.", then the two usual reasons: a name of this Mac's, and Remote Login's list of allowed
  users. A name that cannot be one ("Sam Rivers") is told so before anything is sent.
- **The last step** has the short name, and what is missing on that Mac (hooks, tmux) once its first state came.

## 8. A heading folds, a click shows, no ellipses (0X‴; the user, 2026-12-25)

**Folding.** A click on a Mac's heading, This Mac's too, folds and unfolds what stands under it: repositories, chats and the lines of §3 and
§4. A chevron at the left says which. The count, "1 waits" or the state stays on a folded heading.

What unfolds comes from under the heading in one piece, and the Macs below move with it; folding is the same way back (the user,
2026-12-25). `ControlRoomFoldMotion` moves the rows: a `List`'s own animation moves a repository's name and its chats apart. With
Reduce Motion they are there at once.
- The menu moves to three dots at the right, in the place of the count while the pointer is on the heading; a right click opens the same
  menu: Settings for this Mac; Try Now (when away), Rename, Remove for another.
- What is folded is remembered over a restart, by the Mac's ID only, and forgotten with the Mac. With no other Mac there is no heading and
  nothing is folded.
- ↑↓ pass over folded chats. Only the open list folds: the collapsed list, the panes, the notch and the counts do not change. A chat asked
  for from outside the list (the notch, What runs) unfolds its Mac; ⌥N only goes to a pane *(my call)*.

**One click in the list.** A click shows a chat where that breaks no layout; the feed follows it as before.
- A pane is zoomed: a running chat shows zoomed at once and has the keyboard. In another pane already: the zoom goes there. In none: it takes
  the zoomed pane, pinned as by Open; the chat that was there runs on.
- The grid shows: a chat in a pane gets the keyboard there. One in no pane is only picked; a double click, Return or Open places it as before.
- A chat that ended is only picked; a double click continues it. One outside Workdeck's tmux is only picked. ↑↓ only pick, always.
- Another Mac's chats do the same. Until now one click placed them, whatever they pushed out *(changed)*.
- A pane kept for a chat that is starting is not taken *(my call)*.

**No ellipses.** Menu items and buttons do not end with "…", in the app and in `workdeck`. It stays for what is under way, in the
placeholders of fields and where a text is cut.

## Not

Writing to another Mac's chats from the message field; changing another Mac's settings from here; a narrower pane than 40 columns (the
user, 2026-12-24); the landing page and the README's Control Room part, which come after 1.5.2 is accepted.

## Rules

- What another Mac says stays a stranger's: its name is cleaned before a short name is made of it, and no text of it reaches a command.
- The short name lives in `macs.json` only: never in a log or Copy Diagnostics, as the Macs' names now.
- `dseditgroup -o checkmember` reads the access list, with the user's own name as an array argument and a time limit; a missing group
  means that everyone is let in. No new request to the app, none to the helper, and no new message between Macs.
- Unknown `claude` processes are counted only: no arguments, folder or title is kept, shown or logged.
- Drawn as the artboards; where a name does not fit, the project and the title are cut and the badge is not.

## Approaches

- *The list:* A, a badge in every row of the shared repositories, or B, a part for each Mac. **B** (the user): the name stands once, rows
  keep their width, and the Mac's state has a place. Its cost: a repository on two Macs stands twice.
- *What is missing:* a checklist in Settings only, or the first-run card made into a check with a line under the list. **The card**: it
  exists, and the line is where the gap is noticed.

## Tests

Pure and unit tests for the suggested names, the list's parts and their order, ↑↓, the lines' rules, the `@` list, the setup rows and the
sign-in; views against the artboards with a long Mac name in every place; `make verify-macs` once at the end. By hand, on the two Macs:
rename, hooks off there, a blank chat, `@` and Open, a refused name, and Install tmux… on a Mac without it. `make screenshots` afterwards:
the notch changes only with another Mac, so its images should not.
