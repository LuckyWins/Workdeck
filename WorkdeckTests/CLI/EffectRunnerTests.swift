import Darwin
import Foundation
import Testing
@testable import Workdeck

/// Records what the view asks of the terminal, in order; the test process's own terminal is never touched.
private final class FakeTerminal: TerminalDevice {
    var events: [String] = []
    var refusesRawMode = false
    var rows = 24
    /// Whether a Ctrl-C was typed and not read yet: the next flush drops it and says so.
    var typedControlC = false
    /// What the terminal answers when asked where the cursor is; only in raw mode, as the real one.
    var column: Int?
    private var isRaw = false

    func enterRawMode() throws {
        events.append("raw")
        if refusesRawMode { throw TerminalDeviceError.rawModeRefused }
        isRaw = true
    }

    func cursorColumn(timeout milliseconds: Int32) -> Int? {
        events.append("cursor")
        return isRaw ? column : nil
    }

    func restore() { events.append("restore") }
    func flushInput() -> Bool {
        events.append("flush")
        defer { typedControlC = false }
        return typedControlC
    }
    func write(_ text: String) { events.append("write " + text) }
    var size: (columns: Int, rows: Int) { (80, rows) }
}

/// Records the arguments instead of starting anything; `whileRunning` looks at the disk as `claude` would see it.
@MainActor
private final class FakeLauncher: ClaudeLaunching {
    let terminal: FakeTerminal
    var launched: [[String]] = []
    var whileRunning: () -> Void = {}
    var status: Int32? = 0

    init(terminal: FakeTerminal) {
        self.terminal = terminal
    }

    func run(_ arguments: [String]) -> Int32? {
        launched.append(arguments)
        terminal.events.append("launch")
        whileRunning()
        return status
    }
}

@MainActor
struct EffectRunnerTests {
    let environment = CLIEnvironment.test()
    private let terminal = FakeTerminal()
    private let launcher: FakeLauncher
    let tmux: FakeTmux
    let link: FakeAppLinking
    var home: URL { environment.home }
    var project: URL { home.appending(path: "project") }
    var main: ClaudeInstance { .main(home: home) }
    var work: ClaudeInstance { .extra(named: "work", home: home) }
    var links: Set<String> { ChatLinkStore(defaults: environment.appDefaults).links }

    /// The erase of the two-line frame `drawnRenderer()` drew, the modes `claude` may leave on turned off, and the
    /// line `claude` leaves the view on.
    let erase = "write \u{1B}[1A\r\u{1B}[J"
    let resets = "write \u{1B}[=0;1u\u{1B}[>4;0m\u{1B}[?2004l\u{1B}[?1004l\u{1B}[?1000;1002;1003;1006l"
    let freshLine = "write " + String(repeating: " ", count: 80) + "\r\u{1B}[2K"

