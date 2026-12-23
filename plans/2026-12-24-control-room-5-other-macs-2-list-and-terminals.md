# Control Room: Other Macs, Plan 2 — List and Terminals

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** the chats of the added Macs stand in Control Room's list and in the notch, tell when they need you, and open in a pane
like this Mac's own.

**Architecture:** the app there sends its chats' state by itself over plan 1's link. Here `OtherMacs` holds each Mac's state and hands its
chats out under IDs and pane names that carry the Mac, so the list, the grid, the notch and the alerts take them through the code they
have. A pane of such a chat runs `ssh` over the Mac's open connection; there `workdeck remote` becomes the tmux client once the app allows it.

**Tech Stack:** Swift 6, SwiftUI and AppKit (macOS 26), SwiftTerm, OpenSSH, Swift Testing.

**Spec:** `specs/2026-12-23-control-room-5-other-macs-design.md` (§4, §6, §7, §9, §11, §12; as narrowed on 2026-12-24)

## Global Constraints

- Every text, order and number is the spec's; the drawn ones are 0P, 0Q and 0R's, whose files come with the briefs, and where they show more
  than the spec, the spec holds. "Mac mini" stands for the Mac's name.
- The chat panel stays this Mac's: no chat of another Mac in Everyone, the field, the `@` picker or `@all`.
- A chat is its Mac and its session ID. Another Mac's folders and names never reach code that acts on this Mac: no process looked up, no folder
  opened, no transcript searched, no local tmux session listed, attached, written to or ended with them.
- Nothing here ends a chat there: not ×, a layout, a closed window, quitting, a break or Remove.
- Titles and screens: memory only; never stored, logged, in `description`, `customMirror`, Copy Diagnostics, the feedback attachment,
  `recap.json` or a process argument. `UserDefaults` get a Mac's ID and a session's name. The log has states, versions and counts.
- What comes over the link is a stranger's: names cleaned, IDs checked, counts and lengths bounded, dates finite.
- `/usr/bin/ssh` only, its arguments as an array. A terminal's `ssh` uses the open connection or ends; it never makes one.
- With no Mac added, nothing looks or costs other than before.
- Tests: fakes, `MemoryChannel`, `ManualClock`, private tmux sockets, temporary folders, made-up names; no `~/.ssh`, port 22 or network, no
  `workdeck` tmux socket. Test first, seen failing. Targeted suites per task with `-skipPackagePluginValidation`; the full suite once, at the
  end. No new warnings.
- Commits per `CLAUDE.md`, scope `app`, `cli` or `notch`, without trailers. Nothing is pushed or installed without the user's word.

## Review Focus

1. A copied home folder: both Macs have a chat, and a tmux session, of the same name. They stay two rows and two panes, and typing goes to the one
   whose pane it is (Task 1, `oneIDOnTwoMacsIsTwoChats`; Task 4, `twoPanesOfOneNameAreTwoTerminals`).
2. The MacBook sleeps for an hour with a pane open: no client is left there, and awake again the pane attaches by itself, without taking the
   keyboard (Task 3, `theLinksEndEndsItsTerminals`; Task 4, `backOnlineItAttachesAgainQuietly`).
3. Remove… there while a pane here is open: the terminal ends within a second, its chat works on, and the pane does not try again (Task 3,
   `aRemovedMacsTerminalEndsItsChatDoesNot`; Task 4, `removedThereIsNotTriedAgain`).
4. The link breaks and comes back: what was waiting before does not alert again (Task 6, `aBreakAlertsOnce`).
5. × on a chat of another Mac that is at work: no card, the pane is empty, the chat works on (Task 4, `closingItEndsOnlyTheTerminal`).

---

## Files

