import Darwin
import Foundation
import Testing
@testable import Workdeck

/// Records what the loop asks of the terminal; `flushInput` drains the pipe the keys come from, as `tcflush` drops
/// what was typed, and says whether a Ctrl-C was among it. The test process's own terminal is never touched.
private final class PipeTerminal: TerminalDevice {
    let input: Int32
    var events: [String] = []
    var writes: [String] = []

    init(input: Int32) {
        self.input = input
    }

    func enterRawMode() throws { events.append("raw") }
    func restore() { events.append("restore") }

    func flushInput() -> Bool {
        events.append("flush")
        var pending = pollfd(fd: input, events: Int16(POLLIN), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 4096)
        var typedControlC = false
        while poll(&pending, 1, 0) > 0 {
            let count = read(input, &buffer, buffer.count)
            guard count > 0 else { break }
            if buffer[..<count].contains(0x03) { typedControlC = true }
        }
        return typedControlC
    }

    func write(_ text: String) {
        events.append("write")
        writes.append(text)
    }

    var size: (columns: Int, rows: Int) { (80, 24) }

    func cursorColumn(timeout milliseconds: Int32) -> Int? { nil }
}

@MainActor
private final class CountingLauncher: ClaudeLaunching {
    var launched: [[String]] = []
    /// What happens while `claude` runs, such as keys typed for it.
    var whileRunning: () -> Void = {}

    func run(_ arguments: [String]) -> Int32? {
        launched.append(arguments)
        whileRunning()
        return 0
    }
}

/// The loop on a pipe instead of standard input, with one chat in a temporary home.
@MainActor
final class InteractiveLoopTests {
    private let environment = CLIEnvironment.test()
    private let readEnd: Int32
    private let writeEnd: Int32
    private let terminal: PipeTerminal
    private let launcher = CountingLauncher()
    private var project: URL { environment.home.appending(path: "project") }

    init() throws {
        var descriptors: [Int32] = [0, 0]
        try #require(pipe(&descriptors) == 0)
        readEnd = descriptors[0]
        writeEnd = descriptors[1]
        terminal = PipeTerminal(input: readEnd)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let transcript = ClaudeInstance.main(home: environment.home).projectsDirectory.appending(path: "-project/c1.jsonl")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        let user = String(data: try JSONSerialization.data(withJSONObject: ["type": "user", "cwd": project.path]), encoding: .utf8)!
        try (user + "\n" + #"{"type":"ai-title","aiTitle":"Fix login"}"# + "\n").write(to: transcript, atomically: true, encoding: .utf8)
    }

    deinit {
        close(writeEnd)
        close(readEnd)
    }

    private func makeLoop() -> InteractiveLoop {
        InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd)
    }

    private func send(_ text: String) {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBufferPointer { Darwin.write(writeEnd, $0.baseAddress, $0.count) }
    }

