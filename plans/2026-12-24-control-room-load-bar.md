# Control Room: the Mac's Load — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a bar at the bottom of Control Room shows the whole Mac's processor, memory and swap, is colored when the Mac is
overloaded, and names the chat or program that loads it most; a list shows the rest.

**Architecture:** a reader asks the kernel for one `LoadReading`; pure `LoadSums` turns two of them into a `LoadTick` (what
each chat and program took between them); pure `LoadState` takes ticks and decides colors, graph and name; an observable `LoadModel`
runs the clock and the views draw it. Only the reader and the views touch the system.

**Tech Stack:** Swift 6, SwiftUI (macOS 26), Darwin's `libproc` and Mach host calls, Swift Testing.

**Spec:** `specs/2026-12-24-control-room-load-bar-design.md`

## Global Constraints

- Every rule, limit and text is the spec's; copy verbatim. Look: artboards 0W, 0W′ (their files come with the brief); where the
  spec differs from them (§3: no Spotlight by name; §4: Open Activity Monitor), the spec holds.
- Read every 2 s, off the main actor, only while the window is open and to be seen. No program is started for a reading.
- Never read a process's arguments or environment.
- Nothing is stored, logged, or in `description`, `customMirror`, Copy Diagnostics or `UserDefaults`: no load, no program's name,
  no chat's title.
- Neither the bar nor its list takes the keyboard from a pane, and nothing here ends or signals a process.
- No `TimelineView(.animation)` and no running animation: the views change once per reading.
- Tests: readings made up, an injected clock, `OffscreenWindow`. Test first, seen failing. Targeted suites per task with
  `-skipPackagePluginValidation`; the full suite once, at the end. No new build warnings.
- Commits per `CLAUDE.md`, scope `app`, without trailers. Nothing is pushed or installed.

## Review Focus

1. A build of hundreds of short compiler runs: its chat gets their time, once (Task 1, `aShortLivedProcessCountsForItsParentOnce`).
2. The Mac wakes, or the window comes back after an hour: the first numbers are of the last 2 seconds, not of the hour, and nothing is
   colored by old readings (Task 3, `aPauseStartsAnew`).
3. The processor swings around 85%: the bar does not blink (Task 3, `aSwingDoesNotBlink`).
4. A row is clicked just as the order changes, or its chat ends: the click goes to the chat under the pointer, or nowhere (Task 4,
   `aClickMeansTheRowThatWasThere`).
5. Esc while the list is open and a pane has the keyboard closes the list and does not interrupt the agent; without the list Esc
   reaches the agent as before (Task 4, `escClosesTheListOnly`).

---

## Files

| File | Holds |
|---|---|
| `Load/LoadReading.swift` (new) | one reading: the whole Mac and each process; `LoadReading.Pressure` |
| `Load/LoadSums.swift` (new) | from two readings to `LoadTick`: whose process, how much |
| `Load/KernelLoadReader.swift` (new) | `LoadReading` from the kernel, behind `LoadReading.Source` |
| `Load/LoadState.swift` (new) | ticks to colors, graph, name, the list's order |
| `Load/LoadModel.swift` (new) | the clock, the chats' names, open and closed |
| `Views/ControlRoomLoadBar.swift`, `Views/ControlRoomLoadList.swift` (new) | drawn |
| `Views/ControlRoomWindow.swift`, `Views/ControlRoomWindowKeys.swift`, `Views/ControlRoomText.swift`, `ControlRoomController.swift` | changed |

All under `Workdeck/Features/ControlRoom/`; tests under `WorkdeckTests/ControlRoom/`.

**Order:** Task 1's types first, as a commit of their own; then 1 and 2 side by side; 3; 4; 5. Reviewed right after: 1 and 4. It starts
once the panes' plan is merged, as both change the window.

---

### Task 1: Whose load it is

**Files:** create `Load/LoadReading.swift`, `Load/LoadSums.swift`; test `LoadSumsTests.swift`.

**Produces:**

