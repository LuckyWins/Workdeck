import Foundation
import Testing
@testable import Workdeck

/// The landing tour's CLI scene (landing CLI scene spec §4, §7): its beats are the command's own screens, reached
/// with its own keys, on made-up data. Pure: runs in every test run.
@MainActor
struct CLITerminalAnimationTests {
    private typealias Scene = CLITerminalAnimation

    private var frames: [SceneFrame] {
        SceneTimeline.frames(Scene.phases)
    }

    private func frame(_ phase: String) throws -> SceneFrame {
        try #require(frames.first { $0.phase == phase }, "no phase \(phase)")
    }

    /// A row's text as the window draws it: an agent line starts with `⏺ `.
    private func text(_ line: TerminalScreenLine) -> String {
        switch line {
        case .styled(let styled): styled.plainText
        case .agent(let text): "⏺ " + text
        case .text(let text): text
        }
    }

    /// The shell's lines above the view and the view's own lines, which come last.
    private func parts(_ screen: TerminalScreen) -> (shell: [TerminalScreenLine], view: [StyledLine]) {
        let shell = Array(screen.lines.prefix { if case .styled = $0 { false } else { true } })
        let view = screen.lines.dropFirst(shell.count).compactMap { line -> StyledLine? in
            if case .styled(let styled) = line { styled } else { nil }
        }
        return (shell, view)
    }

    /// Home as the view opens on `data`, the working mark where the scene keeps it.
    private func opened(_ data: InteractiveData) -> InteractiveState {
        var state = InteractiveModel.initialState(data)
        state.spinnerFrame = Scene.spinnerFrame
        return state
    }

    /// Every screen a frame draws: one, or a dissolve's two.
    private func screens(_ frame: SceneFrame) -> [TerminalScreen] {
        Scene.shown(at: frame).screens
    }

    @Test func theSceneLastsAboutSeventeenSeconds() {
        #expect((16...18).contains(SceneTimeline.length(Scene.phases)))
    }

    @Test func typingRunsAtMostThirtyFramesASecond() {
        for phase in Scene.phases where phase.sampling != .hold {
            #expect((phase.rate ?? .infinity) <= 30, "\(phase.name)")
        }
    }

    @Test func theSceneEndsAsItStarts() throws {
        let first = try #require(frames.first), last = try #require(frames.last)
        #expect(last.repeatsFirstFrame)
        #expect(Scene.shown(at: first) == .screen(Scene.screen(at: first)))
        #expect(Scene.shown(at: first) == Scene.shown(at: last))
    }

    /// Calm pacing (the user, 2026-12-15): a screen worth reading holds 1.5–2 s, the menu about 1.2 s, a selection
    /// move about 0.5 s.
    @Test func everyScreenHoldsLongEnoughToRead() {
        func shown(_ phases: [String]) -> TimeInterval {
            Scene.phases.filter { phases.contains($0.name) }.map(\.duration).reduce(0, +)
        }
        // Chats until the first ↓; Home after reconnecting until ⏎, with the ↑ to the live chat.
        for screen in [["home"], ["chats"], ["claude"], ["home2", "live"], ["attach"]] {
            #expect((1.5...2.0).contains(shown(screen)), "\(screen)")
        }
        // The dropped connection's lines stay while ssh is typed again.
        #expect(shown(["drop"]) >= 1.0)
        #expect(shown(["drop", "reconnect"]) >= 2.0)
        #expect((1.0...1.4).contains(shown(["menu"])))
        for move in ["header", "chat", "live"] {
            #expect((0.4...0.7).contains(shown([move])), "\(move)")
        }
    }

    /// A screen change dissolves; typing and selection moves change the screen at once, as in a real terminal.
    @Test func theScreenChangesDissolveAndKeyMovesDoNot() {
        let dissolvedInto = Scene.phases.compactMap { Scene.dissolveNeighbours($0.name)?.to }
        #expect(dissolvedInto == ["home", "menu", "chats", "claude", "drop", "home2", "attach", "end"])
        for phase in Scene.phases where Scene.dissolveNeighbours(phase.name) != nil {
            #expect(phase.duration == Scene.dissolveLength, "\(phase.name)")
            #expect(phase.sampling == .transition, "\(phase.name)")
        }
        #expect((0.15...0.25).contains(Scene.dissolveLength))
        for frame in frames where Scene.dissolveNeighbours(frame.phase) == nil {
            #expect(Scene.shown(at: frame) == .screen(Scene.screen(at: frame)), "\(frame.phase)")
        }
    }