| File | Holds |
|---|---|
| `AgentCore/Macs/MacChatID.swift` (new) | an ID or session name with its Mac |
| `AgentCore/Macs/Link/MacState.swift` (new) | the state as it is sent |
| `AgentCore/Macs/Link/LinkMessage.swift`, `LinkSession.swift`, `AgentCore/Macs/MacHello.swift` | the state's message; link version 2 |
| `Workdeck/Core/Macs/MacStateSource.swift` (new) | there: the state, and when it is sent |
| `Workdeck/Core/Macs/OtherMacs.swift` (new) | here: every Mac's state, chats, last contact |
| `Workdeck/Core/Macs/OtherMacsAlerts.swift` (new) | here: alerts of chats there |
| `CLIKit/Remote/RemoteCommand.swift`, `RemoteRunner.swift`, `AgentCore/AppLink/AppLinkMessages.swift`, `AppLinkHandler`, `VisitorsController` | `attach` there |
| `ControlRoom/Grid/ControlRoomPaneClient.swift` (moved out of `ControlRoomTerminal.swift`) | the command of a pane's client, here or there |
| `ControlRoomController`, `Grid/`, `Views/`; `NotchComposer`, `SessionsPresentation`, `SessionsNotchViews`; `MacsController`, `MacConnection`; `AppDelegate` | changed |

## Order

| Line one | Line two |
|---|---|
| 1, 2 | 3 |
| 4 | 6 (after 2) |
| 5 | |
| 7 | |

It starts from the branch with the panes and the link merged. 1, 2, 3 and 6 touch no view of the window, so they go beside the load bar; 4 and 5
begin once that is merged. Reviewed right after: 3 (security, with 2) and 4. The rest is reviewed with the branch.

---

### Task 1: A chat of another Mac

**Files:** create `AgentCore/Macs/MacChatID.swift`, `AgentCore/Macs/Link/MacState.swift`; test `MacChatIDTests`, `MacStateTests`.

**Produces:**

```swift
nonisolated enum MacChatID {
    /// "<mac>/<name>", for a session ID or a tmux session's name. Neither holds a slash (`TranscriptLocator.isSafe`), so every
    /// lookup on this Mac refuses it.
    static func make(_ mac: MacID, _ name: String) -> String?              // nil: not a safe name
    static func split(_ id: String) -> (mac: MacID, name: String)?         // nil: this Mac's
}

nonisolated struct MacState: Codable, Equatable, Sendable {
    var chats: [MacChat]            // at most 200
    var hasTmux, hasClaudeHooks, hasCodexHooks: Bool
}

nonisolated struct MacChat: Codable, Equatable, Sendable {
    var session: String; var agent: AgentKind; var title: String?; var tmuxSession: String?
    var project: String             // the name, worked out there; no path goes over
    // and of `ClaudeSession`: status, since, instance, isBlank, lastEventAt, waitingAgentID, action, steps, turn, workStartedAt,
    // quietSince, lastStopAt, statusBeforeCompact, agents (type, description, action, startedAt, model, isBackground, steps)
    init(_ session: ClaudeSession, title: String?, tmuxSession: String?)
    /// Its ID is `MacChatID.make`'s, its `cwd` "/<project>", which only names it; pid, host app and entrypoint are nil.
    func chat(on mac: MacID) -> ClaudeSession?
}
```

`MacState` and `MacChat` are `DescribedByType`.

- [ ] **Step 1: Failing tests:** `anIDIsReadBack`, `aNameWithASlashIsRefused`, `aLocalNameIsNoMacs`; `aChatSurvivesTheLine` (encoded, decoded and
  turned into a session it gives the same notch row and `SessionAlertPolicy` outcome as the original, dates equal to the bit); `noPathOrProcessGoesOver`
  (the encoded line searched for them); `aStrangersStateIsBounded` (201 chats give 200, a title of 10,000 characters 200, control characters go, an
  unsafe session name or a date that is not finite drops that chat only); `oneIDOnTwoMacsIsTwoChats`; `itsDescriptionNamesNothing`.
- [ ] **Step 2:** see them fail, write it, see them pass.
- [ ] **Step 3: Commit** `feat(app): describe a chat of another Mac`.

### Task 2: The state goes over by itself

**Files:** create `MacStateSource.swift`, `OtherMacs.swift`; modify `LinkMessage`, `LinkSession`, `MacHello`, `VisitorsController`, `MacConnection`,
`MacsController`, `AppDelegate`; test `MacStateSourceTests`, `OtherMacsTests`, `LinkSessionTests`, `VisitorsControllerTests`.

