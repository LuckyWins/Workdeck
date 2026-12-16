# Control Room Part 2 — The Terminal Grid Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Put the live terminals of the chats in Workdeck's tmux in a grid in the middle of the Control Room window, as artboards 0, 2A and 0G of the design canvas draw them.

**Architecture:** Each pane is a SwiftTerm `LocalProcessTerminalView` subclass running one tmux client (`attach -t <session>`) on Workdeck's server. A pure grid model (layout and six slots of tmux session names, persisted) sits under an app-level `@MainActor @Observable` grid controller that the window, the panes, the picker and the app's open paths share. Panes show tmux sessions, not chats: the controller maps each Workdeck tmux session to the newest live chat in it.

**Tech Stack:** Swift 6 (strict concurrency, `MainActor` default isolation), SwiftUI with AppKit views, SwiftTerm (SPM), tmux, Swift Testing.

**Spec:** `specs/2026-12-16-control-room-2-terminals-design.md` (part 1: `specs/2026-12-15-control-room-1-window-design.md`).

## Global Constraints

- Read `CLAUDE.md` first; its conventions bind every task (English only, comments in the codebase's style, `nonisolated` pure types, protocols over system services, Conventional Commits with no `Co-Authored-By` and no mention of Claude or AI).
- The design canvas's artboards 0, 2A and 0G are the reference for arrangement and look; every value below that comes from them is to be used as written. Where the spec marks *(my call)*, that is decided.
- One new dependency only: SwiftTerm, `https://github.com/migueldeicaza/SwiftTerm`, "Up to Next Minor" from the newest tag that builds (v1.99.6 was the newest on 2026-12-07; check `git ls-remote --tags`). Its manifest also names swift-argument-parser, swift-docc-plugin and swift-png: they may be resolved, never linked into a Workdeck target.
- Privacy: a pane's screen and scrollback live in memory only; never stored, logged, in `description`/`customMirror`, diagnostics, the feedback attachment or `recap.json`. A tmux client's arguments carry the session name only. The slots in `UserDefaults` are session names, never titles.
- Never kill a tmux session, never detach another client, never change the tmux server's settings. Panes attach with `-N` (never start a server).
- Tests never touch the user's tmux server (socket name `workdeck`): a test with a real tmux uses a socket name of its own, kills that server at the end, and is skipped when no tmux is installed.
- Keys reach a pane only while it is the first responder (a click in it, ⌥1–6, ⌥N, §7a). The list keeps its ↑↓/Return while it has the keyboard.
- New Swift files need no `project.pbxproj` edit (synchronized groups); only Task 1 edits it, for the package.
- Copy (exact strings): "Terminals"; "N of M on screen"; "· +K waiting off screen"; layout labels "2×2", "1 + 2", "3×2"; shortcuts line "⌥1–4 focus a pane · ⌥Z zoom · ⌥N next that needs you · ⌘0 chat list" (with "⌥1–6" in 3×2); "Empty", "Show a chat…"; "ended"; "Detached — click to attach again"; "new chat"; picker "Show in pane N", "now: repository › title", "Find a chat", sections "WAITING FOR YOU, NOT ON SCREEN", "NOT ON SCREEN", "ON SCREEN · SWAPS PLACES", "Leave pane N empty", "↑↓ ⏎ · esc".
- Sizes (artboard 0, spec §3, §5): the feed column 368 pt; the window's default size 1400 × 900; a pane's minimum width 480 pt; the list goes to its rail below a window width of 1130 pt *(spec's my call, value set here)*; pane terminal font `NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)`; borders 2 pt blue (keyboard), 2 pt orange (needs you), 1 pt separator otherwise.
- Test cadence: run the suites a task touches; the full suite only at Task 10. Task 0 is a part 1 fix that goes first; after it, install the app (`make install`) so the user can check it while part 2 is built.

## Review Focus

1. **Keys into the wrong chat.** A click on a list row, ↑↓ and Return in the list never give a pane the keyboard; only a click in a pane, ⌥1–6 or ⌥N do. Test: Task 7, `aListPickNeverGivesAPaneTheKeyboard`.
2. **Closing the window or emptying a pane must leave the session running.** Test: Task 6, `closingAPaneEndsItsClientNotItsSession` (real tmux, private socket).
3. **`/clear` in a pane.** The chat ID changes, the tmux session does not: the pane stays live and its header follows the new chat ("new chat" while blank). Test: Task 3, `aPaneFollowsItsSessionAcrossAClear`.
4. **A grid restored at launch with sessions gone.** Their slots come back empty, and no client is started for them. Test: Task 4, `goneSessionsLeaveEmptySlotsOnOpening`.
5. **The window closed.** Open, the notch and new tmux chats behave exactly as before (Terminal). Test: Task 9, `withTheWindowClosedAttachOpensTerminal`.

---

### Task 0: No "You" for a turn the user did not start (part 1 fix, before part 2)

The user (2026-12-16, a screenshot): Control Room showed two bare "You" bubbles where they had written nothing. Claude Code starts a turn for a subagent's hand-back (`origin.kind == "peer"`) and a background task's notification (`origin.kind == "task-notification"`): the hook reports `UserPromptSubmit`, `PromptReader` rightly finds no prompt of the user's (`typedOrigin` is `"human"`), and the feed shows "You" with nothing (checked on this session's transcript, keys only).

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Words/PromptReader.swift`, `Words/TranscriptWordsSource.swift` (`AgentWordsSource.prompts`), `ControlRoomReader.swift` (prompts, awaited prompts), `ControlRoomController.swift`, `Views/ControlRoomFeedView.swift` (`ControlRoomFeedRow.rows`)
- Modify: the test fakes of `AgentWordsSource` (`FakeWordsSource`)
- Test: `WorkdeckTests/ControlRoom/PromptReaderTests.swift`, `ControlRoomControllerTests.swift`, `ControlRoomViewsTests.swift`

**Interfaces:**
- Produces:

```swift
/// What a turn's start reads as: the user's prompt, or a turn the user did not start.
nonisolated struct ReadPrompts: Equatable, Sendable {
    var typed: [Date: AgentWords] = [:]
    var notYours: Set<Date> = []     // a line at the start with an `origin.kind` other than "human"
}
// AgentWordsSource:
func prompts(for chat: FeedChat, starts: [Date], activeAt: Date) async -> ReadPrompts
// ControlRoomController:
func isNotYours(_ key: PromptKey) -> Bool
// ControlRoomFeedRow:
static func rows(_ items: [FeedItem], everyone: Bool, hasWords: (TurnKey) -> Bool, isNotYours: (PromptKey) -> Bool) -> [ControlRoomFeedRow]
```

- [ ] **Step 1: Write failing tests:**
  - `PromptReaderTests.aPeerOrNotificationTurnIsNotYours`: transcript lines with `origin.kind` `"peer"` and `"task-notification"` at two starts → `notYours` holds both, `typed` neither; a `"human"` line and a line without `origin` stay `typed`; a `queued_command` attachment with a non-human origin is `notYours`.
  - `ControlRoomControllerTests.aTurnYouDidNotStartIsNotAwaited`: a start read as not yours is never read again (the awaited budget is not spent) and `isNotYours` is true.
  - `ControlRoomViewsTests.aTurnYouDidNotStartShowsNoYou`: `rows` drops that `.you` item and keeps the turn's steps and words.
  - Only the kind is read: the tests assert that `notYours` carries dates, never text.
- [ ] **Step 2: Run** `… -only-testing:WorkdeckTests/PromptReaderTests -only-testing:WorkdeckTests/ControlRoomControllerTests -only-testing:WorkdeckTests/ControlRoomViewsTests …` — expected: compile failure.
- [ ] **Step 3: Implement.** The line matched to a start is read as today; a non-human `origin.kind` (on the line, or on a `queued_command` attachment) records the start in `notYours` instead of being skipped as missing. A line without `origin` is still judged by its text. Codex has no such kind: unchanged. Update part 1's spec §12.5 with one sentence (turns from a subagent's hand-back or a task notification show no "You") and `CLAUDE.md`'s `PromptReader` description.
- [ ] **Step 4: Run** — expected: pass.
- [ ] **Step 5: Commit** `fix(app): show no you for a turn the user did not start`.

### Task 1: SwiftTerm in the project

**Files:**
- Modify: `Workdeck.xcodeproj/project.pbxproj` (package reference, product dependency, build file, Frameworks entry, the Workdeck target's `packageProductDependencies`, the project's `packageReferences`; IDs in the `0000000000000005X0000000/1` pattern DynamicNotchKit and Sparkle use)
- Modify: `Workdeck.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
- Modify: `Makefile`, `.github/workflows/release.yml`, `CLAUDE.md` (Build and Test commands; Conventions' agreed exceptions), `README.md` (line 63's credits)
- Test: `WorkdeckTests/ControlRoom/ControlRoomTerminalTests.swift` (new)

**Interfaces:**
- Produces: `import SwiftTerm` available to the Workdeck app target (only that target links it).

- [ ] **Step 1: Write the failing test** `swiftTermDrawsFedText` in a new `@MainActor struct ControlRoomTerminalTests`: makes a `TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))`, feeds `"hello grid"` with `feed(text:)`, and expects the first buffer line's text to start with `"hello grid"` (use SwiftTerm's line accessor on `getTerminal()`).
- [ ] **Step 2: Run** `xcodebuild -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/ControlRoomTerminalTests 2>&1 | grep -E "error:|recorded an issue|Test run with"` — expected: build error, `no such module 'SwiftTerm'`.
- [ ] **Step 3: Add the package.** Resolve it with `xcodebuild -resolvePackageDependencies`. SwiftTerm applies a build tool plugin (`SwiftTermBuildInfoPlugin`). If `xcodebuild` refuses it as unvalidated, add `-skipPackagePluginValidation` to every `xcodebuild` in `Makefile` (build, test, screenshots) and in `release.yml`'s archive, and to CLAUDE.md's Build/Test commands. Then add the dependency to CLAUDE.md's agreed exceptions: "SwiftTerm (MIT, SPM, "Up to Next Minor" from <tag>) for Control Room's terminal panes". Add to README line 63: "Control Room's terminals are drawn with [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT)."
- [ ] **Step 4: Run** the Step 2 command, then `make build` — expected: the test passes and the Release build succeeds. Check that `otool -L build/Build/Products/Release/Workdeck.app/Contents/MacOS/Workdeck` (or the frameworks folder) shows no ArgumentParser, DocC or PNG product.
- [ ] **Step 5: Commit** `build: add swiftterm for control room's terminal panes`, naming the pinned tag and whether the plugin flag was needed in the body.

