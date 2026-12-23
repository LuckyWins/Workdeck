# Workdeck — Control Room: Panes Resized by Their Borders

**Status:** For approval, 2026-12-23. `TODO.md` item 22. Branch `feature/control-room` (the merge into `develop` is the
user's call). Changes part 2's grid (`specs/2026-12-16-control-room-2-terminals-design.md`, §4), whose panes in a layout
are all of one size until now. Drawn on the design canvas: 0U (the window, its borders can be dragged) and 0U′ (step by
step), approved by the user on 2026-12-23.

## Intent

The user (2026-12-23): in a column with two chats they wanted to give one of them a little more height. The screen had
the room, but the only way was to zoom that pane over the whole grid. The borders between panes should be draggable, one
pane growing as its neighbor shrinks, and where borders meet, one drag should move both ways at once.

**Goals:** any border between panes, and any crossing, can be dragged; sizes last, for each layout its own, over closing
the window and a restart.

**Non-goals:** a grid of the user's own (the next plan, in `TODO.md`); sizes that follow a chat or go back by themselves;
more than six panes; resizing by keys.

**Must not happen:** a pane too small to answer its chat in; a client that restarts, loses its screen or its keyboard
because of a drag; a click or drag meant for a terminal taken by a border.

## Approaches

1. **Shares inside today's layouts (picked by the user, 2026-12-23).** A layout is columns with panes in them; it keeps
   the columns' widths and, in each column, the panes' heights. Numbers, slots, pins and the zoom do not change. Gives no
   new layouts, but a grid of one's own can later be stored in the same form.
2. **Free splitting, as tmux and iTerm do.** Any pane split either way. The most flexible, and it covers a grid of one's
   own, but the numbers, the six slots, what is remembered and the automatic fill would all be rebuilt.
3. **AppKit's split views.** No crossings and no lining up, both to be written anyway, and terminals would be made anew
   when the layout changes.

## Design

### 1. Sizes

- A layout's sizes are shares of the grid: the columns' widths, and in each column the heights of its panes. `2×1` has
  two columns of one pane, `1 + 2` a column of one and a column of two, `2×2` two columns of two, `3×2` three of two. The
  8 pt gaps are taken off first, then the rest is shared. Equal shares are exactly today's panes.
- Sizes belong to the place, not to the chat: a chat that moves takes its new pane's size.
- Each layout keeps its own; changing the layout changes no other's.
- Kept in `UserDefaults` under `controlRoom.grid.sizes`: for each layout, by its raw value, the columns, each with its
  width and its panes' heights. Numbers only. A missing, unreadable or impossible value (another count, a share not above
  zero, a sum that is not 1 within rounding) gives that layout equal shares. Written once, as a drag ends.

### 2. Dragging

- **A border inside a column** changes the heights of the two panes it separates and nothing else. **A border between
  two columns** changes the widths of those two columns, all their panes with them.
- **A crossing** is where a border inside a column meets one between columns. When the columns on both sides have their
  borders at the same height, it is one crossing (a cross), and moves the width and both heights. Else there are two (each
  a T), and each moves the width and the height in its own column only. `3×2` has crossings at both of its borders between
  columns, `1 + 2` one, `2×1` none. A crossing's area is 20 × 20 pt over the gaps, and it wins over the borders under it.
- **Lining up:** a height within 8 pt of the next column's border holds there, so a cross can be put together again; so
  does one within 8 pt of the middle, and a width within 8 pt of equal columns. A drag that goes on leaves it.
- **Double-click** makes the two panes, or the two columns, of that border equal; on a crossing, both ways.
- The grab area of a border is its 8 pt gap, no point of a pane *(my call: 0U′ draws no wider; the terminal keeps its
  edges for its own selection)*.
- **The pointer** is the row-resize or column-resize one; over a crossing, the four-way one macOS has for moving, over the
  area and for the whole drag.
- The terminals resize as the drag goes on. tmux and the agent hear only of a changed number of columns or rows, and at
  most ten times a second *(my call)*; the last size is always sent as the drag ends. Panes that keep their size hear
  nothing.

### 3. How it looks

- At rest nothing is drawn, as today. With the pointer on a border, or while it is dragged, a line of 2 pt, white at 55 %
  (black at 45 % in a light window, *my call*), runs along it through the gap. On a crossing, all the borders it moves are
  drawn, and a white dot of 10 pt where they meet.
- No animation, except that a double-click eases to equal in 0.2 s; with Reduce Motion it does not.

### 4. The smallest pane

- 40 columns by 8 rows of text, with the header *(to be tried on a real Claude Code question with four answers in the
  plan's first task, and raised when that does not fit)*. A border stops there; the pointer goes on alone.
- A drag moves only the panes beside it: at its limit it does not push the next one.
- **A smaller window** keeps the shares. Where one would put a pane under the smallest size, that pane is drawn at it and
  the others in that row or column give the room; the kept shares do not change, so a larger window brings them back. In
  a window too small for all of them, that direction is drawn in equal parts and its borders cannot be dragged.

### 5. The rest of the window

- **Zoom:** no border can be dragged under it; the panes keep their sizes and are back as they were.
- **The picker, a card or the welcome over the window:** borders take no pointer. The picker opens under its pane's header,
  wherever that is now.
- A drag gives no pane the keyboard and takes it from none.
- A chat's drag from the list drops on panes as before; a border is no target.
- An ended pane keeps its last screen; at a new size it is cut or has room left, and is not sent again.
- **The chat panel, the list and the rail** change the grid's width as today; the shares hold.
- **VoiceOver:** each border is a splitter with a name ("Between panes 2 and 4", "Between columns 1 and 2") and a value in
  percent, and can be moved by 5 % steps. Crossings are left out: the borders do the same.

## Testing

- Pure, without a window: frames for every layout from shares, equal ones the same as today to the point; drags, limits,
  lining up, crosses and Ts, reset; a small window; reading what is stored, damaged values included.
- In an offscreen window, with events sent to the grab areas: a border, a crossing and a double-click; that a press beside
  the gap reaches the terminal; that a drag keeps the client and the keyboard; how often a size is sent.
- By hand: two or more working chats while dragging, in Claude Code and Codex; the four-way pointer; a restart.

## Left to the builder

Whether one AppKit view holds all grab areas or each has its own; the names of types; how the ten times a second are kept.