**Produces:** `LinkMessage.state(MacState)`; `LinkSession.tell(_ state: MacState)`, `var onState: ((MacState) -> Void)?`; `MacHello.versions = 2...2`
(no release has version 1).

```swift
@MainActor final class MacStateSource {         // there
    init(state: @escaping () -> MacState, clock: any Clock<Duration>)
    var onState: ((MacState) -> Void)?
    var isWatched: Bool                          // a link is ready; nothing is worked out without one
    func changed()                               // the stores, titles, tmux
}

@MainActor @Observable final class OtherMacs {  // here
    struct Seen: Identifiable { let id: MacID; var name: String; var status: MacStatus; var state: MacState? }
    private(set) var macs: [Seen]
    /// Of connected Macs, under `MacChatID`s.
    var sessions: [ClaudeSession] { get }
    var titles: [String: String] { get }
    /// The pane name of each chat in Workdeck's tmux there, by chat ID.
    var paneNames: [String: String] { get }
    func name(of mac: MacID) -> String?
    var onChange: ((MacID) -> Void)?
}
```

A ready link gets the state at once. A change of a chat's status, tmux session or title, or of the set of chats, goes at once; anything else at most once a
second, and the last change is never lost. The same state is not sent twice. One over 1 MB goes without steps. Before each sending
`VisitorsController` asks the check that answers go through (`refusal(of:)`). The tmux session is known from the listing the app there has; a new chat
without one has Workdeck's tmux listed again.

- [ ] **Step 1: Failing tests:** `aReadyLinkGetsTheState`, `aStatusGoesAtOnceStepsOnceASecond`, `theLastChangeIsNotLost`, `nothingIsWorkedOutUnwatched`,
  `aStateTooLongLosesItsSteps`; `aLinkThatIsNotReadyGetsNone`, `aRemovedMacGetsNoMore`; `itsChatsGoWithTheLink`, `aLateStateOfAnOldLinkIsNothing`,
  `aRenamedMacKeepsItsChats`; `anOlderWorkdeckReadsUpdateThere`.
- [ ] **Step 2:** fail, write, pass. **Step 3: Commit** `feat(app): send this Mac's chats to the Macs that see it`.

### Task 3: `attach`, there

**Files:** modify `RemoteCommand.swift`, `RemoteRunner.swift`, `AppLinkMessages.swift`, `AppLinkHandler.swift`, `VisitorsController.swift`; test
`RemoteCommandTests`, `RemoteRunnerTests`, `AppMacsLinkTests`, `VisitorsControllerTests`.

**Produces:** `RemoteCommand.attach(MacID, key: String, session: String)` for the wish `attach <session>`, one space, the name whole and as
`WorkdeckTmux.sessionName(forChat:)` accepts it; `AppLinkRequest.macAttach = "mac-attach"` with ID, key and session.

The app answers with a connection that stays open when `mayLink` allows the key, that Mac's link is up, the session is one of Workdeck's tmux
sessions listed now, and that Mac has fewer than 10 terminals; else with a refusal. The command then runs the tmux client (`WorkdeckTmux.clientArguments`, as `workdeck attach`)
as a child on its own terminal and waits for both: the client's end is its exit code; the connection's end sends the client SIGHUP, and SIGKILL after 2 s.
The app closes the connections of a Mac with its link, at Remove…, at a new key and as it quits. The command prints nothing of its own before the client: a refusal is
one line, "Not in Workdeck's tmux any more." for a session that is gone, "Workdeck does not let this Mac in." else, and exit code 1. Without a
terminal it refuses.

- [ ] **Step 1: Failing tests:** `onlyAWholeSafeNameIsRead` (two spaces, a line break, `;`, `..`, a slash, an empty name), `aKeyThatIsGoneIsRefused`,
  `aMacWithoutALinkIsRefused`, `aSessionOutsideWorkdecksTmuxIsRefused`, `theEleventhTerminalIsRefused`; with a private tmux server and a pseudo-terminal:
  `theClientShowsTheSession` (and follows a new size), `theLinksEndEndsItsTerminals`, `aRemovedMacsTerminalEndsItsChatDoesNot`,
  `aDetachEndsTheCommand`; `theLogNamesNoSession`.