    /// Lets the main queue run the loop's sources until `condition` holds, ten seconds at most: it returns as soon as it
    /// holds, and other suites' tests may keep the main actor busy meanwhile.
    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Lets the loop run for `duration` with nothing to wait for.
    private func idle(_ duration: Duration) async {
        let end = ContinuousClock.now + duration
        while ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Starts the loop and waits for the first chat scan.
    private func start(_ loop: InteractiveLoop) async -> Task<Int32, Never> {
        let running = Task { await loop.run() }
        await waitUntil { loop.state.data.chatsScanned }
        return running
    }

    /// Home draws before the chats are read: limits and sessions at once, the chats once the scan is done.
    @Test func homeShowsBeforeTheChatScan() async throws {
        let loop = makeLoop()
        let running = await start(loop)
        #expect(terminal.writes.first == ANSI.hideCursor)
        let first = try #require(terminal.writes.dropFirst().first)
        #expect(first.contains("Workdeck · mac-mini"))
        #expect(first.contains("Reading chats…"))
        await waitUntil { terminal.writes.last?.contains("Fix login") == true }
        #expect(terminal.writes.last?.contains("Fix login") == true)
        #expect(InteractiveModel.selectedKey(loop.state) == "chat:main/c1")
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// Ctrl-C quits from Home: the frame is erased, the cursor shown, the terminal restored, exit code 0.
    @Test func controlCQuitsAndRestoresTheTerminal() async {
        let loop = makeLoop()
        let running = await start(loop)
        send("\u{03}")
        #expect(await running.value == 0)
        #expect(terminal.events.first == "raw")
        #expect(terminal.events.last == "restore")
        #expect(terminal.writes.last == ANSI.showCursor)
    }

    /// ⏎ with keys typed right after it in the same read, and keys typed while `claude` runs: one launch, and none of
    /// those keys reaches the view afterwards.
    @Test func typeaheadAfterEnterGoesToClaudeOnly() async {
        let loop = makeLoop()
        let running = await start(loop)
        launcher.whileRunning = { self.send("xyz") }
        // ⏎ asks (no tmux), 1 runs here.
        send("\r1abc")
        await waitUntil { !launcher.launched.isEmpty && !loop.state.isLaunching }
        await idle(.milliseconds(200))
        #expect(launcher.launched.count == 1)
        #expect(loop.state.filter.isEmpty)
        #expect(loop.state.stack == [.home])
        #expect(terminal.events.contains("flush"))
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// ⏎ with keys typed right after it, and keys typed (a second ⏎ among them) while the view waits for the app,
    /// which then refuses: the refusal shows, nothing launches again, and none of those keys reaches the view.
    @Test func typeaheadIsDroppedWhenTheAppRefuses() async throws {
        let tmux = try FakeTmux()
        var environment = environment
        environment.tmux = tmux.binary
        environment.tmuxCall = tmux.call
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: tmux))
        link.ensured = .failure(.appDidNotStart)
        link.whileWaiting = { self.send("\rxyz") }
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        send("\rabc")
        await waitUntil { loop.state.message != nil }
        await idle(.milliseconds(200))
        #expect(loop.state.message == StyledLine("Workdeck didn't start on this Mac. Start it there, then try again.", .error))
        // The view lists tmux sessions in the background as well: only the app link matters here.
        #expect(link.timeline.events.filter { $0 != "tmux list-panes" } == ["ensure-app"])
        #expect(launcher.launched.isEmpty)
        #expect(loop.state.filter.isEmpty)
        #expect(loop.state.stack == [.home])
        #expect(terminal.events.contains("flush"))
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// `/lid` opens at once, reads the app in the background, and ⏎ turns the switch on with the notice drawn first.
    @Test func lidOpensReadsAndSwitches() async throws {
        let tmux = try FakeTmux()
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: tmux))
        var isOn = false
        var frameWhileTurningOn: String?
        link.respond = { request in
            if request == .lidOn {
                frameWhileTurningOn = self.terminal.writes.last
                isOn = true
            }
            return .success(AppLinkResponse(lid: LidReport(
                isActive: isOn, isWanted: isOn, needsApproval: false, unavailable: nil, onBattery: false,
                batteryPercent: nil, threshold: 20, thermal: "nominal", notice: nil)))
        }
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        send("/lid\r")
        await waitUntil { loop.state.data.lid != nil }
        #expect(loop.state.screen == .lid)
        #expect(terminal.writes.last?.contains("○ Off") == true)
        send("\r")
        await waitUntil { loop.state.data.lid?.isOn == true }
        #expect(frameWhileTurningOn?.contains("Turning Closed-Lid Mode on…") == true)
        #expect(terminal.writes.last?.contains("● On") == true)
        #expect(!link.timeline.events.contains("ensure-app"))
        #expect(link.timeline.events.filter { $0.hasPrefix("lid") } == ["lid-status", "lid-on"])
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// A chat is ended while tmux hangs: Ctrl-C does not wait for it.
    @Test(.hangGuard) func controlCQuitsWhileAChatIsEnded() async throws {
        var environment = environment
        let tmux = try FakeTmux()
        (tmux.sessions, tmux.panePIDs) = (["c1"], ["c1": 500])
        (environment.tmux, environment.tmuxCall, environment.parentPID) = (tmux.binary, tmux.call, { $0 == 500 ? 1 : nil })
        writeSessionEvent(hookEvent(.sessionStart, at: -60, session: "c1") { $0.pid = 500 }, to: environment.sessionsDirectory)
        (environment.liveness as! FakeLiveness).startTimes[500] = fixedNow.addingTimeInterval(-3600)
        let (isEnding, answer) = (LockedValue(false), DispatchSemaphore(value: 0))
        tmux.onCall = { arguments in
            guard arguments.contains("kill-session") else { return }
            isEnding.value = true
            answer.wait()
        }
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd)
        let running = await start(loop)
        await waitUntil { loop.state.data.end(ofChat: "c1") != nil }
        send("/chats\r")
        await waitUntil { loop.state.screen == .chats }
        send("\u{1B}[C")
        await waitUntil { loop.state.screen != .chats }
        // The last action, then End Chat above Cancel.
        send(String(repeating: "\u{1B}[B", count: 8) + "\r")
        await waitUntil { if case .confirmEnd = loop.state.screen { true } else { false } }
        send("\u{1B}[A\r")
        await waitUntil { isEnding.value }
        send("\u{03}")
        await waitUntil { terminal.events.last == "restore" }
        #expect(terminal.events.last == "restore", "tmux has not answered yet")
        answer.signal()
        #expect(await running.value == 0)
    }

