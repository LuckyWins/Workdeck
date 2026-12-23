# Control Room: Other Macs, Plan 1 — Link and Adding

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Another Mac is added to Control Room in the window or a terminal, its link stays up, says why it is down, comes
back by itself, and is removed from either side.

**Architecture:** the app here runs one `/usr/bin/ssh` per added Mac with a configuration of its own; there the key's line
in `authorized_keys` runs `workdeck remote`, which passes lines to the app's socket. Both ends speak through the same
`LinkSession`, over a `LineChannel` that is a pipe, a socket or, in tests, memory. `MacsController` holds the Macs seen
from here, `VisitorsController` those that see this one.

**Tech Stack:** Swift 6, SwiftUI and AppKit (macOS 26), CryptoKit, dnssd, Network (path changes only), OpenSSH through
`Process`, Swift Testing.

**Spec:** `specs/2026-12-23-control-room-5-other-macs-design.md` (§2, §4, §5, §10–§12)

**Not in this plan:** the state, events and words of chats, counts and offline panes (plan 2); `attach`, actions and their
outcomes kept for ten minutes (plan 3). `workdeck remote` knows neither `attach` nor any action until then: no door is
opened before something uses it.

## Global Constraints

- Every text, order and number is the spec's; the drawn texts are 0B, 0B′, 0S and 0H's, repeated in the tasks that show
  them. "Mac mini" in a text stands for the Mac's name.
- `/usr/bin/ssh`, `ssh-keyscan` and `sshd` only; arguments as an array, never a shell string built from a name, address or
  path. The one shell string sent to another Mac is a constant (Task 8).
- Passwords, private keys and invitations: never in an argument, environment variable, log, `description`, `customMirror`
  or `UserDefaults`; the password never in a file. Log and Copy Diagnostics: states, versions, counts; no Mac's name, user
  or address.
- Workdeck writes only its own marked lines in `~/.ssh/authorized_keys`, and nothing else in `~/.ssh`.
- The socket's peer stays the signed command. Names, addresses and IDs from another Mac are checked as a stranger's.
- Tests use temporary folders, fakes and channels in memory; never `~/.ssh`, Remote Login, port 22, the network, the real
  socket or tmux. They start system programs in place (`/bin/sh`, `/bin/cat`, `/usr/bin/ssh-keygen`), never a copy.
  Waits run on an injected clock. Made-up names in fixtures.
- Pure types in `AgentCore/` are `nonisolated`. Targeted suites per task with `-skipPackagePluginValidation`; the full suite
  once, at the end. New build warnings: none.
- Commits per `CLAUDE.md`, scope `app` or `cli`, without trailers. Nothing is pushed or installed without the user's word.

## Review Focus

1. `authorized_keys` is not as expected: missing, a link of a dotfiles manager, no newline at its end, bytes that are not
   text, writable for the group. The user's own login never breaks (Task 2, `theUsersLinesStayByteForByte`,
   `aLinkIsFollowedInsideTheHomeOnly`).
2. `ssh` asks for something other than the Mac's password: a key's passphrase, a jump host's password. It gets nothing
   (Task 8, `onlyTheMacsPasswordPromptIsAnswered`).
3. Workdeck here crashed and its `ssh` still runs: the next start ends that one first (Task 7,
   `aConnectionLeftBehindIsEndedFirst`).
4. The card is closed, or the network goes, between the key's line there and the first link: no key stays there (Task 4,
   `aKeyThatNeverLinkedIsTakenOut`).
5. A Mac that removed this one is added again: that works, and no second row or line appears (Task 8,
   `aMacThatRemovedThisOneIsAddedAnew`).

## Order

| Line one | Line two |
|---|---|
| 1, then 2, 3, 4, 5 | 6, 9 (after 1), 7 (after 3), 8 (after 5) |
| 10, 11 | 12, 13 |
| 14 | |

A review of their own: Tasks 2, 4 with 5, 7, 8. The rest is covered by the whole-branch review. The security review is a
step of Task 14, before the first install.

**The spec's four checks (§12).** Host keys on a new Mac: launchd's job for Remote Login runs `sshd-keygen-wrapper` for each
connection, so the loopback look makes them (seen here 2026-12-23; a Mac without keys is still to be seen). The other three
need an installed build, a second user or a second Mac, so they are in Task 14. Nothing waits for them: a refusal of the local
network is read from dnssd, not from `ssh`'s words (Task 9), and App Nap is held off either way (Task 4).

---

### Task 1: Who this Mac is, its key, the invitation's text

**Files:**
- Create: `AgentCore/Macs/MacID.swift`, `SSHKeys.swift`, `SSHAddress.swift`, `MacHello.swift`, `MacInvitation.swift`;
  `Workdeck/Core/Macs/MacsStore.swift`, `Workdeck/Core/Macs/MacFacts.swift`
- Test: `WorkdeckTests/Macs/MacKeysTests.swift`, `MacInvitationTests.swift`, `MacsStoreTests.swift`

**Interfaces — Produces:**
- `struct MacID: Hashable, Codable, Sendable { init?(_ text: String); let text: String }`: a lowercase UUID, nothing else.
- `struct SSHPublicKey: Hashable, Codable, Sendable { init?(line: String); let type: String; let blob: Data; var line: String }`
- `struct SSHKeyPair: Sendable { init(); init?(seed: Data); let seed: Data; var publicKey: SSHPublicKey; func privateFile() -> String }`
- `struct SSHAddress: Hashable, Codable, Sendable { init?(_ text: String); let host: String; let port: Int }`: `host`,
  `host:port`, `[v6]:port`; `static func login(_ text: String) -> (user: String?, address: SSHAddress)?` for `user@host`.
- `struct MacHello: Codable, Equatable, Sendable { id: MacID; name, user, model, chip, version: String; oldest, newest: Int; addresses: [String]; hostKeys: [SSHPublicKey] }`,
  `static func common(_ a: MacHello, _ b: MacHello) -> Int?`.
- `struct MacInvitation: Equatable, Sendable { mac: MacID; name, user: String; addresses: [SSHAddress]; hostKey: SSHPublicKey; key: SSHKeyPair; until: Date; var text: String; static func read(_ text: String) -> Result<MacInvitation, ReadError> }`,
  `ReadError` `.notOne`, `.incomplete`.
- `struct AddedMac: Codable, Equatable, Sendable { id: MacID; name, givenName: String?, chip, user, version: String; addresses: [SSHAddress]; configHost: String?; hostKeys: [SSHPublicKey]; lastContact: Date? }`
- `struct MacsFolder: Sendable { url, keyURL, listURL, identityURL, knownHostsURL: URL; func configURL(_ id: MacID) -> URL; func controlURL(_ id: MacID) -> URL }`
- `@MainActor final class MacsStore { init(folder: MacsFolder, facts: any MacFacts); let id: MacID; var publicKey: SSHPublicKey; private(set) var macs: [AddedMac]; private(set) var visitorsSeen: [MacID: Date]; func save(_ mac: AddedMac) throws; func remove(_ id: MacID) throws; func noteVisitor(_ id: MacID, at: Date?) throws }`
- `protocol MacFacts { computerName, userName, model, chip, hardwareID, appVersion: String; addresses: [String] }`, `SystemMacFacts`.