- [ ] **Step 2:** fail, write, pass. **Step 3: Commit** `feat(cli): open a chat's terminal for another Mac`.
- [ ] **Step 4: Security review** of Tasks 1 to 3 by a fresh reviewer, against the spec's §4 and §11.

### Task 4: A pane of another Mac

**Files:** create `Grid/ControlRoomPaneClient.swift`; modify `ControlRoomTerminal.swift`, `ControlRoomPaneView.swift`, `ControlRoomGridController.swift`,
`ControlRoomGridView.swift`, `ControlRoomGridStore.swift`, `ControlRoomPicker.swift`, `ControlRoomController.swift`, `MacsController.swift`; test
`ControlRoomPaneClientTests`, `ControlRoomGridControllerTests`, `ControlRoomGridViewsTests`, `ControlRoomPickerTests`, `ControlRoomControllerTests`.

**Produces:**

```swift
/// `/usr/bin/ssh -F <its file> -oControlMaster=no -oProxyCommand=/usr/bin/false -tt <mac> attach <name>`: with the connection gone
/// the proxy fails, and no new one is made.
static func ControlRoomPaneClient.remote(config: URL, mac: MacID, session: String) -> (executable: String, arguments: [String])

enum ControlRoomPanePlace: Equatable {          // what a pane of another Mac's chat is
    case connecting(mac: String), attached, offline(mac: String, since: Date?), gone
}
```

`ControlRoomController.tmuxChats` takes in `OtherMacs`' chats under their pane names, and the list's rows its sessions; `init` gets
`otherMacs: OtherMacs?`. Everything that acts on this Mac leaves them out: `writableChat`, `liveChatPlaces`, `projectFolder(…)`, `process(…)`, the tmux
listing, the limit work, the reader, the composer's chats, Everyone. `keepOnly` after a tmux read keeps the panes of Macs whose state has not come yet; a
state that lacks the chat empties its pane, or leaves it "ended" when it was on screen, as today.

A pane whose client ended while its Mac is connected and still lists the chat attaches again after 1, 2, 5 and 10 seconds, then says "detached" as today. ×
on such a pane ends its `ssh` and empties it without a card.

- [ ] **Step 1: Failing tests:** `itsCommandNamesTheSessionOnly`, `aConnectionThatIsGoneMakesNoNewOne` (the arguments, and `ssh` run on a missing socket ends
  within a second without a connection); `twoPanesOfOneNameAreTwoTerminals`, `theFillTreatsAllMacsAlike`, `thePickerNamesItsMac`, `openTakesTheSamePaneAsALocalOne`;
  `offlineKeepsItsPlaceAndScreen` (dimmed, the text with its time, the keyboard given up, neither empty nor ended for the fill),
  `backOnlineItAttachesAgainQuietly`, `removedThereIsNotTriedAgain`, `aKeptPaneConnectsAfterALaunch`, `aChatThatIsGoneEmptiesItsPane`;
  `closingItEndsOnlyTheTerminal` (no card, `endSession` never called), `aMacsClearMovesThePane`; `nothingOfItsMacIsLookedUpHere` (each function above, with a chat
  whose session name also runs here); `onlyIDsAreStored`.
- [ ] **Step 2:** fail, write, pass, with all suites of the grid. **Step 3: Commit** `feat(app): open another Mac's chat in a pane`.

### Task 5: In the list

**Files:** modify `ControlRoomSidebar.swift`, `ControlRoomMacRows.swift`, `ControlRoomRailRow.swift`, `ControlRoomPaneView.swift` (header),
`ControlRoomDragPayload.swift`, `ControlRoomText.swift`; test `ControlRoomMacRowsTests`, `ControlRoomViewsTests`, `ControlRoomRowDragTests`,
`ControlRoomRailRowTests`.

