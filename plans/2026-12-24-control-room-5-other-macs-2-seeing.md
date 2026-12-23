# Control Room: Other Macs, Plan 2 — Seeing

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** the chats, words, alerts and limits of the added Macs show in Control Room and the notch beside this Mac's own, and
an offline Mac says so.

**Architecture:** there, `MacStateSource` sends the whole state by itself, and a second `ControlRoomController`, without a window, runs
only while a Mac watches and tells which chats a limit stopped; events and words are asked for. Here, `OtherMacs` holds each Mac's
state and hands its chats out as `ClaudeSession`s and `FeedChat`s whose ID carries the Mac, so the list, the feed, the alerts and
the notch take them through the code they have.

**Tech Stack:** Swift 6, SwiftUI (macOS 26), Swift Testing; plan 1's `LinkSession`.

**Spec:** `specs/2026-12-23-control-room-5-other-macs-design.md` (§4 The messages and What is read there, §6, §9, §11, §12)

**Not in this plan** (plan 3): terminals, messages, quick answers, ×, new, continued and moved chats on another Mac, outcomes of
actions, offline panes. Until then, *my calls*, to be replaced there:
- A chat of another Mac has in the field's place: "This chat runs on Mac mini. You can read it here."
- It is dragged onto no pane, no picker or `@` list has it, `@all` leaves it out, a question's options are no buttons, and an ended one
  has no Continue.
- A click on it in the notch, also one in tmux there, opens Control Room with its feed.

## Global Constraints

- Every text, order and number is the spec's; the drawn ones are 0P, 0Q and 0R's, whose files come with the briefs. "Mac mini"
  stands for the Mac's name.
- A chat is its Mac and its session ID. Another Mac's process IDs, paths and session names never reach code that acts on this Mac:
  no process is looked up, no folder opened, no transcript searched, no tmux session named with them.
- Titles, words, prompts and calls of another Mac: memory only; never stored, logged, in `description`, `customMirror`, Copy
  Diagnostics, the feedback attachment, `recap.json`, `UserDefaults` or a process argument. The log has states, versions and counts.
- There, words are read and sent only while Control Room is open on a Mac that is linked by a key that still holds; everything sent or
  answered goes through `VisitorsController`'s check, also what is sent by itself.
- What comes over the link is a stranger's: names cleaned, IDs checked, counts and lengths bounded, dates finite.
- With no Mac added, nothing looks or costs other than before.
- Tests: fakes, `MemoryChannel`, `ManualClock`, temporary folders, made-up names; no `~/.ssh`, port 22 or network. Test first, seen
  failing. Targeted suites per task with `-skipPackagePluginValidation`; the full suite once, at the end. No new warnings.
- Commits per `CLAUDE.md`, scope `app`, without trailers. Nothing is pushed or installed without the user's word.

## Review Focus

1. A copied home folder: both Macs have a chat with the same ID. They stay two in the list, the feed, the words and the notch (Task 1,
   `oneIDOnTwoMacsIsTwoChats`; Task 4, `itsWordsAreItsOwn`).
2. A chat there has a process ID or a folder that also exists here: nothing here takes it for its own (Task 1,
   `nothingOfItsMacIsLookedUpHere`).
3. The link breaks and comes back with Control Room open: nothing shows twice, nothing is missing, and what was waiting before does
   not alert again (Task 3, `afterABreakOnlyTheNewerComes`; Task 6, `aBreakAlertsOnce`).
4. Remove… there while Control Room here is open: from then on nothing is sent, a page asked for before included (Task 3,
   `aRemovedMacGetsNothingMore`).
5. The same account on both Macs passes a threshold: one warning, also when the older figures come last (Task 7,
   `oneAccountWarnsOnce`).

---

## Files

| File | Holds |
|---|---|
| `AgentCore/Macs/Link/MacState.swift` (new) | the state as it is sent: chats, accounts, titles |
| `AgentCore/Macs/Link/MacEvents.swift` (new) | pages of events, words, prompts, calls as they are sent |
| `AgentCore/Macs/Link/LinkMessage.swift`, `LinkSession.swift`, `AgentCore/Macs/MacHello.swift` | the new messages; link version 2 |
| `AgentCore/Macs/MacChatID.swift` (new) | a chat's ID with its Mac |
| `Workdeck/Core/Macs/MacStateSource.swift` (new) | there: the state, when it is sent |
| `Workdeck/Core/Macs/MacWatch.swift` (new) | there: what a Mac with Control Room open gets |
| `Workdeck/Core/Macs/OtherMacs.swift` (new) | here: every Mac's state, chats, last contact |
| `Workdeck/Core/Macs/MacWordsSource.swift` (new) | here: `AgentWordsSource` over the links |
| `Workdeck/Core/Macs/OtherMacsLimits.swift` (new) | here: one account, once |
| `Workdeck/Core/Macs/OtherMacsAlerts.swift` (new) | here: alerts of chats there |
| `VisitorsController`, `MacConnection`, `MacsController`; `ControlRoomController`, `ControlRoomHistory`, `FeedModel` and `ControlRoom/Views/`; `NotchComposer`, `SessionsPresentation`, `SessionsNotchViews`; `AppDelegate` | changed |

