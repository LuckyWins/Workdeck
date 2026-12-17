# Turning a Claude Code Account Off Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Any Claude Code account can be turned off (at least one stays on): it leaves the limits, alerts, Statistics
(unless it has data for the period), Chats, Instances, quick notes and the command's choices, and comes back as it was
when turned on.

**Architecture:** `UserDefaults` gains `claudeInstances.off`, the names that are off, next to `claudeInstances.list`.
`ClaudeInstanceStore` and `ClaudeInstancesController` answer `isOn(_:)` and `enabledInstances`; each place that shows or
offers an account takes the enabled ones, the places that recognize an owner keep all. The command reads the set from the
app's defaults domain and changes it through a new app-link request, `account-power`.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing; `AgentCore/Instances/`, `Workdeck/Features/ClaudeCode/`,
`Workdeck/Features/Recap/`, `Workdeck/Features/Notes/`, `CLIKit/`, `AgentCore/AppLink/`, `Workdeck/Core/CommandLineTool/`.

**Spec:** `specs/2026-12-17-accounts-turned-off-design.md`.

## Global Constraints

- Off only hides: it never touches `~/.zshrc`, an account's `settings.json`, status line, hooks, folder, login or Keychain item.
- Any account may be off, `main` too; at least one of the list (`main` and the extra accounts) stays on. A stored set that would leave none on counts `main` as on.
- `claudeInstances.off` holds names only; a name not in `claudeInstances.list` (or `main`) is ignored; Remove drops the name; Add of a name in the set removes it (the account starts on).
- Texts (in `InstanceText`, shared by the window and `/settings`): the switch's accessibility label `<name> on`; an off row's caption `Off`; the last account on: `At least one account stays on.`; the command's error: `<name> is turned off. Turn it on in Workdeck's Settings or workdeck /settings.` (exit 1); `/settings` account actions `Turn off` / `Turn on`.
- Statistics: an account that is off shows in a period only with a 5-hour hit or a weekly peak above 0 %; an account that is on shows as today, zeros included.
- Session rows' account tags (the notch, Control Room) keep counting every account in the list, on or off.
- English only in code, comments, docs, commits; Conventional Commits, no `Co-Authored-By` or AI mentions; a user-visible change adds a `CHANGELOG.md` line in the same commit as its docs.
- The new app-link request gets its own security review before the branch is done (`CLAUDE.md`: "A new request still needs its own security review").
- Tests: `xcodebuild -skipPackagePluginValidation -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/<Suite> 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`; test defaults from `makeTestDefaults()`; a test window is an `OffscreenWindow`.

## Review Focus

- The account the compact notch shows is turned off: the compact notch moves to the first account on at once (Task 2).
- An account turned back on after its usage crossed a threshold while it was off: no burst of old threshold alerts (Task 2).
- A chat owned by an account that is off and linked into two accounts, one off and one on: listed once, opened in the one on (Task 4).
- A hand-edited `claudeInstances.off` naming every account, or names that do not exist: `main` counts as on, unknown names are ignored, nothing crashes (Task 1).
- A settings report from an app without the field (an older app answering a newer command): every account reads as on (Task 6).

## Rulings made while planning

- `/settings` turns an account off or on from the account's action list (`Turn off` / `Turn on`, beside `Sign in` and `Remove`), not by a key on the row: the spec left the key to the builder, and the action list is where the command already acts on one account.
- `account-power` carries the account in `name` and the new state as `value: .bool` (the `LinkValue` that `set` already uses), so no new field is added to `AppLinkCall`.

---

### Task 1: The set of accounts that are off

**Files:**
- Modify: `AgentCore/Instances/ClaudeInstanceStore.swift`, `AgentCore/Instances/InstanceText.swift`, `Workdeck/Features/ClaudeCode/Instances/ClaudeInstancesController.swift`
- Test: the store's and the controller's existing suites (`grep -rln "ClaudeInstanceStore\|ClaudeInstancesController" WorkdeckTests`)

**Interfaces:**
- Produces:
  - `ClaudeInstanceStore.offKey = "claudeInstances.off"`; `func isOn(_ name: String) -> Bool`; `var enabledInstances: [ClaudeInstance]` (the list's order, `main` first when on); `func setOn(_ name: String, _ on: Bool) throws(AccountPowerError)`; `nonisolated enum AccountPowerError: Error, Equatable { case unknown, lastOn }` with `message` (`lastOn` → `InstanceText.lastOnHelp`).
  - `remove(_:)` also drops the name from the set; `add(_:)` removes the name from the set.
  - `ClaudeInstancesController.enabledInstances`, `isOn(_:)`, `func setOn(_ instance: ClaudeInstance, _ on: Bool) throws(AccountPowerError)` (updates its observable state, then calls `onPowerChanged?(instance, on)`), `var onPowerChanged: ((ClaudeInstance, Bool) -> Void)?`.
  - `InstanceText`: `static func switchLabel(_ name: String) -> String` (`"<name> on"`), `static let offCaption = "Off"`, `static let lastOnHelp = "At least one account stays on."`, `static func turnedOff(_ name: String) -> String`, `static let turnOffAction = "Turn off"`, `static let turnOnAction = "Turn on"`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func anAccountTurnedOffLeavesTheEnabledList()   // list [work, personal]; setOn("personal", false) → enabledInstances names == ["main", "work"]; isOn("personal") == false
@Test func theLastAccountOnCannotBeTurnedOff()         // main and work off → setOn("personal", false) throws .lastOn
@Test func mainCanBeOff()                               // setOn("main", false) with work on → enabledInstances.first?.name == "work"
@Test func anUnknownNameIsRefused()                     // setOn("nobody", false) throws .unknown
@Test func aHandEditedSetThatTurnsAllOffKeepsMainOn()   // defaults off = ["main", "work", "ghost"] with list [work] → isOn("main") == true, isOn("work") == false, "ghost" ignored
@Test func removeAndAddForgetTheOffState()              // off personal → remove → add "personal" → isOn("personal")
@Test func theControllerAnnouncesAChange()              // ClaudeInstancesController.setOn → onPowerChanged called once with (personal, false)
```