    /// `/update` checks the feed with its notice drawn, then asks; `1` leaves the view with the terminal given back and
    /// nothing installed yet: `CLIRunner` installs once the view is gone (settings spec §5.6).
    @Test func confirmingAnUpdateLeavesTheViewForTheInstall() async throws {
        var environment = environment
        environment.appBundle = URL(filePath: "/Applications/Workdeck.app")
        environment.appVersion = "1.8.0"
        environment.appBuild = 141
        let script = FakeUpdateScript(.newest(version: "1.9.0", build: 142))
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd,
                                   updates: script)
        let running = await start(loop)
        send("/update\r")
        await waitUntil { loop.state.screen == .confirmUpdate(from: "1.8.0", to: "1.9.0") }
        #expect(terminal.writes.contains { $0.contains("Checking for updates…") })
        #expect(terminal.writes.last?.contains("Update Workdeck 1.8.0 → 1.9.0?") == true)
        #expect(!loop.installsUpdate)
        send("1")
        #expect(await running.value == 0)
        #expect(loop.installsUpdate)
        #expect(script.installed.isEmpty)
        #expect(launcher.launched.isEmpty)
        #expect(terminal.events.last == "restore")
    }

    /// A Ctrl-C read with the `1` that confirms quits the view without leaving it to install, as before a chat.
    @Test func aControlCReadWithTheConfirmationInstallsNothing() async throws {
        var environment = environment
        environment.appBundle = URL(filePath: "/Applications/Workdeck.app")
        environment.appVersion = "1.8.0"
        environment.appBuild = 141
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd,
                                   updates: FakeUpdateScript(.newest(version: "1.9.0", build: 142)))
        let running = await start(loop)
        send("/update\r")
        await waitUntil { loop.state.screen == .confirmUpdate(from: "1.8.0", to: "1.9.0") }
        send("1\u{03}")
        #expect(await running.value == 0)
        #expect(!loop.installsUpdate)
    }

    /// `/settings` opens at once and reads the app in the background; ⏎ flips Launch at login, and keys typed while
    /// the app answers are dropped, so ⏎ ⏎ ⏎ is one change, not a switch flipped back.
    @Test func settingsOpenReadsAndSwitches() async throws {
        let tmux = try FakeTmux()
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: tmux))
        var launchAtLogin = false
        var frameWhileChanging: String?
        link.respond = { request in
            if request == .set {
                frameWhileChanging = self.terminal.writes.last
                launchAtLogin = true
                self.send("\r\r")
            }
            return .success(AppLinkResponse(settings: InteractiveFixtures.settingsReport(launchAtLogin: launchAtLogin)))
        }
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        send("/settings\r")
        await waitUntil { loop.state.data.settings != nil }
        #expect(loop.state.screen == .settings)
        #expect(terminal.writes.last?.contains("○ off") == true)
        send("\r")
        await waitUntil { loop.state.data.settings?.report?.launchAtLogin == true }
        await idle(.milliseconds(300))
        #expect(frameWhileChanging?.contains("Changing Launch at login…") == true)
        #expect(loop.state.message == nil)
        #expect(loop.state.screen == .settings)
        #expect(link.timeline.events.filter { $0 != "tmux list-panes" } == ["ensure-app", "settings", "ensure-app", "set"])
        #expect(link.calls.last == AppLinkCall(request: .set, setting: .launchAtLogin, value: .bool(true)))
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// `/update` typed while `/settings` waits for the app: the settings' answer arrives during the update check and is
    /// dropped, so the check's end asks again, and `/settings` never stays on `Asking Workdeck…`; also when the
    /// update's question opened on top of it.
    @Test(arguments: [false, true])
    func settingsAreAskedAgainAfterAnEffect(newer: Bool) async throws {
        var environment = environment
        environment.appBundle = URL(filePath: "/Applications/Workdeck.app")
        environment.appVersion = "1.8.0"
        environment.appBuild = 141
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: try FakeTmux()))
        let report = InteractiveFixtures.settingsReport()
        link.answer = .success(AppLinkResponse(settings: report))
        let script = FakeUpdateScript(.newest(version: newer ? "1.9.0" : "1.8.0", build: newer ? 142 : 141))
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd,
                                   appLink: link, updates: script)
        let running = await start(loop)
        // One read: the settings' request is on its way when the check starts.
        send("/settings\r/update\r")
        await waitUntil { loop.state.data.settings != nil }
        #expect(loop.state.data.settings == .report(report))
        #expect(link.timeline.events.filter { $0 == "settings" }.count == 2)
        if newer {
            #expect(loop.state.screen == .confirmUpdate(from: "1.8.0", to: "1.9.0"))
            send("\u{1B}")
            await waitUntil { loop.state.screen == .settings }
        }
        #expect(loop.state.screen == .settings)
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// The Default Account picker may be the first to need the app: while it is started, the view says so over the
    /// request's notice, and the line goes with the answer (settings spec §5.7).
    @Test func theDefaultAccountSaysWhenItStartsTheApp() async throws {
        _ = try ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home).add("work")
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: try FakeTmux()))
        link.startsApp = true
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        send("/chats\r")
        await waitUntil { loop.state.screen == .chats }
        // Up to the project's header, its actions, Default account…, then `work` (None, main, work).
        send("\u{1B}[A\u{1B}[C\r3")
        let call = AppLinkCall(request: .defaultAccount, project: "-project", account: "work")
        await waitUntil { link.calls == [call] }
        // The effect reads the chats again after the answer.
        await idle(.milliseconds(300))
        #expect(link.calls == [call])
        #expect(terminal.writes.contains { $0.contains(TmuxRunner.startingApp) })
        #expect(loop.state.message == nil)
        #expect(loop.state.screen == .chats)
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// Sign In from `/settings` runs `claude` (here: no tmux at this Mac), then the view is on `/settings` again and
    /// asks the app, which has the email by then.
    @Test func aSignInComesBackToSettingsAndAsksAgain() async throws {
        let tmux = try FakeTmux()
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: tmux))
        var email: String?
        link.respond = { _ in
            .success(AppLinkResponse(settings: InteractiveFixtures.settingsReport(accounts: [
                AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
                AccountReport(name: "dev", email: email, summary: nil, note: nil),
            ])))
        }
        launcher.whileRunning = { email = "dev@example.com" }
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        send("/settings\r")
        await waitUntil { loop.state.data.settings != nil }
        // Down to dev, its actions, Sign In.
        send(String(repeating: "\u{1B}[B", count: 7) + "\r\r")
        await waitUntil { loop.state.data.settings?.report?.accounts.last?.email == "dev@example.com" }
        #expect(launcher.launched.count == 1)
        #expect(loop.state.stack == [.home, .settings])
        #expect(InteractiveModel.selectedKey(loop.state) == SettingsRow.account("dev").key)
        #expect(link.timeline.events.filter { $0 == "settings" }.count == 2)
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// A link whose `account-add` adds `team`, not signed in until `claude` runs; `main` and `dev` signed in.
    private func addingLink() throws -> FakeAppLinking {
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: try FakeTmux()))
        var accounts = [
            AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
            AccountReport(name: "dev", email: "dev@example.com", summary: nil, note: nil),
        ]
        link.respond = { request in
            if request == .accountAdd { accounts.append(AccountReport(name: "team", email: nil, summary: nil, note: nil)) }
            return .success(AppLinkResponse(settings: InteractiveFixtures.settingsReport(accounts: accounts)))
        }
        launcher.whileRunning = { accounts[2].email = "team@example.com" }
        return link
    }

    /// `/settings` with the name box open: down to `+ Add account…`, ⏎.
    private func openNameBox(_ loop: InteractiveLoop) async {
        send("/settings\r")
        await waitUntil { loop.state.data.settings != nil }
        send(String(repeating: "\u{1B}[B", count: 8) + "\r")
        await waitUntil { loop.state.screen == .addAccount }
    }

    /// Add, then the sign-in as an effect of its own: `claude` runs for the new account here (no tmux at this Mac),
    /// and `/settings` asks the app again, on the new account.
    @Test func addingSignsInToTheNewAccount() async throws {
        let link = try addingLink()
        // What was drawn before `claude` took the terminal: the sign-in's notice among it.
        var drawnBefore: [String] = []
        let signIn = launcher.whileRunning
        launcher.whileRunning = {
            drawnBefore = self.terminal.writes
            signIn()
        }
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        await openNameBox(loop)
        send("team\r")
        await waitUntil { loop.state.data.settings?.report?.accounts.last?.email == "team@example.com" }
        #expect(drawnBefore.contains { $0.contains("Signing in to team…") })
        let team = ClaudeInstance.extra(named: "team", home: environment.home)
        let claude = try #require(ShellCommand.claude(team, in: environment.home))
        #expect(launcher.launched == [ShellCommand.loginShellArguments(running: claude)])
        #expect(loop.state.stack == [.home, .settings])
        #expect(InteractiveModel.selectedKey(loop.state) == SettingsRow.account("team").key)
        #expect(link.timeline.events == ["ensure-app", "settings", "ensure-app", "account-add", "ensure-app", "settings"])
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// A Ctrl-C the view has read while the app adds the account (⏎ and Ctrl-C arrive in one read, so the Ctrl-C waits
    /// among the view's keys during the request, as it does while the real link waits off the main actor): the
    /// account is added, then the view quits; no `claude` runs.
    @Test func aControlCTypedWhileAddingQuitsBeforeSigningIn() async throws {
        let link = try addingLink()
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        await openNameBox(loop)
        send("team\r\u{03}")
        #expect(await running.value == 0)
        #expect(link.calls.last == AppLinkCall(request: .accountAdd, name: "team"))
        #expect(launcher.launched.isEmpty)
    }

    /// Keys typed while a lid request waits are dropped: ⏎ ⏎ ⏎ ends with one request, not a flipped mode.
    @Test func keysTypedWhileTheSwitchChangesAreDropped() async throws {
        let tmux = try FakeTmux()
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: tmux))
        var isOn = false
        link.respond = { request in
            if request == .lidOn {
                isOn = true
                self.send("\r\r")
            }
            return .success(AppLinkResponse(lid: LidReport(
                isActive: isOn, isWanted: isOn, needsApproval: false, unavailable: nil, onBattery: false,
                batteryPercent: nil, threshold: 20, thermal: "nominal", notice: nil)))
        }
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        send("/lid\r")
        await waitUntil { loop.state.data.lid != nil }
        send("\r")
        await waitUntil { loop.state.data.lid?.isOn == true }
        await idle(.milliseconds(300))
        #expect(loop.state.screen == .lid)
        #expect(link.timeline.events.filter { $0.hasPrefix("lid") } == ["lid-status", "lid-on"])
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// A status read that started before the switch changed and ends after it is dropped.
    @Test func aStaleLidReadIsDropped() async throws {
        let tmux = try FakeTmux()
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: tmux))
        link.answer = .success(AppLinkResponse(lid: report(isOn: true)))
        var reads = 0
        var gate: CheckedContinuation<Void, Never>?
        let loop = InteractiveLoop(
            environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link,
            lidPeriod: .milliseconds(50),
            lidRead: {
                reads += 1
                let number = reads
                if number == 2 { await withCheckedContinuation { gate = $0 } }
                // The first two reads, the gated one included, saw the switch off; later ones see it on.
                return .report(self.report(isOn: number > 2))
            })
        let running = await start(loop)
        send("/lid\r")
        await waitUntil { loop.state.data.lid != nil }
        // The next read starts on a tick and waits at the gate.
        await waitUntil { gate != nil }
        send("\r")
        await waitUntil { loop.state.data.lid?.isOn == true }
        gate?.resume()
        await idle(.milliseconds(100))
        // The released read was made before the change: whatever it carried, the view still shows the applied state.
        #expect(loop.state.data.lid == .report(report(isOn: true)))
        send("\u{03}")
        #expect(await running.value == 0)
    }

    private func report(isOn: Bool) -> LidReport {
        LidReport(isActive: isOn, isWanted: isOn, needsApproval: false, unavailable: nil, onBattery: false,
                  batteryPercent: nil, threshold: 20, thermal: "nominal", notice: nil)
    }

    /// An app that does not answer never freezes the view: keys work while the status request waits.
    @Test func anUnansweringAppDoesNotFreezeTheView() async throws {
        let tmux = try FakeTmux()
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: tmux))
        link.answer = .failure(.notRunning)
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        send("/lid\r")
        await waitUntil { loop.state.data.lid != nil }
        #expect(loop.state.data.lid == .unreachable(AppLinkError.notRunning.message))
        send("\u{1B}")
        await waitUntil { loop.state.stack == [.home] }
        #expect(loop.state.stack == [.home])
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// The sessions in Workdeck's tmux are listed when the view starts and again once an effect is over, even when a
    /// listing was in flight while the effect changed them.
    @Test func tmuxSessionsAreListedAtStartAndAfterAnEffect() async throws {
        let tmux = try FakeTmux()
        tmux.sessions = ["other"]
        var environment = environment
        environment.tmux = tmux.binary
        environment.tmuxCall = tmux.call
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: tmux))
        link.ensured = .failure(.appDidNotStart)
        link.whileWaiting = { tmux.sessions = ["other", "made"] }
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        await waitUntil { loop.state.data.tmuxSessions.map(\.name) == ["other"] }
        #expect(loop.state.data.tmuxSessions.map(\.name) == ["other"])
        send("\r")
        await waitUntil { loop.state.data.tmuxSessions.map(\.name) == ["other", "made"] }
        #expect(loop.state.data.tmuxSessions.map(\.name) == ["other", "made"])
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// Before it waits for the app, the view says it is starting the chat; keys typed during the wait are dropped
    /// before the tmux client starts, so they never reach the new chat.
    @Test func aTmuxLaunchSaysItIsStartingAndDropsTheWaitsKeys() async throws {
        let tmux = try FakeTmux()
        tmux.sessions = []
        var environment = environment
        environment.tmux = tmux.binary
        environment.tmuxCall = tmux.call
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: tmux))
        var frameWhileWaiting: String?
        link.whileWaiting = {
            frameWhileWaiting = self.terminal.writes.last
            self.send("xyz\r")
        }
        var pendingAtLaunch: Bool?
        launcher.whileRunning = { pendingAtLaunch = self.hasPendingInput() }
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        send("\r")
        await waitUntil { !launcher.launched.isEmpty && !loop.state.isLaunching }
        await idle(.milliseconds(200))
        #expect(frameWhileWaiting?.contains("Starting the chat in Workdeck's tmux…") == true)
        #expect(pendingAtLaunch == false)
        #expect(launcher.launched == [WorkdeckTmux.clientArguments(tmux.binary, WorkdeckTmux.attach(name: "c1"))])
        #expect(loop.state.message == nil)
        #expect(loop.state.filter.isEmpty)
        #expect(loop.state.stack == [.home])
        #expect(terminal.events.last != "restore")
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// A Ctrl-C typed while the view waits for the chat's session quits it as Ctrl-C does anywhere: nothing is
    /// attached, and the chat keeps running in tmux.
    @Test func aControlCTypedDuringATmuxLaunchQuits() async throws {
        let tmux = try FakeTmux()
        tmux.sessions = []
        var environment = environment
        environment.tmux = tmux.binary
        environment.tmuxCall = tmux.call
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: tmux))
        link.whileWaiting = { self.send("x\u{03}") }
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        send("\r")
        #expect(await running.value == 0)
        #expect(launcher.launched.isEmpty)
        #expect(tmux.commands.contains("new-session"))
        #expect(terminal.events.last == "restore")
    }

    /// The same while the app answers a lid request, and for a Ctrl-C read with the ⏎ that starts a chat.
    @Test func aControlCTypedDuringALidRequestQuits() async throws {
        let tmux = try FakeTmux()
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: tmux))
        link.respond = { request in
            if request == .lidOn { self.send("\u{03}") }
            return .success(AppLinkResponse(lid: LidReport(
                isActive: request == .lidOn, isWanted: request == .lidOn, needsApproval: false, unavailable: nil,
                onBattery: false, batteryPercent: nil, threshold: 20, thermal: "nominal", notice: nil)))
        }
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        send("/lid\r")
        await waitUntil { loop.state.data.lid != nil }
        send("\r")
        #expect(await running.value == 0)
        #expect(terminal.events.last == "restore")
    }

    @Test func aControlCReadWithEnterQuitsBeforeTheChatStarts() async throws {
        let tmux = try FakeTmux()
        tmux.sessions = []
        var environment = environment
        environment.tmux = tmux.binary
        environment.tmuxCall = tmux.call
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: tmux))
        let loop = InteractiveLoop(environment: environment, terminal: terminal, launcher: launcher, input: readEnd, appLink: link)
        let running = await start(loop)
        send("\r\u{03}")
        #expect(await running.value == 0)
        #expect(launcher.launched.isEmpty)
        #expect(!link.timeline.events.contains("ensure-app"))
    }

    /// Whether keys wait in the pipe, unread.
    private func hasPendingInput() -> Bool {
        var pending = pollfd(fd: readEnd, events: Int16(POLLIN), revents: 0)
        return poll(&pending, 1, 0) > 0
    }

    /// A lone Escape waits for the rest of a sequence, then counts as Escape: here it clears the filter.
    @Test func loneEscapeIsFlushedAfterTheWait() async {
        let loop = makeLoop()
        let running = await start(loop)
        send("x")
        await waitUntil { loop.state.filter == "x" }
        #expect(loop.state.filter == "x")
        let sent = ContinuousClock.now
        send("\u{1B}")
        await waitUntil { loop.state.filter.isEmpty }
        #expect(loop.state.filter.isEmpty)
        #expect(ContinuousClock.now - sent >= .milliseconds(90))
        send("\u{03}")
        #expect(await running.value == 0)
    }

    /// An Escape read with ⏎ belonged to the keys for `claude`: it does not pop the screen afterwards, here the
    /// Chats screen a refused launch stays on.
    @Test func escapeReadWithEnterIsDropped() async throws {
        let loop = makeLoop()
        let running = await start(loop)
        send("/chats\r")
        await waitUntil { loop.state.screen == .chats }
        try #require(loop.state.screen == .chats)
        try FileManager.default.removeItem(at: project)
        send("\r1\u{1B}")
        await waitUntil { loop.state.message != nil }
        await idle(.milliseconds(250))
        #expect(loop.state.message == StyledLine("This chat's project folder no longer exists.", .error))
        #expect(loop.state.stack == [.home, .chats])
        #expect(launcher.launched.isEmpty)
        send("\u{03}")
        #expect(await running.value == 0)
    }
}
