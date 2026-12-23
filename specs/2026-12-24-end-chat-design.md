# Workdeck — End a Chat from Chats and `workdeck`

**Status:** Written 2026-12-24, waiting for the user's approval. From `TODO.md` ("End a chat that runs in tmux", asked on
2026-12-14); the user picked it on 2026-12-24. Branch `feature/control-room`. *My call* marks what the user did not decide.

## Why

A chat in Workdeck's tmux runs on when its window closes. Outside Control Room, whose × ends it, it ends only with `/exit`
typed in it, so forgotten chats pile up, over SSH most of all.

## What

- **Chats window.** A chat that runs in Workdeck's tmux has **End Chat…** last in its `…` and context menus, after a divider.
- **`workdeck`.** The same chat has **End chat…** last in its actions; and `workdeck end ID [--yes]`, `ID` being the chat's.
- **It always asks** *(my call)*: neither place shows the chat's screen, so what is typed in its box cannot be seen. In the window a
  system alert, as its others are *(my call)*; in the view a question box; the command prints the text and
  "Run workdeck end ID --yes to end it.", exit code 1.
- **The question:** "End this chat?" with the chat's title, then a sentence for what it is doing: "It is working. What it is doing stops.",
  "It is waiting for your answer.", or none when idle; "Another pane or chat runs in the same terminal and ends too." when one does; and
  always "Text typed in it and not sent is lost. The chat stays in Chats, and you can continue it." Buttons: **End Chat**, red, and
  **Cancel**, which Return presses *(my call)*.
- **Ending** closes its tmux session, as Control Room's × does. The transcript, the links and the project stay.

## Not

A chat outside Workdeck's tmux (Terminal, VS Code): no item; `workdeck end` says where it is open and to end it there. Several chats at
once. Codex chats. Ending over a link to another Mac.

## Rules

- What the question said must still be true when it is answered: the session is found again by the chat's process, never by its name alone,
  in a listing made then. When the chat ended meanwhile, nothing is ended and nothing is said. When another chat runs in that session now
  (a `/clear`), it is left alone: "The chat is no longer in that terminal."
- A chat that is just being started, continued or moved is left alone ("It is just starting. Try again in a moment."): the window asks the
  guard its other actions ask, the command takes the chat's lock (`ChatStartLocks`).
- The command and the view end it themselves through tmux, without the app; the app's stores see its process go. No new request to the app.
- A failure is said ("tmux could not end the chat.") and the chat stays listed as it is.
- Only the chat's ID reaches a process argument, as its session's name; the title is drawn and nothing else.

## Approaches

1. **Through tmux from each place, one shared rule** (picked): the app has `endSession`, the command has tmux already.
2. A request to the app from the command: fails without the app, and is one more thing to be asked over the socket.
3. Typing `/exit` into the chat: gentler, but it lands in a menu or behind a draft, and a working chat takes it only later.