### Task 2: The grid model and its persistence

**Files:**
- Create: `Workdeck/Features/ControlRoom/Grid/ControlRoomGrid.swift`
- Create: `Workdeck/Features/ControlRoom/Grid/ControlRoomGridStore.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridTests.swift`

**Interfaces:**
- Produces:

```swift
nonisolated enum ControlRoomGridLayout: String, CaseIterable, Sendable {
    case twoByTwo = "2x2", oneAndTwo = "1+2", threeByTwo = "3x2"
    var slotCount: Int      // 4, 3, 6
    var label: String       // "2×2", "1 + 2", "3×2"
}

nonisolated struct ControlRoomGrid: Equatable, Sendable {
    static let slotLimit = 6
    var layout: ControlRoomGridLayout = .twoByTwo
    private(set) var slots: [String?]                 // always 6 tmux session names; slots past the layout are remembered
    var visibleSlots: Range<Int> { get }              // 0..<layout.slotCount
    func session(in slot: Int) -> String?
    func slot(of session: String) -> Int?            // visible slots only
    var onScreen: [String] { get }                    // sessions in visible slots, in slot order
    var firstEmptySlot: Int? { get }                  // visible only
    mutating func place(_ session: String, in slot: Int)
    mutating func clear(_ slot: Int)
    mutating func keepOnly(_ alive: Set<String>)      // every slot whose session is not alive becomes nil
}

@MainActor final class ControlRoomGridStore {
    init(defaults: UserDefaults = .standard)
    func load() -> ControlRoomGrid
    func save(_ grid: ControlRoomGrid)
}
```