- [ ] **Step 2: Run them to verify they fail** — build fails on `setOn`.
- [ ] **Step 3: Implement** as the Interfaces block says.
- [ ] **Step 4: Run them to verify they pass**, with the existing instances suites.
- [ ] **Step 5: Commit** — `feat(instances): turn a claude code account off`

### Task 2: Limits, alerts and the recap's samples

**Files:**
- Modify: `Workdeck/Features/ClaudeCode/Limits/ClaudeLimitsController.swift` (alerts and polling skip accounts that are off), `Workdeck/Features/ClaudeCode/ClaudeCodeController.swift` (`notchPart.accounts`, `compactIndex`, the popover's blocks and `recapSample` take the accounts on; wires `instances.onPowerChanged` to the limits and a refresh), `Workdeck/App/AppDelegate.swift` if the wiring lives there
- Test: `ClaudeLimitsController`'s and `ClaudeCodeController`'s existing suites, `NotchComposerTests`

**Interfaces:**
- Consumes: Task 1's `isOn`, `onPowerChanged`.
- Produces: `ClaudeLimitsController.isAccountOn: (String?) -> Bool` (`nil` = main; default `{ _ in true }`), `func accountPowerChanged()` (starts or stops each account's usage-API poller to match; refreshes). `takeAlerts()` still moves every account's `previousWindows` forward but returns no alert for an account that is off.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func anAccountThatIsOffHasNoBlock()            // notchPart.accounts names == ["main"] with personal off; the popover's blocks the same
@Test func theCompactNotchMovesToAnAccountOn()       // compact on personal, then personal off → compactBlock is main's
@Test func noLimitAlertForAnAccountThatIsOff()       // personal crosses 80 % while off → takeAlerts() has none for personal
@Test func turningOnFiresNoOldThresholds()           // personal crossed 80 % while off; on again, same windows → takeAlerts() empty
@Test func theUsageAPIIsNotAskedForAnAccountThatIsOff() // fetch-from-API on: personal's poller stopped while off, started when on again
@Test func theRecapRecordsNoSampleForAnAccountThatIsOff() // recapSample.accounts names exclude personal
```

- [ ] **Step 2: Run them to verify they fail.**
- [ ] **Step 3: Implement** as the Interfaces block says.
- [ ] **Step 4: Run them to verify they pass**, plus `RecapControllerTests`, `AlertAccountTests`, `UpdateAlertTests`.
- [ ] **Step 5: Commit** — `feat(limits): hide an account that is off from limits and alerts`

### Task 3: Statistics keeps an account that is off only with data

**Files:**
- Modify: `Workdeck/Features/Recap/RecapModel.swift` (the summary's accounts), its callers in `Workdeck/Features/Recap/` (Statistics and the weekly card) to pass the names that are off
- Test: the recap model's existing suite (`grep -rln "summary(" WorkdeckTests/Recap`)

**Interfaces:**
- Produces: the summary function gains `hidingIdle offAccounts: Set<String> = []` (Claude Code account names); an account of Claude Code in that set with `hits == 0` and `weeklyPeak == 0` is left out of `summary.accounts`. The window and the card pass the instances controller's names that are off.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func anAccountThatIsOffWithZerosIsLeftOut()   // days with personal at 0 hits, 0 % → summary(… offAccounts: ["personal"]).accounts names lack personal
@Test func anAccountThatIsOffWithDataStays()         // personal 7d peak 12 % → listed
@Test func anAccountThatIsOnWithZerosStays()         // personal on at 0 % → listed, as today
```

- [ ] **Step 2: Run them to verify they fail.** **Step 3: Implement.** **Step 4: Run them to verify they pass.**
- [ ] **Step 5: Commit** — `feat(recap): keep an account that is off only when it has data`

### Task 4: Chats, Instances and quick notes

**Files:**
- Modify: `Workdeck/Features/ClaudeCode/Chats/ChatsController.swift` (which chats are listed, the account a chat opens in, the account choosers' list, the default account), `Workdeck/Features/ClaudeCode/Chats/ChatsWindow.swift` (filter, Open in, New chat, the chooser shown only with two or more accounts on), `AgentCore/Chats/ChatDefaultAccounts.swift` (callers pass the accounts on), `Workdeck/Features/ClaudeCode/InstancesCompare/InstancesCompareController.swift` (columns and copy targets: accounts on), `Workdeck/Features/Notes/NotesController.swift` and `Workdeck/Features/Notes/NotesSettings.swift` (`resolve` and the account menu with the accounts on)
- Test: the Chats, Instances window and notes suites (`ChatsControllerTests`, `InstanceComparisonTests` or the compare controller's suite, `NotesControllerTests`, `NotesSettingsTests`; `grep -rln` to confirm names)

**Interfaces:**
- Consumes: Task 1's `enabledInstances`, `isOn`.
- Produces: `ChatsController` lists a chat when its owner is on or one of `linkedInto` is on; `func openAccount(for chat: ChatSummary) -> ClaudeInstance?` = the owner when on, else the first of `linkedInto` that is on in the list's order. Every chooser, the filter and New chat take `enabledInstances`; a project's Default Account that is off counts as unset.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func aChatOnlyInAccountsThatAreOffIsNotListed()      // owner personal (off), linkedInto [] → hidden
@Test func aLinkedChatStaysAndOpensInTheAccountOn()          // owner personal (off), linkedInto ["dev" (off), "main"] → listed once; openAccount == main; tags unchanged
@Test func aChatOwnedByAnAccountOnKeepsItsTagToOneOff()      // owner main, linkedInto ["personal" (off)] → listed with tag "→ personal"
@Test func choosersOfferOnlyAccountsOn()                     // Open in / New chat / filter lists lack personal
@Test func aDefaultAccountThatIsOffCountsAsUnset()           // default personal (off) → the first account on is used
@Test func theInstancesWindowHasNoColumnForAnAccountOff()    // columns == [main, work]; one on → one column; copy targets exclude personal
@Test func notesHandOffToTheFirstAccountOn()                 // list's account personal (off) → resolve gives main; the menu lacks personal
```

- [ ] **Step 2: Run them to verify they fail.** **Step 3: Implement.** **Step 4: Run them to verify they pass**, plus `ChatIndexTests`.
- [ ] **Step 5: Commit** — `feat(chats): leave accounts that are off out of chats, instances and notes`

### Task 5: The switch in Settings

**Files:**
- Modify: `Workdeck/Features/ClaudeCode/Instances/InstancesSettingsSection.swift`
- Test: its view suite (`grep -rln "InstancesSettingsSection" WorkdeckTests`)

**Interfaces:**
- Consumes: Task 1's controller API and texts.
- Produces: each account row (main's too) has a `Toggle` before `Remove…` (none on main's, which has no Remove: the toggle sits where the row's trailing controls are), labeled `InstanceText.switchLabel(name)`; an account that is off has its text in `.secondary` and `Off` in place of its connection line; the last account on has its toggle disabled with `.help(InstanceText.lastOnHelp)`; turning one off calls `setOn` and shows the controller's error text if any.

- [ ] **Step 1: Write the failing tests** — `@Test func eachAccountHasASwitch()`, `@Test func anAccountOffSaysOff()`, `@Test func theLastAccountOnCannotBeSwitchedOff()` (the toggle is disabled, its help text), in the suite's existing rendering style.
- [ ] **Step 2: Run them to verify they fail.** **Step 3: Implement.** **Step 4: Run them to verify they pass.**
- [ ] **Step 5: Commit** — `feat(instances): switch an account off in settings`

### Task 6: The command: reading the set, `account-power` and `/settings`

**Files:**
- Modify: `AgentCore/AppLink/AppLinkMessages.swift` (`AppLinkRequest.accountPower = "account-power"`, the call's validation: `name` and `value: .bool` required), `AgentCore/AppLink/SettingsReport.swift` (`AccountReport.isOn: Bool`, decoded as `true` when absent), `Workdeck/Core/CommandLineTool/AppSettingsLink.swift` and `AppLinkHandler` (answer the request), `CLIKit/CLIChats.swift`, `CLIKit/CLILimits.swift`, `CLIKit/CLIResume.swift`, `CLIKit/Interactive/InteractiveDataSource.swift` (`enabledInstances`), `CLIKit/Screens/AccountScreens.swift` and `CLIKit/Interactive/InteractiveModel.swift` (the `Turn off` / `Turn on` action and its effect), `CLIKit/Interactive/EffectRunner.swift` (sends the request), `CLIKit/Screens/SettingsScreen.swift` (`on` / `off` on each account row)
- Test: `AppLinkMessagesTests`, `AppSettingsLinkTests`, the CLI suites for chats, resume, limits and the interactive model (`grep -rln` under `WorkdeckTests/CLI`)

**Interfaces:**
- Consumes: Task 1's store API and texts; `AccountPowerError.message`.
- Produces: `account-power` answered by `AppSettingsLink.setAccountPower(name: String, on: Bool) -> answer` with the new `SettingsReport`, or an error answer with `AccountPowerError.message` (`unknown` → `No account named <name>.`); it reads and writes no file. The command: `chats --account <off>`, `resume --as <off>`, `new --as <off>` and `resume ID` of a chat only in accounts that are off print `InstanceText.turnedOff(name)` and exit 1; the interactive view's pickers and limits use `enabledInstances`; `/settings`' account actions add `Turn off` (on an account on) or `Turn on`; the last account on shows `At least one account stays on.` as the action's note and sends nothing.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func accountPowerNeedsANameAndABool()          // a call without name, or with value .int, is refused before reaching the app
@Test func theAppTurnsAnAccountOffAndReports()       // AppSettingsLink: personal → report.accounts[personal].isOn == false
@Test func theAppRefusesTheLastAccountOn()           // error text "At least one account stays on."
@Test func anOlderReportReadsEveryAccountAsOn()      // JSON without isOn → isOn == true
@Test func resumeAsAnAccountOffFails()               // exit 1, stderr "personal is turned off. Turn it on in Workdeck's Settings or workdeck /settings."
@Test func chatsLeaveOutAccountsOff()                 // piped `chats` lacks a chat only in personal
@Test func settingsOffersTurnOffAndTurnOn()           // AccountScreens.actions for personal on contain .turnOff; for personal off .turnOn; the effect is .setAccountPower("personal", false)
```

- [ ] **Step 2: Run them to verify they fail.** **Step 3: Implement.** **Step 4: Run them to verify they pass.**
- [ ] **Step 5: Commit** — `feat(cli): turn an account off from the command`

### Task 7: Docs

**Files:**
- Modify: `docs/claude-code.md` (accounts: turning one off and what it hides), `docs/cli.md` (`/settings`' action, the error), `CHANGELOG.md` (Unreleased → New: `Turn a Claude Code account off for a while: it leaves limits, alerts, Statistics, Chats and the account choices until you turn it on again.`), `CLAUDE.md` (`claudeInstances.off`, `enabledInstances`, the `account-power` request in the app-link list), `docs/testing.md` (manual checks: turn an account off in Settings and from `/settings`; the notch, Chats, Statistics; the last account's switch)

- [ ] **Step 1: Write the docs.**
- [ ] **Step 2: Commit** — `docs(instances): describe turning an account off`
