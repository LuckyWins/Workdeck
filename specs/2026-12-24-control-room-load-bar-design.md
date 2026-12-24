# Workdeck — Control Room: the Mac's Load

**Status:** Approved and implemented 2026-12-24; the checks by hand are open (`docs/testing.md`, CR102–CR110). From `TODO.md`,
"The Mac's load at the bottom of Control Room". What was decided while building is at the end.
Branch `feature/control-room`. Drawn on the design canvas and approved by the user on 2026-12-24: 0W (the window) and 0W′
(state by state). Where this spec differs from them, it says so (§3, §4).

## Intent

The user (2026-12-23): with many chats at work the Mac gets slow, and it is not always plain that it is overloaded. They want
to see the whole system's processor and memory at the bottom of Control Room, not Workdeck's own, and who loads it.

**Goals:** a glance says whether the Mac is overloaded; when it is, the bar names the chat or program that loads it most, and
a click gets to that chat; a list shows the rest.

**Non-goals:** ending or slowing anything; history past the last minutes; an alert or a sound; other Macs; disk, network,
graphics, temperature; a setting.

**Must not happen:** a bar that is colored so often that nobody looks; a chat blamed for what it did not start; the bar itself
loading the Mac; what runs on the Mac stored or logged anywhere.

## Approaches

1. **Ask the kernel, sum by chat.** Workdeck reads each process's time and memory itself and adds up the ones a chat started.
   Picked: one reading of all 586 processes took 2 ms on the user's Mac, and nothing is started for it.
2. **Run `ps` or `top` every two seconds.** They also see what belongs to macOS, but start a program each time, give a
   smoothed percent, and count memory in another way than Activity Monitor.
3. **The privileged helper reads.** It would see everything, but a new request to a root process is a poor price for names of
   macOS's own services.

## What macOS tells (tried on the user's Mac, 2026-12-24)

- The processor's use, the swap in use and the memory pressure (normal, warning, critical) are open to any program.
- Time and memory are readable only for the user's own processes: 397 of 586 then. The others (`WindowServer`, Spotlight, other
  system services) stay closed, so they can only be shown together, as what is left.
- A build's processes hang under their chat: compiler, build service, `xcodebuild`, shell, `claude`. But an app that
  `xcodebuild` starts for its tests, a simulator and a virtual machine are started by macOS, and no open interface says for whom.
- With three builds running the processor was at 100%, the pressure at "warning" and 7.2 GB swapped.

## Design

### 1. The bar

- 30 pt high, across the whole window under the list, the grid and the chat panel, always there. A card or the picker dims it with
  the rest.
- Left: **Processor**, its percent and a graph; **Memory** with a word; **Swap** with its size. Right: who loads the Mac most, only
  while the bar is colored, then **What runs**.
- Percent is of the whole Mac: 100% is every core busy.
- The graph has 40 bars of 6 seconds each, four minutes *(my call)*. It starts empty when the window opens. Bars of 85% and more
  have the bar's color while the processor is what colors it.
- Memory's word is macOS's own pressure: `enough`, `short`, `very short`.
- Under 1130 pt of width, where the list goes to its rail, the words, "Mostly" and the swap go; icons, percent, graph and
  memory's word stay.
- VoiceOver reads the bar as one sentence and is told when its color changes, not each new number.

### 2. When it is colored

- **Orange:** the processor at 85% or more in every reading for 10 seconds; or the pressure at "warning" for 10 seconds.
- **Red:** the pressure at "critical" for 10 seconds. The processor alone is never red: the Mac is busy then, not in trouble.
- Back to gray, or from red to orange, once that has been over for 10 seconds.
- The part that is the reason has the color, and so has the bar's background, faintly. Two reasons color both parts; the worse
  one colors the background and decides who is named, the processor when they are equal.
- To be watched in use: whether the pressure stays at "warning" for whole days of ordinary work. If so, orange for memory also
  takes a swap that grows.

### 3. Who loads it

- **A chat** has its agent and everything started under it, on whatever level. With one chat under another, the nearest counts.
  It is named as everywhere in Control Room: its pane's number tile when it is on screen, project › title.
- **Codex's app-server** runs several chats in one process: it is the program Codex, no chat's.
- **A program** is everything else of the user's, summed up by app: a browser's page processes count for the browser. macOS
  has no public way to ask which app a helper belongs to; the private one that Activity Monitor uses is looked up as Workdeck runs,
  and without it a helper is named by the app its file is in, else by its file.
- An app that a chat's tests started is a program, not the chat (above). When it runs from a build folder, its line says
  `from a build`, so a tested Workdeck is not taken for this one.