    /// A dissolve blends the screen its phase follows and the screen that comes next, no other, and fades the new one
    /// in step by step; the title switches halfway.
    @Test func theDissolvesBlendOnlyTheirNeighbours() throws {
        for phase in Scene.phases {
            guard let (fromPhase, toPhase) = Scene.dissolveNeighbours(phase.name) else { continue }
            let before = try #require(frames.last { $0.phase == fromPhase }, "\(fromPhase)")
            let after = try #require(frames.first { $0.phase == toPhase }, "\(toPhase)")
            let blended = frames.filter { $0.phase == phase.name }
            #expect(blended.count >= 4, "\(phase.name)")
            var last = 0.0
            for frame in blended {
                guard case .dissolve(let from, let to, let progress) = Scene.shown(at: frame) else {
                    Issue.record("\(phase.name) shows a frame that is not a dissolve")
                    continue
                }
                #expect(from == Scene.screen(at: before), "\(phase.name)")
                #expect(to == Scene.screen(at: after), "\(phase.name)")
                #expect(from != to, "\(phase.name)")
                #expect(progress > last && progress < 1, "\(phase.name): \(progress)")
                last = progress
                #expect(Scene.shown(at: frame).title == (progress < 0.5 ? from.title : to.title), "\(phase.name)")
            }
        }
    }

