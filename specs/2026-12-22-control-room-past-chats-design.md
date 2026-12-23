# Workdeck — Control Room: Past Chats, Even Cards, Folder or Worktree

**Status:** Approved by the user and built 2026-12-22. Follows part 4 (`2026-12-21-control-room-4-dialogs-design.md`),
whose §4 "Branch" it replaces. Branch `feature/control-room`. Drawn on the private design canvas: artboards 0L and 0L′
(the pane's picker with past chats), 0M (an ended chat), 0N and 0N′ (the New chat card). The canvas's link stays out of
the repository. *My call* marks what neither the user nor an artboard decided.

## 1. Intent

The user tried part 4 and named three things (2026-12-22):
1. A chat that has ended cannot be started from Control Room: only a new one, or one that runs.
2. In the New chat card the agents' cards are lower than the accounts' beside them.
3. The card proposed a new branch at once. The current one should come first, with a list of the others and a name for a
   new one. The first drawing folded "with or without a worktree" into that list; the user missed the choice, so it is
   explicit.

**Non-goals:** past Codex chats (later: the Chats index has Claude Code's only); dragging an ended chat onto a pane;
switching the branch of the project folder; removing worktrees; pruning git's list of them.

**Anti-goals:** two `claude` processes writing one transcript; a chat continued on an account the user did not expect; a
branch or a file of the user's changed without being asked.

## 2. Approaches

**Past chats.** (A, picked) In the picker people already open to fill a pane, plus the Ended list and the ended chat's
own feed. (B) A "Past chats" section in the left list: always in sight, but it doubles the list and says nothing of the
pane. (C) A button that opens the Chats window: least work, and it leaves Control Room for what the user wants there.

**Where a chat works.** (A, picked) Two cards, "Project folder" and "Worktree"; the branch only for a worktree. (B) One
list of branches where the current one means the folder: shorter, but it hides the choice, which is what the user missed.
(C) Part 4's two radio lines with another default: no way to an existing branch but typing its name.

## 3. Past chats

### In the pane's picker (0L, 0L′)
- A section **"PAST CHATS · CONTINUE HERE"** between "NOT ON SCREEN" and "ON SCREEN · SWAPS PLACES": the latest five by
  last change, then a line "34 older ones: type to find one". Typing searches all of them by repository and title, along
  with the live chats; at most 30 matches show, then "More match: keep typing" *(my call)*.
- **Which:** every Claude Code chat on disk, however old, that the Chats window would list (an account that has it is
  on), whose folder exists, and that does not run or start now. A worktree's chat is listed under its repository. One
  without a title reads "Untitled chat", as in Chats.
- **A row:** the repository's tile, "**repository** › title", and on the right the account it continues on and its age,
  "work · 40 min" ("2 h", "yesterday", "Dec 9"). With one account on, only the age. An account at its limit reads
  "work · limit" in orange *(my call)*: the chat can still be continued there, and its `limit` then offers another
  account, as for any chat.
- With nothing typed, the picker starts on its first live chat, never on a past one, so Return alone continues nothing.
  With something typed it starts on the first match *(my call)*.
- The list is read as the picker opens, off the main actor, through the Chats window's index (it reads only files that
  changed). Until the first read is done the section says "Reading past chats…" and keeps the room of the
  latest five, so nothing under it moves when they come *(my call, 2026-12-23)*. Without tmux there is no section, and none
  without session hooks: Workdeck could not tell that a chat still runs *(my call)*. A chat that any
  account without them has, on or off, is left out too *(my call)*.
- **A click or Return** closes the picker, continues the chat in that pane and pins the pane, as picking a live chat
  does. The keyboard stays where it was. The chat the pane showed leaves it and keeps running.

### In the list and the chat's feed (0M)
- A double click or Return on an **Ended** Claude Code chat continues it as Open does for a live one: in the pane Open
  would take (pinned, as Open pins it), else in Terminal. Its pane gets the keyboard, but only if Control Room is the key
  window, the keyboard has not moved and no key was pressed since the click or the Return *(my call; ruling,
  2026-12-22)*: words typed meanwhile, in the same pane or field too, must not reach the agent. The chat comes to its
  pane all the same.
- Return does nothing on a chat for half a second after it ended: one pressed twice on End Chat would start it again.
- An ended chat without a title reads "Untitled chat", as in the picker: its project stands under it.
- At the foot of its feed, in the message field's place, a bar: "This chat ended", under it "Goes on in pane 4, on work"
  ("…in Terminal"; without the account when one is on), and the blue button **Continue**, which does the same. Without
  tmux the button is off and the second line says how to install it. An ended Codex chat keeps today's field.

### Its account
The one the chat last ran on, when Control Room still knows it (its 7 days) and that account is on and has the chat;
else its owner; else the first account on that it is linked into *(my call; the user: "on its own account")*. This
matters after a move at a limit: the transcript's owner is then the account that ran out. No other account is linked.

### Continuing
One service, `ChatContinuer`, for all three ways, in this order:
1. A chat that runs by now is opened instead. One that is being started or moved is refused, and so is one the Chats
   window opened in Terminal, until its process reports or 30 s have passed *(my call)*. That window refuses it as long.
2. Its pane is kept, as for a new chat. An empty one says "Continuing…" in place of its buttons.
3. Its transcript and folder are checked as the Chats window does (`ChatLaunch.prepare`), and the session hooks are read
   anew. An account that has the chat and is without them refuses it: "Workdeck cannot tell whether this chat runs on
   <account>: its session hooks are not connected. You can continue it from the Chats window."
4. `claude --resume <id>`, without a prompt, starts in a new session of Workdeck's tmux, whatever Run Terminal chats in
   tmux says, through the private script. The command names the folder the transcript is filed under.
   Right before that tmux is listed anew, its server started when it does not answer: a session named for the chat that no
   known chat runs in may be this one, from before Workdeck started or opened by `workdeck resume`. Then nothing starts,
   and the card says how to see it: "This chat may still run in Workdeck's tmux, so it was not started again. To see it:
   workdeck attach --session <name>". A chat that has just ended is waited for, up to 10 s, until its old process has
   left: it still writes the last of its transcript *(my calls)*.
   Last before the start, whatever made a chat unknown (one that ran before its session hooks were connected says nothing
   until its next prompt), Workdeck looks for a `claude` of this user's that none of its known chats runs in. One that
   works in the chat's folder, or was started with the chat's ID, starts nothing: "A Claude Code that Workdeck does not
   know runs in this chat's folder and may be this chat. Quit it there, then try again." What cannot be read of one is a
   doubt too. It gets 3 s to leave or to report, as another chat that just ended there does; after such a wait tmux is
   listed and asked once more. Claude Code's own searches, and the service and terminal hosts of its background chats, are
   no chats. The ID a fork resumes does not count (`--fork-session`, as a background copy runs): it writes another chat. Nor
   does the folder of a chat Workdeck started in its tmux at most two minutes ago, known by its pane, until that chat
   reports: its hooks may be slow, or it waits at a question first. Not longer, nor once any account's hooks were connected
   since: one without hooks never reports, and this chat may have been resumed in it (`/resume`). A process's arguments can
   hold a prompt: they are compared where they are read and never kept or logged.
5. The chat is listed under its title at once, though it says nothing until its next prompt. Until its process has
   reported, nothing starts it a second time: neither Control Room nor the Chats window. The guard is shared with the
   move to another account, which has it today.
   `workdeck resume` and the terminal view keep to it too *(2026-12-23)*: whoever starts a chat holds its lock, a file in the
   support folder (`ChatStartLocks`, `flock`), from before the checks until the chat's process has reported or, for the
   command, its tmux session is there. Control Room refuses a chat whose lock is taken, as one being opened; the command
   waits up to 20 s and then attaches to it.

**A failure** shows in Control Room's own card, the one that says a chat could not be ended: "The chat could not be
continued", the reason ("This chat's project folder no longer exists."), OK. It names the chat in the same box, without
a state: it may come long after the click, with another chat's feed picked. It ignores Return and Esc for its first half
second, which may be meant for a pane. The picker is closed by then and the chat panel may be hidden, so a line in either
could go unseen *(my call)*. When tmux does not say whether the chat started,
the card says so and to look in the list first.

With the window closed meanwhile, the chat waits in its pane, as a new one does.

## 4. Even cards (0N)

Beside each other, Agent's and Account's cards are all as tall as the tallest of them, their text at the top. Under each
other (a narrow card) each row keeps its own height. The Codex note keeps its place.

## 5. New chat: the project folder or a worktree (0N, 0N′)

In a git repository, in place of part 4's Branch row:

**WORKS IN**, two cards:
- **Project folder** — "on `feature/cli`, the files as they are" ("on a detached HEAD, …"). Always picked at first.
  Workdeck never switches the folder's branch: that would change it for every chat there.
- **Worktree** — "on another branch, with files of its own".

When another live chat works in the folder, under the picked Project folder in orange: "Docs pass for the CLI works in
this folder too: both would change the same files." and a link "Use a worktree", which picks the other card. Several:
"3 chats work in this folder too: they would change the same files." One without a title is "A new chat". *(The artboard
says "is working"; an idle chat is not.)*

**BRANCH**, only for a worktree: `[New branch ⌄] [review-screen] from [feature/cli ⌄]`.
- **New branch**, picked at first. Its name is suggested from the first message as today. "from" is the current branch at
  first; its list has every local branch. Note: "Starts from feature/cli's last commit. Uncommitted changes stay in the
  project folder." (the second sentence only while "from" is the current branch *(my call)*). A typed name that exists
  turns the note orange, "review-screen exists already. Pick it in the list to work on it.", and Start is off.
- **A branch you have:** the name and "from" go; the list's button takes the width. Note: "Workdeck makes a worktree for
  this branch.", or "This branch already has a worktree: the chat opens there." When a live chat works in that worktree:
  "`<name>` works in this worktree too: both would change the same files.", in orange.

**The list** opens over the card, its buttons included, as wide as the row, under it or over it where there is more
room: "Find a branch", "New branch", a line, "BRANCHES YOU HAVE", at most 8 rows, then it scrolls. Local branches, newest
commit first; on the right "2 h", "yesterday", "Dec 12", and "has a worktree · " before it. The current branch is first,
dimmed, "open in the project folder": git has a branch checked out in one place only, so "New branch from it" is the
way. When the project is itself a worktree, the branch of the repository's main folder is dimmed for the same reason,
"open in the repository's main folder". Asked for at Start all the same (the folder's branch was switched meanwhile), it
fails: "The branch 'feature/cli' is open in the project folder." A branch whose worktree's folder is gone is dimmed,
"its worktree is missing" *(my call)*: git refuses it, and Workdeck prunes nothing. ↑↓ move, Return picks, and so does
⌘↩, which starts the chat only once the list is closed; Esc or a click elsewhere closes the list only, never the card.
The branches, and the one the folder is on, are read when Worktree is picked and again as a list opens; an open list
keeps its rows, so none moves under the pointer.

**Start:** a new branch is made with `git branch -- <name> <commit of "from">`, then `git worktree add`, as today.
"from" goes to git by its name, the current branch too, so a folder switched meanwhile changes nothing, also before
the branches are read; only on a detached HEAD or without commits is it the folder's HEAD. An existing one is looked
up once more at Start: its worktree is used while its folder is there, else one is made; one open in the project
folder or in the repository's main folder is refused, and one that is gone from the list has no line under it and
fails. A suggested name taken meanwhile gets a number, as today; a typed one fails with a sentence, and nothing is
reused silently. A worktree whose chat then did not start stays, the card says where, and its branch is picked, so
another try opens it there.

A folder outside git has neither section, as today.

## 6. Privacy and safety

- Titles, the names of chats, branches, folders and "from" are for the window only: never logged, stored, in
  `description` or `customMirror`, or in tmux's arguments. The log says "continued a chat on `<account>`" and why one
  stopped, by the error's case name.
- The past chats' titles are held while the window is open and dropped as it closes.
- No transcript is changed or removed. A link is made by none of these (§3, Its account).
- git runs only in `SystemGitCheckouts`, as today; one more read, `for-each-ref`.

## 7. Verification

Unit tests on fakes and temporary repositories; the views in offscreen windows. By hand, new rows in `docs/testing.md`:
CR63 past chats in the picker, CR64 an ended chat from the list and its feed, CR65 folder or worktree. CR59 is brought up
to date. Docs: `docs/control-room.md`, `CLAUDE.md`, `CHANGELOG.md`, `TODO.md` (past Codex chats).