```swift
nonisolated struct LoadProcess: Sendable {
    struct ID: Hashable, Sendable { let pid: Int32; let start: UInt64 }
    let id: ID
    let parent: Int32
    /// Nanoseconds since it started: its own, and those of the processes it started that ended and that it waited for.
    let time, endedChildrenTime: UInt64
    let memory: UInt64              // the footprint, as Activity Monitor shows it
    let file: String?
    /// The process macOS holds responsible for it; `nil` when it does not say.
    let responsible: Int32?
}

nonisolated struct LoadReading: Sendable {
    enum Pressure: Int, Comparable, Sendable { case enough, short, veryShort }
    typealias Source = @Sendable () -> LoadReading?
    let at: ContinuousClock.Instant
    /// Of all cores together, since the Mac started.
    let busyTicks, allTicks: UInt64
    let cores: Int
    let pressure: Pressure
    let swap: UInt64
    let processes: [LoadProcess]
}

nonisolated enum LoadOwner: Hashable, Sendable { case chat(String), program(String), others }

nonisolated struct LoadRow: Equatable, Sendable {
    let owner: LoadOwner
    var processor: Double           // of the whole Mac, 0…1
    var memory: UInt64?             // nil: others
    var heaviest: String            // a program's file name; "" for others
    var processes: Int
    var isFromBuild: Bool
}

nonisolated struct LoadTick: Equatable, Sendable {
    let processor: Double
    let pressure: LoadReading.Pressure
    let swap: UInt64
    let rows: [LoadRow]             // the last one is `others`
}

nonisolated enum LoadSums {
    /// `chats`: the live chats by their agent's process; a process that several have is no chat's.
    static func tick(from old: LoadReading, to new: LoadReading, chats: [Int32: [String]]) -> LoadTick?
}
```

The algorithm where the signature leaves a choice:

- **Time of a process** between the readings: its own time's growth, plus `max(0, growth of endedChildrenTime − the whole time
  that children of it seen in the old reading and gone in the new one had there)`. One that is new, by ID, counts whole when it
  started after the old reading, and is left out of this tick when it was only not readable before. A share is that over
  `cores × (new.at − old.at)`. When the shares add up to more than `processor`, they are scaled down to it; `others` is the
  rest.
- **Whose:** walk from the process up through `parent`; the first process that is one chat's agent makes it that chat's. The walk
  ends at PID 1, at a process that is not there, at a process several chats share, and at one seen before.
- **A program's name:** the outermost `.app` in the file of the responsible process, without `.app`; the process's own when nobody else is
  responsible, or when the responsible one is `tmux` or an agent of a chat; without an app the file's name. Rows of one name are
  one row. `isFromBuild`: the app's path has `/DerivedData/` or `/Build/Products/`, and those are a row apart from an
  installed app of the name.
- `nil` when the readings are less than 1 s apart, or `allTicks` did not grow.

- [ ] **Step 1: The types**, in a commit of their own, so Task 2 can start: `feat(app): describe a reading of the Mac's load`.
- [ ] **Step 2: Failing tests** in `LoadSumsTests`, each with made-up readings 2 s apart on 10 cores:
  - `aBuildCountsForItsChat`: agent 100 ← shell 101 ← `xcodebuild` 102 ← 8 × `swift-frontend`, 2 s each: chat row 0.8,
    heaviest `swift-frontend`, 11 processes.
  - `theNearestChatCounts`: an agent under another chat's shell: its processes are its own chat's only.
  - `aProcessOfSeveralChatsIsAProgram`: one PID with two chats: a program row, its children too.
  - `aShortLivedProcessCountsForItsParentOnce`: a child with 1 s in the old reading, gone in the new one, the parent's
    `endedChildrenTime` grown by 1.4 s: 0.4 s are counted. A child never seen, 0.5 s: 0.5 s. A parent that did not wait (no
    growth): 0, never below.
  - `anIDUsedAgainIsAnother`: same PID, another start: counted from 0, and its old time taken from nobody.
  - `aLateReadableProcessWaitsForTheNextReading`.
  - `helpersCountForTheirApp`: a page process whose responsible one is `/Applications/Safari.app/…`: row `Safari`; the same with
    `responsible: nil`: the app its own file is in, else the file's name.
  - `aTestedAppIsNotTheInstalledOne`: `Workdeck` in `/Applications` and in `…/DerivedData/…/Build/Products/Debug`: two rows, one
    `isFromBuild`.
  - `theSumsNeverPassTheWhole`: rows of 1.3 with `processor` 0.9: scaled to 0.9, `others` 0; rows of 0.6: `others` 0.3, its memory
    `nil`.
  - `readingsTooCloseGiveNothing`, and a loop of parents ends.
- [ ] **Step 3:** run `LoadSumsTests`, see them fail; write `LoadSums`; see them pass.
- [ ] **Step 4: Commit** `feat(app): sum the Mac's load by chat and program`.

### Task 2: Asking the kernel