    @Test func everyBeatShowsTheRealScreen() throws {
        // Home: the view as it opens on the data, inline under the shell's lines, in the rows they leave.
        let home = Scene.screen(at: try frame("home"))
        let (shell, view) = parts(home)
        #expect(!shell.isEmpty)
        #expect(shell.count + view.count == home.lines.count)
        #expect(view == InteractiveModel.lines(
            opened(Scene.data(afterReconnect: false)), width: Scene.columns, height: Scene.rows - shell.count,
            now: Scene.now, calendar: Scene.calendar
        ))

        // Every beat of the view: the command's own lines of the beat's state, in the rows the shell leaves.
        for phase in Scene.phases.map(\.name) {
            guard let state = Scene.viewState(phase) else { continue }
            let screen = Scene.screen(at: try frame(phase))
            let (shell, view) = parts(screen)
            #expect(shell.count + view.count == screen.lines.count, "\(phase)")
            #expect(state.viewHeight == Scene.rows - shell.count, "\(phase)")
            #expect(view == InteractiveModel.lines(state, width: Scene.columns, height: state.viewHeight, now: Scene.now,
                                                   calendar: Scene.calendar), "\(phase)")
        }

        // `/`: Home with the command menu open, /chats highlighted, every command drawn.
        let menu = try #require(Scene.viewState("menu"))
        #expect(menu.screen == .home)
        #expect(menu.commandMenu == "")
        #expect(CommandMenu.matches("")[menu.commandSelection].name == "/chats")
        let menuLines = parts(Scene.screen(at: try frame("menu"))).view
        #expect(CommandMenu.lines(typed: "", selected: menu.commandSelection).allSatisfy { menuLines.contains($0) })

        // ⏎: Chats, on its first chat.
        let opened = try #require(Scene.viewState("chats"))
        #expect(opened.screen == .chats)
        #expect(opened.commandMenu == nil)
        guard case .chat = ChatsScreen.rows(opened, now: Scene.now)[opened.selection] else {
            Issue.record("Chats does not open on a chat")
            return
        }

        // ↓: orbit-app's project header, its name drawn as selected.
        let header = try #require(Scene.viewState("header"))
        #expect(header.screen == .chats)
        guard case .header(let group, _) = ChatsScreen.rows(header, now: Scene.now)[header.selection] else {
            Issue.record("the selected row is not a project header")
            return
        }
        #expect(group.title == "orbit-app")
        let headerLines = parts(Scene.screen(at: try frame("header"))).view
        #expect(headerLines.line(containing: "▍ orbit-app")?.role(of: "orbit-app") == .selected)

        // ↓: Chats, with orbit-app's chat selected.
        let chats = try #require(Scene.viewState("chat"))
        #expect(chats.screen == .chats)
        let rows = ChatsScreen.rows(chats, now: Scene.now)
        guard case .chat(let chat) = rows[chats.selection] else {
            Issue.record("the selected row is not a chat")
            return
        }
        #expect(chat.projectName == "orbit-app")

        // After the connection dropped: Home with the chat among the live sessions, working, then selected.
        let home2 = parts(Scene.screen(at: try frame("home2"))).view
        #expect(home2.contains { $0.plainText.contains("orbit-app") && $0.plainText.contains("working") })
        let live = try #require(Scene.viewState("live"))
        #expect(live.screen == .home)
        guard case .session(let session) = HomeScreen.items(live)[live.selection] else {
            Issue.record("the selected row is not a live session")
            return
        }
        #expect(session.projectName == "orbit-app")
        #expect(session.status == .working)
        #expect(session.id == chat.id)
    }

    @Test func theKeysAskForWhatTheSceneShowsNext() throws {
        // Only each visit's last key asks the loop for something; the scene shows that in the view's place.
        #expect(Scene.firstVisit.effectsBefore.isEmpty)
        #expect(Scene.secondVisit.effectsBefore.isEmpty)

        // ⏎ on orbit-app's chat in Chats continues it at once, with its owner, in Workdeck's tmux.
        let selected = try #require(Scene.viewState("chat"))
        guard case .chat(let chat) = ChatsScreen.rows(selected, now: Scene.now)[selected.selection] else {
            Issue.record("the selected row is not a chat")
            return
        }
        #expect(chat.projectName == "orbit-app")
        #expect(Scene.firstVisit.effects == [.continueChat(chat, chat.owner, here: false)])

        let live = try #require(Scene.viewState("live"))
        guard case .session(let session) = HomeScreen.items(live)[live.selection] else {
            Issue.record("the selected row is not a live session")
            return
        }
        let name = try #require(live.data.tmuxName(for: session))
        #expect(Scene.secondVisit.effects == [.attach(name)])
    }

    @Test func theDataIsInTheOrderTheCommandReadsIt() {
        for reconnected in [false, true] {
            let data = Scene.data(afterReconnect: reconnected)
            #expect(data.sessions == data.sessions.sorted(by: ClaudeSessionStore.displayOrder))
            #expect(data.chats == data.chats.sorted { $0.modifiedAt > $1.modifiedAt })
            #expect(data.instances.map(\.name) == ["main", "personal"])
            #expect(data.home.path == "/Users/dev")
        }
    }

    @Test func everyFrameFitsTheWindow() {
        for frame in frames {
            for screen in screens(frame) {
                #expect(screen.lines.count <= Scene.rows, "\(frame.phase)")
                for line in screen.lines {
                    #expect(text(line).count <= Scene.columns, "\(frame.phase): \(text(line))")
                }
            }
        }
    }

    /// No frame shows anything that depends on the time zone today: the limits' resets are under a day away and drawn
    /// as durations (`↺ 1h 20m`), chat ages are durations, and Codex's block, whose week reset is a weekday and a time,
    /// is not in the data. So this pins only that every beat is drawn with a UTC calendar; the system's own time zone
    /// is varied by running the suite with `TEST_RUNNER_TZ` (no global state is changed here). A frame that comes to
    /// show a date or a clock time should also be checked against a far-off calendar here.
    @Test func theSceneUsesItsOwnCalendar() throws {
        #expect(Scene.calendar.timeZone == TimeZone(identifier: "UTC"))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))

        let (shell, view) = parts(Scene.screen(at: try frame("home")))
        #expect(view == InteractiveModel.lines(
            opened(Scene.data(afterReconnect: false)), width: Scene.columns, height: Scene.rows - shell.count,
            now: Scene.now, calendar: utc
        ))
        for phase in Scene.phases.map(\.name) {
            guard let state = Scene.viewState(phase) else { continue }
            let view = parts(Scene.screen(at: try frame(phase))).view
            #expect(view == InteractiveModel.lines(state, width: Scene.columns, height: state.viewHeight, now: Scene.now,
                                                   calendar: utc), "\(phase)")
        }
    }

    @Test func noFrameShowsThisMac() {
        let user = NSUserName()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for frame in frames {
            for screen in screens(frame) {
                for text in [screen.title] + screen.lines.map(text) {
                    if user.count >= 3 {
                        #expect(!text.contains(user), "\(frame.phase)")
                    }
                    #expect(!text.contains(home), "\(frame.phase)")
                }
            }
        }
    }
}
