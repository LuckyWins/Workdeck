# Workdeck — Landing CLI Scene Design

**Status:** Draft, 2026-12-15. Closes `TODO.md` → Distribution → "Command line tool on the landing page".

## 1. Intent

The landing tour (`site/index.html`, specs `2026-11-04-landing-page-design.md` and `2026-11-09-landing-tour-animations-design.md`) shows every feature but the `workdeck` command, which is now complete (CLI parts 1–4 and settings from the terminal). One new tab shows it in a short animation, so a visitor sees what the README's "In the terminal too" line promises: your agents from any terminal, over SSH, and chats that keep running when the connection drops.

**Goals**
- One tab, one animated scene of about 17 s (first about 14 s; §4, calmer pacing), a still for reduced motion.
- The scene shows the real `workdeck` screens: what a visitor sees is what the command draws.
- Made-up data only, the same made-up projects and accounts as the other scenes (`orbit-app`, …).

**Non-goals**
- Settings, `/lid`, `/update`, accounts from the terminal: named in the caption at most, not shown.
- Workdeck's tmux from the app side (the notch attaching to a chat): not shown (the user, 2026-12-15: one animation is enough).
- No change to the app or the command.

**Anti-goals**
- A hand-typed imitation of the CLI that drifts from the real screens.
- Any real chat title, path, account or email in a frame.

## 2. Approaches

1. **Real screens (picked by the user, 2026-12-15).** The scene calls the CLI's screen functions (`HomeScreen.lines(...)`, the Chats and actions screens) on a made-up `InteractiveState`, moves it with the CLI's own state machine (`InteractiveModel`, key presses), and draws the returned `StyledLine`s in the drawn Terminal window with the CLI's colors. A screen change shows up in the next `make screenshots`. Costs a small renderer from style roles to colors and a demo state.
2. Hand-drawn lines typed into `DrawnTerminal`. Fastest, but a copy by hand that goes stale with the first screen change.
3. A recording of the real `workdeck` in a pseudo-terminal with a fixture home. Most real, but needs an ANSI parser and depends on tmux and `claude` being present: a fragile render test.

## 3. The Tab

- **Place:** after "Close the lid, the work goes on" (tab 3), as tab 4; the later tabs move down one. *(My call: the scene continues that tab's story — away from the Mac, the work goes on — and the tour's order stays features-first.)*
- **Title:** `Your agents from any terminal`
- **Caption:** `workdeck shows your chats, live sessions and limits in a terminal, over SSH too. Chats it starts keep running in tmux when the connection drops.` *(My call: the README's "In the terminal too" line, shortened to the tab's length; the caption names `workdeck` in `<code>`.)*
- `data-seconds` = the scene's length, rounded up.
- Slide class `slide` without `bleed`, as Closed-Lid Mode's slide: the 80 × 24 window is about 1.46:1 and the block about 1.1:1, so `bleed`'s cover crop would cut the window's sides and the first characters of every line (as built, 2026-12-15). Alt text describing the scene.

## 4. The Scene — `cli-terminal-animated.png` (about 17 s)

As built (the user, 2026-12-15: calmer pacing). The first cut ran about 14 s through the actions list and the account picker, most screens held 0.35–0.8 s, and every screen change was a hard cut: it felt jerky. Now ⏎ on the chat continues it at once, as the real command does, every screen holds long enough to read, and screen changes dissolve.

```
Terminal window, title "dev — ssh mac-mini"
$ ssh mac-mini ─▶ $ workdeck (typed)
≈ Home: live sessions (one working, one waiting), limits, recent chats  1.7 s
/ ≈ the command menu over Home, /chats highlighted                      1.2 s
⏎ ≈ Chats: projects and their chats                                     1.5 s
↓ orbit-app's header 0.5 s ─▶ ↓ its chat 0.5 s ─▶ ⏎ continues it at once
≈ Claude Code runs (drawn as in the alert scene): ⏺ Running the tests…  1.6 s
≈ the connection drops: "Connection to mac-mini closed.", local prompt  1.2 s
$ ssh mac-mini ─▶ $ workdeck (typed)
≈ Home: that chat among the live sessions, working 1.3 s ─▶ ↑ to it 0.5 s
⏎ ≈ attached: ⏺ Done. All 48 tests pass.                                1.6 s
≈ back to the first frame (the empty local prompt)
```