## Order

| Line one | Line two |
|---|---|
| 1, 2 (messages, there) | 5 with made-up chats (after 1) |
| 3, 4 | 6, 7 |
| 8 | |

It starts from the branch with the panes and the link merged. Tasks 1 to 4 touch no view of the window, so they go beside the load bar;
5 begins once that is merged. Reviewed right after: 1, 3 (security), 6. The rest is reviewed with the branch.

---

### Task 1: A chat of another Mac

**Files:** create `AgentCore/Macs/MacChatID.swift`, `AgentCore/Macs/Link/MacState.swift`; modify `FeedModel.swift` (`FeedChat.mac`),
`ControlRoomHistory.swift`, `ControlRoomController.swift`; test `MacChatIDTests`, `MacStateTests`, `ControlRoomControllerTests`.

**Produces:**

```swift
nonisolated enum MacChatID {
    /// "<mac>/<session>": the slash is in no session ID (`TranscriptLocator.isSafe`), so a lookup here refuses it.
    static func make(_ mac: MacID, _ session: String) -> String?    // nil: not a safe session ID
    static func split(_ id: String) -> (mac: MacID, session: String)?   // nil: this Mac's
}

nonisolated struct MacState: Codable, Equatable, Sendable {
    var chats: [MacChat]            // at most 200
    var accounts: [MacAccount]      // at most 50
    var hasTmux, hasClaudeHooks, hasCodexHooks: Bool
}
nonisolated struct MacChat: Codable, Equatable, Sendable {
    var session: String; var agent: AgentKind; var title: String?; var tmuxSession: String?
    /// What `ClaudeSession` holds that its notch rows, alerts and list row go by; no process ID, host app or path of a transcript.
    /// `folder` is only named (`ProjectFolder.name`), never opened.
    // status, since, folder, account, isBlank, lastEventAt, waitingAgentID, action, steps, turn, workStartedAt, quietSince,
    // lastStopAt, statusBeforeCompact, agents (type, description, action, startedAt, model, isBackground, steps)
    init(_ session: ClaudeSession, title: String?, tmuxSession: String?)
    func session(on mac: MacID) -> ClaudeSession?       // its ID is MacChatID.make's; pid, host and entrypoint nil
}
nonisolated struct MacAccount: Codable, Equatable, Sendable {
    var agent: AgentKind; var name: String; var plan: String?
    /// Claude Code: account and organization ID. Codex: SHA-256 of email and plan.
    var owner: String?; var organization: String?
    var windows: [UsageWindow]; var capturedAt: Date?; var freeResets: Int?
}
```

`FeedChat` gets `mac: MacID?` (`nil`: this Mac). `ControlRoomController.init` gets `otherSessions: () -> [ClaudeSession] = { [] }`, which join
the live ones, and `macName: (MacID) -> String?`. Everything that acts on this Mac leaves them out: `writableChat`, `liveChatPlaces`,
`projectFolder(…)`, `process(…)`, tmux matching, the limit work, `isWithoutProcess`, the composer's chats. `MacState` and `MacChat` are
`DescribedByType`.