- **macOS and others** is what is left of the processor. It has no memory number. The canvas shows Spotlight by its name; that is
  not possible.
- Processes that lived less than two seconds count for the one that started them, as far as the kernel passes their time on;
  otherwise they are in "macOS and others". Nothing is counted twice.
- The bar names the one with the most over the last 10 seconds, by processor or by memory, as §2 says: `Mostly`, tile, name, its
  percent or its gigabytes.
- **A click on a chat** picks it in the list and, when a pane shows it, gives that pane the keyboard. It opens and moves nothing
  *(my call)*. On a program it does nothing.

### 4. What runs

- A click on "What runs" opens a list over the bar's right end, at any time; another click, Esc or a click beside it closes it.
  It does not take the keyboard from a pane.
- "What loads this Mac", with Processor and Memory: at most six chats and programs, then "macOS and others". By memory when
  memory is the reason for the color, else by processor. The second line is the heaviest program and how many there are:
  `swift-frontend, 14 processes`. With memory as the reason it is the one with the most memory. It is left out when it would
  only repeat the program's name: one process of that name.
- The number that colors the bar has its color in the first row.
- It follows each reading, but the rows keep their places while the pointer is over them.
- A click on a chat's row does what §3 says and closes the list. A program's row is no button.
- Under the rows, **Open Activity Monitor** (not on the canvas; offered to the user in the conversation).

### 5. Reading

- Every two seconds, off the main actor, only while Control Room's window is open and to be seen: not minimized, nor wholly
  covered. After a pause the first reading only starts the count.
- A process is told by its ID and its start time, so an ID used again is not the old one.
- Processes' arguments and environment are never read: they may hold secrets. Only IDs, times, memory and the program's file.
- A reading that fails leaves the last numbers for 10 seconds, then a dash; the bar goes gray.
- In demo mode and in screenshots the numbers are made up.

### 6. Privacy

Nothing of it is stored, logged, sent, or in Copy Diagnostics: not the load, not what runs. Chat titles are display-only, as
everywhere. `docs/install.md`'s privacy list says that Workdeck reads the names and use of the user's running programs while
Control Room is open.

## Verification

- By tests, with readings made up: the 10 seconds both ways, the worse reason, nested chats, an ID used again, a process that ended
  between readings, one that cannot be read, sums that never pass the whole, the narrow window, rows that hold under the pointer.
- One test reads this Mac's real processes: it finds its own process and takes less than 50 ms.
- By hand: a real build in a chat colors the bar and names that chat; Activity Monitor shows about the same; Workdeck's own
  use with the window open does not noticeably rise.
- `docs/control-room.md`, `CHANGELOG.md` and `CLAUDE.md` in the same plan.

## Left to the builder

Files and types, how the kernel is read, the exact colors in a light window (0W′ has the metrics), how the list is built, as long
as it takes no keyboard.

## Decided while building

- **Names.** A file that is only a version, as a natively installed Claude Code's, is named by the folder that holds the versions.
  A process several chats share is a program's row with everything under it, whatever process macOS holds responsible.
- **Starting anew.** Ten seconds or more between two readings, as after a sleep, drop the numbers, the graph and the color.
- **The bar** names only one that is still there in the last reading. A chat off screen has no tile there; in the list its tile
  has its repository's color and no number, a program's is gray.
- **Under the pointer** nothing moves: a chat or program that ends keeps its place, dimmed, with dashes, and is no button; new
  ones wait. It all settles when the pointer leaves. A list that has no rows yet takes the first that come.
- **A zoomed pane** stays zoomed: a click on a chat in a pane the zoom hides only picks the chat, and the keyboard stays.
- **The list.** A card or the picker closes it. While it is open the borders under it cannot be dragged and the collapsed list
  shows no row under the pointer. The toolbar and the window's shortcuts leave it open. While an input method composes, Esc is
  the input method's. Esc held on after it closed does not reach the agent either. A click beside it
  only closes it; the wheel beside it scrolls what lies there. "macOS and others" has no second line.
- **A chat without a prompt yet** is called "new chat" and is not in the chat list, so a click only gives its pane the keyboard. A click
  on a chat that ended meanwhile does nothing.
- **Memory** is counted in 1024s, as Activity Monitor does.
- **The demo** has programs only, one of them busy for about half a minute.
- **Summed up off the main actor,** as read. On 400 processes the sums took 30 ms with each path taken apart each time, and
  take under half a millisecond with each file's name kept while a process has that file.
- **The percent** has 36 pt, not the canvas's 32, which cut "100%".
- **The window's least height** is 450 pt, 30 more than before, so the panes have what they had.
- **Known limits.** A process that becomes another program of the same name keeps the file it had first.