- A chat's second line: "Mac mini · " and its step or state; orange "needs you" as a local one, without the question's text.
- A click opens it; ↑↓ highlight it only; while it is highlighted `filter.chat` is `nil`. One outside Workdeck's tmux: highlight and the tooltip, no drag.
- Macs rows, this Mac's too: the number of chats, an orange "1 waits", or gray "offline · 18:04".
- The pane's header: the Mac's name in a frame after the title; a narrow header drops the account before it.
- The rail's hover card names the Mac.

- [ ] **Step 1: Failing tests:** `aRowNamesItsMac`, `thisMacsRowsAreAsBefore`, `itStandsInItsRepository`, `theMacsCountTheirChats`, `aWaitingChatThereIsOrange`;
  `aClickOpensItEveryoneStays`, `arrowsOpenNothing`, `outsideTmuxItOnlySaysWhy`, `itsDragLandsInAPane`; `theChatPanelKnowsNoOtherMac` (Everyone, `@`, `@all`);
  `aLongMacNameIsCutBeforeTheTitle`, `voiceOverNamesTheMac`.
- [ ] **Step 2:** fail, write, pass; draw 0P and 0Q's states dark and light, compare by eye, the picture with the report.
- [ ] **Step 3: Commit** `feat(app): list other Macs' chats in Control Room`.

### Task 6: The notch and the alerts

**Files:** create `OtherMacsAlerts.swift`; modify `NotchComposer` (`otherMacs: () -> OtherMacsPart`), `SessionsPresentation`, `SessionsNotchViews`,
`LimitsAlertPolicy.swift` (`LimitsAlert`: a Mac's name on the session alerts, `.macIsBack(name:waiting:)`), `NotchFlash`, `AppDelegate`; test
`OtherMacsAlertsTests`, `NotchComposerTests`, `SessionsPresentationTests`.

- This Mac's three rows stay; at most three of other Macs follow, those that need you first, then the latest; the rest are counted. Project line:
  "api-server · Mac mini".
- The working count and "With sessions" take them in; keep-awake, the recap, Statistics and the limits do not.
- `SessionAlertPolicy.evaluate` runs on each Mac's former and new sessions, with this Mac's settings and no app in front. The first state after launch
  alerts nothing. The first after a break: `.macIsBack` for the chats that wait and did not before, "2 chats need you / Mac mini is back online"; for one
  chat its own alert.
- A click on a row or an alert opens Control Room with the chat in a pane, one outside tmux highlighted; `.macIsBack` opens the first that waits.

- [ ] **Step 1: Failing tests:** `threeHereAndThreeThere`, `whoNeedsYouComesFirst`, `oneProjectOnTwoMacsIsTwoGroups`, `keepAwakeAndRecapCountOnlyHere`,
  `theCompactPercentIsThisMacs`; `aFinishedChatThereAlerts`, `theFirstStateAlertsNothing`, `aBreakAlertsOnce`, `aWaitThatEndedMeanwhileIsNotTold`,
  `anAlertsLogNamesNoMac`; `aClickOpensItsPane`; `theDemoHidesOtherMacs`.
- [ ] **Step 2:** fail, write, pass. **Step 3: Commit** `feat(notch): tell of other Macs' chats`.

### Task 7: Words, the whole, the review

- [ ] `LiveMacsTests` (`make verify-macs`): over the private `sshd` with a private tmux server: the state arrives; a terminal shows a scripted chat, takes typing and
  a new size; the link cut and back; the key removed while the terminal is open; six terminals and the link on one connection.
- [ ] `docs/control-room.md` (what a link shows now), `docs/install.md` (privacy: titles all the time, screens while a pane is open), `docs/testing.md` (the list for a
  second user and a second Mac: sleep, another network, VPN), `README.md` with `site/index.html` if the overview changes, `CHANGELOG.md`, `CLAUDE.md`,
  `TODO.md` (item 22, and the spec's §8 as ideas). Commit `docs: describe other Macs' chats`. `make screenshots` only if a picture changed.
- [ ] A review of the whole range by a fresh reviewer, one pass of fixes; then the full suite once, `make verify-macs` and the release scripts' tests.
- [ ] Ask the user before an install; both Macs need this version.
