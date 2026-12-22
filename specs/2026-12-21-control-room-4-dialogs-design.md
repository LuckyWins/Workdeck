# Workdeck — Control Room, Part 4: New Chat, a Reached Limit, First Run

**Status:** Built 2026-12-22, not merged. Approved by the user 2026-12-21. §4's "Branch" is replaced by
`2026-12-22-control-room-past-chats-design.md` §5. `TODO.md` item 22, part 4. Branch `feature/control-room` (the merge
into `develop` is the user's call). Drawn on the private design canvas: artboards 0C (new chat), 0F (limit reached), 0E
(first run), 0G (pane picker). The canvas's link stays out of the repository.

## 1. Intent

The user (2026-12-21) wants the three dialogs in one design and one plan, built in one go and checked together:
- **New chat (0C)** as drawn, except the Mac: "leave only ours, and on the right coming soon". The worktree is built
  now. Also reached from an empty pane, beside "Show a chat…" (the user, 2026-12-21), and from the pane picker, where 0G
  draws "New chat here…".
- **Limit reached (0F)** and **first run (0E)** as drawn, less what needs other Macs.

**Goals:** start a chat without leaving Control Room; carry a chat that ran out of its account's limit over to another
account, in its pane, with its history; show a new user what the window does and what to turn on.

**Non-goals:** other Macs and runs (part 5); removing worktrees; `.worktreeinclude`; Codex accounts (Codex has one
sign-in); continuing a chat that runs outside Workdeck's tmux (the Chats window does that).

**Anti-goals:** two `claude` processes writing one transcript; a dialog that opens by itself and takes the keyboard from
a terminal; a chat lost when a step fails halfway; a branch or a file of the user's changed without being asked.

## 2. Facts this rests on (checked 2026-12-21, Claude Code 2.1.354)

- At a subscription limit the CLI stays open, shows `Usage limit reached · limit resets 3:45pm` and goes on by itself
  after the reset (2.1.234 and later, on by default). So the old process must end **before** the chat runs elsewhere:
  otherwise both write the transcript at the reset.
- Which hook fires at that moment is **not documented**. `StopFailure` carries `error` (`rate_limit` is its limit-like
  value); the `quota_auto_resume_*` notifications come only at the wait's end.
- `claude --resume <id> "prompt"` is documented. `--session-id` with a prompt is not: checked on a scratch chat before
  it is relied on (§7).
- `claude --worktree` bases on the remote's default branch, names the branch `worktree-<name>`, and is Claude's only.
  Its folder, `<repo>/.claude/worktrees/<name>`, is the one Claude Code knows.

## 3. The dialogs' shell

One card at a time over the dimmed window, as the close card (0H) is today: its scrim, colors (dark from the artboards,
light the system's), radius 16, shadow, padding 20 × 22, 16 pt between rows, 60 pt from the top (0E: 40), centered over
the grid and the chat panel. Widths: new chat 700, limit 600, first run 720, close 560; at most the area less 40; taller
than the area, the card's content scrolls and its buttons stay.

- Opening a card closes the pane picker. While a card shows no other opens; a close question or a failure waits for it.
- **Keys:** none reaches a pane or the composer. In a card with fields, keys go to the field that has the keyboard; Tab
  moves between the card's controls; Esc cancels; ⌘↩ is the main button, and so is Return outside a multi-line field.
  ⌘ keys go on to the menu as today, ⌘V and the like to the card's own field. Afterwards the keyboard returns to the
  pane that had it, or, with none or one the zoom hides, to the chat list.
- **A chat that starts or moves comes by itself**, seconds or minutes after its button. Its pane gets the keyboard only
  while that chat's card still shows and Control Room is the key window; else what is typed elsewhere meanwhile, with its
  Return, would go to the agent. It never brings the window forward. With the window closed it waits in its pane.
- A click on the dim cancels; with a first message typed it does nothing, so a slip loses no text.

## 4. New chat (0C)

**Opens** from ⌘N; `+` on a repository's header in the list on hover (that project picked); "New chat here…" in an
empty pane and at the picker's bottom (that pane). Not on the rail.

**Fields, in the artboard's order:**
- **Project:** a search field over rows (tile, name, path in SF Mono), the folders agents ran in, newest first (the quick
  notes' source), existing ones only; three rows tall, then it scrolls. "Choose a folder…" opens the system panel.
  Picked at first: the project it was opened from, else the project of the chat in the pane with the keyboard, else the
  newest.
- **Mac:** this Mac's card, picked ("this Mac · N chats"), and to its right a dimmed "Other Macs" card, "Coming soon".
- **Agent:** Claude Code and Codex, each with its version once known (read in the background); Codex dimmed, "not
  installed", without it.
- **Account:** a card per account that is on: name, "62% · resets 1 h 20", the bar. The bar shows the fuller of the
  5-hour and weekly windows, the one that stops you first; blue, orange from 80 %, red at 100 %. "most left" marks the
  lowest. Picked at first: the project's Default Account, else the one with the most left. An account without data shows
  no bar. With Codex picked the row says "Codex uses its own sign-in".
- **Branch:** *(replaced 2026-12-22 by `2026-12-22-control-room-past-chats-design.md` §5: the project folder or a
  worktree, on a new branch or one from a list; "Worktree" below still holds, but a new branch starts from the one
  picked, and a typed name that exists is refused)*
  "Current branch `<name>`" or "New worktree on branch [name]". The name is suggested from the first
  message's first words (lowercase Latin letters, other scripts transliterated, dashes, at most 40 characters) until
  edited; `new-chat` without any. Picked at first: the current branch,
  or the worktree when another live chat works in the same checkout. A folder outside git has no Branch row. Under the
  worktree choice: "Starts from `<current branch>`'s last commit; uncommitted changes stay here."
- **First message**, optional, three lines, then scrolling.
- **Footer:** "Opens in pane 3 (replaces landing › Hero variants, which keeps running)." or "Opens in pane 3.";
  "Cancel", "Start chat ⌘↩".

**Pane:** the one it was opened from; else a free one, as a new chat takes today (`paneForNew`), else the one Open would
take (`paneForOpen`); a displaced chat keeps running. With none, the footer says "Opens in Terminal."

**Start:** the chat always runs in Workdeck's tmux, whatever Run Terminal chats in tmux says, since a pane needs it.
Without tmux the button is off and the footer says how to install it. The first message is the agent's prompt argument,
as a quick note's hand-off is: it goes through the private self-deleting script, never tmux's arguments, and never into
a log. While starting the button shows progress and the card stays; an error shows in the card and nothing is lost.

**Worktree:** Workdeck runs git itself: `git worktree add -b <branch> <repo>/.claude/worktrees/<folder> HEAD`, the
folder being the branch with `/` as `-`; for a branch that exists and is checked out nowhere, the same without `-b`. The
name is checked with `git check-ref-format --branch`; a suggested one that exists gets a number, a typed one that
exists is used and the card says so. A chat in such a worktree is listed under its repository. `.claude/worktrees/` is added once to the repository's
`.git/info/exclude`, so it never shows as untracked and no file of the repository changes. A failure shows git's own
message in the card, and no chat starts. A worktree never goes inside another one, where git
would delete it with the outer one: from inside a worktree it goes under the main checkout, and a repository without
one (bare) is refused with a sentence that says so. A failure removes only what it made, and names what it could not. If the chat then fails to start, the worktree stays and the card says where.
A checkout may take 10 minutes. After 5 s the footer says that it still runs and that closing the window lets it finish,
the chat then starting in its pane; Cancel stays off.

## 5. Limit reached (0F)

**A chat is at its limit** while its account's 5-hour or weekly window reads 100 % and has not reset, or once one of
these said so, until the reset, the next prompt, tool call, stop or start of the chat:
- a `StopFailure` with `error` `rate_limit` (the hook keeps this one field, from its documented values only);
- the line `Usage limit reached` among its screen's last lines, read only for a chat in Workdeck's tmux that reads as
  working, has been silent for 30 s, and whose account is at 90 % or more.

It **stopped mid-task** when its turn had not ended, and stays so once the limit is over, until it works on or gets a
prompt. Codex chats and chats outside Workdeck's tmux are left out.

Claude Code sends no event as a chat stops there. For its first 30 s of silence it is **still working**; after that it
works nowhere: "limit" is its state, its ring is still. After the limit it reads "stopped", in the idle gray, until its
next event. × asks first for it all along.

**How it shows** *(my call: 0F draws the card, not how it opens)*: never by itself, since one account's limit stops all
its chats at once and a card would take the keyboard mid-word.
- The pane's header: an orange "limit" button beside the state, "Continue with another account…" as its help. In a
  narrow header it goes after the title; for a chat that stopped it is the state, and stays as a state does.
- The list row's orange line: "limit · resets 21:40". The chat's own feed: a row "main reached its 5-hour limit" with
  the button "Continue with another account…". Everyone's limit row stays as it is.
- With one account on there is no button, only the words.

**The card, as drawn:** the orange flag tile; "main reached its 5-hour limit"; "**Workdeck › Review screen** stopped
mid-task. The limit resets at 21:40 (in 1 h 20 min)." ("is at its limit" when idle, "is still working" while it is; no
reset sentence when unknown);
"CONTINUE THIS CHAT WITH" over the accounts that are on, most left first, the chat's own last, dimmed; the most left is
picked; one at 100 % cannot be. The box: "Workdeck ends this terminal, links the chat into **work** and resumes it in
the same pane (1). Its history stays; nothing is copied." The checkbox "Open Workdeck's new chats on work from now on"
(the project's name) sets that project's Default Account. "Wait for the reset" closes the card; "Continue on work".

**Continue**, in this order, each step only after the one before:
1. The chat is linked into the account (`ChatLaunch`, as the Chats window does; its folder and transcript are checked here too). A failure changes nothing else.
2. Its tmux session ends through the pane's own close path, which checks it is the session shown. A refusal stops here:
   the chat goes on where it was. Then its process is watched until it is gone, 10 s at most: `kill-session` answers
   before `claude` has left. Still running: nothing starts, and the card gives the command to copy.
3. `claude --resume <id>` starts on the account in a new session of Workdeck's tmux, placed in the same pane, pinned if
   it was; the pane is kept from the fill meanwhile, and gets the keyboard as §3 says. A chat stopped mid-task gets the prompt "Continue."; an idle one
   gets none.
4. A failure of step 3 says so, with the command to copy. The chat is safe: its transcript is untouched.

A chat that still works, waits for an answer or has a draft in its box, or a session shared with another program, says
so in the card before Continue, as × does; the words go as the chat stops or is answered.

## 6. First run (0E)

Shown once, the first time the window opens with this version (`controlRoom.welcomeShown`), never at a login launch.
- "NEW IN WORKDECK", "Control Room", "Every agent in one window."
- The three cards: "One chat for all agents", "Terminals side by side" ("Live chats in a grid, the ones waiting for you
  first."), and "Tests on your fastest Mac" dimmed with "Coming soon".
- "GET STARTED": "This Mac", checked, "9 chats found in 5 repositories"; "Run Terminal chats in tmux" with "Turn On" (the
  setting itself; checked when on; without tmux "Needs tmux: brew install tmux"); "Session hooks" with "Connect…", only
  while they are not connected, since they tell Workdeck about new chats *(my call)*: it opens Settings. Codex's hooks
  have no row. The rows for other Macs and runs come with part 5.
- The privacy line and "Open Control Room", which closes the card, as Esc and Return do; ⌘N closes it and opens New chat.

## 7. Approaches

- **Worktree: git run by Workdeck (picked)**, against `claude --worktree`: that one starts from the remote's default
  branch, cannot take the user's branch name, and does not exist for Codex. The folder is Claude Code's own.
- **Continuing: end, then resume in a new session (picked)**, against typing `/exit` and a command into the old shell
  (fragile over a waiting screen) and against resuming beside it (two writers of one transcript).
- **First message as the prompt argument (picked)**, as quick notes do, against typing it once the box shows: a trust or
  sign-in question first would swallow it.
- **Checked before building on it, on a scratch chat in a private tmux:** `--session-id` with a prompt; whether a new
  worktree under a trusted repository asks for trust again.

## 8. Privacy

The first message lives in the card until Start: never logged, stored, in `description` or `customMirror`. Logs name the
action and the account, never a title, a branch, a folder (a worktree's has its branch's name) or a message. The hook keeps `error`'s documented value only.
Screens are read in memory for the one line. Titles stay display-only. git runs only in the folder picked.

## 9. Left to the builder

Names and the split of the types; the order of the checks inside a step; how progress draws. Tests: named per task in
`plans/2026-12-21-control-room-4-dialogs.md`. Docs: `docs/control-room.md`, `docs/testing.md` (CR58–CR62), `docs/install.md`'s privacy list, `CLAUDE.md`,
`CHANGELOG.md`, `TODO.md` item 22.