**Files:** create `Load/KernelLoadReader.swift`; test `KernelLoadReaderTests.swift`.

**Consumes:** `LoadReading`, `LoadProcess` (Task 1, Step 1), `UserProcesses.all()`.
**Produces:** `nonisolated final class KernelLoadReader: Sendable { init(); func read() -> LoadReading? }`; Task 3 passes `reader.read`.

Calls (tried on 2026-12-24): `host_statistics(HOST_CPU_LOAD_INFO)`, whose 32-bit ticks wrap, so the reader adds up their growth;
`kern.memorystatus_vm_pressure_level` (1, 2, 4 → enough, short, veryShort; anything else enough); `vm.swapusage` (`xsu_used`);
for each of the user's processes `proc_pid_rusage(RUSAGE_INFO_V4)` (`ri_user_time + ri_system_time`, `ri_child_user_time +
ri_child_system_time`, both in Mach units: convert with `mach_timebase_info`; `ri_phys_footprint`; `ri_proc_start_abstime`),
`proc_pidinfo(PROC_PIDTBSDINFO)` for the parent, `proc_pidpath` once per process and kept by its ID while it lives. Responsible:
`responsibility_get_pid_responsible_for_pid` by `dlsym`, `nil` without it. A process that ends in between is left out. `nil` when the
host's ticks cannot be read. The Mach host port is taken once.

- [ ] **Step 1: Failing tests**:
  - `thisProcessIsRead`: `getpid()` is there with its parent (`getppid()`), its file, memory above 10 MB, and time that grows after
    50 ms of work, by between 40 and 500 ms (the units are right).
  - `aReadingIsQuick`: the fastest of five is under 50 ms.
  - `theWholeMacIsRead`: `allTicks` grows between two readings 100 ms apart, `busyTicks` never by more; `cores` is
    `activeProcessorCount`.
  - `ticksGoOnPastTheirWrap`: the pure step from old and new 32-bit values, across `UInt32.max`.
  - `filesAreForgottenWithTheirProcess`: the pure cache keeps only IDs of the last reading.
- [ ] **Step 2:** see them fail, write the reader, see them pass.
- [ ] **Step 3: Commit** `feat(app): read the Mac's load from the kernel`.

### Task 3: Colors, graph and name

**Files:** create `Load/LoadState.swift`, `Load/LoadModel.swift`; modify `ControlRoomController.swift` (`loadChats`); test
`LoadStateTests.swift`, `LoadModelTests.swift`.

**Produces:**

```swift
nonisolated struct LoadState: Equatable, Sendable {
    enum Level: Int, Comparable, Sendable { case calm, high, critical }
    enum Reason: Sendable { case processor, memory }
    mutating func take(_ tick: LoadTick, at: ContinuousClock.Instant)
    mutating func missed(at: ContinuousClock.Instant)
    var processor: Double? { get }          // nil: a dash
    var pressure: LoadReading.Pressure? { get }
    var swap: UInt64? { get }
    var graph: [Double] { get }             // at most 40, the newest last, 6 s each
    var processorLevel: Level { get }       // calm or high
    var memoryLevel: Level { get }
    var level: Level { get }                // the worse one
    var reason: Reason? { get }             // the processor when equal
    var most: LoadRow? { get }              // over the last 10 s; nil while calm
    func rows() -> [LoadRow]                // the last tick: at most six, then others
}

@MainActor @Observable final class LoadModel {
    init(read: @escaping LoadReading.Source, clock: any Clock<Duration> = ContinuousClock(), chats: @escaping () -> [Int32: [String]])
    var isShown: Bool                       // the window is open and to be seen
    private(set) var state: LoadState
    private(set) var isListOpen: Bool
    func toggleList(); func closeList()
    var holdsRows: Bool                     // the pointer is over the list
    private(set) var listRows: [LoadRow]    // held while `holdsRows`: the numbers follow, the places stay
}
```

`ControlRoomController.loadChats: [Int32: [String]]`: the session IDs of the live chats by `pid`, as `ownProcess(of:)` accepts them.

A level rises after readings at or over it for 10 s in a row, and falls after readings under it for 10 s in a row. Readings run on one task
that sleeps 2 s between them; `isShown = false` ends it and drops the last reading, the state and the list.

