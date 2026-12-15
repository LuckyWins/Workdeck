# Landing CLI Scene Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A new landing tour tab, "Your agents from any terminal", whose animation shows the real `workdeck` screens over SSH and a chat that survives a dropped connection.

**Architecture:** The scene lives in the test target next to the other tour scenes (`WorkdeckTests/Screenshots/`). It builds a made-up `InteractiveState`, moves it with the CLI's own `InteractiveModel.handle`, draws `InteractiveModel.lines(...)` in a drawn Terminal window with the CLI's own true-color palette, and records it with the existing `SceneTimeline` / `ScreenshotRenderer.writeAnimation` / `APNGWriter` pipeline. The page gets one tab and slide.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing, the screenshots pipeline (`make screenshots`, `oxipng`), static HTML.

**Spec:** `specs/2026-12-15-landing-cli-scene-design.md` (with `specs/2026-11-09-landing-tour-animations-design.md` §4 for the pipeline, canvas and size rules).

## Global Constraints

- Made-up data only: no real chat title, path, account, email or user name in any frame (anti-goal, spec §1). The scene's home folder is `/Users/dev`, the Mac `mac-mini`, projects from the other scenes (`orbit-app`, `api-server`, `workdeck-site`, `wordle-bot`), accounts `main` and `personal`.
- The screens are the CLI's own: frames come from `InteractiveModel.lines(...)` and `InteractiveModel.handle(...)`; no hand-typed copy of a CLI screen.
- Colors: the CLI's own `TerminalPalette.style(for:)` in true color; no second palette.
- Tab title `Your agents from any terminal`; caption `workdeck shows your chats, live sessions and limits in a terminal, over SSH too. Chats it starts keep running in tmux when the connection drops.` with `workdeck` in `<code>`.
- Files `docs/media/screenshots/cli-terminal-animated.png` (about 14 s, under 8 MB before `oxipng`) and `docs/media/screenshots/cli-home.png` (2×).
- First and last frames identical (the last hold repeats the first frame).
- No change to the app's or the command's behavior; no CHANGELOG line.
- `CLAUDE.md` conventions: Swift 6 strict concurrency, Swift Testing, English only; commits Conventional Commits, header ≤ 72 characters, no `Co-Authored-By`, no mention of Claude or AI tools.
- Only the two new images are committed from `docs/media/screenshots/`; other regenerated images are restored with `git checkout` unless they really changed (`notch-expanded.png` changes on every run).

## Review Focus

- A frame whose CLI line is wider than the window's 80 columns, or a screen taller than its rows: it would crop silently. Task 2's `everyFrameFitsTheWindow` pins it.
- The scene's time zone: `make screenshots` runs with `TZ=Europe/Berlin`; ages and times in the screens must not change with it. Task 2 passes a UTC calendar and a fixed `now`; `theSceneDoesNotDependOnTheTimeZone` pins it.
- The real user's home or name leaking into a frame through a default (`FileManager.homeDirectoryForCurrentUser`, `NSUserName()`). Task 2's `noFrameShowsThisMac` pins it.
- A beat that shows a state the real key flow cannot reach (for example Continue on a screen that has no such item): Task 2 builds each beat's state with `InteractiveModel.handle` and asserts the screen it lands on.
- The page's tab ids after the insert: a tab whose `aria-controls` points at the wrong slide. Task 3's page step checks every tab/slide pair.

---

### Task 1: Styled lines in a drawn Terminal

**Files:**
- Modify: `CLIKit/Terminal/StyledLine.swift` (`TerminalPalette`: `private` → internal, nothing else)
- Modify: `WorkdeckTests/Screenshots/DrawnTerminal.swift` (extract the window chrome; existing look unchanged)
- Create: `WorkdeckTests/Screenshots/StyledTerminal.swift`
- Test: `WorkdeckTests/Screenshots/StyledTerminalTests.swift` (normal run, not gated)