`≈` marks a dissolve.

- **Real screens:** Home and Chats are the CLI's own screen functions on a made-up state built in the test target (sessions, chats, limits, accounts), with a fixed `now`. Moving through them uses the CLI's key handling where it is pure (`InteractiveModel`); where an effect would run (loading, launching `claude`, attaching), the scene sets the next state itself. *(Builder's call where exactly that line falls.)* ⏎ on the chat asks for `.continueChat(chat, owner, here: false)`, which the scene shows as Claude Code at work.
- **Not CLI screens, drawn as the alert scene draws Claude Code:** the shell prompt and typed commands, Claude Code's lines inside tmux (Workdeck's tmux has no status bar: `set -g status off`, so none is drawn), the disconnect lines.
- **Pacing:** a screen worth reading holds 1.5–2 s (Home, Chats, Claude Code at work, Home after reconnecting with orbit-app live, the attached chat; the drop's lines stay while `ssh` is typed again), the menu 1.2 s, a selection move 0.5 s.
- **Typing and selection moves** change the screen at once, as in a real terminal: commands appear a character a frame, a key press moves the selection one step.
- **Dissolves:** every other change (the view opening, the menu, Chats, the jump to Claude Code, the disconnect, back into `workdeck`, attaching, the loop's start) cross-fades over 0.2 s in five frames. The window stays still; only its content blends, the next screen faded in over the last one, and the title switches at the midpoint. A dissolve blends only the two neighbouring frames, each the command's own. The next screen fades in over the window's content from outside the window's shadowed view: a fading layer inside it shifts the shadow's pixels a little, and every dissolve frame would then store the whole canvas. Each dissolve frame still stores all the text of both screens, so five frames (not six) keep the file under 8 MB before `oxipng` (about 6.9 MB, 4 MB after).
- **Size:** about 80 × 24 cells, so the Home screen fits whole; the window keeps the drawn Terminal's look (§4.2 of the animations spec).
- **Still, `cli-home.png`:** the Home screen in the window, at 2×.

## 5. How It Is Made

- The existing pipeline (animations spec §4.1): a pure timeline of phases (`SceneTimeline`), frames recorded in one offscreen window, `APNGWriter`, `oxipng` in `make screenshots`. Last hold repeats the first frame.
- **Styled lines in the drawn Terminal:** a test-target view renders `[StyledLine]` in the system monospaced font, each role in the color the CLI itself emits for it in true color, taken from the CLI's own mapping (no second palette). `DrawnTerminal` gains a way to show such lines (builder's call: a mode or a sibling view sharing its window chrome).
- Canvas and size as the other window scenes: clear canvas, the file under 8 MB before `oxipng`.

## 6. Edge Cases

| Condition | Behavior |
|---|---|
| Reduced motion | `cli-home.png`. |
| A CLI screen changes | `make screenshots` remakes the scene and the still. |
| A screen gets wider than the window | The render test fails (a line longer than the window's columns), not a cropped frame. |

## 7. Testing

- **Timeline (normal run):** total length; first and last frames the same state; each beat's screen is the one named in §4 (Home, the menu, Chats with the chat selected, ⏎ on it asking for `.continueChat`, Home with the chat live); every frame's text is the real screen's, whatever its wording; the hold lengths of §4; which changes dissolve, and that a dissolve shows only its two neighbouring screens.
- **Rendering (screenshots switch only):** the file written, an APNG with more than one frame and loop count 0, 2× canvas, first and last frames identical, under 8 MB; the still written; `everyImageWasWritten` includes both.
- The site: `scripts/release/test_install.py` still passes.

## 8. Documentation

- `site/index.html`: the new tab and slide, the later tabs renumbered.
- `CLAUDE.md`: the screenshots note mentions the CLI scene and the styled-line rendering.
- `TODO.md`: "Command line tool on the landing page" marked done.
- No CHANGELOG line: the app does not change.