    init() throws {
        launcher = FakeLauncher(terminal: terminal)
        tmux = try FakeTmux()
        link = FakeAppLinking(timeline: TmuxTimeline(tmux: tmux))
        _ = try ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home).add("work")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try writeTranscript("c1", in: main)
    }

    private func transcript(_ id: String, in instance: ClaudeInstance) -> URL {
        instance.projectsDirectory.appending(path: "-project/\(id).jsonl")
    }

    private func writeTranscript(_ id: String, in instance: ClaudeInstance, title: String = "Fix login") throws {
        let url = transcript(id, in: instance)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let user = String(data: try JSONSerialization.data(withJSONObject: ["type": "user", "cwd": project.path]), encoding: .utf8)!
        try (user + "\n" + #"{"type":"ai-title","aiTitle":"\#(title)"}"# + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// With `withTmux`, the environment has the fake tmux (in memory); without it, tmux is not installed. `isSSH` as
    /// with `SSH_CONNECTION` set.
    private func makeRunner(withTmux: Bool = false, isSSH: Bool = false, parents: [Int32: Int32] = [:]) -> EffectRunner {
        var environment = environment
        environment.parentPID = { parents[$0] }
        environment.tmux = withTmux ? tmux.binary : nil
        environment.tmuxCall = tmux.call
        environment.isSSH = isSSH
        return EffectRunner(environment: environment, terminal: terminal, launcher: launcher,
                            linkStore: ChatLinkStore(defaults: environment.appDefaults), appLink: link)
    }

    /// The view as the loop starts it, with the launch the model marked when it asked for one.
    private func loadedState() async -> InteractiveState {
        var state = InteractiveModel.initialState(await InteractiveDataSource().load(environment))
        state.isLaunching = true
        return state
    }

    private func drawnRenderer() -> FrameRenderer {
        var renderer = FrameRenderer()
        _ = renderer.draw([StyledLine("a"), StyledLine("b")], width: 80, mode: .none)
        return renderer
    }

    @discardableResult
    private func perform(_ effect: InteractiveEffect, _ state: inout InteractiveState,
                         withTmux: Bool = false, isSSH: Bool = false, parents: [Int32: Int32] = [:]) async -> EffectRunner.Outcome {
        var renderer = drawnRenderer()
        return await makeRunner(withTmux: withTmux, isSSH: isSSH, parents: parents).perform(effect, state: &state, renderer: &renderer)
    }

    /// The arguments that run `claude` here, or in Workdeck's tmux with true color.
    private func arguments(_ instance: ClaudeInstance, resuming id: String? = "c1", inTmux: Bool = false) throws -> [String] {
        ShellCommand.loginShellArguments(running: try #require(ShellCommand.claude(instance, in: project, resuming: id,
                                                                                    trueColorInTmux: inTmux)))
    }

    private func lidReport(isOn: Bool) -> LidReport {
        LidReport(isActive: isOn, isWanted: isOn, needsApproval: false, unavailable: nil, onBattery: false, batteryPercent: nil,
                  threshold: 20, thermal: "nominal", notice: nil)
    }

    /// The switch's effects only ask the app: no chat scan, the other data stays, `ensure-app` is never called.
    @Test func settingTheLidAsksTheAppAndKeepsTheData() async throws {
        var state = await loadedState()
        state.isLaunching = false
        let chats = state.data.chats
        link.answer = .success(AppLinkResponse(lid: lidReport(isOn: true)))
        await perform(.setLid(true), &state)
        #expect(state.data.lid == .report(lidReport(isOn: true)))
        #expect(state.data.chats == chats)
        #expect(state.message == nil)
        #expect(link.timeline.events == ["lid-on"])
        await perform(.loadLid, &state)
        #expect(link.timeline.events == ["lid-on", "lid-status"])
    }

    /// A safeguard refusal comes back as an Off report: its notice is the message line, else that nothing changed.
    @Test func aRefusedSwitchSaysWhy() async throws {
        var state = await loadedState()
        var refused = lidReport(isOn: false)
        refused.notice = "Battery is below 20%."
        link.answer = .success(AppLinkResponse(lid: refused))
        await perform(.setLid(true), &state)
        #expect(state.message == StyledLine("Battery is below 20%.", .error))
        #expect(state.data.lid == .report(refused))

        link.answer = .success(AppLinkResponse(lid: lidReport(isOn: true)))
        await perform(.setLid(false), &state)
        #expect(state.message == StyledLine("Closed-Lid Mode is still on.", .error))
    }

    /// A Ctrl-C typed while the app answered quits the view.
    @Test func aControlCTypedDuringALidRequestQuits() async throws {
        var state = await loadedState()
        link.answer = .success(AppLinkResponse(lid: lidReport(isOn: true)))
        terminal.typedControlC = true
        #expect(await perform(.setLid(true), &state) == EffectRunner.Outcome(dropsTypeAhead: true, quits: true))
        #expect(await perform(.setLid(true), &state) == EffectRunner.Outcome(dropsTypeAhead: true, quits: false))
    }

    @Test func aFailedSwitchShowsTheMessageAndTheState() async throws {
        var state = await loadedState()
        link.respond = { request in
            request == .lidOff ? .failure(.failed("Closed-Lid Mode is changing right now. Try again in a moment."))
                : .success(AppLinkResponse(lid: self.lidReport(isOn: true)))
        }
        await perform(.setLid(false), &state)
        #expect(state.message == StyledLine("Closed-Lid Mode is changing right now. Try again in a moment.", .error))
        #expect(state.data.lid == .report(lidReport(isOn: true)))
        #expect(link.timeline.events == ["lid-off", "lid-status"])
    }

    /// An app older than the command does not know its JSON requests: `/lid` says so instead of `Unknown request.`.
    @Test func anOlderAppIsSaidOnLid() async throws {
        var state = await loadedState()
        link.answer = .failure(.failed(AppLink.unknownRequest))
        await perform(.loadLid, &state)
        #expect(state.data.lid == .unreachable(AppLinkError.olderApp))
        await perform(.setLid(true), &state)
        #expect(state.message == StyledLine(AppLinkError.olderApp, .error))
        #expect(state.data.lid == .unreachable(AppLinkError.olderApp))
    }

    /// `/settings` only asks the app (started first when needed): no chat scan, the other data stays.
    @Test func loadingTheSettingsAsksTheAppAndKeepsTheData() async throws {
        var state = await loadedState()
        state.isLaunching = false
        let chats = state.data.chats
        let report = InteractiveFixtures.settingsReport()
        link.answer = .success(AppLinkResponse(settings: report))
        #expect(await perform(.loadSettings, &state) == EffectRunner.Outcome())
        #expect(state.data.settings == .report(report))
        #expect(state.data.chats == chats)
        #expect(link.timeline.events == ["ensure-app", "settings"])
    }

    /// A change shows the app's answer; keys typed meanwhile go, as for the lid.
    @Test func changingASettingShowsTheAnswer() async throws {
        var state = await loadedState()
        state.isLaunching = false
        var changed = InteractiveFixtures.settingsReport()
        changed.launchAtLogin = false
        link.answer = .success(AppLinkResponse(settings: changed))
        // The loop drew the notice before the effect; the answer replaces it.
        state.message = EffectRunner.notice(before: .setSetting(.launchAtLogin, .bool(false)))
        #expect(await perform(.setSetting(.launchAtLogin, .bool(false)), &state) == EffectRunner.Outcome(dropsTypeAhead: true))
        #expect(state.data.settings == .report(changed))
        #expect(state.settingsNote == nil)
        #expect(state.message == nil)
        #expect(link.calls.last == AppLinkCall(request: .set, setting: .launchAtLogin, value: .bool(false)))
        terminal.typedControlC = true
        #expect(await perform(.setSetting(.launchAtLogin, .bool(true)), &state)
            == EffectRunner.Outcome(dropsTypeAhead: true, quits: true))
    }

    /// The app's refusal is a note under the row it was about, with the settings read again.
    @Test func aSettingRefusalIsANoteUnderItsRow() async throws {
        var state = await loadedState()
        let report = InteractiveFixtures.settingsReport()
        link.respond = { request in
            request == .set ? .failure(.failed("Needs tmux: brew install tmux")) : .success(AppLinkResponse(settings: report))
        }
        await perform(.setSetting(.tmuxChats, .bool(true)), &state)
        #expect(state.settingsNote == SettingsNote(row: .tmuxChats, text: "Needs tmux: brew install tmux"))
        #expect(state.data.settings == .report(report))
    }

    /// The diff opens on top of `/settings`; an answer with settings (nothing to write) or an error leaves it.
    @Test func aReviewOpensTheDiffOrChangesTheRow() async throws {
        var state = await loadedState()
        state.isLaunching = false
        let review = ReviewFixtures.review()
        link.answer = .success(AppLinkResponse(review: review))
        state.message = EffectRunner.notice(before: .review(.statusLine, .connect))
        #expect(await perform(.review(.statusLine, .connect), &state) == EffectRunner.Outcome(dropsTypeAhead: true))
        #expect(state.screen == .review(review))
        #expect(state.message == nil)

        var changed = InteractiveFixtures.settingsReport()
        changed.statusLine.connected = false
        link.answer = .success(AppLinkResponse(settings: changed))
        var plain = await loadedState()
        await perform(.review(.statusLine, .disconnect), &plain)
        #expect(plain.data.settings == .report(changed))
        #expect(plain.screen != .review(review))

        link.answer = .failure(.failed("settings.json is not valid JSON."))
        await perform(.review(.claudeHooks, .connect), &plain)
        #expect(plain.settingsNote == SettingsNote(row: .claudeHooks, text: "settings.json is not valid JSON."))
    }

    /// Confirming leaves the diff with the new settings, or swaps it for the new diff when a file changed.
    @Test func applyingClosesTheDiffOrReplacesIt() async throws {
        var state = await loadedState()
        state.isLaunching = false
        let shown = ReviewFixtures.review()
        InteractiveModel.push(.review(shown), &state)
        let depth = state.stack.count
        var changed = InteractiveFixtures.settingsReport()
        changed.statusLine.connected = true
        link.answer = .success(AppLinkResponse(settings: changed))
        await perform(.applyReview(shown), &state)
        #expect(state.stack.count == depth - 1)
        #expect(state.data.settings == .report(changed))

        InteractiveModel.push(.review(shown), &state)
        let fresh = ReviewFixtures.review(changed: true)
        link.answer = .success(AppLinkResponse(review: fresh))
        await perform(.applyReview(shown), &state)
        #expect(state.screen == .review(fresh))
        #expect(state.stack.count == depth)

        link.answer = .failure(.failed("Could not write."))
        await perform(.applyReview(fresh), &state)
        #expect(state.stack.count == depth - 1)
        #expect(state.settingsNote == SettingsNote(row: .statusLine, text: "Could not write."))
        #expect(EffectRunner.notice(before: .applyReview(shown)) == StyledLine("Connecting…", .dim))
        #expect(EffectRunner.notice(before: .applyReview(ReviewFixtures.review(action: .disconnect)))
            == StyledLine("Disconnecting…", .dim))
    }

    /// Another effect's reload keeps the settings the app answered.
    @Test func theSettingsSurviveAReload() async throws {
        var state = await loadedState()
        let report = InteractiveFixtures.settingsReport()
        state.data.settings = .report(report)
        let chat = try #require(state.data.chats.first)
        await perform(.unlink(chat, "work"), &state)
        #expect(state.data.settings == .report(report))
    }

    @Test func continuingWithTheOwnerRunsClaudeHereAndReloads() async throws {
        var state = await loadedState()
        let chat = try #require(state.data.chats.first)
        state.data.chats = []
        await perform(.continueChat(chat, "main", here: true), &state)
        #expect(launcher.launched == [try arguments(main)])
        #expect(terminal.events == [erase, "restore", "launch", "raw", resets, "cursor", freshLine, "flush", "write \u{1B}[?25l"])
        #expect(state.isLaunching == false)
        #expect(state.message == nil)
        #expect(state.data.chats.map(\.id) == ["c1"])
        #expect(links.isEmpty)
    }

    /// Keys typed while `claude` ran that it did not read go nowhere: the flush comes after it returns, in raw mode.
    @Test func inputIsFlushedAfterClaudeReturns() async throws {
        var state = await loadedState()
        await perform(.continueChat(try #require(state.data.chats.first), "main", here: true), &state)
        let launch = try #require(terminal.events.firstIndex(of: "launch"))
        let raw = try #require(terminal.events.firstIndex(of: "raw"))
        let flush = try #require(terminal.events.firstIndex(of: "flush"))
        #expect(launch < raw && raw < flush)
        #expect(terminal.events.filter { $0 == "flush" }.count == 1)
    }

    @Test func continuingWithAnotherAccountLinksFirst() async throws {
        var state = await loadedState()
        let chat = try #require(state.data.chats.first)
        var linkedWhileRunning = false
        launcher.whileRunning = {
            linkedWhileRunning = ChatLinker.fileIdentity(transcript("c1", in: work)) == ChatLinker.fileIdentity(transcript("c1", in: main))
        }
        await perform(.continueChat(chat, "work", here: true), &state)
        #expect(linkedWhileRunning)
        #expect(links == ["work/c1"])
        let launched = try #require(launcher.launched.first)
        #expect(launcher.launched == [try arguments(work)])
        // The command inside the login shell's lines is quoted once more.
        #expect(launched[2].contains("CLAUDE_CONFIG_DIR='\\''" + work.directory.path + "'\\''"))
        #expect(state.data.chats.first?.linkedInto == ["work"])
        #expect(state.isLaunching == false)
    }

    @Test func linkConflictShowsTheWindowsMessage() async throws {
        var state = await loadedState()
        let chat = try #require(state.data.chats.first { $0.owner == "main" })
        try writeTranscript("c1", in: work, title: "Its own")
        await perform(.continueChat(chat, "work", here: true), &state)
        #expect(state.message == StyledLine("work already has its own chat with this ID.", .error))
        #expect(launcher.launched.isEmpty)
        #expect(terminal.events.isEmpty)
        #expect(state.isLaunching == false)
        #expect(links.isEmpty)
    }

    @Test func otherLinkFailuresShowTheWindowsMessage() async throws {
        var state = await loadedState()
        let chat = try #require(state.data.chats.first)
        // A file where work's projects folder belongs: the link cannot be made.
        try FileManager.default.createDirectory(at: work.directory, withIntermediateDirectories: true)
        try Data().write(to: work.projectsDirectory)
        await perform(.continueChat(chat, "work", here: true), &state)
        #expect(state.message == StyledLine("Could not link the chat into work.", .error))
        #expect(launcher.launched.isEmpty)
        #expect(state.isLaunching == false)
        #expect(links.isEmpty)
    }

    @Test func missingFolderShowsMessageAndLaunchesNothing() async throws {
        var state = await loadedState()
        let chat = try #require(state.data.chats.first)
        #expect(chat.projectExists)
        try FileManager.default.removeItem(at: project)
        await perform(.continueChat(chat, "work", here: true), &state)
        #expect(state.message == StyledLine("This chat's project folder no longer exists.", .error))
        #expect(launcher.launched.isEmpty)
        #expect(terminal.events.isEmpty)
        #expect(state.isLaunching == false)
        #expect(links.isEmpty)
        // The view goes on: the next key works as before.
        #expect(InteractiveModel.handle(.down, &state, now: fixedNow).isEmpty)
        #expect(state.message == nil)
    }

    @Test func missingTranscriptShowsMessageAndLaunchesNothing() async throws {
        var state = await loadedState()
        let chat = try #require(state.data.chats.first)
        try FileManager.default.removeItem(at: transcript("c1", in: main))
        await perform(.continueChat(chat, "work", here: true), &state)
        #expect(state.message == StyledLine("This chat no longer exists.", .error))
        #expect(launcher.launched.isEmpty)
        #expect(state.isLaunching == false)
        #expect(links.isEmpty)
    }

    @Test func unsafeSessionIDIsRefused() async throws {
        var state = await loadedState()
        var chat = try #require(state.data.chats.first)
        chat.id = "c1; rm -rf ~"
        await perform(.continueChat(chat, "work", here: true), &state)
        #expect(state.message == StyledLine("This chat can't be continued from here.", .error))
        #expect(launcher.launched.isEmpty)
        #expect(state.isLaunching == false)
        #expect(links.isEmpty)
    }

    @Test func linkAndUnlinkChangeTheLinksWithoutLaunching() async throws {
        var state = await loadedState()
        state.isLaunching = false
        let chat = try #require(state.data.chats.first)
        await perform(.link(chat, "work"), &state)
        #expect(links == ["work/c1"])
        #expect(ChatLinker.fileIdentity(transcript("c1", in: work)) == ChatLinker.fileIdentity(transcript("c1", in: main)))
        let linked = try #require(state.data.chats.first)
        #expect(linked.linkedInto == ["work"])

        await perform(.unlink(linked, "work"), &state)
        #expect(links.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: transcript("c1", in: work).path))
        #expect(FileManager.default.fileExists(atPath: transcript("c1", in: main).path))
        #expect(state.data.chats.first?.linkedInto == [])
        #expect(launcher.launched.isEmpty)
        #expect(terminal.events.isEmpty)
        #expect(state.message == nil)
    }

    @Test func linkConflictWithoutLaunchingShowsTheMessage() async throws {
        var state = await loadedState()
        state.isLaunching = false
        let chat = try #require(state.data.chats.first { $0.owner == "main" })
        try writeTranscript("c1", in: work, title: "Its own")
        await perform(.link(chat, "work"), &state)
        #expect(state.message == StyledLine("work already has its own chat with this ID.", .error))
        #expect(links.isEmpty)
    }

    @Test func newChatRunsClaudeInTheFolderWithTheAccount() async throws {
        var state = await loadedState()
        await perform(.newChat(project, "work", here: true), &state)
        #expect(launcher.launched == [try arguments(work, resuming: nil)])
        #expect(terminal.events == [erase, "restore", "launch", "raw", resets, "cursor", freshLine, "flush", "write \u{1B}[?25l"])
        #expect(state.isLaunching == false)
    }

    /// `claude` left the cursor mid-line: a real new line, so the frame does not continue `claude`'s last line.
    @Test func aCursorLeftMidLineGetsANewLine() async throws {
        var state = await loadedState()
        terminal.column = 12
        await perform(.newChat(project, "work", here: true), &state)
        #expect(terminal.events.contains("write \r\n\u{1B}[2K"))
        #expect(!terminal.events.contains(freshLine))
    }

    @Test func freshLineBreaksOnlyWhenTheCursorIsNotAtALineStart() {
        #expect(EffectRunner.freshLine(columns: 80, cursorColumn: 1) == "\r\u{1B}[2K")
        #expect(EffectRunner.freshLine(columns: 80, cursorColumn: 2) == "\r\n\u{1B}[2K")
        #expect(EffectRunner.freshLine(columns: 80, cursorColumn: 80) == "\r\n\u{1B}[2K")
        #expect(EffectRunner.freshLine(columns: 3, cursorColumn: nil) == "   \r\u{1B}[2K")
    }

    @Test func newChatInAVanishedFolderLaunchesNothing() async throws {
        var state = await loadedState()
        try FileManager.default.removeItem(at: project)
        await perform(.newChat(project, "main", here: true), &state)
        #expect(state.message == StyledLine("This project's folder no longer exists.", .error))
        #expect(launcher.launched.isEmpty)
        #expect(terminal.events.isEmpty)
        #expect(state.isLaunching == false)
    }

    @Test func anAccountRemovedMeanwhileIsNamed() async throws {
        var state = await loadedState()
        await perform(.continueChat(try #require(state.data.chats.first), "gone", here: true), &state)
        #expect(state.message == StyledLine("No account named \"gone\".", .error))
        #expect(launcher.launched.isEmpty)
        #expect(state.isLaunching == false)
    }

    @Test func claudeMissingFromThePathIsSaid() async throws {
        var state = await loadedState()
        launcher.status = 127
        await perform(.continueChat(try #require(state.data.chats.first), "main", here: true), &state)
        #expect(state.message == StyledLine("claude wasn't found in your login shell's PATH.", .error))
        #expect(state.isLaunching == false)

        // Any other status says nothing (the next key clears a message, as here).
        state.message = nil
        launcher.status = 1
        await perform(.newChat(project, "main", here: true), &state)
        #expect(state.message == nil)
    }

    /// The launcher's own failure is not `claude`'s 127: the shell never ran.
    @Test func aShellThatCouldNotStartIsSaid() async throws {
        var state = await loadedState()
        launcher.status = nil
        await perform(.continueChat(try #require(state.data.chats.first), "main", here: true), &state)
        #expect(state.message == StyledLine("Could not start your login shell.", .error))
        #expect(state.isLaunching == false)
        #expect(terminal.events.contains("raw"))
    }

    /// Spec §5.5: when `claude` exits, Home comes back with the filter cleared and the newest chat, the one just
    /// used, selected; nothing of the screens left is kept.
    @Test func claudeExitingBringsHomeBack() async throws {
        // c1 is older than c0 until `claude` continues it.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)],
                                              ofItemAtPath: transcript("c1", in: main).path)
        try writeTranscript("c0", in: main, title: "Older")
        var state = await loadedState()
        #expect(state.data.chats.map(\.id) == ["c0", "c1"])
        state.isLaunching = false
        _ = InteractiveModel.runCommand("chats", &state)
        for character in "Fix" { _ = InteractiveModel.handle(.character(character), &state, now: Date()) }
        let chat = try #require(state.data.chats.first { $0.id == "c1" })
        state.isLaunching = true
        launcher.whileRunning = {
            // `claude` writes to the chat it continues, so it is the newest afterwards.
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)],
                                                   ofItemAtPath: transcript("c1", in: main).path)
        }
        await perform(.continueChat(chat, "main", here: true), &state)
        #expect(state.stack == [.home])
        #expect(state.filter.isEmpty)
        #expect(state.saved.isEmpty)
        #expect(InteractiveModel.selectedKey(state) == "chat:main/c1")

        // From `/new`, the same.
        _ = InteractiveModel.runCommand("new", &state)
        #expect(state.stack == [.home, .newChat])
        await perform(.newChat(project, "work", here: true), &state)
        #expect(state.stack == [.home])
        #expect(state.filter.isEmpty)
        #expect(InteractiveModel.selectedKey(state) == "chat:main/c1")
    }

    /// A refusal is a message on the screen the launch was asked from.
    @Test func aRefusedLaunchKeepsItsScreen() async throws {
        var state = await loadedState()
        state.isLaunching = false
        _ = InteractiveModel.runCommand("chats", &state)
        let chat = try #require(state.data.chats.first)
        try FileManager.default.removeItem(at: project)
        await perform(.continueChat(chat, "main", here: true), &state)
        #expect(state.stack == [.home, .chats])
        #expect(state.message == StyledLine("This chat's project folder no longer exists.", .error))

        _ = InteractiveModel.runCommand("new", &state)
        await perform(.newChat(project, "main", here: true), &state)
        #expect(state.stack == [.home, .newChat])
        #expect(launcher.launched.isEmpty)
    }

    /// A window resized while `claude` ran: the reload already sees the new height, so scrolling screens stop at
    /// their last row for it. A link reloads the same way and stays on its screen.
    @Test func theNewHeightCountsBeforeTheReload() async throws {
        var state = await loadedState()
        state.isLaunching = false
        state.viewHeight = 8
        _ = InteractiveModel.runCommand("help", &state)
        let short = InteractiveModel.itemKeys(state).count
        state.selection = short - 1
        terminal.rows = 40
        await perform(.link(try #require(state.data.chats.first), "work"), &state)
        #expect(state.screen == .help)
        #expect(state.viewHeight == 40)
        let tall = InteractiveModel.itemKeys(state).count
        #expect(tall < short)
        #expect(state.selection == tall - 1)
    }

    // MARK: Workdeck's tmux

    /// The keys typed during the wait dropped, then the terminal handed over and taken back as for `claude` here,
    /// with the detach line written in between.
    var tmuxEvents: [String] {
        ["flush", erase, "restore", "write " + TmuxRunner.detachLine + "\r\n", "launch", "raw", resets, "cursor", freshLine,
         "flush", "write \u{1B}[?25l"]
    }

    /// What the view says before it may wait for the app or tmux; nothing before anything else.
    @Test func noticesNameTheWait() throws {
        let chat = InteractiveFixtures.chats[0]
        let starting = StyledLine("Starting the chat in Workdeck's tmux…", .dim)
        #expect(EffectRunner.notice(before: .continueChat(chat, "main", here: false)) == starting)
        #expect(EffectRunner.notice(before: .newChat(project, "main", here: false)) == starting)
        #expect(EffectRunner.notice(before: .attach("c1")) == StyledLine("Attaching…", .dim))
        #expect(EffectRunner.notice(before: .continueChat(chat, "main", here: true)) == nil)
        #expect(EffectRunner.notice(before: .newChat(project, "main", here: true)) == nil)
        #expect(EffectRunner.notice(before: .link(chat, "work")) == nil)
        #expect(EffectRunner.notice(before: .quit) == nil)
        // A setting can wait up to 10 s, plus an app start: the row's own label says what changes.
        #expect(EffectRunner.notice(before: .setSetting(.launchAtLogin, .bool(true)))
            == StyledLine("Changing Launch at login…", .dim))
        #expect(EffectRunner.notice(before: .setSetting(.batteryFloor, .int(30)))
            == StyledLine("Changing Closed-Lid Mode: turn off below…", .dim))
        #expect(EffectRunner.notice(before: .setSetting(.fetchUsage, .bool(true)))
            == StyledLine("Changing Fetch usage from Anthropic (unofficial)…", .dim))
        #expect(EffectRunner.notice(before: .setSetting(.tmuxChats, .bool(false)))
            == StyledLine("Changing Run Terminal chats in tmux…", .dim))
        #expect(EffectRunner.notice(before: .loadSettings) == nil)
        // The accounts' requests and a sign-in's start name the account.
        #expect(EffectRunner.notice(before: .addAccount("team")) == StyledLine("Adding team…", .dim))
        #expect(EffectRunner.notice(before: .removeAccount("dev")) == StyledLine("Removing dev…", .dim))
        #expect(EffectRunner.notice(before: .signIn("dev")) == StyledLine("Signing in to dev…", .dim))
        // The feed can take seconds; leaving the view to install needs no notice.
        #expect(EffectRunner.notice(before: .checkUpdate) == StyledLine("Checking for updates…", .dim))
        #expect(EffectRunner.notice(before: .installUpdate) == nil)
    }

    // MARK: Updates

    /// A runner for `workdeck` in `/Applications/Workdeck.app` at 1.8.0 (build 141), or outside an app, whose script
    /// answers `answer`.
    private func updateRunner(_ script: FakeUpdateScript, inApplications: Bool = true) -> EffectRunner {
        var environment = environment
        environment.appBundle = inApplications ? URL(filePath: "/Applications/Workdeck.app") : nil
        environment.appVersion = "1.8.0"
        environment.appBuild = 141
        return EffectRunner(environment: environment, terminal: terminal, launcher: launcher,
                            linkStore: ChatLinkStore(defaults: environment.appDefaults), appLink: link, updates: script)
    }

    /// `/update`'s check: the question for a newer version, the line otherwise, a refusal outside `/Applications`
    /// without checking; keys typed while it waited go, and a Ctrl-C among them quits. Nothing is installed.
    @Test func checkingForAnUpdateAsksOrSaysWhy() async throws {
        var renderer = drawnRenderer()
        let newer = FakeUpdateScript(.newest(version: "1.9.0", build: 142))
        var state = await loadedState()
        state.isLaunching = false
        state.message = EffectRunner.notice(before: .checkUpdate)
        #expect(await updateRunner(newer).perform(.checkUpdate, state: &state, renderer: &renderer)
            == EffectRunner.Outcome(dropsTypeAhead: true))
        #expect(state.screen == .confirmUpdate(from: "1.8.0", to: "1.9.0"))
        #expect(state.message == nil)
        #expect(newer.checkedScripts == [URL(filePath: "/Applications/Workdeck.app/Contents/Resources/install.sh")])
        #expect(newer.installed.isEmpty)

        var current = await loadedState()
        current.isLaunching = false
        terminal.typedControlC = true
        #expect(await updateRunner(FakeUpdateScript(.newest(version: "1.8.0", build: 141)))
            .perform(.checkUpdate, state: &current, renderer: &renderer) == EffectRunner.Outcome(dropsTypeAhead: true, quits: true))
        #expect(current.stack == [.home])
        #expect(current.message == StyledLine("Workdeck 1.8.0 is up to date."))

        let elsewhere = FakeUpdateScript(.newest(version: "1.9.0", build: 142))
        await updateRunner(elsewhere, inApplications: false).perform(.checkUpdate, state: &current, renderer: &renderer)
        #expect(current.message == StyledLine(AppLinkError.appNotFound.message, .error))
        #expect(elsewhere.checkedScripts.isEmpty)
        #expect(!terminal.events.contains("launch"))
    }

    /// Confirming leaves the view: nothing runs here, `CLIRunner` installs once the terminal is the shell's again.
    @Test func installingAnUpdateLeavesTheView() async throws {
        var renderer = drawnRenderer()
        let script = FakeUpdateScript(.newest(version: "1.9.0", build: 142))
        var state = await loadedState()
        #expect(await updateRunner(script).perform(.installUpdate, state: &state, renderer: &renderer)
            == EffectRunner.Outcome(installsUpdate: true))
        #expect(script.installed.isEmpty)
        #expect(script.checkedScripts.isEmpty)
        #expect(launcher.launched.isEmpty)
    }

    private func attachArguments(_ name: String) -> [String] {
        WorkdeckTmux.clientArguments(tmux.binary, WorkdeckTmux.attach(name: name))
    }

    /// What is installed in the fake file system: a runner whose `isExecutable` answers from it.
    private final class Installed {
        var paths: Set<String>
        init(_ paths: Set<String>) { self.paths = paths }
    }

    private func makeRunner(installed: Installed) -> EffectRunner {
        var environment = environment
        environment.tmuxCall = tmux.call
        environment.isExecutable = { installed.paths.contains($0) }
        return EffectRunner(environment: environment, terminal: terminal, launcher: launcher,
                            linkStore: ChatLinkStore(defaults: environment.appDefaults), appLink: link)
    }

    /// `brew install tmux` runs in this terminal handed over as for `claude`, then the data is read again and tmux
    /// is found without restarting the view.
    @Test func installRunsBrewThenReloads() async throws {
        let installed = Installed(["/opt/homebrew/bin/brew"])
        launcher.whileRunning = { installed.paths.insert("/opt/homebrew/bin/tmux") }
        var state = await loadedState()
        #expect(state.data.tmux == nil)
        var renderer = drawnRenderer()
        let outcome = await makeRunner(installed: installed).perform(.installTmux, state: &state, renderer: &renderer)
        #expect(launcher.launched == [["/opt/homebrew/bin/brew", "install", "tmux"]])
        #expect(terminal.events == [erase, "restore", "launch", "raw", resets, "cursor", freshLine, "flush", "write \u{1B}[?25l"])
        #expect(outcome == EffectRunner.Outcome())
        #expect(state.isLaunching == false)
        #expect(state.message == nil)
        #expect(state.data.tmux == URL(filePath: "/opt/homebrew/bin/tmux"))
        #expect(state.screen == .home)

        // Homebrew on an Intel Mac, and a failed install says so.
        let intel = Installed(["/usr/local/bin/brew"])
        launcher.status = 1
        _ = await makeRunner(installed: intel).perform(.installTmux, state: &state, renderer: &renderer)
        #expect(launcher.launched.last == ["/usr/local/bin/brew", "install", "tmux"])
        #expect(state.message == StyledLine("brew install tmux ended with an error (status 1).", .error))
    }

    /// brew ended well but tmux is still not where it is looked for: said, not silently ignored.
    @Test func brewWithoutTmuxAfterwardsSaysSo() async {
        var state = await loadedState()
        var renderer = drawnRenderer()
        await makeRunner(installed: Installed(["/opt/homebrew/bin/brew"])).perform(.installTmux, state: &state, renderer: &renderer)
        #expect(state.message == StyledLine("brew finished, but tmux wasn't found on this Mac.", .error))
        #expect(state.data.tmux == nil)
    }

    @Test func withoutHomebrewSaysWhere() async {
        var state = await loadedState()
        var renderer = drawnRenderer()
        await makeRunner(installed: Installed([])).perform(.installTmux, state: &state, renderer: &renderer)
        #expect(launcher.launched.isEmpty)
        #expect(terminal.events.isEmpty)
        #expect(state.message == StyledLine("Install Homebrew from https://brew.sh, then run: brew install tmux", .error))
        #expect(state.isLaunching == false)
    }

    /// `here: true` is part 2's path, unchanged, even with tmux installed: no app, no tmux.
    @Test func hereRunsAsBefore() async throws {
        tmux.sessions = []
        var state = await loadedState()
        await perform(.continueChat(try #require(state.data.chats.first), "main", here: true), &state, withTmux: true)
        await perform(.newChat(project, "work", here: true), &state, withTmux: true)
        #expect(launcher.launched == [try arguments(main), try arguments(work, resuming: nil)])
        let once = [erase, "restore", "launch", "raw", resets, "cursor", freshLine, "flush", "write \u{1B}[?25l"]
        #expect(terminal.events == once + once)
        #expect(link.timeline.events.isEmpty)
        #expect(tmux.calls.isEmpty)
    }

    /// The chat Control Room starts at this moment, as `CLIResumeTests` has it: the view waits, says so, and attaches to it.
    @Test func continuingWaitsForTheChatWorkdeckStarts() async throws {
        let locks = ChatStartLocks(supportDirectory: environment.paths.supportDirectory)
        tmux.sessions = ["c1"]
        tmux.panePIDs = ["c1": 21]
        var state = await loadedState()
        let chat = try #require(state.data.chats.first)
        for here in [false, true] {
            let lock = try #require(locks.take("c1").lock)
            var said: [StyledLine] = []
            var environment = environment
            (environment.tmux, environment.tmuxCall) = (tmux.binary, tmux.call)
            environment.sleep = { _ in
                writeSessionEvent(hookEvent(.sessionStart, at: -60, session: "c1") { $0.pid = 21 }, to: environment.sessionsDirectory)
                (environment.liveness as! FakeLiveness).startTimes[21] = fixedNow.addingTimeInterval(-3600)
                lock.release()
            }
            let runner = EffectRunner(environment: environment, terminal: terminal, launcher: launcher,
                                      linkStore: ChatLinkStore(defaults: environment.appDefaults), appLink: link)
            runner.showWhileWaiting = { said.append($0) }
            var renderer = drawnRenderer()
            state.isLaunching = true
            await runner.perform(.continueChat(chat, "main", here: here), state: &state, renderer: &renderer)
            #expect(said == [StyledLine("Workdeck is opening this chat…", .dim)])
            #expect(launcher.launched.last == attachArguments("c1") && !state.isLaunching)
        }
        #expect(launcher.launched.count == 2 && !tmux.calls.contains { $0.contains("new-session") })
    }

    @Test func aChatStillBeingStartedIsNotContinued() async throws {
        let locks = ChatStartLocks(supportDirectory: environment.paths.supportDirectory)
        tmux.sessions = []
        var state = await loadedState()
        let lock = try #require(locks.take("c1").lock)
        var environment = environment
        (environment.tmux, environment.tmuxCall, environment.sleep) = (tmux.binary, tmux.call, { _ in })
        let runner = EffectRunner(environment: environment, terminal: terminal, launcher: launcher,
                                  linkStore: ChatLinkStore(defaults: environment.appDefaults), appLink: link)
        var renderer = drawnRenderer()
        let chat = try #require(state.data.chats.first)
        // A second ⏎ typed meanwhile starts nothing.
        #expect(await runner.perform(.continueChat(chat, "main", here: false), state: &state, renderer: &renderer).dropsTypeAhead)
        #expect(state.message == StyledLine("This chat is still being opened in Workdeck. Try again in a moment.", .error))
        #expect(launcher.launched.isEmpty)

        // The view's own start holds the chat until its session is there, or until `claude` here has told of itself.
        lock.release()
        var held: [Bool] = []
        launcher.whileRunning = { held.append(locks.take("c1").isBusy) }
        for here in [false, true] {
            await runner.perform(.continueChat(chat, "main", here: here), state: &state, renderer: &renderer)
        }
        #expect(held == [false, true] && locks.take("c1").lock != nil)
    }

    @Test func continuingInTmuxStartsTheSessionThenAttaches() async throws {
        tmux.sessions = []
        var state = await loadedState()
        _ = InteractiveModel.runCommand("chats", &state)
        state.isLaunching = true
        await perform(.continueChat(try #require(state.data.chats.first), "main", here: false), &state, withTmux: true)
        #expect(link.timeline.events == ["ensure-app", "start-tmux", "tmux list-panes", "tmux new-session"])
        let command = try arguments(main, inTmux: true)
        #expect(command[2].contains("CLAUDE_CODE_TMUX_TRUECOLOR=1 claude --resume c1"))
        #expect(tmux.calls.last == ["-N", "-u", "-L", "workdeck", "new-session", "-d", "-E", "-s", "c1", "-c", project.path,
                                    "-x", "80", "-y", "24", "--", "/usr/bin/env", "COLORTERM=truecolor"] + command)
        #expect(launcher.launched == [attachArguments("c1")])
        #expect(terminal.events == tmuxEvents)
        #expect(state.isLaunching == false)
        #expect(state.message == nil)
        #expect(state.stack == [.home])
    }

    /// True color is for Workdeck's tmux only: `claude` run here keeps Claude Code's own choice.
    @Test func onlyChatsInTmuxAreToldToUseTrueColor() async throws {
        tmux.sessions = []
        var state = await loadedState()
        await perform(.continueChat(try #require(state.data.chats.first), "main", here: true), &state, withTmux: true)
        await perform(.newChat(project, "work", here: true), &state, withTmux: true)
        #expect(launcher.launched.count == 2)
        #expect(launcher.launched.allSatisfy { !$0[2].contains("CLAUDE_CODE_TMUX_TRUECOLOR") && $0[0] == "/bin/zsh" })
    }

    /// Continue anyway on a chat that runs in Workdeck's tmux: a separate session (`c1-2`), never the one that runs,
    /// and the link into the other account is made for it alone. Attaching instead links nothing.
    @Test func continuingAnywayStartsASeparateSessionAndLinksOnlyThen() async throws {
        tmux.sessions = ["c1"]
        tmux.panePIDs = ["c1": 500]
        var state = await loadedState()
        await perform(.attach("c1"), &state, withTmux: true)
        #expect(links.isEmpty)
        #expect(launcher.launched == [attachArguments("c1")])

        state.isLaunching = true
        await perform(.continueChat(try #require(state.data.chats.first), "work", here: false), &state, withTmux: true)
        let created = try #require(tmux.calls.last)
        #expect(Array(created.prefix(9)) == ["-N", "-u", "-L", "workdeck", "new-session", "-d", "-E", "-s", "c1-2"])
        #expect(links == ["work/c1"])
        #expect(launcher.launched.last == attachArguments("c1-2"))
    }

    /// A Ctrl-C typed while the session started quits the view instead of attaching; the chat keeps running there.
    @Test func aControlCTypedDuringATmuxLaunchQuitsWithoutAttaching() async throws {
        tmux.sessions = []
        var state = await loadedState()
        terminal.typedControlC = true
        let outcome = await perform(.continueChat(try #require(state.data.chats.first), "main", here: false), &state, withTmux: true)
        #expect(outcome == EffectRunner.Outcome(keepsTerminal: true, dropsTypeAhead: false, quits: true))
        #expect(tmux.commands == ["list-panes", "new-session"])
        #expect(launcher.launched.isEmpty)
        #expect(terminal.events == ["flush"])
    }

    /// The same Ctrl-C after a refused launch: the message is set, and the view quits.
    @Test func aControlCTypedBeforeARefusalQuits() async throws {
        tmux.sessions = []
        link.ensured = .failure(.appDidNotStart)
        var state = await loadedState()
        terminal.typedControlC = true
        let outcome = await perform(.continueChat(try #require(state.data.chats.first), "main", here: false), &state, withTmux: true)
        #expect(outcome == EffectRunner.Outcome(keepsTerminal: true, dropsTypeAhead: true, quits: true))
        #expect(launcher.launched.isEmpty)
    }

    /// The link into another account is made once the app's server runs, before the session starts `claude`.
    @Test func theLinkIsMadeBeforeTheSessionStarts() async throws {
        tmux.sessions = []
        let linkedAtStart = LockedValue<Bool?>(nil)
        let mainTranscript = transcript("c1", in: main)
        let workTranscript = transcript("c1", in: work)
        tmux.onCall = { arguments in
            guard arguments.count > 4, arguments[4] == "new-session" else { return }
            linkedAtStart.value = ChatLinker.fileIdentity(workTranscript) == ChatLinker.fileIdentity(mainTranscript)
        }
        var state = await loadedState()
        await perform(.continueChat(try #require(state.data.chats.first), "work", here: false), &state, withTmux: true)
        #expect(linkedAtStart.value == true)
        #expect(links == ["work/c1"])
        #expect(launcher.launched == [attachArguments("c1")])
    }

    /// The app refusing comes before the link: nothing is linked, nothing runs, and the frame is never touched; the
    /// keys typed while the view waited are dropped.
    @Test func aFailedAppLinkIsTheMessageLine() async throws {
        tmux.sessions = []
        link.ensured = .failure(.appDidNotStart)
        var state = await loadedState()
        _ = InteractiveModel.runCommand("chats", &state)
        state.isLaunching = true
        let outcome = await perform(.continueChat(try #require(state.data.chats.first), "work", here: false), &state, withTmux: true)
        #expect(outcome == EffectRunner.Outcome(keepsTerminal: true, dropsTypeAhead: true))
        #expect(state.message == StyledLine("Workdeck didn't start on this Mac. Start it there, then try again.", .error))
        #expect(launcher.launched.isEmpty)
        #expect(tmux.calls.isEmpty)
        #expect(links.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: transcript("c1", in: work).path))
        #expect(terminal.events == ["flush"])
        #expect(state.stack == [.home, .chats])
        #expect(state.isLaunching == false)
    }

    @Test func newChatUsesItsSessionIDAsTheTmuxName() async throws {
        tmux.sessions = []
        var state = await loadedState()
        await perform(.newChat(project, "work", here: false), &state, withTmux: true)
        let created = try #require(tmux.calls.last)
        #expect(created.prefix(7) == ["-N", "-u", "-L", "workdeck", "new-session", "-d", "-E"])
        let id = created[8]
        #expect(created[7] == "-s")
        #expect(UUID(uuidString: id) != nil)
        #expect(id == id.lowercased())
        let command = ShellCommand.loginShellArguments(running: try #require(ShellCommand.claude(work, in: project, sessionID: id,
                                                                                                 trueColorInTmux: true)))
        #expect(Array(created.drop(while: { $0 != "--" }).dropFirst()) == ["/usr/bin/env", "COLORTERM=truecolor"] + command)
        #expect(command[2].contains("CLAUDE_CODE_TMUX_TRUECOLOR=1 claude --session-id " + id))
        #expect(launcher.launched == [attachArguments(id)])
        #expect(terminal.events == tmuxEvents)
    }

    /// Review focus 5: after a detach (or the chat's end), the view comes back exactly as after `claude` here.
    @Test func attachRestoresTheViewLikeRunningHere() async throws {
        tmux.sessions = ["c1"]
        var state = await loadedState()
        _ = InteractiveModel.runCommand("chats", &state)
        // The loop's notice goes once the chat has run.
        state.message = EffectRunner.notice(before: .attach("c1"))
        await perform(.attach("c1"), &state, withTmux: true)
        #expect(launcher.launched == [attachArguments("c1")])
        #expect(terminal.events == tmuxEvents)
        #expect(link.timeline.events == ["tmux list-panes"])
        #expect(state.stack == [.home])
        #expect(state.message == nil)
        #expect(state.isLaunching == false)
    }

    /// A session that is gone is said without handing the terminal over.
    @Test func attachingToAGoneSessionSaysSo() async throws {
        tmux.sessions = ["c1"]
        var state = await loadedState()
        _ = InteractiveModel.runCommand("chats", &state)
        await perform(.attach("c2"), &state, withTmux: true)
        #expect(state.message == StyledLine("No chat \"c2\" is in Workdeck's tmux.", .error))
        #expect(launcher.launched.isEmpty)
        #expect(terminal.events == ["flush"])
        #expect(state.stack == [.home, .chats])
    }

    /// The tmux client ending with an error is said; Home comes back as after any chat.
    @Test func aTmuxClientErrorIsSaid() async throws {
        tmux.sessions = ["c1"]
        launcher.status = 1
        var state = await loadedState()
        await perform(.attach("c1"), &state, withTmux: true)
        #expect(state.message == StyledLine("The chat in Workdeck's tmux ended with an error (status 1).", .error))
        #expect(terminal.events == tmuxEvents)
        #expect(state.stack == [.home])

        launcher.status = nil
        await perform(.attach("c1"), &state, withTmux: true)
        #expect(state.message == StyledLine("Couldn't start tmux.", .error))
    }

    /// The model asks for tmux only while it is installed; if it is gone meanwhile, nothing runs (and nothing waited).
    @Test func withoutTmuxNothingRunsInIt() async throws {
        var state = await loadedState()
        #expect(await perform(.continueChat(try #require(state.data.chats.first), "main", here: false), &state).dropsTypeAhead == false)
        #expect(state.message == StyledLine("tmux is not installed on this Mac.", .error))
        await perform(.newChat(project, "main", here: false), &state)
        await perform(.attach("c1"), &state)
        #expect(state.message == StyledLine("tmux is not installed on this Mac.", .error))
        #expect(launcher.launched.isEmpty)
        #expect(terminal.events.isEmpty)
        #expect(link.timeline.events.isEmpty)
    }

    /// A chat whose ID is no tmux session name is refused before anything is linked or asked.
    @Test func anIDThatNamesNoSessionLinksNothing() async throws {
        var state = await loadedState()
        var chat = try #require(state.data.chats.first)
        chat.id = "c1.old"
        await perform(.continueChat(chat, "work", here: false), &state, withTmux: true)
        #expect(state.message == StyledLine("This chat can't be continued from here.", .error))
        #expect(links.isEmpty)
        #expect(link.timeline.events.isEmpty)
        #expect(terminal.events == ["flush"])
    }

    // MARK: Accounts

    /// `main` and `work` (not signed in unless `workEmail`), and `team` when `team` says how.
    private func accountsReport(workEmail: String? = nil, team: AccountReport? = nil) -> SettingsReport {
        InteractiveFixtures.settingsReport(accounts: [
            AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
            AccountReport(name: "work", email: workEmail, summary: "Not connected", note: nil),
        ] + (team.map { [$0] } ?? []))
    }

    /// `/settings` as the app answered it.
    private func settingsState(_ report: SettingsReport? = nil) async -> InteractiveState {
        var state = await loadedState()
        state.isLaunching = false
        _ = InteractiveModel.runCommand("settings", &state)
        state.data.settings = .report(report ?? accountsReport())
        return state
    }

    /// The window's sign-in command for `account` (`claude` with its folder, in the home folder, no prompt), through
    /// the login shell; in true color in Workdeck's tmux.
    private func signInArguments(_ account: ClaudeInstance, inTmux: Bool = false) throws -> [String] {
        ShellCommand.loginShellArguments(running: try #require(ShellCommand.claude(account, in: home, trueColorInTmux: inTmux)))
    }

    @Test func signingInRunsInTmuxWhenInstalled() async throws {
        tmux.sessions = []
        var state = await settingsState()
        state.isLaunching = true
        let outcome = await perform(.signIn("work"), &state, withTmux: true)
        #expect(link.timeline.events == ["ensure-app", "start-tmux", "tmux list-panes", "tmux new-session"])
        let created = try #require(tmux.calls.last)
        let name = created[8]
        #expect(UUID(uuidString: name) != nil)
        #expect(name == name.lowercased())
        #expect(Array(created.prefix(11)) == ["-N", "-u", "-L", "workdeck", "new-session", "-d", "-E", "-s", name, "-c", home.path])
        #expect(Array(created.drop(while: { $0 != "--" }).dropFirst())
            == ["/usr/bin/env", "COLORTERM=truecolor"] + (try signInArguments(work, inTmux: true)))
        #expect(launcher.launched == [attachArguments(name)])
        // The sign-in's own detach line, not a chat's.
        #expect(terminal.events == tmuxEvents.map {
            $0 == "write " + TmuxRunner.detachLine + "\r\n" ? "write " + TmuxRunner.signInDetachLine + "\r\n" : $0
        })
        #expect(TmuxRunner.signInDetachLine == " Detach with Ctrl-\\ : the sign-in keeps running in Workdeck's tmux.")
        #expect(outcome == EffectRunner.Outcome(reloadsSettings: true))
        #expect(state.stack == [.home, .settings])
        #expect(state.isLaunching == false)
        #expect(state.message == nil)
    }

    /// A sign-in in Workdeck's tmux that does not start, or ends with an error, says sign-in, not chat.
    @Test func aSignInInTmuxSaysSo() async throws {
        tmux.sessions = []
        tmux.failsNewSession = true
        var state = await settingsState()
        await perform(.signIn("work"), &state, withTmux: true)
        #expect(state.message == StyledLine("Couldn't start the sign-in in Workdeck's tmux.", .error))
        #expect(launcher.launched.isEmpty)
        tmux.failsNewSession = false
        launcher.status = 1
        await perform(.signIn("work"), &state, withTmux: true)
        #expect(state.message == StyledLine("The sign-in in Workdeck's tmux ended with an error (status 1).", .error))
    }

    /// Review focus 4: over SSH with tmux, the sign-in runs in Workdeck's tmux, whose server has the Mac's Keychain.
    @Test func signingInOverSSHRunsInTmux() async throws {
        tmux.sessions = []
        var state = await settingsState()
        let outcome = await perform(.signIn("work"), &state, withTmux: true, isSSH: true)
        #expect(link.timeline.events == ["ensure-app", "start-tmux", "tmux list-panes", "tmux new-session"])
        let name = try #require(tmux.calls.last)[8]
        #expect(launcher.launched == [attachArguments(name)])
        #expect(outcome.reloadsSettings)
        #expect(state.message == nil)
    }

    /// Review focus 4: over SSH without tmux, the two lines of the spec and nothing else: no `claude`, no app, the
    /// frame untouched, `/settings` as it was.
    @Test func signingInOverSSHWithoutTmuxIsRefused() async throws {
        var state = await settingsState()
        state.message = EffectRunner.notice(before: .signIn("work"))
        let outcome = await perform(.signIn("work"), &state, isSSH: true)
        #expect(launcher.launched.isEmpty)
        #expect(link.timeline.events.isEmpty)
        #expect(terminal.events.isEmpty)
        #expect(state.message == StyledLine("Signing in over SSH needs tmux on this Mac: brew install tmux\n"
            + "A login made in an SSH session can't be saved to the Keychain.", .error))
        #expect(outcome == EffectRunner.Outcome())
        #expect(state.stack == [.home, .settings])
        #expect(state.data.settings == .report(accountsReport()))
    }

    /// At the Mac without tmux, `claude` runs in this terminal as a chat's Run here does, without true color.
    @Test func signingInHereWithoutTmuxAtTheMac() async throws {
        var state = await settingsState()
        state.message = EffectRunner.notice(before: .signIn("work"))
        let outcome = await perform(.signIn("work"), &state)
        #expect(launcher.launched == [try signInArguments(work)])
        #expect(!launcher.launched[0][2].contains("CLAUDE_CODE_TMUX_TRUECOLOR"))
        #expect(terminal.events == [erase, "restore", "launch", "raw", resets, "cursor", freshLine, "flush", "write \u{1B}[?25l"])
        #expect(link.timeline.events.isEmpty)
        #expect(outcome == EffectRunner.Outcome(reloadsSettings: true))
        #expect(state.stack == [.home, .settings])
        #expect(state.message == nil)
    }

    /// Add asks the app (which opens no Terminal) and comes back to `/settings` on the new account; the sign-in comes
    /// next, as an effect of its own the loop runs (`signsIn`), unless the folder is signed in already. The alias note
    /// is the report's, under the account, not a second time.
    @Test func addThenSignInUnlessSignedIn() async throws {
        let note = "Uses your existing claude-team alias."
        let added = accountsReport(team: AccountReport(name: "team", email: nil, summary: "Not connected", note: note))
        var state = await settingsState()
        InteractiveModel.push(.addAccount, &state)
        state.filter = "team"
        state.isLaunching = true
        link.answer = .success(AppLinkResponse(settings: added, note: note))
        let outcome = await perform(.addAccount("team"), &state)
        #expect(link.calls == [AppLinkCall(request: .accountAdd, name: "team")])
        #expect(launcher.launched.isEmpty)
        #expect(outcome == EffectRunner.Outcome(dropsTypeAhead: true, signsIn: "team"))
        #expect(state.stack == [.home, .settings])
        #expect(state.filter.isEmpty)
        #expect(InteractiveModel.selectedKey(state) == SettingsRow.account("team").key)
        #expect(state.data.settings == .report(added))
        #expect(state.settingsNote == nil)
        #expect(state.isLaunching == false)

        // Signed in already: no `claude`.
        var signedIn = await settingsState()
        InteractiveModel.push(.addAccount, &signedIn)
        let withEmail = accountsReport(team: AccountReport(name: "team", email: "team@example.com", summary: nil, note: nil))
        link.answer = .success(AppLinkResponse(settings: withEmail))
        #expect(await perform(.addAccount("team"), &signedIn) == EffectRunner.Outcome(dropsTypeAhead: true))
        #expect(signedIn.stack == [.home, .settings])
        #expect(InteractiveModel.selectedKey(signedIn) == SettingsRow.account("team").key)

        // A refusal keeps the box and the name, with the app's text; the settings are read again; nothing runs.
        var refused = await settingsState()
        InteractiveModel.push(.addAccount, &refused)
        refused.filter = "linked"
        let refusal = "~/.claude-linked is a link; add this account in Settings on this Mac."
        link.respond = { request in
            request == .accountAdd ? .failure(.failed(refusal)) : .success(AppLinkResponse(settings: self.accountsReport()))
        }
        await perform(.addAccount("linked"), &refused)
        #expect(refused.screen == .addAccount)
        #expect(refused.filter == "linked")
        #expect(refused.message == StyledLine(refusal, .error))
        #expect(refused.data.settings == .report(accountsReport()))
        #expect(launcher.launched.isEmpty)
        #expect(Array(link.timeline.events.suffix(3)) == ["account-add", "ensure-app", "settings"])
    }

    /// Back from a sign-in, by `claude` exiting or a detach (the tmux client ends with 0 either way), the view is on
    /// `/settings` again, on the account, and the loop asks the app (`reloadsSettings`); a refused one asks nothing.
    @Test func afterSignInSettingsReloads() async throws {
        tmux.sessions = []
        var state = await settingsState()
        InteractiveModel.selectSettingsRow(.account("work"), &state)
        InteractiveModel.push(.accountActions("work"), &state)
        state.settingsNote = SettingsNote(row: .launchAtLogin, text: "Old.")
        #expect(await perform(.signIn("work"), &state, withTmux: true) == EffectRunner.Outcome(reloadsSettings: true))
        #expect(state.stack == [.home, .settings])
        #expect(InteractiveModel.selectedKey(state) == SettingsRow.account("work").key)
        #expect(state.settingsNote == nil)
        // Until the new answer, the last one shows.
        #expect(state.data.settings == .report(accountsReport()))

        // `claude` here ending with an error comes back the same way.
        launcher.status = 1
        #expect(await perform(.signIn("work"), &state).reloadsSettings)

        // Refused before `claude` ran: the message, nothing to ask again.
        link.ensured = .failure(.appDidNotStart)
        let refused = await perform(.signIn("work"), &state, withTmux: true)
        #expect(refused == EffectRunner.Outcome(dropsTypeAhead: true))
        #expect(state.message == StyledLine("Workdeck didn't start on this Mac. Start it there, then try again.", .error))
        #expect(state.screen == .settings)
    }

    @Test func turningAnAccountOffAsksTheAppAndShowsItsAnswer() async {
        var state = await settingsState()
        let after = InteractiveFixtures.settingsReport(accounts: [
            AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
            AccountReport(name: "work", email: nil, summary: nil, note: nil, isOn: false),
        ])
        link.answer = .success(AppLinkResponse(settings: after))
        #expect(EffectRunner.notice(before: .setAccountPower("work", false)) == StyledLine("Turning work off…", .dim))
        #expect(EffectRunner.notice(before: .setAccountPower("work", true)) == StyledLine("Turning work on…", .dim))
        #expect(await perform(.setAccountPower("work", false), &state) == EffectRunner.Outcome(dropsTypeAhead: true))
        #expect(link.calls == [AppLinkCall(request: .accountPower, value: .bool(false), name: "work")])
        #expect(state.data.settings == .report(after))
        #expect(state.settingsNote == nil)

        let refusal = "At least one account stays on."
        link.respond = { request in
            request == .accountPower ? .failure(.failed(refusal)) : .success(AppLinkResponse(settings: self.accountsReport()))
        }
        await perform(.setAccountPower("work", false), &state)
        #expect(state.settingsNote == SettingsNote(row: .account("work"), text: refusal))
        // The note is drawn where the view is: `/settings` (the model leaves the actions before it asks).
        state.stack = [.home, .settings]
        let drawn = InteractiveModel.lines(state, width: 80, height: 40, now: fixedNow).map(\.plainText)
        #expect(drawn.contains { $0.contains(refusal) })

        // An app that cannot be reached: its reason is what `/settings` says.
        link.ensured = .failure(.appDidNotStart)
        await perform(.setAccountPower("work", true), &state)
        let reason = "Workdeck didn't start on this Mac. Start it there, then try again."
        #expect(state.data.settings == .unreachable(reason))
        #expect(InteractiveModel.lines(state, width: 80, height: 40, now: fixedNow).map(\.plainText).contains { $0.contains(reason) })
    }

    /// Remove asks the app. A line it could not delete from `~/.zshrc` is the window's text and the line under
    /// `+ Add account…` (the account's row is gone); a refusal is a note under the account.
    @Test func removingShowsTheLineLeftBehind() async {
        var state = await settingsState()
        let line = "alias claude-work='CLAUDE_CONFIG_DIR=\"$HOME/.claude-work\" claude'  # Workdeck"
        let after = InteractiveFixtures.settingsReport(accounts: [
            AccountReport(name: "main", email: "me@example.com", summary: nil, note: nil),
        ])
        link.answer = .success(AppLinkResponse(settings: after, note: line))
        state.message = EffectRunner.notice(before: .removeAccount("work"))
        #expect(await perform(.removeAccount("work"), &state) == EffectRunner.Outcome(dropsTypeAhead: true))
        #expect(link.calls == [AppLinkCall(request: .accountRemove, name: "work")])
        #expect(state.data.settings == .report(after))
        #expect(state.settingsNote == SettingsNote(
            row: .addAccount, text: "Workdeck could not edit ~/.zshrc. Delete this line from it:", detail: line))
        #expect(state.message == nil)

        link.answer = .success(AppLinkResponse(settings: after))
        await perform(.removeAccount("work"), &state)
        #expect(state.settingsNote == nil)

        let refusal = "~/.zshrc links outside your home folder. Change it in Settings on this Mac."
        link.respond = { request in
            request == .accountRemove ? .failure(.failed(refusal)) : .success(AppLinkResponse(settings: self.accountsReport()))
        }
        await perform(.removeAccount("work"), &state)
        #expect(state.settingsNote == SettingsNote(row: .account("work"), text: refusal))
        #expect(state.data.settings == .report(accountsReport()))
    }

    /// The project's Default Account goes through the app, then the data is read again so the header follows.
    @Test func theHeaderFollowsAfterTheAnswer() async throws {
        var state = await loadedState()
        state.isLaunching = false
        #expect(state.data.defaultAccounts.isEmpty)
        let defaults = environment.appDefaults
        link.respond = { request in
            defaults.set(["-project": "work"], forKey: ChatDefaultAccounts.key)
            return .success(AppLinkResponse(settings: self.accountsReport()))
        }
        state.message = EffectRunner.notice(before: .setDefaultAccount(project: "-project", account: "work"))
        #expect(state.message != nil)
        let outcome = await perform(.setDefaultAccount(project: "-project", account: "work"), &state)
        #expect(outcome == EffectRunner.Outcome(dropsTypeAhead: true))
        #expect(link.calls == [AppLinkCall(request: .defaultAccount, project: "-project", account: "work")])
        #expect(state.data.defaultAccount(forProject: "-project") == "work")
        #expect(state.message == nil)

        // Clearing sends no account.
        link.respond = { _ in
            defaults.removeObject(forKey: ChatDefaultAccounts.key)
            return .success(AppLinkResponse(settings: self.accountsReport()))
        }
        await perform(.setDefaultAccount(project: "-project", account: nil), &state)
        #expect(link.calls.last == AppLinkCall(request: .defaultAccount, project: "-project"))
        #expect(state.data.defaultAccount(forProject: "-project") == nil)
    }

    @Test func anUnknownProjectRefusalIsTheMessage() async {
        var state = await loadedState()
        state.isLaunching = false
        link.answer = .failure(.failed("There are no chats in this project."))
        await perform(.setDefaultAccount(project: "-gone", account: "work"), &state)
        #expect(state.message == StyledLine("There are no chats in this project.", .error))

        // Control characters of the app's text never reach the terminal.
        link.answer = .failure(.failed("There is no account with this name.\u{1B}[2J"))
        await perform(.setDefaultAccount(project: "-project", account: "x"), &state)
        #expect(state.message == StyledLine("There is no account with this name.[2J", .error))

        // An older app does not know the request.
        link.answer = .failure(.failed(AppLink.unknownRequest))
        await perform(.setDefaultAccount(project: "-project", account: "work"), &state)
        #expect(state.message == StyledLine(AppLinkError.olderApp, .error))
    }

    /// While the app is started for a settings request, the view says so over the request's notice (settings spec
    /// §5.7): from the Default Account picker, which may be the first to need the app, and from `/settings`.
    @Test func aSettingsRequestSaysWhenItStartsTheApp() async throws {
        var state = await loadedState()
        state.isLaunching = false
        link.answer = .success(AppLinkResponse(settings: accountsReport()))
        let effects: [InteractiveEffect] = [
            .setDefaultAccount(project: "-project", account: "work"), .setSetting(.fetchUsage, .bool(true)),
            .review(.statusLine, .connect), .addAccount("team"), .removeAccount("work"),
        ]
        for effect in effects {
            for startsApp in [true, false] {
                link.startsApp = startsApp
                let shown = LockedValue<[StyledLine]>([])
                let runner = makeRunner()
                runner.showWhileWaiting = { line in shown.value.append(line) }
                var renderer = drawnRenderer()
                await runner.perform(effect, state: &state, renderer: &renderer)
                // The line is drawn from the main queue, as the real link starts the app on another one.
                await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
                #expect(shown.value == (startsApp ? [StyledLine(TmuxRunner.startingApp, .dim)] : []), "\(effect)")
            }
        }
        #expect(TmuxRunner.startingApp == "Starting Workdeck on this Mac…")
    }

    @Test func aTerminalThatStaysCookedEndsTheView() async throws {
        var state = await loadedState()
        terminal.refusesRawMode = true
        var renderer = drawnRenderer()
        let outcome = await makeRunner().perform(.continueChat(try #require(state.data.chats.first), "main", here: true), state: &state, renderer: &renderer)
        #expect(outcome == EffectRunner.Outcome(keepsTerminal: false, dropsTypeAhead: false))
        #expect(state.isLaunching == false)
    }

    // MARK: Ending a chat (end chat spec)

    /// The chat c1 live in the session c1 of tmux, and the question about it.
    private func endQuestion(_ state: inout InteractiveState) throws -> ChatEndQuestion {
        writeSessionEvent(hookEvent(.sessionStart, at: -60, session: "c1") { $0.pid = 500 }, to: environment.sessionsDirectory)
        (environment.liveness as! FakeLiveness).startTimes[500] = fixedNow.addingTimeInterval(-3600)
        InteractiveDataSource().loadSessions(into: &state.data, environment)
        tmux.sessions = ["c1", "other"]
        tmux.panePIDs = ["c1": 500, "other": 600]
        state.data.tmuxSessions = [TmuxSession(name: "c1", panePID: 500), TmuxSession(name: "other", panePID: 600)]
        state.isLaunching = false
        return ChatEndQuestion(chat: try #require(state.data.chats.first), end: try #require(state.data.end(ofChat: "c1")))
    }

    @Test func theListFollowsTheEnd() async throws {
        var state = await loadedState()
        let question = try endQuestion(&state)
        let outcome = await perform(.endChat(question), &state, withTmux: true)
        #expect(tmux.commands == ["list-panes", "kill-session"])
        #expect(tmux.calls.last?.last == "=c1")
        #expect(state.data.tmuxSessions.map(\.name) == ["other"] && state.data.end(ofChat: "c1") == nil)
        #expect(state.message == nil)
        // A Return typed while it waited is for no row of the list.
        #expect(outcome.dropsTypeAhead && !outcome.quits)
        #expect(ChatStartLocks(supportDirectory: environment.paths.supportDirectory).take("c1").lock != nil)
    }

    @Test func aChatThatCannotBeEndedStaysAndSaysWhy() async throws {
        var state = await loadedState()
        let question = try endQuestion(&state)
        let lock = try #require(ChatStartLocks(supportDirectory: environment.paths.supportDirectory).take("c1").lock)
        await perform(.endChat(question), &state, withTmux: true)
        #expect(state.message == StyledLine("It is just starting. Try again in a moment.", .error) && tmux.calls.isEmpty)
        lock.release()
        // Split since: asked again, Cancel picked.
        tmux.morePanes = ["c1": [510]]
        await perform(.endChat(question), &state, withTmux: true)
        guard case .confirmEnd(let again) = state.screen else { return #expect(Bool(false), "not asked again") }
        #expect(again.end.isShared && state.selection == 1 && state.message == nil)
        InteractiveModel.pop(&state)
        // Another chat has its process.
        writeSessionEvent(hookEvent(.sessionEnd, at: -30, session: "c1") { $0.pid = 500 }, to: environment.sessionsDirectory)
        writeSessionEvent(hookEvent(.sessionStart, at: -20, session: "c2") { $0.pid = 500 }, to: environment.sessionsDirectory)
        await perform(.endChat(question), &state, withTmux: true, parents: [500: 1])
        #expect(state.message == StyledLine("The chat is no longer in that terminal.", .error))
        #expect(!tmux.commands.contains("kill-session"))
        #expect(state.data.tmuxSessions.map(\.name) == ["c1", "other"])
    }

    @Test func aTmuxThatHangsSaysSo() async throws {
        var state = await loadedState()
        let question = try endQuestion(&state)
        tmux.listingTimesOut = true
        await perform(.endChat(question), &state, withTmux: true, parents: [500: 1])
        #expect(state.message == StyledLine("tmux could not end the chat.", .error))
        #expect(!tmux.commands.contains("kill-session") && state.data.end(ofChat: "c1") != nil)
    }
}

@MainActor
struct InteractiveDataSourceTests {
    @Test func loadsEverythingTheViewShows() async throws {
        var environment = CLIEnvironment.test()
        environment.macName = { "studio" }
        _ = try ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home).add("work")
        let folder = environment.home.appending(path: ".claude/projects/-project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"type":"user","cwd":"/nowhere"}"#.utf8).write(to: folder.appending(path: "c1.jsonl"))
        environment.appDefaults.set(["-project": "work"], forKey: ChatDefaultAccounts.key)
        environment.appDefaults.set(70, forKey: LimitsThresholds.firstKey)
        let data = await InteractiveDataSource().load(environment)
        #expect(data.macName == "studio")
        #expect(data.instances.map(\.name) == ["main", "work"])
        #expect(data.chats.map(\.id) == ["c1"])
        #expect(data.defaultAccounts == ["-project": "work"])
        #expect(data.thresholds == [70, 95])
        #expect(data.sessions.isEmpty)
        #expect(data.limits.map(\.name) == ["main", "work"])
    }

    @Test func tmuxSessionsComeFromTheRunnerAndAreEmptyWithoutTmux() async {
        var environment = CLIEnvironment.test()
        environment.isSSH = true
        let source = InteractiveDataSource()
        // No tmux binary: nothing runs.
        let data = await source.load(environment)
        #expect(data.isSSH)
        #expect(data.tmux == nil)
        #expect(data.tmuxSessions.isEmpty)
        #expect(await source.tmuxSessions(environment).isEmpty)

        environment.tmux = URL(filePath: "/opt/homebrew/bin/tmux")
        environment.tmuxCall = { _ in TmuxCallResult(status: 0, output: "chat-a\t11\nchat-b\t12\n") }
        #expect(await source.tmuxSessions(environment) == [TmuxSession(name: "chat-a", panePID: 11), TmuxSession(name: "chat-b", panePID: 12)])

        // No server running: tmux fails.
        environment.tmuxCall = { _ in TmuxCallResult(status: 1, output: "") }
        #expect(await source.tmuxSessions(environment).isEmpty)
        environment.tmuxCall = { _ in nil }
        #expect(await source.tmuxSessions(environment).isEmpty)
    }

    /// Each live session's process has its ancestors read with the sessions, up to `WorkdeckTmux.ancestorLimit`, for
    /// matching it to a tmux pane (a Codex under `node` under the pane's shell).
    @Test func parentsAreReadWithTheSessions() {
        var environment = CLIEnvironment.test()
        let parents: [Int32: Int32] = [21: 20, 20: 10, 10: 5, 5: 3, 3: 2]
        environment.parentPID = { parents[$0] }
        let liveness = environment.liveness as! FakeLiveness
        writeSessionEvent(hookEvent(.sessionStart, at: -60, session: "c1") { $0.pid = 21 }, to: environment.sessionsDirectory)
        writeSessionEvent(hookEvent(.sessionStart, at: -60, session: "c2") { $0.pid = 31 }, to: environment.sessionsDirectory)
        liveness.startTimes[21] = fixedNow.addingTimeInterval(-3600)
        liveness.startTimes[31] = fixedNow.addingTimeInterval(-3600)
        let data = InteractiveDataSource().loadWithoutChats(environment)
        #expect(Set(data.sessions.map(\.id)) == ["c1", "c2"] && data.blankSessions.isEmpty)
        #expect(data.parentPIDs == [21: 20, 20: 10, 10: 5, 5: 3])
        let pane = [TmuxSession(name: "chat", panePID: 5)]
        #expect(WorkdeckTmux.sessionName(runningProcess: 21, parent: { data.parentPIDs[$0] }, in: pane) == "chat")
    }

    /// A chat resumed and not written to since is not listed, but is open: it is matched to its pane too.
    @Test func aSessionWithoutAPromptIsReadToo() {
        var environment = CLIEnvironment.test()
        environment.parentPID = { $0 == 21 ? 20 : nil }
        writeSessionEvent(hookEvent(.sessionStart, at: -60, session: "c1") { $0.pid = 21; $0.source = "resume" }, to: environment.sessionsDirectory)
        (environment.liveness as! FakeLiveness).startTimes[21] = fixedNow.addingTimeInterval(-3600)
        let data = InteractiveDataSource().loadWithoutChats(environment)
        #expect(data.sessions.isEmpty && data.blankSessions.map(\.id) == ["c1"])
        #expect(data.parentPIDs == [21: 20])
    }

    /// A session whose process is already an ancestor of an earlier session's is still walked itself.
    @Test func aSessionThatIsAnAncestorOfAnotherKeepsItsOwnChain() {
        var environment = CLIEnvironment.test()
        let parents: [Int32: Int32] = [21: 20, 20: 10, 10: 5, 5: 3, 3: 2, 2: 1]
        environment.parentPID = { parents[$0] }
        let liveness = environment.liveness as! FakeLiveness
        writeSessionEvent(hookEvent(.sessionStart, at: -60, session: "a") { $0.pid = 21 }, to: environment.sessionsDirectory)
        writeSessionEvent(hookEvent(.sessionStart, at: -50, session: "b") { $0.pid = 10 }, to: environment.sessionsDirectory)
        liveness.startTimes[21] = fixedNow.addingTimeInterval(-3600)
        liveness.startTimes[10] = fixedNow.addingTimeInterval(-3600)
        let data = InteractiveDataSource().loadWithoutChats(environment)
        #expect(Set(data.sessions.map(\.id)) == ["a", "b"])
        let pane = [TmuxSession(name: "chat", panePID: 2)]
        #expect(WorkdeckTmux.sessionName(runningProcess: 10, parent: { data.parentPIDs[$0] }, in: pane) == "chat")
    }

    /// The name before the first dot, without asking a resolver.
    @Test func macNameIsTheLocalHostNameAlone() {
        #expect(CLIEnvironment.macName(fromHostName: "mac-mini.local") == "mac-mini")
        #expect(CLIEnvironment.macName(fromHostName: "studio.corp.example.com") == "studio")
        #expect(CLIEnvironment.macName(fromHostName: "mac-mini") == "mac-mini")
        #expect(CLIEnvironment.macName(fromHostName: "") == "")
        let local = CLIEnvironment.localMacName()
        #expect(!local.isEmpty)
        #expect(!local.contains("."))
    }
}

/// Runs real child processes; standard input is not a terminal under the test runner, so no terminal is touched.
@MainActor
struct HereLauncherTests {
    @Test func returnsTheExitStatus() {
        #expect(HereLauncher().run(["/bin/sh", "-c", "exit 3"]) == 3)
        #expect(HereLauncher().run(["/bin/sh", "-c", "kill -TERM $$"]) == 128 + SIGTERM)
        #expect(HereLauncher().run(["/bin/sh", "-c", "exit 127"]) == 127)
    }

    /// The launcher's own failures are `nil`, never a status a shell could return.
    @Test func failingToStartIsNil() {
        #expect(HereLauncher().run(["/nonexistent/sh"]) == nil)
        #expect(HereLauncher().run([]) == nil)
    }

    /// Only a stop for touching the terminal while `workdeck` holds it continues the child at once.
    @Test func stopsForTheTerminalContinueTheChildInTheForeground() {
        #expect(HereLauncher.stopAction(signal: SIGTTIN, workdeckHoldsTerminal: true) == .continueInForeground)
        #expect(HereLauncher.stopAction(signal: SIGTTOU, workdeckHoldsTerminal: true) == .continueInForeground)
        #expect(HereLauncher.stopAction(signal: SIGTTIN, workdeckHoldsTerminal: false) == .suspendWith)
        #expect(HereLauncher.stopAction(signal: SIGTSTP, workdeckHoldsTerminal: true) == .suspendWith)
        #expect(HereLauncher.stopAction(signal: SIGSTOP, workdeckHoldsTerminal: false) == .suspendWith)
    }

    /// After `bg` the shell holds the terminal, and so does a command of the user's that has just ended (its group's
    /// ID with no process left, or `NO_PID`, 100000): `workdeck` then never takes it back.
    @Test func whoHoldsTheTerminalAfterAStop() {
        #expect(HereLauncher.holder(foregroundGroup: 500, ownGroup: 500, childGroup: 600) == .workdeck)
        #expect(HereLauncher.holder(foregroundGroup: 600, ownGroup: 500, childGroup: 600) == .child)
        #expect(HereLauncher.holder(foregroundGroup: 400, ownGroup: 500, childGroup: 600) == .shell)
        #expect(HereLauncher.holder(foregroundGroup: 100000, ownGroup: 500, childGroup: 600) == .shell)
        #expect(HereLauncher.holder(foregroundGroup: -1, ownGroup: 500, childGroup: -1) == .shell)
    }

    /// The terminal goes back to `workdeck` from the child's own group always, from a group with no process left only
    /// when the shell did not hold the terminal when `workdeck` last continued.
    @Test func takesTheTerminalBackOnlyFromTheChild() {
        func takes(_ holder: HereLauncher.TerminalHolder, foreground: pid_t, ended: Bool, wasForeground: Bool = true) -> Bool {
            HereLauncher.takesTerminalBack(wasForeground: wasForeground, holder: holder, foregroundGroup: foreground,
                                           ownGroup: 500, child: 600, groupHasEnded: ended)
        }
        #expect(takes(.workdeck, foreground: 600, ended: false))
        #expect(takes(.shell, foreground: 600, ended: false))
        #expect(takes(.workdeck, foreground: 700, ended: true))
        #expect(takes(.child, foreground: 700, ended: true))
        #expect(!takes(.shell, foreground: 700, ended: true))
        #expect(!takes(.workdeck, foreground: 400, ended: false))
        #expect(!takes(.workdeck, foreground: 500, ended: false))
        #expect(!takes(.workdeck, foreground: -1, ended: false))
        #expect(!takes(.workdeck, foreground: 600, ended: false, wasForeground: false))
    }

    /// A closed standard descriptor is not inherited, so the spawn does not fail with `EBADF`.
    @Test func closedDescriptorsAreNotInherited() throws {
        let file = open("/dev/null", O_RDONLY)
        let descriptor = fcntl(file, F_DUPFD, 200)
        close(file)
        try #require(descriptor >= 200)
        #expect(HereLauncher.openDescriptors([descriptor]) == [descriptor])
        close(descriptor)
        #expect(HereLauncher.openDescriptors([descriptor]).isEmpty)
    }

    /// The parent ignores Ctrl-C while it waits; the child must not inherit that, and the parent gets its action back.
    @Test func childGetsTheDefaultInterruptAndTheParentItsOwn() {
        #expect(HereLauncher().run(["/bin/sh", "-c", "kill -INT $$; exit 0"]) == 128 + SIGINT)
        var current = sigaction()
        sigaction(SIGINT, nil, &current)
        // `SIG_IGN` is the handler 1.
        #expect(unsafeBitCast(current.__sigaction_u.__sa_handler, to: Int.self) != 1)
    }

    /// Only standard input, output and error reach the child: an open descriptor of the parent does not.
    @Test func childGetsOnlyTheStandardDescriptors() throws {
        let file = open("/dev/null", O_RDONLY)
        // At or above 200, clear of anything the test host uses; `F_DUPFD` leaves it open across `exec`.
        let descriptor = fcntl(file, F_DUPFD, 200)
        close(file)
        defer { close(descriptor) }
        try #require(descriptor >= 200)
        #expect(fcntl(descriptor, F_GETFD) & FD_CLOEXEC == 0)
        #expect(HereLauncher().run(["/bin/test", "-e", "/dev/fd/\(descriptor)"]) == 1)
        for standard in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] where fcntl(standard, F_GETFD) != -1 {
            #expect(HereLauncher().run(["/bin/test", "-e", "/dev/fd/\(standard)"]) == 0)
        }
    }
}

// In `TerminationHandlerTests`, which runs its SIGTERM tests one at a time: this one ignores SIGTERM process-wide.
extension TerminationHandlerTests {
    /// A child run here does not inherit an ignored SIGTERM or SIGHUP (`nohup workdeck`, or a test ignoring SIGTERM
    /// for a while): it still ends on them. The disposition is restored after.
    @Test @MainActor func aChildRunHereEndsOnSignalsWorkdeckIgnores() {
        for number in [SIGTERM, SIGHUP] {
            var ignore = sigaction()
            ignore.__sigaction_u = __sigaction_u(__sa_handler: SIG_IGN)
            sigemptyset(&ignore.sa_mask)
            var previous = sigaction()
            sigaction(number, &ignore, &previous)
            defer { sigaction(number, &previous, nil) }
            let name = number == SIGTERM ? "TERM" : "HUP"
            #expect(HereLauncher().run(["/bin/sh", "-c", "kill -\(name) $$; exit 0"]) == 128 + number)
        }
    }
}