**Interfaces:**
- Produces: `struct TerminalChrome<Content: View>: View` — `init(title: String, width: CGFloat, @ViewBuilder content: () -> Content)`, the title bar, corners, stroke and shadow `DrawnTerminal` draws today; `DrawnTerminal` uses it.
- Produces: `enum TerminalScreenLine: Equatable { case styled(StyledLine); case agent(String); case text(String) }` — a CLI line, a Claude Code answer line (`⏺` in the Claude Code color, as `DrawnTerminal` draws it), or plain shell text (prompt, typed command, `Connection to mac-mini closed.`).
- Produces: `struct TerminalScreen: Equatable { var title: String; var lines: [TerminalScreenLine] }`.
- Produces: `struct StyledTerminal: View` — `init(screen: TerminalScreen, columns: Int = 80, rows: Int = 24)`; a fixed size from the monospaced cell (system monospaced 13 pt, as `DrawnTerminal`), so every frame has the same window size; `static func size(columns: Int, rows: Int) -> CGSize`.
- Produces: `enum TerminalColors` — `static func style(for role: StyleRole) -> (bold: Bool, color: Color)`: `TerminalPalette.style(for:)`'s bold and color as a SwiftUI `Color` (sRGB from the palette's red, green, blue), and the drawn Terminal's default foreground (`Color.white.opacity(0.85)`) where the palette gives `nil`.

- [ ] **Step 1: Tests** in `StyledTerminalTests`:
  - `plainTextUsesTheTerminalsForeground`: `TerminalColors.style(for: .plain)` is not bold and its color is `Color.white.opacity(0.85)`.
  - `rolesUseTheCLIsOwnColors`: for `.working`, `.waiting`, `.dim`, `.level(.critical)`, `.account(1)`, the color equals `Color(.sRGB, red: Double(r)/255, green: Double(g)/255, blue: Double(b)/255)` built from `TerminalPalette.style(for:)`'s color, and bold matches.
  - `theWindowKeepsItsSizeForAnyContent`: `StyledTerminal.size(columns: 80, rows: 24)` is the same for an empty screen and a full one (render both with `ImageRenderer` or compare `size` with a hosting view's fitting size; builder's call), and grows with `columns`.
- [ ] **Step 2: Run** `xcodebuild -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/StyledTerminalTests 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`. Expected: fails to compile (types missing).
- [ ] **Step 3: Implement** the interfaces above. `StyledTerminal` draws each `.styled` line as one `Text` concatenated from its spans, each in `TerminalColors.style(for:)`; rows are fixed-height; lines beyond `rows` are not drawn (Task 2's test keeps them from existing).
- [ ] **Step 4: Run** `StyledTerminalTests` and the other screenshot-target tests that run without the switch (`-only-testing:WorkdeckTests/SceneTimelineTests -only-testing:WorkdeckTests/ScreenshotTests`). Expected: pass; check the "Test run with N tests" line is not 0.
- [ ] **Step 5: Commit** `test: draw the cli's styled lines in a terminal window`.

### Task 2: The scene's timeline and screens

**Files:**
- Create: `WorkdeckTests/Screenshots/CLITerminalAnimation.swift` (the pure part: data, phases, beat states, `screen(at:)`)
- Test: `WorkdeckTests/Screenshots/CLITerminalAnimationTests.swift` (normal run, not gated)

**Interfaces:**
- Consumes: Task 1's `TerminalScreen`, `TerminalScreenLine`; `InteractiveModel.initialState(_:)`, `InteractiveModel.handle(_:_:now:)`, `InteractiveModel.lines(_:width:height:now:calendar:)`, `InteractiveData(macName:home:instances:chats:sessions:limits:tmux:)` (see `WorkdeckTests/CLI/InteractiveFixtures.swift` for building sessions, chats and limits; copy its helpers' approach, not its data).
- Produces: `struct CLITerminalAnimation` with `static let columns = 80`, `static let rows = 24`, `static let phases: [ScenePhase]`, `static let now: Date` (fixed), `static let calendar: Calendar` (UTC), `static func screen(at frame: SceneFrame) -> TerminalScreen`, and `static func data(afterReconnect: Bool) -> InteractiveData`.