- [ ] **Step 1: Write failing tests** in `ControlRoomGridTests`:
  - `layoutsHaveTheirSlotsAndLabels`: 4/3/6 slots; labels "2×2", "1 + 2", "3×2".
  - `placingAChatOnScreenSwapsTheTwo`: `a` in 0, `b` in 1; `place("a", in: 1)` → slot 0 `"b"`, slot 1 `"a"`.
  - `placingIntoAnEmptySlotMovesTheChat`: `a` in 0; `place("a", in: 2)` → slot 0 nil, slot 2 `"a"`.
  - `aSmallerLayoutRemembersTheOthersPlaces`: 3×2 with `a`…`f`; layout 2×2 → `onScreen == ["a","b","c","d"]`, `slot(of: "e") == nil`; back to 3×2 → `session(in: 4) == "e"`.
  - `placingARememberedChatTakesItOffItsHiddenSlot`: 2×2 with `e` remembered in slot 4; `place("e", in: 0)` → slot 4 nil, slot 0 `"e"`, slot 0's previous chat goes to slot 4 (a swap, as on screen).
  - `firstEmptySlotIsVisibleOnly`.
  - `keepOnlyEmptiesGoneSessions`.
  - `theGridRoundTripsThroughDefaults` (with `makeTestDefaults()`): layout and six slots, nil as empty; a stored array of the wrong length or an unknown layout loads as the default grid.
