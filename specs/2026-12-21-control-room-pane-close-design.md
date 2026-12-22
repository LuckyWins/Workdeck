# Workdeck — Control Room: Closing a Chat From Its Pane

**Status:** Implemented, 2026-12-21. `TODO.md` item 22 (the close button, "to discuss" since 2026-12-17). Branch
`feature/control-room` (the merge into `develop` is the user's call). Changes part 2's rule that the app never ends a
chat's session (`specs/2026-12-16-control-room-2-terminals-design.md`): the user's explicit click on × now does.

## Intent

The user (2026-12-17): "a close cross on the terminal pane, since today there is no way to end a session but `/exit`;
on a click, a modal confirmation." On 2026-12-21: an inactive chat closes without the modal, an active one through it;
a chat with a draft typed in its box counts as active; close hard, by ending the tmux session ("the session takes its
child processes with it").

**Goals:** one click ends a chat that sits in Workdeck's tmux and shows in a pane; a chat that is doing something, or
holds unsent text, asks first.

**Non-goals:** a graceful `/exit` (the user chose the hard close); closing from the list, the notch or the feed; a
keyboard shortcut (⌘W stays the window's) *(my call)*.

**Anti-goals:** ending a chat the user did not mean: a session other than the pane's, or an active chat without the
confirmation; losing the chat itself (its transcript stays, it can be continued from Chats or `workdeck resume`).

## Approaches

- A. A graceful `/exit` for an idle chat, the tmux session ended for an active one after the confirmation. Cleanest
  for the agent, but a new screen check of the slash-command menu, verified live, about twice the work.
- **B. Always end the tmux session (picked by the user).** The same for Claude Code and Codex; the screen is read only
  to see a draft, with the recognizer part 3 already has. The agent gets the terminal's hangup: no session-end hook of
  its own may run (Workdeck sees the end by its process, as for any chat that dies), and a process the agent detached
  on purpose (`nohup`, a daemon) can outlive it; MCP servers on standard input end with it.
- C. Always graceful: Esc to interrupt, then `/exit`. Rejected: a fragile key sequence over a working agent and open
  menus.

## Behavior

- **The button:** × in the pane header, after ⤢, drawn like it (an SF Symbol `xmark` at ⤢'s size and color, the same
  hover), on every pane that shows a chat whose tmux session exists *(my call: always shown, like ⤢; an idle chat
  closed by mistake loses nothing, it can be continued)*. Help: "End this chat". On a pane whose chat ended (dimmed,
  "ended") × empties the pane without a question *(my call)*. An empty pane has none.
- **Active or not**, decided at the click:
  - active: the chat's tmux session holds more than the chat, since `kill-session` ends all of it: a tmux listing
    made at the click (and again after the screen read) has another pane in it (a split window, another window), or
    another live chat runs there (a nested agent, Codex's app-server running several); a listing that failed, or that
    has no pane of the session, cannot tell, and asks too *(final review)*;
  - active: the chat's state is working or needs you (a question or a permission prompt);
  - otherwise the pane's screen is read twice about 100 ms apart, as the writer does (`ChatScreen`): both
    `promptEmpty` → inactive; `promptWithDraft`, `unknown`, a pane in tmux's copy mode, or no capture → active (fails
    toward asking).
- **Inactive:** the session ends at once.
- **Active:** a modal alert on the window: title "End this chat?"; message by the reason: "Another program runs in
  its terminal too." (a shared session, which comes first), "The agent is working.", "The chat is waiting for your
  answer.", "Text you typed in it has not been sent.", or for an unreadable screen "Workdeck could not read its
  screen."; then "Ending it stops the agent and closes its terminal. You can continue it later, here or from Chats."
  Buttons "End Chat" (destructive, default) and "Cancel". End Chat answers the question with the press, before the
  session is ended; a dismissal without a button cancels *(final review)*. While the alert asks, and until its end is
  done, the pane is kept from the fill and from Open, so End Chat finds the chat it asked about there.
- **Ending:** `tmux kill-session -t =<name>` on Workdeck's tmux server, for the session the pane showed at the click,
  checked again right before (the pane still shows that session); tmux decides whether it is still there, and nothing
  happens when it is gone already. The session name is the only argument; titles never are.
- **Failure:** when tmux did not end it and it is not gone, the pane keeps its chat and the window shows an alert
  "Workdeck could not end this chat." with OK *(final review)*; never for a chat that was gone already. It waits
  until no question shows, and × does nothing while it does.
- **After:** the pane's client ends with the session; the pane becomes empty at once, not "ended". An automatic pane
  is filled again by the fill as usual; a pinned pane stays pinned and kept empty, as with "Leave pane N empty"
  *(my call)*. A pane that had the keyboard gives it up. The chat leaves the list as any ended chat does.
- **Log:** `WorkdeckLog` names the action and the pane's number, never the session name or the title.

## Left to the builder

- Where the decision lives: a pure function from the chat's state and two screen readings to inactive or the alert's
  reason, tested on its own; the grid controller's `close(slot:)` runs it and the kill through a fakeable tmux call.
- Reading the screen reuses the writer's capture and recognizer (`ChatTerminal.capture`, `ChatScreen.recognize`,
  `isInMode`); one close at a time per pane.
- Tests: the decision table; an inactive close ends the session with no alert; an active one asks and ends only on
  "End Chat"; Cancel leaves everything; a session gone before the click or the confirmation ends nothing; a pinned
  pane stays pinned and empty; an ended pane's × empties it; the kill's arguments carry the session name only.
- Docs: `docs/control-room.md` (the × and when it asks), a manual check in `docs/testing.md`, `CLAUDE.md`'s Control
  Room part (the rule that closing a pane never ends the session now has this one exception), `CHANGELOG.md`'s Control
  Room entry, `TODO.md` item 22 (the × done).