The beats (spec §4), as named phases, about 14 s in all (builder's durations; typing a few characters per frame at a transition rate of at most 30 fps, holds long enough to read):
1. `local` (hold): a local shell prompt, empty; window title `dev — zsh`.
2. `ssh` (transition): `ssh mac-mini` typed; then the remote prompt; title `dev — ssh mac-mini` from here on.
3. `workdeck` (transition): `workdeck` typed at the remote prompt.
4. `home` (hold): Home from `data(afterReconnect: false)`: live sessions (`api-server` working, `workdeck-site` waiting), limits, recent chats including `orbit-app`'s.
5. `chats` (transitions and holds): the shortest real key sequence from Home to the `orbit-app` chat selected in Chats (the command menu, `/chats`, ↓), then to continuing it on its own account (⏎, the actions with its continue item, ⏎). Each step's state comes from `InteractiveModel.handle`; when `handle` returns an effect instead of a screen (loading, launching), the scene sets the next state itself, the way the effect would.
6. `claude` (hold): Claude Code in the chat: two or three `.agent` lines (made-up, e.g. "Running the orbit renderer's tests…").
7. `drop` (hold): `client_loop: send disconnect: Broken pipe`, `Connection to mac-mini closed.`, the local prompt; title back to `dev — zsh`.
8. `reconnect` (transition): `ssh mac-mini`, then `workdeck` typed.
9. `home2` (hold): Home from `data(afterReconnect: true)`: `orbit-app` among the live sessions, working; selected.
10. `attach` (hold): after ⏎, the chat: `.agent` "Done. The orbit renderer now batches draw calls; all 48 tests pass." and Claude Code's empty prompt.
11. `end` (hold): repeats the first frame.

- [ ] **Step 1: Tests** in `CLITerminalAnimationTests`:
  - `theSceneLastsAboutFourteenSeconds`: the sum of `phases`' durations is in `13...15`.
  - `theSceneEndsAsItStarts`: `screen(at:)` of the first frame equals that of the last frame; the last frame has `repeatsFirstFrame`.
  - `everyBeatShowsTheRealScreen`: at `home`, the `.styled` lines equal `InteractiveModel.lines(state, width: columns, height: viewHeight, now: now, calendar: calendar)` of `InteractiveModel.initialState(data(afterReconnect: false))`, where `viewHeight` is the rows the scene leaves the view under the shell lines above it (the view draws inline, no alternate screen, as the real one does); at the `chats` beat with the chat selected, the state's screen is Chats and the selected row is the `orbit-app` chat; at the continue beat, a line's `plainText` contains the real continue item's text (read it from the actions screen's source, not typed in the test); at `home2`, a live-session line contains `orbit-app`.
  - `everyFrameFitsTheWindow`: for every frame of `SceneTimeline.frames(phases)`, `screen(at:).lines.count <= rows` and every line's text is at most `columns` characters (`StyledLine.plainText.count`, or the string's count).
  - `theSceneDoesNotDependOnTheTimeZone`: `screen(at:)` of the `home` frame is the same with `NSTimeZone.default` set to `Europe/Berlin` and to `America/Los_Angeles` (restore it afterwards).
  - `noFrameShowsThisMac`: no frame's text contains `NSUserName()` or `FileManager.default.homeDirectoryForCurrentUser.path` (skip the check for a user name shorter than 3 characters).
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/CLITerminalAnimationTests`. Expected: fails to compile.
- [ ] **Step 3: Implement** `CLITerminalAnimation`'s pure part; beat states precomputed once (`static let`), `screen(at:)` picks by `frame.phase` and `frame.progress` (typing: the first `Int(progress × count)` characters).
- [ ] **Step 4: Run** `CLITerminalAnimationTests` and `StyledTerminalTests`. Expected: pass, "Test run with N tests" not 0.
- [ ] **Step 5: Commit** `test: script the landing page's cli scene from the real screens`.

### Task 3: Render the scene and add the tab