- [ ] **Step 2: Run** `… test -only-testing:WorkdeckTests/ControlRoomGridTests …` — expected: fails to compile.
- [ ] **Step 3: Implement** both files. Keys: `"controlRoom.grid.layout"` (raw value) and `"controlRoom.grid.slots"` (`[String]` of 6, `""` for an empty slot), in the style of `NotesSettings`.
- [ ] **Step 4: Run** — expected: pass.
- [ ] **Step 5: Commit** `feat(app): add control room's grid model`.

### Task 3: Which chat runs in each tmux session

**Files:**
- Modify: `Workdeck/Features/ControlRoom/ControlRoomChat.swift` (`inTmux: Bool` becomes `tmuxSession: String?` with `var inTmux: Bool { tmuxSession != nil }`; `live(…, inTmux:)` becomes `live(…, tmuxSession: (ClaudeSession) -> String?)`)
- Create: `Workdeck/Features/ControlRoom/Grid/ControlRoomTmuxChat.swift`
- Modify: `Workdeck/Features/ControlRoom/ControlRoomController.swift` (`rebuildRows()` ~:521, `refreshTmux()` ~:443)
- Test: `WorkdeckTests/ControlRoom/ControlRoomControllerTests.swift`

**Interfaces:**
- Consumes: `WorkdeckTmuxing.sessionName(for:)`, `ClaudeSession` (`id`, `status`, `since`, `lastEventAt`, `isBlank`, `instance`), `ControlRoomHistory.chat(_:)`.
- Produces:

```swift
nonisolated struct ControlRoomTmuxChat: Equatable, Sendable {
    let sessionName: String
    let chat: FeedChat
    let title: String?          // nil while blank or untitled: the views say "new chat"
    let status: SessionStatus
    let since: Date             // the status's start
    let lastActivity: Date
    let isBlank: Bool
    static func bySession(_ sessions: [ClaudeSession], titles: [String: String],
                          sessionName: (ClaudeSession) -> String?) -> [String: ControlRoomTmuxChat]
}
// ControlRoomController:
private(set) var tmuxChats: [String: ControlRoomTmuxChat]   // by tmux session name; blank sessions included
private(set) var hasReadTmux: Bool                          // a tmux refresh finished since the window opened
func waitingCall(for sessionID: String) -> PendingCall?     // the call a "needs you" waits on, when read
```