- [ ] **Step 1: Failing tests:** `aMacsChatIDIsReadBack`, `aSessionIDWithASlashIsRefused`; `aChatSurvivesTheLine` (encoded, decoded and
  turned into a session, it gives the same row, steps and alert as the original; dates equal to the bit); `aStrangersStateIsBounded` (201 chats,
  a title of 10,000 characters cut to 200, control characters gone, an infinite date refuses the chat, not the state);
  `aStateNamesNothingInItsDescription`; `oneIDOnTwoMacsIsTwoChats`; `nothingOfItsMacIsLookedUpHere` (each function above, for a chat with this
  test's own process ID and folder there); `aMacsChatsStandInTheirRepository`.
- [ ] **Step 2:** see them fail, write it, see them pass, with the whole `ControlRoom…` suites that touch the controller.
- [ ] **Step 3: Commit** `feat(app): hold chats of other Macs apart`.

### Task 2: The state goes over by itself

**Files:** create `Workdeck/Core/Macs/MacStateSource.swift`, `OtherMacs.swift`; modify `LinkMessage`, `LinkSession`, `MacHello`,
`VisitorsController`, `MacConnection`, `MacsController`, `AppDelegate`; test `MacStateSourceTests`, `OtherMacsTests`, `LinkSessionTests`,
`VisitorsControllerTests`.

**Produces:** `LinkMessage.state(MacState)`; `LinkSession.tell(_ message: LinkMessage)` and `var onTold: ((LinkMessage) -> Void)?`;
`MacHello.versions = 2...2` (no release has version 1).

```swift
@MainActor final class MacStateSource {         // there
    init(state: @escaping () -> MacState, clock: any Clock<Duration>)
    var onState: ((MacState) -> Void)?
    var isWatched: Bool                          // a link is ready; nothing is worked out without one
    func changed()                               // the stores, titles, limits
}
@MainActor @Observable final class OtherMacs {  // here
    struct Seen: Identifiable { let id: MacID; var name: String; var status: MacStatus; var state: MacState?; var lastContact: Date? }
    private(set) var macs: [Seen]
    var sessions: [ClaudeSession] { get }        // of connected Macs only
    func titles() -> [String: String]
    var onChange: (() -> Void)?
}
```

A new link gets the state at once. A change of a chat's status, of the set of chats or of an account goes at once; anything else at most once a second,
the last one never lost. The same state is not sent twice. One over 1 MB goes without steps, then without titles.

- [ ] **Step 1: Failing tests:** `aNewLinkGetsTheState`, `aStatusGoesAtOnceStepsOnceASecond`, `theLastChangeIsNotLost`, `nothingIsWorkedOutUnwatched`,
  `aStateTooLongLosesItsStepsFirst`; `aLinkThatIsNotReadyGetsNoState`, `aRemovedMacGetsNoState`; `itsChatsGoWithTheLink`,
  `aLateStateOfAnOldLinkIsNothing`, `aRenamedMacKeepsItsChats`; `anOlderWorkdeckReadsUpdateThere`.
- [ ] **Step 2:** fail, write, pass. **Step 3: Commit** `feat(app): send this Mac's chats to the Macs that see it`.

### Task 3: Events and words, while Control Room is open

**Files:** create `AgentCore/Macs/Link/MacEvents.swift`, `Workdeck/Core/Macs/MacWatch.swift`, `MacWordsSource.swift`; modify `LinkMessage`,
`VisitorsController`, `OtherMacs`, `AppDelegate`; test `MacWatchTests`, `MacWordsSourceTests`, `MacEventsTests`.

**Produces:** the requests, each answered by one line of at most 1 MB:

| Request | Answer |
|---|---|
| `watch(Bool)` | `done`; from then on `told` messages `events([HookEvent])` as they come and `stops([session: stop])` as they change |
| `history(since: Date, page: String?)` | `history([agent: [HookEvent]], next: String?)`: newest first, 256 KB, `next` until the end; seven days at most |
| `words(session, agent, turnEnds)` | the found ones; `rest` names those that did not fit |
| `prompts(session, agent, starts)` | the same, with those that are not the user's |
| `calls(session, agent, ids)` | the same |

An event is sent without its process ID, host app, terminal and transcript path. One request names at most 200 turns. A text over 200,000
characters is cut and ends with "…" *(my call)*. The account is not taken from the request: the app there knows the chat's. A session it has no events of is
answered with nothing.

```swift
@MainActor final class MacWatch {               // there: one for all links that watch
    init(controller: @escaping () -> ControlRoomController, history: …, words: any AgentWordsSource)
    func set(_ isWatching: Bool, for link: MacID)
    func receive(_ batch: [HookEvent], from agent: AgentKind)
    func answer(_ request: LinkRequest) async -> LinkAnswer
}
nonisolated final class MacWordsSource: AgentWordsSource   // here: this Mac's chats to its own source, others over their link
```

The second `ControlRoomController` there is opened with the first watching Mac and closed with the last; it gets the stores' taps, the same tmux, words and
usage, and no grid. It exists for the stops; it opens no window, writes nothing and changes no activation policy.

- [ ] **Step 1: Failing tests:** `historyComesInPagesNewestFirst` (every event once, no line over 1 MB), `afterABreakOnlyTheNewerComes`,
  `whatComesDuringTheHistoryIsNotLost`; `nothingIsReadBeforeWatch`, `theLastWatcherEndsTheReading` (its link's end counts);
  `aRemovedMacGetsNothingMore`; `noPathOrProcessGoesOver` (the encoded line searched for them); `aSessionItDoesNotHaveIsNothing` (also `../`, and
  another account's folder); `wordsThatDoNotFitComeWithTheNext`; `thisMacsWordsStayHere` (no request goes out for them);
  `wordsOfAMacThatWentAreAskedForAgain`; `aSecondControllerOpensNoWindow`.
- [ ] **Step 2:** fail, write, pass. **Step 3: Commit** `feat(app): read a chat's words from another Mac`.
- [ ] **Step 4: Security review** of Tasks 1 to 3 by a fresh reviewer, against the spec's §11.

### Task 4: One feed

**Files:** modify `ControlRoomController`, `ControlRoomReader`, `ControlRoomHistory`, `Feed/FeedBuilder`, `Feed/FeedModel`, `OtherMacs`,
`AppDelegate`; test `ControlRoomControllerTests`, `FeedBuilderTests`, `OtherMacsTests`.

**Produces:** `ControlRoomController.receive(_:from:on:)` with a Mac; `FeedSystemLine.offline(mac: String)`; the window's opening and closing sends
`watch`.

The history of each Mac is asked for page after page as the window opens, beside this Mac's own reading, and shows as it comes. Its IDs
are made with `MacChatID` before they are held. At a break the held events stay; what is asked for after it starts a minute before the last one held, and
`HeldEvents` drops what it has. "Mac mini went offline · 19:52" stands in Everyone's feed and in that Mac's chats' own.

- [ ] **Step 1: Failing tests:** `theFeedHasAllMacsByTime`, `itsWordsAreItsOwn` (same session ID and time on two Macs), `anOfflineMacsChatsLeaveTheList` (ended ones
  too; the feed keeps what was read), `offlineAndBackIsOneLineEach`, `aClosedWindowDropsAllButTheState`, `aMacThatComesLaterFillsIn`,
  `aStoppedChatThereReadsStopped`, `withoutMacsNothingIsAsked`.
- [ ] **Step 2:** fail, write, pass. **Step 3: Commit** `feat(app): put all Macs' chats in one feed`.

### Task 5: In the window

**Files:** modify `ControlRoomSidebar`, `ControlRoomMacRows`, `ControlRoomRailRow`, `ControlRoomFeedView`, `ControlRoomFeedLines`,
`ControlRoomMessageViews`, `ControlRoomEndedBar`, `ControlRoomComposer`, `ControlRoomText`, `ControlRoomDragPayload`; test
`ControlRoomMacRowsTests`, `ControlRoomViewsTests`, `ControlRoomRowDragTests`, `ControlRoomComposerViewTests`.

- A chat's second line starts with "Mac mini · "; the feed's header ends with it: "api-server · Claude · work · Mac mini".
- Macs rows, this Mac's too: the number of chats, an orange "1 waits", or gray "offline · 18:04".
- An offline Mac's chat that the feed still shows has the bar in the field's place: "Mac mini is offline." and Try Now. A connected one has the line
  above (Not in this plan).
- The rail: an avatar as any; its card on hover names the Mac.

- [ ] **Step 1: Failing tests:** `aRowNamesItsMac`, `thisMacsRowsAreAsBefore`, `theMacsCountTheirChats`, `aWaitingChatThereIsOrange`,
  `offlineHasItsTime`; `anotherMacsChatCannotBeWrittenTo` (no field, no option button, no Continue, not in `@`, not in `@all`), `itsRowStartsNoDrag`,
  `aLongMacNameIsCutBeforeTheTime`; `voiceOverNamesTheMac`.
- [ ] **Step 2:** fail, write, pass; draw 0P and 0Q's states dark and light, compare by eye, the picture with the report.
- [ ] **Step 3: Commit** `feat(app): show other Macs' chats in Control Room`.

### Task 6: The notch and the alerts

**Files:** create `OtherMacsAlerts.swift`; modify `NotchComposer` (`otherMacs: () -> OtherMacsPart`), `SessionsPresentation`,
`SessionsNotchViews`, `LimitsAlertPolicy.swift` (`LimitsAlert`: a Mac's name on the session alerts, `.macIsBack(name:waiting:)`), `NotchFlash`,
`AppDelegate`; test `OtherMacsAlertsTests`, `NotchComposerTests`, `SessionsPresentationTests`.

- This Mac's three rows stay; at most three of other Macs follow, those that need you first, then the latest; the rest are counted. Project line:
  "api-server · Mac mini".
- The working count and "With sessions" take them in; keep-awake, the recap and Statistics do not.
- The compact percent goes by other Macs' chats only while none is open here.
- `SessionAlertPolicy.evaluate` runs on each Mac's previous and new sessions, with this Mac's settings and no app in front. The first state after launch
  alerts nothing. The first after a break: `.macIsBack` for the chats that wait and did not before: "2 chats need you / Mac mini is back online"; one
  chat: its own alert.
- A click on a row or an alert opens Control Room with the chat's feed; `.macIsBack` opens Everyone.

- [ ] **Step 1: Failing tests:** `threeHereAndThreeThere`, `whoNeedsYouComesFirst`, `oneProjectOnTwoMacsIsTwoGroups`, `keepAwakeAndRecapCountOnlyHere`,
  `thePercentGoesByThisMacFirst`; `aFinishedChatThereAlerts`, `theFirstStateAlertsNothing`, `aBreakAlertsOnce`, `aWaitThatEndedMeanwhileIsNotTold`,
  `anAlertsLogNamesNoMac`; `aClickOpensItsFeed`; `theDemoHidesOtherMacs`.
- [ ] **Step 2:** fail, write, pass. **Step 3: Commit** `feat(notch): tell of other Macs' chats`.

### Task 7: One account, once

**Files:** create `OtherMacsLimits.swift`; modify `ClaudeAccountFile` (the organization's ID), `CodexAppServerClient` (`account/read`, email and plan kept as
the hash only), `ClaudeLimitsController`, `CodexLimitsController`, `NotchComposer`; test `OtherMacsLimitsTests`, `ClaudeAccountFileTests`,
`CodexAppServerTests`, `ClaudeLimitsControllerTests`.

**Produces:**

```swift
nonisolated enum OtherMacsLimits {
    struct Block: Equatable, Sendable { var account: MacAccount; var here: String?; var macs: [String] }
    /// `here`: this Mac's accounts. Offline Macs' last figures count until their window resets.
    static func merged(here: [MacAccount], others: [(mac: String, accounts: [MacAccount])], now: Date) -> [Block]
    static func name(_ block: Block) -> String      // "team · Mac mini", "team · Mac mini +1"
}
```

Same owner: equal account IDs, and equal organizations or one missing; Codex: equal hashes. Window by window the newer `capturedAt` counts. The merged
figures are used wherever this Mac shows or warns of limits; this Mac's snapshot files stay its own. The fired keys of an account here are this Mac's;
those of one only elsewhere are kept under a hash of its owner. Without an owner an account stands alone with its Mac.

- [ ] **Step 1: Failing tests:** `theNewerFiguresCountWindowByWindow`, `aMissingOrganizationIsTheSameOne`, `twoOrganizationsAreTwoAccounts`,
  `oneAccountWarnsOnce` (both orders, and after a restart), `itsNameIsThisMacs` (chat rows too), `anAccountOnTwoOtherMacs`, `anUnknownOwnerStandsAlone`,
  `offlineFiguresStayUntilTheirReset`, `theSnapshotFileKeepsThisMacsFigures`, `theCodexMailIsKeptNowhere`.
- [ ] **Step 2:** fail, write, pass. **Step 3: Commit** `feat(limits): count one account on two Macs once`.

### Task 8: Words, the whole, the review

- [ ] `LiveMacsTests` (`make verify-macs`): two sides over the private `sshd`: state, a history of several pages, words, a cut in the middle of a page, back
  again; Remove while it is watched.
- [ ] `docs/control-room.md`, `docs/install.md` (privacy: titles all the time, words while Control Room is open), `docs/testing.md` (the list for a second user
  and a second Mac: sleep, another network, VPN), `README.md` with `site/index.html` if the overview changes, `CHANGELOG.md`, `CLAUDE.md`,
  `TODO.md`. Commit `docs: describe seeing other Macs' chats`. `make screenshots` only if a picture changed.
- [ ] A review of the whole range by a fresh reviewer, one pass of fixes; then the full suite once, `make verify-macs` and the release scripts' tests.
- [ ] Ask the user before an install; both Macs need this version.