**Settled:** the folder is `Macs/` in the support folder, 0700; `identity.json` (the ID and the SHA-256 of the hardware's ID),
`id_ed25519` (0600, `isExcludedFromBackup`), `macs.json` (0600), all written atomically. Another hardware ID makes a new ID, a
new key and an empty list: the old ones belong to the Mac they came from. A key missing on the same hardware (restored from
a backup) is made anew; ID and list stay, and those Macs say "removed there" until they are added again. A list that cannot be
read is set aside as `macs.json.unreadable`, never overwritten. The private key's file is the `openssh-key-v1` form written by hand
from the CryptoKit seed (tried: `ssh-keygen -y` reads it). The invitation is `workdeck-invite-` and base64url without
padding of: version 1, the ID, the time as `UInt32` seconds, seed, the host's ed25519 key, name, user, up to 4 addresses,
4 bytes of SHA-256; about 190 characters. `read` drops all white space first. A name is cut to 63 characters and loses
control characters; a user is `[A-Za-z0-9._-]`, not starting with `-`; a host has letters, digits, `.`, `-`, `:`, `%`, `_`,
not starting with `-`. Addresses: the `.local` name, then those of the interfaces that are up, without loopback and
link-local, 8 at most. The chip is `machdep.cpu.brand_string` without "Apple ".

- [ ] **Step 1: Failing tests:** `sshKeygenReadsOurPrivateKey` (`/usr/bin/ssh-keygen -y -f` equals `publicKey.line`),
  `anInvitationComesBackWhole`, `lineBreaksAndSpacesInAPasteAreIgnored`, `aCutInvitationIsIncomplete`,
  `anInvitationWithABadUserOrHostIsRefused` (`-oProxyCommand=x`, a newline, a space), `addressesParse` (`mac.local`,
  `10.0.0.2:2222`, `[fe80::1%en0]:22`, `sam@mac.local`), `theIDStaysTheSame`, `anotherMacsCopyStartsAnew`, `aLostKeyIsMadeAnewAndTheListStays`,
  `filesAreForTheUserOnly` (modes, the backup flag), `anUnreadableListIsSetAside`, `descriptionsHoldNoSecret`.
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/MacKeysTests` and the other two suites: build errors.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the three suites: pass.
- [ ] **Step 5: Commit** `feat(app): give each Workdeck an ID, a key and invitations`

---

### Task 2: The lines in authorized_keys

**Files:**
- Create: `Workdeck/Core/Macs/AuthorizedKeys.swift`
- Test: `WorkdeckTests/Macs/AuthorizedKeysTests.swift`

**Interfaces — Consumes:** `MacID`, `SSHPublicKey`, `LinkedFileRule`. **Produces:**
- `struct AuthorizedKeys { init(home: URL, command: URL) }` with `struct Entry: Equatable { id: MacID; name: String }`,
  `func entries() throws(AuthorizedKeysError) -> [Entry]`, `add(_ id: MacID, name: String, key: SSHPublicKey) throws`,
  `remove(_ id: MacID) throws`, `addInvitation(_ id: String, key: SSHPublicKey, until: Date) throws`,
  `invitations() throws -> [String]`, `removeInvitations(where: (String) -> Bool) throws`, `correctPaths() throws`.
- `enum AuthorizedKeysError: Error, Equatable { case unreadable, linkOutside, changed, writeFailed }`

**Settled:** the lines, `<command>` being the bundled `workdeck`'s path in single quotes for the shell, then with `"` written
`\"` for the option (`sshd` undoes nothing else, seen on a private one):

```
restrict,pty,command="<command> remote --mac <ID>" ssh-ed25519 <key> workdeck-mac:<ID> <name>
restrict,command="<command> remote --invitation <16 hex>",expiry-time="<YYYYMMDDHHMMSS>Z" ssh-ed25519 <key> workdeck-invitation:<16 hex>
```

A line is ours by its comment. The work is on bytes, split at `\n`; only ours are added, replaced or dropped. A second `add`
of an ID replaces its line. `correctPaths` rewrites a line only when it has exactly our form with another path; one the user
edited is listed and can be removed, but not corrected. A missing `~/.ssh` is made 0700, a missing file 0600; of an existing
one only write bits for group and others are cleared, since `sshd` refuses the file with them. The file is read again right
before the rename; other bytes than those the change was made from: `.changed`, and it is tried once more.

- [ ] **Step 1: Failing tests:** `aMissingFolderAndFileAreMade`, `theUsersLinesStayByteForByte` (no newline at the end,
  CRLF, bytes that are not UTF-8, comments), `addingAgainReplacesTheLine`, `onlyThatMacsLineGoes`,
  `aLinkIsFollowedInsideTheHomeOnly` (the link stays; a target outside is `.linkOutside`), `groupWritableIsNarrowed`,
  `aMovedAppIsCorrected`, `anEditedLineIsListedAndNotCorrected`, `aPathWithQuotesIsQuoted` (`/bin/sh -c` of the unescaped
  command with `echo` as the program gives the path back), `anInvitationHasItsTimeInUTC`, `aFileChangedMeanwhileIsReadAgain`.
- [ ] **Step 2: Run** `-only-testing:WorkdeckTests/AuthorizedKeysTests`: build errors.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** it with `LinkedFileRuleTests`: pass.
- [ ] **Step 5: Commit** `feat(app): keep other Macs' keys in authorized_keys`

---

### Task 3: The link's lines and its two ends

**Files:**
- Create: `AgentCore/Macs/Link/LinkMessage.swift`, `LineChannel.swift`, `LinkSession.swift`
- Test: `WorkdeckTests/Macs/LinkMessageTests.swift`, `LineChannelTests.swift`, `LinkSessionTests.swift`

**Interfaces — Consumes:** `MacHello`, `MacID`, `SSHPublicKey`. **Produces:**
- `enum LinkMessage: Codable, Equatable, Sendable { case hello(MacHello), alive, ask(id: String, LinkRequest), answer(id: String, LinkAnswer), refused(LinkRefusal), unknown }`,
  told apart by `"type"`; `enum LinkRequest { case pair(MacPairRequest), forget, unknown }`;
  `enum LinkAnswer { case done, failed(String), unknownRequest }`; `struct MacPairRequest { id: MacID; name: String; key: SSHPublicKey }`.
- `enum LinkRefusal: String, Codable, Error { notInstalled = "not-installed", notRunning = "not-running", nobodyLoggedIn = "nobody-logged-in", notPaired = "not-paired", invitationEnded = "invitation-ended", remoteLoginOff = "remote-login-off", tooMany = "too-many", failed }`
- `enum LinkLine { static let marker = "WORKDECK-LINK "; static let maxBytes = 1_048_576 }`
- `protocol LineChannel: AnyObject, Sendable { var lines: AsyncStream<Data> { get }; func send(_ line: Data); func close() }`;
  `DescriptorChannel(read: Int32, write: Int32, waitsForMarker: Bool)`; `MemoryChannel.pair()` in the tests' fakes.
- `@MainActor final class LinkSession { init(channel: any LineChannel, hello: MacHello, speaksFirst: Bool, expects: MacID?, clock: any Clock<Duration>); var onReady: ((MacHello) -> Void)?; var onAsk: ((LinkRequest) async -> LinkAnswer)?; var onEnd: ((LinkEnd) -> Void)?; func start(); func ask(_ request: LinkRequest) async -> LinkAnswer?; func end() }`
- `enum LinkEnd: Equatable, Sendable { case closed, silent, refused(LinkRefusal), updateHere, updateThere, wrongMac, garbled }`

**Settled:** the side there speaks first; the other answers with its hello, and only then is the link ready. No hello within
20 s: `.silent`. `alive` goes every 10 s, whatever else is sent; 30 s without a line ends it. `ask` is `nil` when the link
ended before the answer. No common version: whoever's `newest` is lower needs the update. A hello of another ID than
expected: `.wrongMac`. An unknown type is skipped, an unknown request answered `unknownRequest`; a line that is not JSON or
is over 1 MB ends the link, `.garbled`. With `waitsForMarker` everything before the first line that starts with the marker is
dropped, 1 MB of it at most. More than 4 MB waiting to go out closes the channel. Each end calls `onEnd` once.
Descriptions of messages give the type only.

- [ ] **Step 1: Failing tests:** `everyMessageComesBack`, `aNewerTypeIsUnknownNotAnError`, `whatAShellPrintsFirstIsDropped`
  (a banner without a newline, then `\nWORKDECK-LINK {…}`), `aLongLineEndsTheChannel`, `aPeerThatDoesNotReadIsClosed`,
  `bothSaySoWhenReady`, `aliveGoesBothWays`, `thirtySecondsOfSilenceEndIt`, `anAskIsAnswered`,
  `anAskWhoseLinkEndsGetsNothing`, `theOlderSideIsToldToUpdate` (both ways round), `anotherMacsHelloIsRefused`,
  `endIsToldOnce`, `descriptionsGiveTheTypeOnly`.
- [ ] **Step 2: Run** the three suites: build errors.
- [ ] **Step 3: Implement.** `DescriptorChannel` works on a serial queue with dispatch sources, as `AppLinkConnection`.
- [ ] **Step 4: Run** them: pass.
- [ ] **Step 5: Commit** `feat(app): add the link between two Macs' Workdecks`

---

### Task 4: The Macs that see this one

**Files:**
- Create: `Workdeck/Core/Macs/VisitorsController.swift`, `Workdeck/Core/Macs/LoopbackHostKeys.swift`
- Modify: `AgentCore/AppLink/AppLinkMessages.swift`, `Workdeck/Core/CommandLineTool/AppLinkServer.swift`,
  `AppLinkHandler.swift`, `AgentCore/WorkdeckLog.swift` (category `macs`), `Workdeck/App/AppDelegate.swift`
- Test: `WorkdeckTests/Macs/VisitorsControllerTests.swift`, `WorkdeckTests/CommandLineTool/AppLinkServerTests.swift`,
  `AppLinkHandlerTests.swift`

**Interfaces — Consumes:** Tasks 1–3. **Produces:**
- `AppLinkRequest`: `.macHello = "mac-hello"`, `.macPair = "mac-pair"`, `.macLink = "mac-link"`. `AppLinkCall.mac: MacCall?`,
  `struct MacCall { id, name, key, invitation, target, user, password: String? }`, its descriptions naming the fields that
  are set, never their values. `AppLinkResponse.hello: MacHello?`, `refusal: LinkRefusal?`.
- `AppLinkHandler.answer(_ line: String) async -> AppLinkReply`, `enum AppLinkReply { case answer(AppLinkResponse), stream((any LineChannel) -> Void) }`.
- `@MainActor @Observable final class VisitorsController`:
  `struct Visitor: Identifiable, Equatable { id: MacID; name: String; connectedSince: Date?; lastSeen: Date? }`,
  `private(set) var visitors: [Visitor]`, `private(set) var invitation: OpenInvitation?` (`text`, `until`),
  `private(set) var isRemoteLoginOn: Bool?`, `var onNewVisitor: ((String) -> Void)?`,
  `func start()`, `stop()`, `refresh() async`, `hello() async -> MacHello`,
  `pair(_ request: MacPairRequest, invitation: String?) async -> LinkRefusal?`,
  `mayLink(_ id: MacID) -> LinkRefusal?`, `open(_ id: MacID, over channel: any LineChannel)`,
  `invite() async -> Result<OpenInvitation, LinkRefusal>`, `cancelInvitation()`, `remove(_ id: MacID) -> Bool`.
- `protocol HostKeyReading { func read() async -> [SSHPublicKey]? }`: `nil` when nothing answers on the loopback.

**Settled:** a stream's connection answers one line, `{}`, then belongs to the channel: no timeout, not among the 16
connections being answered; 8 streams at most, one more is refused `tooMany`. `mac-link` needs an ID with a line in
`authorized_keys` now, read at that moment. A new link of a Mac ends its old one. A line written by `pair` that has had no
link within 60 s is taken out, and until its first link the Mac is not listed; then `onNewVisitor`. (If the app is quit in
that minute, the line is listed after its next start as one never seen, and can be removed.) `forget` removes the
line of the link it came over and ends it. `remove` takes the line out first, then ends the link. An invitation is open for
10 minutes, one at a time, a new one replacing the last; its line goes at its use, end, cancel, `start()` and `stop()`; a
`pair` with one that is not open is `invitationEnded`. `invite` with Remote Login off is `remoteLoginOff`. Host keys:
`/usr/bin/ssh-keyscan -T 3 127.0.0.1`, kept for a minute; macOS runs its key maker on each connection, so this makes them
on a new Mac. While any link is open the app holds `ProcessInfo.beginActivity(.userInitiatedAllowingIdleSystemSleep)`:
no App Nap, and the Mac may still sleep. `start()` corrects the paths; it and everything here run after `AppDelegate`'s
test guard, and `RestartSignal` calls `stop()` too.

- [ ] **Step 1: Failing tests:** in the server: `aStreamStaysOpenAndCarriesLines`, `aNinthStreamIsRefused`,
  `streamsDoNotUseUpTheConnections`, `stoppingEndsTheStreams`, `anUntrustedPeerGetsNoStream`. In the handler:
  `aMacRequestWithABadFieldRunsNothing`, `logsNameTheRequestOnly`. In the controller: `aMacWithoutALineIsRefused`,
  `aLinkOfTheSameMacReplacesTheOld`, `aKeyThatNeverLinkedIsTakenOut`, `aNewMacIsToldOnceAtItsFirstLink`,
  `removeEndsTheLinkAtOnce`, `forgetTakesOutItsOwnLineOnly`, `anInvitationWorksOnce`, `anInvitationEndsAfterTenMinutes`,
  `anOldInvitationsLineIsGoneAtLaunch`, `aLineDeletedByHandIsGoneFromTheList`, `anOpenLinkHoldsAnActivity`.
- [ ] **Step 2: Run** the three suites: build errors.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them with `AppLinkClientTests` and `AppSettingsLinkTests`: pass.
- [ ] **Step 5: Commit** `feat(app): let another Mac link to this one`

---

### Task 5: workdeck remote

**Files:**
- Create: `CLIKit/Remote/RemoteCommand.swift`, `CLIKit/Remote/RemoteRunner.swift`
- Modify: `CLIKit/CLICommand.swift`, `CLIRunner.swift`, `CLIEnvironment.swift`, `AppLinkClient.swift`,
  `Workdeck/Features/ControlRoom/AppPresence.swift`, `Workdeck/App/AppDelegate.swift`
- Test: `WorkdeckTests/CLI/RemoteRunnerTests.swift`, `CLICommandTests.swift`, `WorkdeckTests/ControlRoom/AppPresenceTests.swift`

**Interfaces — Consumes:** Tasks 3 and 4's requests. **Produces:**
- `enum RemoteCommand: Equatable { case link(MacID, startsApp: Bool), pair(invitation: String?) ; static func read(arguments: [String], wish: String?) -> RemoteCommand? }`
- `AppLinkClient.openStream(_ call: AppLinkCall) -> Result<Int32, AppLinkError>`: a connected descriptor after the `{}`.
- `CLIEnvironment.openAppInBackground: @Sendable (URL) -> Bool`: `open -g <app> --args --background`;
  `LaunchKind.background`, read from the arguments before the launch event, which opens no window and does not come forward.
- `WORKDECK_CLI_HOME` also moves `paths` (the socket's folder), for Task 13; `docs/testing.md` says so.

**Settled:** `--mac <ID>` takes the wishes `link` and `link start` from `SSH_ORIGINAL_COMMAND`, exactly; `--invitation <16
hex>` takes `pair`; `remote pair` without either is an ordinary login's. Anything else prints a refusal and exits 1, and runs
nothing. The first line out is `\n`, the marker and the message, refusals too. `link` never starts the app: `notRunning`;
`link start` and `pair` do, or say `nobodyLoggedIn`. `link` then passes bytes both ways until either side ends, with
`poll`, a 64 KB buffer each way and no whole-line reading. `pair` prints the hello (`mac-hello`), reads one `ask` of at most
1 KB, sends `mac-pair`, prints the answer. Input that ends before the `ask`: exit 0, nothing asked of the app. The command is
left out of `--help`.

- [ ] **Step 1: Failing tests:** `onlyTheListedWishesRun` (`link; id`, `link  start`, `bash`, empty, `attach x`),
  `aLinkNeverStartsTheApp`, `linkStartAndPairDo`, `nobodyAtTheScreenIsSaid`, `theMarkerComesOnALineOfItsOwn`,
  `linesPassBothWays` (against an `AppLinkServer` in a temporary folder), `eitherEndEndsIt`, `pairWithoutAKeyAsksNothing`,
  `aBackgroundLaunchOpensNoWindow`, `theHelpDoesNotNameIt`.
- [ ] **Step 2: Run** the three suites: build errors.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them with `AppLinkClientTests` and `CLIResumeTests`: pass.
- [ ] **Step 5: Commit** `feat(cli): add workdeck remote for other Macs' links`

---

### Task 6: ssh with a configuration of our own

**Files:**
- Create: `Workdeck/Core/Macs/SSHConfiguration.swift`, `SSHRunner.swift`, `SSHResolver.swift`
- Test: `WorkdeckTests/Macs/SSHConfigurationTests.swift`, `SSHRunnerTests.swift`

**Interfaces — Consumes:** Task 1's types, `DescriptorChannel`. **Produces:**
- `struct SSHRoute: Equatable, Sendable { host: String; port: Int; user: String; way: Way }`,
  `enum Way { case direct, jumps([String]), command(String) }`.
- `enum SSHConfiguration { static func text(_ route: SSHRoute, id: MacID, folder: MacsFolder) -> String?; static func knownHosts(_ macs: [AddedMac]) -> String }`
- `protocol SSHRunning: Sendable { func start(_ arguments: [String], environment: [String: String]) throws -> any SSHProcess; func run(_ arguments: [String], limit: Duration) async -> SSHOutcome? }`;
  `protocol SSHProcess: AnyObject, Sendable { var channel: any LineChannel { get }; func ended() async -> SSHOutcome; func terminate() }`;
  `struct SSHOutcome: Sendable { status: Int32; output, errors: String }`; `SystemSSH`.
- `enum SSHFailure: Equatable { case refusedKey, otherKey, noAnswer, noCommand, other; static func read(_ outcome: SSHOutcome) -> SSHFailure }`
- `struct SSHResolver { init(ssh: any SSHRunning, configuration: URL?); func route(_ host: String) async -> SSHRoute? }`

**Settled:** the file, 0600, written anew at each connect, `ssh -F <file> <ID>`:

```
Host <ID>
  HostName, Port, User                    from the route
  IdentityFile "<folder>/id_ed25519"      IdentitiesOnly yes   IdentityAgent none   PreferredAuthentications publickey
  HostKeyAlias <ID>                       UserKnownHostsFile "<folder>/known_hosts"  GlobalKnownHostsFile /dev/null
  StrictHostKeyChecking yes               UpdateHostKeys no    BatchMode yes         ConnectTimeout 5
  ControlPath "<folder>/<first 8 of the ID>"  ControlPersist no
  ForwardAgent no  ForwardX11 no  ClearAllForwardings yes  PermitLocalCommand no  EscapeChar none  Compression yes
  LogLevel ERROR
  ProxyCommand                            for jumps a,b: /usr/bin/ssh -oBatchMode=yes -J a -l <b's user> -p <b's port> -W [%h]:%p <b>
```

The link is run with `-oControlMaster=yes -T <ID> link`. A value with a quote, a newline or a control character: no file; nor for a
jump that is not a plain `user@host:port` by Task 1's rules, as `ssh` hands that line to a shell. A
control path over 86 bytes (`ssh` adds 17) goes to the user's temporary folder. `ssh -G <host>` gives `hostname`, `port`,
`user`, `proxyjump`, `proxycommand`, within 5 s; a command of the user's own is passed on as `ssh` printed it. The
environment is `HOME`, `USER`, `LOGNAME`, the system `PATH`, and `SSH_AUTH_SOCK` where the user's own configuration is used.
`read` goes by `ssh`'s words, which it never translates: `Permission denied`, `Too many authentication failures`; `Host key
verification failed`, `No … host key is known`; `Connection refused`, `timed out`, `No route to host`, `Could not
resolve`, `Connection closed|reset`; status 126 and 127 are `noCommand`. The words are not logged.

- [ ] **Step 1: Failing tests:** `sshReadsTheFileAsMeant` (`/usr/bin/ssh -F <file> -G <ID>` lists each value, folder with a
  space), `aStrangeValueMakesNoFile` (in a jump too), `jumpsGoThroughAnSSHOfTheirOwn`, `theUsersOwnProxyCommandStays`,
  `aLongFolderMovesTheControlPath`, `routesComeFromTheUsersConfig` (a temporary config with `Include`, `ProxyJump a,b`),
  `failuresAreRead` (one line of `ssh`'s each), `aProcessGivesItsLinesAndItsEnd` (`/bin/cat` as the program),
  `itsErrorsAreHeldToATail` (64 KB).
- [ ] **Step 2: Run** the two suites: build errors.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them: pass.
- [ ] **Step 5: Commit** `feat(app): run ssh for other Macs with its own configuration`

---

### Task 7: Connecting and coming back

**Files:**
- Create: `Workdeck/Core/Macs/MacsController.swift`, `MacConnection.swift`, `NetworkChanges.swift`,
  `WorkdeckTests/Fakes/FakeSSH.swift`
- Modify: `Workdeck/App/AppDelegate.swift`
- Test: `WorkdeckTests/Macs/MacConnectionTests.swift`, `MacsControllerTests.swift`

**Interfaces — Consumes:** Tasks 1, 3, 6. **Produces:**
- `enum MacStatus: Equatable, Sendable { case connecting, connected(since: Date), offline(MacOffline, since: Date?) }`,
  `enum MacOffline: Equatable, Sendable { case noAnswer, otherMac, removedThere, notRunning, nobodyLoggedIn, updateThere, updateHere }`.
- `@MainActor final class MacConnection { init(mac: AddedMac, …); var onChange: ((MacStatus, MacHello?) -> Void)?; func start(); func tryNow(); func ask(_ request: LinkRequest) async -> LinkAnswer?; func stop() async }`
- `@MainActor @Observable final class MacsController { private(set) var macs: [SeenMac]; func start(); func stop(); func tryNow(_ id: MacID); func tryAll(); func rename(_ id: MacID, to: String); func check(_ mac: AddedMac) async -> MacHello?; func add(_ mac: AddedMac) throws; func remove(_ id: MacID) async -> Bool }`,
  `struct SeenMac: Identifiable, Equatable { id: MacID; name: String; version: String; status: MacStatus }`.
- `protocol NetworkChanges { var onChange: (() -> Void)? { get set }; func start() }`: `NSWorkspace.didWakeNotification` and
  `NWPathMonitor`.
- `MacsText.state(_ status: MacStatus, now: Date) -> String` in `AgentCore/Macs/MacsText.swift`.

**Settled:** one round tries the ways in order, each 5 s to answer and 20 s to a hello: the config host's route, then the last
address that worked, then the others. Another key at an address is passed over; the round's outcome is the first of
`removedThere`, what the app there refused, `otherMac`, `noAnswer` that came up. Rounds follow after 1, 2, 5, 10 and 30 s,
then every 60 s; a link that lasted a minute starts over at 1 s; a wake, a network change (after 1 s of quiet) and Try Now
go at once. `removedThere` waits for Try Now only: a refused key, no marker, or `notPaired`. `notRunning` is tried like the
rest, with `link start` for Try Now. Before each connect and after each end, `ssh -F <file> -O exit <ID>` (2 s) and the
control file removed; `terminate()` 2 s later if it still runs. `stop()` at quit only terminates: it must not wait. Each
hello updates the name, chip, version, addresses and host keys (none given: the known ones stay) and `lastContact`, saved
when changed and as the link ends. `remove` asks `forget`, waits 5 s at most, and is `true` when that Mac did it; the row and
the files go either way. `check` is one round without a row, for adding. Two of one name both get their chip: "Mac mini (M5
Pro)". A given name is trimmed, 63 characters at most; empty gives the Mac's own back. The state's texts: "connecting…",
"connected", "offline · 18:04" (another day: "offline · Dec 22"), "removed there", "Workdeck isn't running there", "no one is
logged in there", "Another Mac answers at its address. Nothing was sent.", "update Workdeck there", "update Workdeck here".

- [ ] **Step 1: Failing tests:** `theLastAddressThatWorkedIsFirst`, `anotherMacAtAnAddressIsPassedOver`,
  `onlyAnotherMacAnswersIsSaid`, `itTriesAfterOneTwoFiveTenThirtyThenEachMinute`, `wakingTriesAtOnce`,
  `aRefusedKeyWaitsForTryNow`, `aShellWithoutTheMarkerIsRemovedThere`, `tryNowStartsTheAppThere`,
  `aConnectionLeftBehindIsEndedFirst` (the order of `ssh`'s runs), `everyEndExitsTheMaster`, `helloUpdatesWhatIsKept`,
  `offlineKeepsTheTimeOfTheLastContact` (over a new controller too), `removeAsksForForgetAndGoesEitherWay`,
  `twoOfOneNameGetTheirChip`, `nothingConnectsWithoutAMac`, `statesReadAsWritten`.
- [ ] **Step 2: Run** the two suites: build errors.
- [ ] **Step 3: Implement.** `FakeSSH` gives scripted outcomes per address and a `MemoryChannel` whose other end is a
  `LinkSession`. In `AppDelegate`, start after the test guard; `stop()` in `applicationWillTerminate` and `RestartSignal`.
- [ ] **Step 4: Run** them with `LinkSessionTests`: pass.
- [ ] **Step 5: Commit** `feat(app): stay connected to other Macs`

---

### Task 8: Adding

**Files:**
- Create: `Workdeck/Core/Macs/MacAdder.swift`, `Workdeck/Core/Macs/SSHPassword.swift`, `Workdeck/Resources/ssh-askpass.sh`
- Test: `WorkdeckTests/Macs/MacAdderTests.swift`, `SSHPasswordTests.swift`

**Interfaces — Consumes:** `SSHRunning`, `SSHResolver`, `MacsController.check`/`add`, `MacInvitation`, `LinkMessage`.
**Produces:**
- `enum MacTarget: Equatable, Sendable { case found(name: String, address: SSHAddress), configHost(String), address(user: String?, SSHAddress) }`,
  descriptions giving the case only.
- `@MainActor protocol MacAdding: AnyObject { func look(_ target: MacTarget) async -> Result<MacLogin, MacAddError>; func signIn(_ target: MacTarget, user: String, password: String) async -> Result<MacLogin, MacAddError>; func redeem(_ invitation: MacInvitation) async -> Result<MacLogin, MacAddError>; func add(_ login: MacLogin) async -> Result<AddedMac, MacAddError> }`,
  `MacAdder` its one implementation.
- `@MainActor final class MacLogin { let hello: MacHello; let through: String?; func close() }`: signed in, nothing changed there.
- `enum MacAddError: Error, Equatable, Sendable { needsPassword, wrongPassword, noAnswer, notInstalled, tooOld, invitationEnded, otherKey, nobodyLoggedIn, localNetwork, thisMac, alreadyHere, keysRefused, failed; func message(_ mac: String) -> String }`

**Settled:** the login's command is this constant, tried under zsh, bash and tcsh (both paths, the marker's refusal
`not-installed`):

```
exec /bin/sh -c 'for w in /Applications/Workdeck.app/Contents/Helpers/workdeck "$HOME/.local/bin/workdeck"; do [ -x "$w" ] && exec "$w" remote pair; done; printf "\nWORKDECK-LINK %s\n" "{\"type\":\"refused\",\"reason\":\"not-installed\"}"'
```

`look` uses the user's own `ssh` configuration and keys with `BatchMode=yes`; `signIn` has `PubkeyAuthentication=no`,
`PreferredAuthentications=keyboard-interactive,password`, `NumberOfPasswordPrompts=1`. Both add `RemoteCommand=none`,
`RequestTTY=no`, `ControlPath=none`, `ForwardAgent=no`, `ClearAllForwardings=yes`, `PermitLocalCommand=no`,
`StrictHostKeyChecking=accept-new` and `UserKnownHostsFile="<temporary> ~/.ssh/known_hosts"`: what is new is noted in the
temporary file, what is known must match. A jump is always the `BatchMode=yes` `ssh` of Task 6, so it can ask for nothing.
The password goes through a named pipe (0600, in a 0700 temporary folder): `SSH_ASKPASS` is the bundled script, which answers
only a prompt ending in `assword:`, whatever spaces follow, with `exec /bin/cat` of the pipe; the app writes once, then
removes the pipe. `redeem` uses the invitation's key from a 0600 file in that folder, its host key pinned, its addresses in
order. `add`: this Mac's ID is `thisMac`; one in the list is `alreadyHere`, unless its status is `removedThere`; then `ask(.pair)`,
then `MacsController.check` with the new key, which must reach the hello, then `MacsController.add`. A failed check is
`keysRefused` (the line there goes by itself, Task 4). No marker and a word about an unknown command is `tooOld`. A refused
key in `redeem` is `invitationEnded`. `close()` and a cancelled task end the `ssh`.

The messages, with the Mac's name: `wrongPassword` "Mac mini did not accept this name and password."; `noAnswer` "Mac mini
doesn't answer. Is it awake, and on this network or VPN?"; `notInstalled` "Workdeck isn't on Mac mini. Install it there, then
add the Mac again."; `tooOld` "Workdeck on Mac mini is too old for this. Update it there first."; `invitationEnded` "This
invitation has ended. Make a new one on Mac mini."; `otherKey` "This is not the Mac you added: its key is different. Nothing
was sent."; `nobodyLoggedIn` `AppLinkError.nobodyLoggedIn`'s; `localNetwork` "macOS keeps Workdeck from this network. Allow
it in System Settings → Privacy & Security → Local Network."; `thisMac` "This is this Mac."; `alreadyHere` "Mac mini is
already here."; `keysRefused` "Mac mini does not take keys for this user."; `failed` "Mac mini could not be added. Try again."

- [ ] **Step 1: Failing tests:** `ownKeysOpenItWithoutAPassword`, `withoutThemAPasswordIsAsked`, `aWrongPasswordIsSaid`,
  `thePasswordIsInNoArgumentVariableOrFile`, `onlyTheMacsPasswordPromptIsAnswered` (the real script under `/bin/sh`:
  "Enter passphrase for key …", a yes/no question, a second prompt), `anInvitationNeedsNoPassword`, `anEndedInvitationIsSaid`,
  `aMacWithAnotherKnownKeyGetsNothing`, `itIsAddedOnceItsKeyWorked`, `aKeyThatDoesNotWorkAddsNothing`,
  `thisMacAndOneAlreadyHereAreRefused`, `aMacThatRemovedThisOneIsAddedAnew`, `closingEndsTheLogin`,
  `noFileIsLeftBehind`, `messagesReadAsWritten`.
- [ ] **Step 2: Run** the two suites: build errors.
- [ ] **Step 3: Implement.** The script is copied into the bundle as `install.sh` is, and is executable there.
- [ ] **Step 4: Run** them with `MacsControllerTests` and `MacInvitationTests`: pass.
- [ ] **Step 5: Commit** `feat(app): add another Mac by key, password or invitation`

---

### Task 9: Macs to pick from

**Files:**
- Create: `Workdeck/Core/Macs/MacFinder.swift`, `SSHConfigHosts.swift`
- Modify: `Config/Workdeck-Info.plist`
- Test: `WorkdeckTests/Macs/SSHConfigHostsTests.swift`, `MacFinderTests.swift`

**Interfaces — Consumes:** `SSHAddress`, `SSHResolver`. **Produces:**
- `struct MacCandidate: Codable, Equatable, Identifiable, Sendable { enum Kind: String, Codable { case network, config }; id, name, detail: String; kind: Kind }`
- `@MainActor @Observable final class MacFinder { private(set) var candidates: [MacCandidate]; private(set) var isRefused: Bool; func start(leavingOut: [AddedMac]); func stop(); func target(_ id: String) -> MacTarget? }`
- `protocol ServiceBrowsing { func start(_ onChange: @escaping @MainActor ([FoundService], _ refused: Bool) -> Void); func stop() }`,
  `struct FoundService { name: String; address: SSHAddress }`; `BonjourBrowser` on `DNSServiceBrowse` and `DNSServiceResolve`.
- `enum SSHConfigHosts { static func read(_ file: URL, home: URL) -> [String] }`

**Settled:** `kDNSServiceErr_PolicyDenied` is the refusal, so what `ssh` says then does not matter. Left out: this Mac by its
`.local` name, added ones by theirs, a config host already added. A network row's detail is its `.local` name without the
last dot; a config row's "through gate.example.com" for a jump, else its address. Config: `Host` names without `*`, `?` and
`!`, in the file's order, once each; `Include` with `~`, globs and paths relative to `~/.ssh`, 16 deep; 50 at most. Each is
resolved with `ssh -G`, 4 at a time, 2 s each; those whose user is `git` are left out *(my call)*: they are code hosts. The
two Info.plist keys: `NSBonjourServices` `_ssh._tcp`, `NSLocalNetworkUsageDescription` "Workdeck looks for your other Macs
while you add one, and connects to those you added."

- [ ] **Step 1: Failing tests:** `hostsComeWithoutPatterns`, `includesAreFollowed`, `aLoopOfIncludesEnds`, `codeHostsAreLeftOut`,
  `aJumpIsNamed`, `thisMacAndAddedOnesAreLeftOut`, `aServiceThatWentIsGone`, `aRefusalIsTold`, `nothingIsLookedForAfterStop`,
  `theInfoPlistNamesTheService`.
- [ ] **Step 2: Run** the two suites: build errors.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them: pass.
- [ ] **Step 5: Commit** `feat(app): find Macs on the network and in the SSH config`

---

### Task 10: In Control Room: the card, the Macs section, Remove

**Files:**
- Create: `Workdeck/Features/ControlRoom/Dialogs/AddMacModel.swift`, `Views/ControlRoomAddMacCard.swift`,
  `Views/ControlRoomRemoveMacCard.swift`, `Views/ControlRoomMacRows.swift`
- Modify: `ControlRoomDialogs.swift`, `Grid/ControlRoomGridController.swift`, `Views/ControlRoomSidebar.swift`,
  `Views/ControlRoomWindow.swift`, `Views/ControlRoomNewChatCard.swift`, `Views/ControlRoomText.swift`, `Workdeck/App/AppDelegate.swift`
- Test: `WorkdeckTests/ControlRoom/AddMacModelTests.swift`, `ControlRoomAddMacCardTests.swift`, `ControlRoomMacRowsTests.swift`

**Interfaces — Consumes:** `MacAdding`, `MacFinder`, `MacsController`, the shell every card shares. **Produces:**
- `ControlRoomDialogs.Kind`: `.addMac(AddMacModel)`, `.removeMac(RemoveMacModel)`;
  `ControlRoomGridController.openAddMac() -> Bool`, `openRemoveMac(_ id: MacID) -> Bool`.
- `@MainActor @Observable final class AddMacModel { let finder: MacFinder; var picked: String?; var line, user, password: String; private(set) var way: Way; private(set) var error: MacAddError?; private(set) var isAdding: Bool; var canAdd: Bool; func add() async -> Bool; func tryAgain(); func close() }`,
  `enum Way: Equatable { case nothing, looking, password(String), key(String, through: String?), invitation(String, minutes: Int) }`.

**Settled:** a pick, or typing that rests for 0.6 s, starts `look`; another one ends it. The user's field starts with this
Mac's user name, or the one typed before `@`. An invitation is known by `workdeck-invite-`; one cut short says "This
invitation is not complete. Copy it again." in the box. Its minutes are held to 1–10, as clocks differ. Return adds when
`canAdd`. An error is one line over the buttons and what was typed stays; the next change of a field clears it. `close()`
ends the login and the look, and forgets password and line. Its texts, beside Task 8's: "Add a Mac", "See its chats here and
work in them.", "ON THIS NETWORK", "FROM YOUR SSH CONFIG", "NOT IN THE LIST", "Paste an invitation, or type user@host", "An
invitation is made on that Mac, in Workdeck's Settings → Macs.", "Sign in to Mac mini", "User name on that Mac", "Password",
"Used once, not saved. First time on this Mac: sign in only on a network you trust.", "Your SSH key opens Mac mini", "Through
gate.example.com, as in your SSH config. No password needed." (without a jump: "No password needed."), "Invitation from Mac
mini", "No password needed. Good for 9 more minutes, once.", "Workdeck adds a key of its own there. It can only run
Workdeck.", Cancel, Add Mac. Beside an error: Try Again (`noAnswer`), Copy Command (`notInstalled`, the README's install
line), Open Settings (`localNetwork`). Both network groups are left out while empty.

Values (0B): width 640, top 60; rows `#26272D`, line `#34353B`, radius 10, padding 8 × 12, gap 11, picked
`ControlRoomPickerMetrics.selection` with line `#2F5F9A`; the symbol `macmini` 20 pt; names 13.5 pt bold, details 11.5 pt
`#98989D`; the sign-in box `#26272D`, radius 12, padding 13 × 15, its fields `#1F2025`; hints 12 pt; errors 12.5 pt
`#FFB340` (light: `ControlRoomTint.orange`). The list scrolls inside the card, the box and the buttons stay.

The section is the list's last: "MACS" with **+** (15 pt, "Add a Mac"), rows padding 5 × 7, a dot of 8 pt (`#30D158`; offline a
1.5 pt ring `#8E8E93`; connecting the ring in the working blue *(my call)*), the name 12.5 pt, the note 11 pt `#98989D`; offline names in
the note's gray. This Mac first, with how many live chats it has ("1 chat", "5 chats"); the others say `MacsText.state` until
plan 2 brings their counts. A long state wraps under the name. Without other Macs only "Add a Mac…". A click opens the menu:
Try Now (not while connected), Settings…, Remove…. The rail has no section *(my call)*. In the New chat card "Add a Mac…"
takes the place of "Coming soon"; it opens this card in place of that one. Remove (0H): width 560, "Remove Mac mini?", "Its
chats and limits leave this Mac, and this Mac's key is taken out there. Chats there keep running."; offline "Its chats and
limits leave this Mac. Chats there keep running." and in orange "Mac mini is offline, so this Mac's key stays there. Take it
out there too, in Workdeck's Settings → Macs."; Cancel, Remove in red. Online that did not confirm: the orange line shows
then, with Close alone.

- [ ] **Step 1: Failing tests:** in the model: `aPickLooksWithYourKeysFirst`, `anotherPickEndsTheFirst`, `aPastedInvitationIsKnown`,
  `aCutOneSaysSo`, `whatWasTypedStaysAfterAnError`, `closingForgetsThePassword`, `aClosedCardAddsNothing`,
  `addingTwiceIsOneAdd`. In the card: `returnAdds`, `escCloses`, `tabWalksRowsAndFields`, `anErrorIsReadAloud`,
  `aShortWindowKeepsTheButtons` (700 × 560). In the rows: `withoutMacsOnlyAddShows`, `statesAndDots`, `theMenuFitsTheState`,
  `offlineRemoveSaysTheKeyStays`, `addAMacFromTheNewChatCard`.
- [ ] **Step 2: Run** the three suites: build errors.
- [ ] **Step 3: Implement.** The password is a `SecureField`'s plain counterpart of `ControlRoomPlainLineField`; it never takes part
  in state restoration or undo after closing.
- [ ] **Step 4: Run** them with `ControlRoomDialogCardTests`, `ControlRoomNewChatCardTests`, `ControlRoomViewsTests`: pass.
- [ ] **Step 5: Commit** `feat(app): add and remove Macs in Control Room`

---

### Task 11: Settings → Macs and the notch

**Files:**
- Create: `Workdeck/Core/Macs/MacsSettingsSection.swift`, `Workdeck/App/SettingsReveal.swift`
- Modify: `Workdeck/App/SettingsView.swift`, `Features/ClaudeCode/Limits/LimitsAlertPolicy.swift`, `LimitsText+App.swift`,
  `Features/Notch/NotchFlash.swift`, `NotchHaptics.swift`, `LimitsNotchViews.swift`, `ControlRoomHistory.swift`,
  `Features/ClaudeCode/DiagnosticsReport.swift`, `Workdeck/App/AppDelegate.swift`
- Test: `WorkdeckTests/Macs/MacsSettingsTests.swift`, `WorkdeckTests/Notch/MacAlertTests.swift`

**Interfaces — Consumes:** `VisitorsController`, `MacsController`, `openAddMac`. **Produces:**
- `LimitsAlert.macConnected(name: String)`, its description without the name.
- `struct SettingsReveal: ViewModifier { let places: [Place] }`, `Place { row: String; isAsked: Bool; shown: () -> Void }`, in place of
  `SettingsHooksReveal`: one scroll reader for the hooks' row, asked as today, and for the Macs section, asked by
  `VisitorsController.asksForSettings`, which the alert's click sets.
- `MacsDiagnostics.lines(macs:visitors:remoteLogin:) -> [String]`: "Macs seen from here: 2 (1 connected, 1 no answer)",
  "Macs that see this one: 1 (1 connected); Remote Login: on".

**Settled:** the section is below Notch, `SettingsHeader("Macs", symbol: "macbook.and.macmini", color: .indigo)`. "Macs you see": name,
`MacsText.state` and "Workdeck <version>", Rename (in the row), Remove… (Control Room's card), Add a Mac… (opens Control Room with
the card *(my call)*). "Macs that see this one": the name, "connected now" or "last seen 18:04", Remove… with a system
confirmation as Settings' others: "MacBook Pro will no longer see this Mac's chats."; "Let another Mac see this one's chats and
work in them." with Invite Another Mac…; the open invitation as 0B′ draws it: "Invitation copied", its time left as 9:41,
the text in one line of SF Mono, "On the other Mac, open Control Room, click + beside Macs and paste it. It works once. Until
then whoever has this line can connect, so send it only to yourself.", Copy Again, Cancel Invitation. It is copied as it is
made, with `org.nspasteboard.ConcealedType` beside the string. While Remote Login is off: "Other Macs connect through Remote
Login. Turn it on first." with Open Sharing… (`x-apple.systempreferences:com.apple.Sharing-Settings.extension`), and no
Invite. While a Mac sees this one and Launch at login is off: "After a restart this Mac is offline for them until Workdeck is
opened. Turn on Launch at login." `refresh()` as Settings opens and every 10 s while it shows. The alert: `+` in teal
(`#64D2FF`), "MacBook Pro connected", "it sees this Mac's chats · Settings"; a click opens Settings at Macs. The demo drops
it as other alerts.

- [ ] **Step 1: Failing tests:** `aCopiedInvitationIsMarkedSecret` (a pasteboard of the test's own), `theTimeLeftCountsDown`,
  `withoutRemoteLoginThereIsNoInvite`, `launchAtLoginIsMentionedOnlyWhenItMatters`, `theAlertNamesTheMacAndOpensSettings`,
  `itsDescriptionHasNoName`, `diagnosticsCountAndNameNoMac`, `hooksAreStillRevealed`.
- [ ] **Step 2: Run** the two suites: build errors.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them with `NotchFlashTests`, `LimitsTextTests` and `WelcomeModelTests`: pass.
- [ ] **Step 5: Commit** `feat(app): show other Macs in Settings and tell of new ones`

---

### Task 12: In the terminal

**Files:**
- Create: `CLIKit/CLIMacs.swift`, `CLIKit/Screens/MacsScreen.swift`, `CLIKit/Interactive/MacsFlow.swift`,
  `Workdeck/Core/CommandLineTool/AppMacsLink.swift`, `AgentCore/AppLink/MacsReport.swift`
- Modify: `CLICommand.swift`, `CLIRunner.swift`, `CLIHelp.swift`, `Screens/CommandMenu.swift`, `Interactive/InteractiveState.swift`,
  `InteractiveModel.swift`, `EffectRunner.swift`, `InteractiveLoop.swift`, `AppLinkMessages.swift`, `AppLinkHandler.swift`
- Test: `WorkdeckTests/CLI/CLIMacsTests.swift`, `MacsScreenTests.swift`, `CommandLineTool/AppMacsLinkTests.swift`

**Interfaces — Consumes:** Tasks 4, 7, 8, 9. **Produces:**
- `AppLinkRequest`: `.macs`, `.macInvite = "mac-invite"`, `.macInviteCancel = "mac-invite-cancel"`, `.macLook = "mac-look"`,
  `.macAdd = "mac-add"`, `.macRemove = "mac-remove"`; `AppLinkResponse.macs: MacsReport?`.
- `struct MacsReport: Codable, Equatable, Sendable { visitors, macs: [Row]; invitation: Invitation?; isRemoteLoginOn: Bool?; candidates: [MacCandidate] }`,
  `Row { id, name, state: String; isConnected: Bool; since: Date? }`, `Invitation { text: String; until: Date }`.
- `protocol MacsControlling` (one function a request), `AppMacsLink`, `FakeMacsControl`.
- `CLICommand.macs(MacsAction)`: `.list`, `.invite`, `.add`, `.remove(name: String)`, `.usage`.

**Settled:** `mac-look` keeps the finder going for 10 s after the last ask, unless the card runs it. `mac-add` has `target`: an
invitation, `user@host` or a candidate's ID; without a password it tries the user's keys and answers `needsPassword`'s
error, whereupon the command asks for name (when none was typed) and password and asks again; 60 s to answer. Every one of
these answers with the report. No answer holds a password; the invitation only `mac-invite`'s and `macs`' while it is open.
Remove is by name, exact, else by a name's only match regardless of case; one in both lists is asked about twice.

Commands: `macs invite` prints the invitation, then, on a terminal only, "Works once, for 10 minutes. Paste it in Add a Mac on
the other Mac."; `macs` prints "See this one", "Seen from here", rows as 0S, "None." for an empty list, tab-separated when
piped; `macs add` asks "Invitation or user@host: (not shown)", "User name: ", "Password: (not shown)" from the terminal with
echo off, restored on every exit, then "Added Studio."; without a terminal it exits 2, "workdeck macs add needs a terminal.";
`macs remove NAME` prints what the card or Settings says and "Remove? [y/N] ", then "Removed.". Errors go to stderr, exit 1.

`/macs` ("Other Macs") is drawn as 0S: the two lists, "+ Invite another Mac…", "+ Add a Mac…", the open invitation wrapped to
the width with "Invitation · works once, for 9:41 more", "Paste it in Add a Mac on the other Mac.", "⏎ done · x cancel the
invitation"; Add a Mac with the same three groups, the line shown as `•` once it starts with `workdeck-invite-`, and the box
"Sign in to Studio" with "User name", "Password", "Used once, not saved.", "⏎ add · esc back". ⏎ on a Mac: a question box with
Try Now (seen from here, not connected), Remove…, Cancel. The report is read every 2 s while `/macs` shows, as sessions are.

- [ ] **Step 1: Failing tests:** `commandsParse`, `aPipedInviteIsTheInvitationAlone`, `addAsksForThePasswordOnlyWhenNeeded`,
  `theTerminalEchoesAgainAfterEveryExit`, `addWithoutATerminalIsRefused`, `removeAsksAndNIsNo`, `aNameInBothListsIsAskedTwice`,
  `theScreenIsAsDrawn` (0S's three, at 58 columns), `anInvitationIsNotShownWhileTyped`, `namesAreSanitized`; in the link:
  `eachRequestAnswersWithTheReport`, `thePasswordIsInNoAnswerOrLog`, `lookingStopsByItself`.
- [ ] **Step 2: Run** the three suites: build errors.
- [ ] **Step 3: Implement.** The password's effect holds it in a type whose descriptions leave it out, and the state drops it as the
  effect starts.
- [ ] **Step 4: Run** them with `CLICommandTests`, `InteractiveModelTests`, `CommandMenuTests`, `AppLinkHandlerTests`: pass.
- [ ] **Step 5: Commit** `feat(cli): connect Macs from the terminal`

---

### Task 13: make verify-macs

**Files:**
- Create: `WorkdeckTests/Macs/LiveMacsTests.swift`
- Modify: `Makefile`, `docs/testing.md`

**Interfaces — Consumes:** everything above, with `SystemSSH`, `AppLinkServer` and the built `workdeck`.

**Settled:** on only with `WORKDECK_VERIFY_MACS=1`, as `LiveScreenTests`. `/usr/sbin/sshd -D -f <conf>` as the user on
`127.0.0.1` and a free high port, everything in one temporary folder: its host key, `AuthorizedKeysFile`, `StrictModes no`,
`UsePAM no`, `SetEnv WORKDECK_CLI_HOME=<there>`; an `ssh` configuration file of its own in the user's place. The test app
plays both Macs with two folders and two IDs. It ends its `sshd` and `ssh` by their process IDs and removes the folder in
every outcome, and refuses to run when any path it was given is under `~/.ssh` or the real support folder.

- [ ] **Step 1: Write the checks:** `addedByKeyAndLinked`, `anInvitationTwiceAndTooLate` (an `expiry-time` in the past),
  `aWrongHostKeySendsNothing`, `aHostEntryWithAKeyOfItsOwn` (our line taken out: "removed there", though the entry's key would
  open a shell), `aCutLinkComesBack` (the `sshd` session killed), `removedThereEndsItWithinASecond`,
  `forwardingAndAShellAreRefused`, `aShellThatPrintsFirst` (`SetEnv ZDOTDIR` with a `.zshenv` that prints).
- [ ] **Step 2: Run** `make verify-macs`: all pass; `pgrep -f <the folder>` finds nothing after it.
- [ ] **Step 3: Fix** what it finds in the task that owns it, with a test there.
- [ ] **Step 4: Run** `-only-testing:WorkdeckTests/LiveMacsTests` without the switch: skipped.
- [ ] **Step 5: Commit** `test(app): check the link against a private sshd`

---

### Task 14: Words, reviews, the first look

**Files:** `docs/control-room.md`, `docs/cli.md`, `docs/install.md`, `docs/testing.md` (CR70 on), `README.md` (one line, when the
overview changes), `CHANGELOG.md`, `CLAUDE.md`, `TODO.md`

- [ ] **Step 1: Write them.** The docs say plainly what a key gives (spec §11), to ask the company about a work Mac, and that
  nothing connects before a Mac is added. `CHANGELOG.md`: that Macs can be linked, not yet what comes with plans 2 and 3.
- [ ] **Step 2: Look at it:** the card in its four ways and with an error, the Macs section, Remove, Settings → Macs, the alert,
  light and dark, in an offscreen window; compare with 0B, 0B′, 0P's section and 0H.
- [ ] **Step 3: Run the full suite** (`make test`), `make verify-macs`, `python3 -I scripts/release/test_release.py`: all pass.
- [ ] **Step 4: Security review** by a fresh agent on the most capable model: the nine new requests, `workdeck remote`,
  `authorized_keys`, the password's way, the invitation, `ssh`'s configuration; then the whole-branch review of this plan's
  range. One round of fixes. Commit `docs: other Macs in Control Room`.
- [ ] **Step 5: Ask the user** before an install. The manual checks (CR70 on), a second macOS user playing the other Mac through
  `name@localhost`: adding by password and by invitation; the notch there; removing from each side; quitting Workdeck there,
  Try Now; locking the screen for ten minutes with the other user in front (App Nap, a link that stays); an update of
  Workdeck. On a real second Mac, later: the local network prompt and its refusal with `ssh`, sleep, another network, a VPN,
  a Mac that never had Remote Login on.