- [ ] **Step 1: Write failing tests** in `ControlRoomControllerTests` (with `FakeWorkdeckTmux.names`):
  - `tmuxChatsAreKeyedBySessionName`: two live sessions, one in tmux `"s1"` → `tmuxChats.keys == ["s1"]`, its chat's ID and title.
  - `aPaneFollowsItsSessionAcrossAClear`: session `a` in `"s1"`; it ends and blank session `b` appears with the same pid in `"s1"` → `tmuxChats["s1"]?.chat.sessionID == "b"`, `isBlank`, `title == nil`.
  - `theNewestChatOfASessionWins` (Codex's app-server leaves two live chats in one session): the higher `lastEventAt` wins.
  - `hasReadTmuxTurnsTrueAfterTheFirstRefreshAndFalseOnClose`.
  - The existing tests that check `inTmux` keep passing (it is now computed).
- [ ] **Step 2: Run** `… -only-testing:WorkdeckTests/ControlRoomControllerTests -only-testing:WorkdeckTests/ControlRoomViewsTests …` — expected: compile failure.
- [ ] **Step 3: Implement.** Rebuild `tmuxChats` in `rebuildRows()` from `currentSessions()` (blank ones included); `waitingCall(for:)` goes through `waitingRequests[sessionID]` and `call(for:)`.
- [ ] **Step 4: Run** — expected: pass.
- [ ] **Step 5: Commit** `feat(app): tell control room which chat runs in each tmux session`.

### Task 4: The grid controller

**Files:**
- Create: `Workdeck/Features/ControlRoom/Grid/ControlRoomGridController.swift`
- Modify: `Workdeck/App/AppDelegate.swift` (create it lazily beside `controlRoom`; chain `controlRoom.onOpenChange` to both `presence.windowOpenChanged` and `controlRoomGrid.windowOpenChanged`; `bringForward: { WindowOpener.shared.open(ControlRoomWindow.id); NSApp.activate() }`)
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridControllerTests.swift`

**Interfaces:**
- Consumes: Task 2's `ControlRoomGrid`, `ControlRoomGridStore`; Task 3's `tmuxChats`, `hasReadTmux`.
- Produces:

```swift
@MainActor @Observable final class ControlRoomGridController {
    init(controlRoom: ControlRoomController, store: ControlRoomGridStore, bringForward: @escaping () -> Void)
    private(set) var grid: ControlRoomGrid
    var keyboardSlot: Int?               // the pane that is first responder; set by the panes (Task 6/7)
    private(set) var focusRequest: Int?  // a pane to make first responder; the pane clears it with `focusHandled()`
    private(set) var zoomedSlot: Int?
    var pickerSlot: Int?                 // the pane whose picker shows
    private(set) var pickerPreselect: String?
    func openPicker(for slot: Int)            // "Show a chat…", the title's ⌄
    func closePicker()                        // pickerSlot and pickerPreselect go
    func windowOpenChanged(_ isOpen: Bool)   // open: load the grid; closed: keyboard, zoom and picker go
    func setLayout(_ layout: ControlRoomGridLayout)
    func place(_ session: String, in slot: Int)
    func clear(_ slot: Int)
    func focus(_ slot: Int)
    func focusHandled()
    func toggleZoom()                         // zooms `keyboardSlot` (or slot 0)
    func nextNeedingYou()                     // ⌥N, spec §8
    var counts: (onScreen: Int, total: Int, waitingOffScreen: Int) { get }
    func show(session: String, isNew: Bool) -> Bool   // spec §7a; false while the window is closed
}
```

- [ ] **Step 1: Write failing tests** (a controller from `ControlRoomFixture`, `FakeWorkdeckTmux.names`, `makeTestDefaults()`):
  - `goneSessionsLeaveEmptySlotsOnOpening`: stored slots `["s1","gone",…]`; open; after `hasReadTmux`, `grid.session(in: 1) == nil`, `s1` kept.
  - `countsAreOnScreenTotalAndWaitingOffScreen`: 3 tmux chats, 1 placed, 1 off screen waiting → `(1, 3, 1)`.
  - `nextNeedingYouGoesToTheNextWaitingPaneAfterTheKeyboard`, wrapping, skipping non-waiting panes; with none on screen but one off screen → `pickerSlot == keyboardSlot ?? 0`.
  - `showFocusesAChatOnScreen`, `showPlacesAChatInTheFirstEmptyPane`, `showOpensThePickerWhenTheGridIsFull` (`pickerPreselect == session`), `aNewChatWithAFullGridIsOnlyListed` (returns true, grid unchanged, no picker), `showWithTheWindowClosedReturnsFalse`; `bringForward` is called on every `true` but the listed-only one.
  - `closingTheWindowDropsKeyboardZoomAndPicker`; every placement is saved to the store.
- [ ] **Step 2: Run** `… -only-testing:WorkdeckTests/ControlRoomGridControllerTests …` — expected: compile failure.
- [ ] **Step 3: Implement.** "Needs you" means `status == .waiting`. Save to the store on every grid change. Prune with `keepOnly(Set(tmuxChats.keys))` once per opening, at the first `hasReadTmux`.
- [ ] **Step 4: Run** — expected: pass.
- [ ] **Step 5: Commit** `feat(app): add control room's grid controller`.

### Task 5: The pane picker's rows and states

**Files:**
- Create: `Workdeck/Features/ControlRoom/Grid/ControlRoomPicker.swift`
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomText.swift` (the picker's and the grid's strings from Global Constraints)
- Test: `WorkdeckTests/ControlRoom/ControlRoomPickerTests.swift`

**Interfaces:**
- Consumes: `ControlRoomTmuxChat`, `ControlRoomGrid`, `PendingCall`.
- Produces:

```swift
nonisolated enum ControlRoomPickerSection: CaseIterable, Sendable { case waitingOffScreen, offScreen, onScreen
    var title: String }  // "WAITING FOR YOU, NOT ON SCREEN", "NOT ON SCREEN", "ON SCREEN · SWAPS PLACES"
nonisolated enum ControlRoomPickerState: Equatable, Sendable {
    case asksQuestion(since: Date), needsYou(since: Date), working, finished, idle(since: Date)
    func text(now: Date) -> String   // "asks a question · 3m", "needs you · 3m", "working", "✓ finished", "idle 1 h"
    var isOrange: Bool }
nonisolated struct ControlRoomPickerRow: Identifiable, Equatable, Sendable {
    let id: String /* tmux session name */; let project: String; let title: String; let state: ControlRoomPickerState; let slot: Int? }
nonisolated enum ControlRoomPicker {
    static func sections(chats: [String: ControlRoomTmuxChat], grid: ControlRoomGrid, query: String,
                         call: (String) -> PendingCall?, now: Date) -> [(ControlRoomPickerSection, [ControlRoomPickerRow])]
}
```

- [ ] **Step 1: Write failing tests:**
  - `sectionsSplitWaitingOffScreenOnScreen`, with empty sections left out.
  - `onScreenRowsCarryTheirSlot`.
  - `searchMatchesProjectAndTitleIgnoringCase`.
  - `statesReadAsDrawn`: a `.questions` call → `"asks a question · 3m"`; a command → `"needs you · 3m"`; working → `"working"`; idle with last activity 4 minutes ago → `"✓ finished"`; 11 minutes → `"idle 11 min"`; 2 hours → `"idle 2 h"`; 3 days → `"idle 3 d"`.
  - `aBlankChatIsANewChat`: title `"new chat"`.
  - Rows within a section sort by last activity, newest first.
- [ ] **Step 2: Run** — expected: compile failure.
- [ ] **Step 3: Implement.** "finished" means idle with its last activity within 10 minutes (spec §7). The minute figure for questions and needs-you uses part 1's relative time (`ControlRoomText`'s `4m`/`2h` form).
- [ ] **Step 4: Run** — expected: pass.
- [ ] **Step 5: Commit** `feat(app): sort control room's chats for the pane picker`.

### Task 6: A terminal pane

**Files:**
- Modify: `AgentCore/Tmux/WorkdeckTmux.swift` (`clientArguments(_:_:socketName:)`, default `socketName`)
- Create: `Workdeck/Features/ControlRoom/Grid/ControlRoomTerminal.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomTerminalTests.swift`

**Interfaces:**
- Produces:

```swift
// AgentCore
static func clientArguments(_ tmux: URL, _ command: [String], socketName: String = socketName) -> [String]

// Workdeck
nonisolated enum ControlRoomPaneClient {
    /// `/usr/bin/env` and its arguments: `WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.attach(name: session), socketName:)`.
    static func command(tmux: URL, session: String, socketName: String = WorkdeckTmux.socketName) -> (executable: String, arguments: [String])
    /// `KEY=VALUE` lines: `base` without `TMUX` and `TMUX_TMPDIR`, with `TERM=xterm-256color` and `COLORTERM=truecolor`.
    static func environment(_ base: [String: String]) -> [String]
}

/// One pane's terminal: SwiftTerm's `LocalProcessTerminalView` with the pane's font and colors, Option as Meta, and a
/// drag that selects in the pane (mouse reporting off from `mouseDown` to `mouseUp`) while the wheel still goes to tmux.
final class ControlRoomTerminal: LocalProcessTerminalView {
    var onFirstResponder: ((Bool) -> Void)?
    var onProcessEnd: (() -> Void)?
    func apply(dark: Bool)       // dark: background near #121214, text near #C7C7CC; light: white and black (spec §5)
    func attach(_ command: (executable: String, arguments: [String]), environment: [String])
}

struct ControlRoomTerminalView: NSViewRepresentable {
    let session: String
    let tmux: URL
    var socketName = WorkdeckTmux.socketName
    let focusRequested: Bool                  // makes it first responder once
    let onFirstResponder: (Bool) -> Void
    let onProcessEnd: () -> Void
    // makeNSView starts the client; dismantleNSView calls `terminate()`.
}
```