**Files:**
- Modify: `WorkdeckTests/Screenshots/CLITerminalAnimation.swift` (`write()`, `writeStill()`, canvas)
- Modify: `WorkdeckTests/Screenshots/ScreenshotTests.swift` (a gated `cliTerminalAnimation` test; `everyImageWasWritten` gains `cli-terminal-animated` and `cli-home`)
- Modify: `Makefile` (the screenshots target's "at least 25 images" check becomes 27)
- Modify: `site/index.html` (tab and slide)
- Create: `docs/media/screenshots/cli-terminal-animated.png`, `docs/media/screenshots/cli-home.png` (generated)
- Modify: `CLAUDE.md` (the `WorkdeckTests/Screenshots/` paragraph), `TODO.md` (Distribution → "Command line tool on the landing page" marked done)

**Interfaces:**
- Consumes: Task 1's `StyledTerminal`, Task 2's `CLITerminalAnimation.phases`, `screen(at:)`, `columns`, `rows`.
- Produces: `CLITerminalAnimation.write() async throws -> URL` (name `cli-terminal-animated`), `writeStill() throws -> URL` (name `cli-home`, the `home` beat), `var canvas: CGSize` (the window's size plus `AlertSessionAnimation.windowMargin` around it, clear, as the other window scenes).

- [ ] **Step 1: Write** `write()` and `writeStill()` like `AlertSessionAnimation`'s (a `SceneState`-style observable holding the current `TerminalScreen`, set in the frame callback; `ScreenshotRenderer.writeAnimation(view, canvas:, frames: SceneTimeline.frames(phases, transitionRate: 30), name:)`), and the gated test in `ScreenshotTests` before `everyImageWasWritten`: `try expectAnimation(try await animation.write(), canvas: animation.canvas, limit: 8_000_000)` and the still exists. Add both names to `everyImageWasWritten`; Makefile check 25 → 27.
- [ ] **Step 2: Render** only this scene: `TEST_RUNNER_WORKDECK_SCREENSHOTS=1 TEST_RUNNER_TZ=Europe/Berlin xcodebuild -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/ScreenshotTests/cliTerminalAnimation() 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST|^Wrote "`, then `oxipng -q -o 4 --strip safe docs/media/screenshots/cli-terminal-animated.png`. Expected: both files written, the test passes. Look at `cli-home.png` and a few frames of the animation (Read the PNG; for frames, decode a few with a short script into the scratchpad) and check: the window is whole, colors match the CLI's, nothing cropped, text readable at 1×.
- [ ] **Step 3: Page.** In `site/index.html` insert the tab after `tab-3` (title and caption from Global Constraints; `data-seconds` = the scene's length rounded up) and its slide after `slide-3` (class as the window scenes, `<picture>` with the still for reduced motion and `data-animated` for the APNG, `loading="lazy" data-zoom`, an alt text describing the scene); renumber the later tabs and slides (`tab-4…7`, `slide-4…7`, their `aria-controls` / `aria-labelledby`). Check: every `tab-N` has `aria-controls="slide-N"` and every `slide-N` has `aria-labelledby="tab-N"`; `python3 -I scripts/release/test_install.py` passes. Open the page (`file://…/site/index.html` with `docs/media/screenshots` reachable as `screenshots/` — copy both into a scratch folder as the Pages workflow does) in a browser, pick the new tab, and screenshot it: the animation plays in the block like the neighboring scenes.
- [ ] **Step 4: Docs.** `CLAUDE.md`'s screenshots paragraph: the landing tour's scenes gain `cli-terminal-animated.png` (`CLITerminalAnimation`: the real `workdeck` screens from `InteractiveModel` on made-up data, drawn by `StyledTerminal` in the CLI's own true-color palette; a dropped SSH connection and the chat still running in tmux) and the still `cli-home.png`. `TODO.md`: the Distribution entry marked done with the spec path.
- [ ] **Step 5: Commit** `docs: add the cli scene to the landing tour` with the two images, `site/index.html`, `ScreenshotTests.swift`, `CLITerminalAnimation.swift`, `Makefile`, `CLAUDE.md`, `TODO.md`. Restore any other regenerated image (`git checkout docs/media/screenshots/<file>`).