- [ ] **Step 1: Failing tests** for `LoadState`: `aShortPeakChangesNothing` (8 s at 0.95: calm); `tenSecondsColorTheProcessor`;
  `aSwingDoesNotBlink` (0.95 for 12 s, then 0.95 and 0.7 by turns: stays high); `itIsGrayTenSecondsAfter`;
  `criticalMemoryIsRedAndFallsToOrange`; `theWorseReasonNames` (processor high and memory critical: memory's top is named; both
  high: the processor's); `mostIsOverTenSeconds` (one tick with another on top does not rename; `others` can be named);
  `theGraphHasFourMinutes` (6 s averages, 40 kept); `aFailedReadingKeepsTheNumbersForTenSeconds`, then `nil` and calm; `sixRowsAndOthers`,
  by memory when memory is the reason.
- [ ] **Step 2: Failing tests** for `LoadModel` with `ManualClock`: `nothingIsReadWhileHidden`; `aPauseStartsAnew`;
  `readingIsOffTheMainActor`; `rowsHoldUnderThePointer` (a new order waits, numbers follow, a row that is gone goes); `anEndedChatIsNoLongerNamed`.
  For the controller: `loadChatsAreTheLiveOnes`.
- [ ] **Step 3:** see them fail, write both, see them pass.
- [ ] **Step 4: Commit** `feat(app): tell when the Mac is overloaded, and by whom`.

### Task 4: The bar and the list

**Files:** create `Views/ControlRoomLoadBar.swift`, `Views/ControlRoomLoadList.swift`; modify `Views/ControlRoomWindow.swift`,
`Views/ControlRoomWindowKeys.swift`, `Views/ControlRoomText.swift`, `Workdeck/App/AppDelegate.swift` (the reader; `nil` source in tests, the
demo's made-up one in demo mode); test `ControlRoomLoadBarTests.swift`.

**Consumes:** `LoadModel`, `LoadState`; `ControlRoomPickerScrim(grid:)`; `ControlRoomWindow.railBelow`;
`ControlRoomGridController.focus(_:)`.

- The bar lies under the split view, 30 pt, its hairline above, with a scrim of its own so that cards and the picker dim it too.
- `isShown` follows the window's appearing and its occlusion state.
- The list is a view over the window, not an `NSPopover`, which takes the keyboard. Terminals lie under it: it takes the pointer,
  the arrow and the wheel from them, as `ControlRoomRailCardView` does.
- A click on a chat: `filter.chat` as a click in the list sets it, then `focus(slot)` when a pane shows it. A program's row and
  `macOS and others` are no buttons.
- `Open Activity Monitor` opens it through `NSWorkspace` by its bundle identifier, `com.apple.ActivityMonitor`, behind a closure.
- Texts: `Processor`, `Memory`, `enough`, `short`, `very short`, `Swap 1.1 GB`, `Mostly`, `What runs`, `What loads this Mac`,
  `macOS and others`, `swift-frontend, 14 processes` (one: the name alone), `from a build`, `Open Activity Monitor`. Percents whole,
  gigabytes with one decimal.

- [ ] **Step 1: Failing tests**: `theBarIsUnderEverything` (30 pt, the window's whole width, panes and panel end above it);
  `calmNamesNobody`; `aColoredBarNamesTheChat` (tile, project › title, percent; gigabytes for memory); `aNarrowWindowKeepsTheIcons` (at 1129 and
  1130 pt); `aClickPicksTheChatAndItsPane` (with a pane, without one, ended meanwhile: nothing); `aClickMeansTheRowThatWasThere`;
  `escClosesTheListOnly`; `aClickBesideClosesTheList` and does not reach the terminal; `theListTakesNoKeyboard`; `aCardDimsTheBar`;
  `voiceOverHearsTheColorOnly` (the sentence; an announcement as the level changes, none for a new number).
- [ ] **Step 2:** see them fail, write the views, see them pass. Draw both artboards' states offscreen, dark and light, and compare
  with 0W and 0W′ by eye; the picture goes with the report.
- [ ] **Step 3: Commit** `feat(app): show the Mac's load in Control Room`.

### Task 5: Words, the whole, the review

- [ ] `docs/control-room.md` (a section "The Mac's load", with what cannot be told: §"What macOS tells"), `docs/install.md` (the privacy
  list), `docs/testing.md` (the spec's three checks by hand, and whether the pressure stays at "warning" for days), `CHANGELOG.md` (`### New`),
  `CLAUDE.md`, `TODO.md` (the item goes). Commit `docs: describe the Mac's load bar`.
- [ ] A review of the whole range by a fresh reviewer, one pass of fixes.
- [ ] The full suite once; the release scripts' tests. Then ask the user before an install.