- [ ] **Step 1: Write failing tests:**
  - `aPaneAttachesWithTheSessionNameOnly`: `command(tmux: /opt/homebrew/bin/tmux, session: "abc")` → executable `/usr/bin/env`, arguments end with `["-N", "-u", "-L", "workdeck", "attach", "-t", "abc"]` (check `WorkdeckTmux.attach(name:)`'s exact form).
  - `theEnvironmentDropsTmuxAndAsksForColor`: `TMUX`/`TMUX_TMPDIR` gone, `TERM=xterm-256color`, `COLORTERM=truecolor`, others kept.
  - Real tmux, `@Suite(.serialized, .enabled(if: WorkdeckTmuxController.installedTmux() != nil))`, socket `"workdeck-test-" + 8 random hex`, server started with `-f /dev/null`: `aPaneShowsItsSession` (a session running `printf 'hello pane'; sleep 30`; the pane's buffer shows `hello pane` within 5 s) and `closingAPaneEndsItsClientNotItsSession` (after `terminate()`, `onProcessEnd` fires and `tmux -L <socket> has-session -t <name>` still exits 0). Every test ends with `kill-server` on its socket.
- [ ] **Step 2: Run** — expected: compile failure.
- [ ] **Step 3: Implement.** SwiftTerm has no line-spacing setting: keep its default and say so in a comment (spec §5's 1.5 cannot be set). Never log what the terminal shows.
- [ ] **Step 4: Run** `… -only-testing:WorkdeckTests/ControlRoomTerminalTests -only-testing:WorkdeckTests/WorkdeckTmuxTests -only-testing:WorkdeckTests/TmuxRunnerTests …` — expected: pass (the real-tmux tests run when tmux is installed).
- [ ] **Step 5: Commit** `feat(app): add control room's terminal pane`.

### Task 7: The window with the grid

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomWindow.swift` (detail: grid and feed side by side; `minWidth: 940`; rail below 1130 pt; the hidden shortcuts ⌥1–6, ⌥Z, ⌥N, ⌘0 as `.keyboardShortcut` buttons)
- Modify: `Workdeck/App/WorkdeckApp.swift` (`.defaultSize(width: 1400, height: 900)`; pass the grid controller)
- Create: `Workdeck/Features/ControlRoom/Grid/ControlRoomGridView.swift` (header, layout switch, panes in the layout, zoom, shortcuts line)
- Create: `Workdeck/Features/ControlRoom/Grid/ControlRoomPaneView.swift` (header, border, body states)
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridViewsTests.swift`; update `ControlRoomViewsTests` call sites of `ControlRoomWindow(controller:…)`

**Interfaces:**
- Consumes: Tasks 4–6.
- Produces:

```swift
ControlRoomWindow(controller: ControlRoomController, grid: ControlRoomGridController, initialState: ControlRoomWindowState = …)

/// What a pane's header and border say (spec §5), pure for tests.
nonisolated struct ControlRoomPaneLook: Equatable, Sendable {
    enum Border: Equatable, Sendable { case keyboard, needsYou, plain }
    let slot: Int; let project: String; let title: String; let account: String; let state: String
    let stateTint: ControlRoomTint; let border: Border; let isEnded: Bool
    static func make(slot: Int, chat: ControlRoomTmuxChat?, hasKeyboard: Bool, isRunning: Bool, now: Date) -> ControlRoomPaneLook
}
```

- [ ] **Step 1: Write failing tests:**
  - `aPaneLookReadsAsDrawn`: account `"main"` for a nil account, `"codex"` for Codex; state `"working 22 min"` blue, `"needs you"` orange, `"idle"` gray; the keyboard border wins over needs-you; an ended session → `"ended"`, `isEnded`.
  - `theGridHeaderCounts`: `"2 of 5 on screen"`, `"· +1 waiting off screen"` only when > 0.
  - `theShortcutsLineFollowsTheLayout`: `"⌥1–4 …"` in 2×2, `"⌥1–6 …"` in 3×2.
  - `aListPickNeverGivesAPaneTheKeyboard`: setting `controller.filter.chat` to a placed chat leaves `grid.keyboardSlot` and `focusRequest` nil.
  - Hosted: the window at 1400 × 900 lays out the feed 368 pt wide and the grid beside it; at 1100 pt the list is a rail.
  - `withoutTmuxTheGridSaysSo`: `FakeWorkdeckTmux.isAvailable = false` → the grid shows `TmuxSettingText.caption(tmuxAvailable: false)` instead of panes; `withNoTmuxChatsAnEmptyPanePointsAtTheSetting`: an empty pane's text names Settings → Run Terminal chats in tmux (spec §11).
- [ ] **Step 2: Run** — expected: compile failure.
- [ ] **Step 3: Implement.** A pane's `onFirstResponder` sets `grid.keyboardSlot` (to its slot, or nil when it resigns and still holds it); a pane whose slot equals `grid.focusRequest` becomes first responder and calls `focusHandled()`. In `1 + 2` slot 0 spans both rows on the left. A zoomed pane fills the grid. An empty pane shows "Empty" and "Show a chat…" (opens the picker, Task 8). A pane without a running client over a live session shows "Detached — click to attach again", which remounts its terminal (`.id` with an attempt counter). An ended pane keeps its terminal, dimmed. Each pane is one accessibility element: "Pane N, project, title, state".
- [ ] **Step 4: Run** `… -only-testing:WorkdeckTests/ControlRoomGridViewsTests -only-testing:WorkdeckTests/ControlRoomViewsTests …` — expected: pass.
- [ ] **Step 5: Commit** `feat(app): put control room's terminal grid in the window`.

### Task 8: Placing chats: the picker, drag and drop, the list's numbers

**Files:**
- Create: `Workdeck/Features/ControlRoom/Grid/ControlRoomPanePickerView.swift` (the 0G popover)
- Modify: `ControlRoomPaneView.swift` (title with ⌄ opens the picker; drop destination), `Workdeck/Features/ControlRoom/Views/ControlRoomSidebar.swift` (`ControlRoomChatRow`: the slot badge after the time; tmux chats `.draggable` as their tmux session name)
- Test: `WorkdeckTests/ControlRoom/ControlRoomGridViewsTests.swift`

**Interfaces:**
- Consumes: Task 5's `ControlRoomPicker`, Task 4's `place`, `clear`, `pickerSlot`, `pickerPreselect`.
- Produces: `ControlRoomPanePickerView(grid:controlRoom:slot:)`; `ControlRoomSlotBadge(slot: Int, color: Color)` (16 × 16, radius 4, white bold 9.5 pt number, the repository's color).

- [ ] **Step 1: Write failing tests:**
  - `thePickerPreselectsAndPlaces`: after `show(session: "s3", isNew: false)` on a full grid, the selection starts on `s3`; Return places it in `pickerSlot` and calls `closePicker()`.
  - `leavingAPaneEmptyClearsIt`.
  - `theListShowsSlotNumbersOnly` (no dimming, spec §7).
  - `onlyTmuxChatsDrag`: a non-tmux row offers no drag item.
  - A drop of a session on screen swaps (through `place`).
- [ ] **Step 2: Run** — expected: compile failure.
- [ ] **Step 3: Implement.** The popover sits under the pane's header, 420 pt wide (0G): the title line, the search field, the sections from `ControlRoomPicker.sections`, the rows (tile, **project** › title, state, slot badge on on-screen rows), a divider, "Leave pane N empty", and "↑↓ ⏎ · esc" trailing. Keyboard: ↑↓ move, Return places, Esc closes. No "New chat here…" (part 4).
- [ ] **Step 4: Run** — expected: pass.
- [ ] **Step 5: Commit** `feat(app): place chats in control room's panes`.

### Task 9: Opening chats in the grid while the window is open

**Files:**
- Modify: `Workdeck/Core/CommandLineTool/WorkdeckTmuxController.swift` (`attach(name:)` ~:99, `run(_:baseName:in:)` ~:130)
- Modify: `Workdeck/App/AppDelegate.swift` (wire the hook)
- Test: `WorkdeckTests/CommandLineTool/WorkdeckTmuxControllerTests.swift`

**Interfaces:**
- Consumes: Task 4's `show(session:isNew:)`.
- Produces: on `WorkdeckTmuxController`, `var showsInControlRoom: ((_ name: String, _ isNew: Bool) -> Bool)?`. `attach(name:)` asks it first, with `isNew` false, after the name check. `run` asks it with `isNew` true instead of attaching in Terminal. `true` means handled: no Terminal tab, no script. AppDelegate sets it to `controlRoomGrid.show(session:isNew:)`.

- [ ] **Step 1: Write failing tests:**
  - `withTheWindowOpenAttachShowsInControlRoom`: the hook returns true → `attach` returns true, no script runs, nothing launches.
  - `withTheWindowClosedAttachOpensTerminal`: hook nil or false → today's behaviour (existing expectations).
  - `aNewChatAsksControlRoomAsNew`: `run` → the hook gets `(name, true)`; with true, no Terminal; the session is not killed.
  - An invalid name is still refused before the hook.
- [ ] **Step 2: Run** `… -only-testing:WorkdeckTests/WorkdeckTmuxControllerTests …` — expected: fail.
- [ ] **Step 3: Implement** the hook in `attach(name:)` and in `run`, and the AppDelegate wiring.
- [ ] **Step 4: Run** — expected: pass.
- [ ] **Step 5: Commit** `feat(app): open tmux chats in control room's grid while it shows`.

### Task 10: Documentation, the manual checks and the full run

**Files:**
- Modify: `docs/control-room.md`, `docs/install.md` (privacy list), `CHANGELOG.md` (Control Room's Unreleased line), `CLAUDE.md` (the Control Room paragraph: `Grid/`, panes show tmux sessions, the hook), `TODO.md` (item 22: part 2 done), `docs/testing.md` (new CR checks), `specs/2026-12-16-control-room-2-terminals-design.md` (status, and any value the plan settled: the rail threshold, the line spacing SwiftTerm lacks, the plugin flag)

- [ ] **Step 1: Write the docs.**
  - `docs/testing.md` gains checks CR19–CR27, one per row:
    - CR19 typing, Esc, colors and resizing in a pane;
    - CR20 the wheel scrolling history, a drag and ⌘C;
    - CR21 the picker (search, sections, swap, leave empty);
    - CR22 drag from the list;
    - CR23 zoom and ⌥1–6;
    - CR24 ⌥N on screen and off screen;
    - CR25 the same chat in a Terminal tab;
    - CR26 `/clear` in a pane;
    - CR27 Open, the notch and a new tmux chat with the window open, then closed.
- [ ] **Step 2: Run the full suite** `xcodebuild -scheme Workdeck -destination 'platform=macOS' test 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"` (with the plugin flag if Task 1 added it) — expected: all pass (rerun an older timing suite alone before believing a failure in it).
- [ ] **Step 3: Commit** `docs: describe control room's terminal grid`.
