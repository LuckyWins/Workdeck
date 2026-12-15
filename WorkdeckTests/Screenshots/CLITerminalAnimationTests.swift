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

    @Test func theSceneLastsAboutFourteenSeconds() {
        #expect((13...15).contains(SceneTimeline.length(Scene.phases)))
    }

    @Test func typingRunsAtMostThirtyFramesASecond() {
        for phase in Scene.phases where phase.sampling != .hold {
            #expect((phase.rate ?? .infinity) <= 30, "\(phase.name)")
        }
    }

    @Test func theSceneEndsAsItStarts() throws {
        let first = try #require(frames.first), last = try #require(frames.last)
        #expect(last.repeatsFirstFrame)
        #expect(Scene.screen(at: first) == Scene.screen(at: last))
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

        // Its actions, with the continue item selected and drawn.
        let actions = try #require(Scene.viewState("actions"))
        #expect(actions.screen == .actions(chat))
        let items = ActionsScreen.items(for: chat, instances: actions.data.instances)
        let continueItem = try #require(items.first { $0.kind == .continueWith })
        #expect(items[actions.selection] == continueItem)
        let actionLines = parts(Scene.screen(at: try frame("actions"))).view
        #expect(actionLines.contains { $0.plainText.contains("› " + continueItem.label) })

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

        let picker = try #require(Scene.viewState("picker"))
        guard case .accountPicker(let box) = picker.screen, case .continueChat(let chat) = box.purpose else {
            Issue.record("the picker does not continue a chat")
            return
        }
        // Its own account, the box's first choice.
        #expect(box.choices[picker.selection] == chat.owner)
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
            let screen = Scene.screen(at: frame)
            #expect(screen.lines.count <= Scene.rows, "\(frame.phase)")
            for line in screen.lines {
                #expect(text(line).count <= Scene.columns, "\(frame.phase): \(text(line))")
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
            let screen = Scene.screen(at: frame)
            for text in [screen.title] + screen.lines.map(text) {
                if user.count >= 3 {
                    #expect(!text.contains(user), "\(frame.phase)")
                }
                #expect(!text.contains(home), "\(frame.phase)")
            }
        }
    }
}
