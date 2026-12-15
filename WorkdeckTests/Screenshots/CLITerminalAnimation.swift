import Foundation
import SwiftUI
@testable import Workdeck

/// The landing tour's CLI tab (landing CLI scene spec §4): `workdeck` over SSH on made-up data. Every frame of the
/// view is the command's own (`InteractiveModel.lines`), each beat's state made from the one before by its own key
/// handling (`InteractiveModel.handle`). Around it the shell, Claude Code in Workdeck's tmux and the dropped connection
/// are drawn, as the alert scene draws Claude Code. The view draws inline under the shell's lines, as the real one does,
/// in the rows they leave. A screen change is a short dissolve that blends two of these frames, nothing else.
struct CLITerminalAnimation {
    static let columns = 80
    static let rows = 24
    /// Monday 2026-12-14 10:00 UTC.
    static let now = Date(timeIntervalSince1970: 1_797_242_400)
    /// UTC, so the time zone `make screenshots` runs in changes no frame.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    /// A working session's mark, `✻`: one of the frames the view's tick cycles through.
    static let spinnerFrame = 4
    /// Typing's frames a second: about a character a frame.
    static let typingRate: Double = 20
    /// A screen change's cross-fade: short, so the scene stays a terminal. Five frames: each blends the two screens
    /// all over the window, so each costs about as much as the screens' text, and the file has to stay small.
    static let dissolveLength: TimeInterval = 0.2
    static let dissolveRate: Double = 25

    /// Calm pacing (the user, 2026-12-15): a screen worth reading holds 1.5–2 s, the menu 1.2 s, a selection move
    /// about 0.5 s. Typing and selection moves change the screen at once, as in a real terminal; every other change
    /// (another screen of the view, the view opening, Claude Code, the dropped connection, the loop's start) dissolves.
    static let phases: [ScenePhase] = [
        .hold("local", 0.6),
        .transition("ssh", 1.0, rate: typingRate),
        .transition("workdeck", 0.6, rate: typingRate),
        dissolve(into: "home"), .hold("home", 1.7),
        // A key a beat (`firstVisit`): `/`, ⏎ on /chats, ↓ past orbit-app's header to its chat, then ⏎ continues
        // it. The menu dissolves in too: Home makes room for its eight rows (blank lines go, Live keeps one row).
        dissolve(into: "menu"), .hold("menu", 1.2),
        dissolve(into: "chats"), .hold("chats", 1.5), .hold("header", 0.5), .hold("chat", 0.5),
        dissolve(into: "claude"), .hold("claude", 1.6),
        dissolve(into: "drop"), .hold("drop", 1.2),
        .transition("reconnect", 1.3, rate: typingRate),
        // `secondVisit`: Home as it opens, ↑ to the chat's live session, then ⏎ attaches to it.
        dissolve(into: "home2"), .hold("home2", 1.3), .hold("live", 0.5),
        dissolve(into: "attach"), .hold("attach", 1.6),
        dissolve(into: "end"), .hold("end", 0.3),
    ]

    private static let dissolvePrefix = "dissolve:"

    /// The cross-fade from the phase before it into `phase`, which must come next.
    static func dissolve(into phase: String) -> ScenePhase {
        .transition(dissolvePrefix + phase, dissolveLength, rate: dissolveRate)
    }

    /// The phases a dissolve leads from and into; nil for any other phase.
    static func dissolveNeighbours(_ phase: String) -> (from: String, to: String)? {
        guard phase.hasPrefix(dissolvePrefix), let index = phases.firstIndex(where: { $0.name == phase }),
              index > 0, index + 1 < phases.count else { return nil }
        let to = phases[index + 1].name
        precondition(dissolvePrefix + to == phase, "\(phase) is not followed by its phase")
        return (phases[index - 1].name, to)
    }

    // MARK: The view's beats

    /// One run of the view in the scene: the state each of its phases shows, each made from the one before by a key,
    /// and what its last key asked the loop to do, which the scene shows in the view's place.
    struct Visit: Sendable {
        /// The shell's lines above the view; it draws in the rows they leave.
        let shell: [TerminalScreenLine]
        private(set) var states: [String: InteractiveState] = [:]
        /// What the keys before the last asked for: nothing, as the scene shows only the last key's effect.
        private(set) var effectsBefore: [InteractiveEffect] = []
        /// What the last key asked for.
        private(set) var effects: [InteractiveEffect] = []

        var viewHeight: Int {
            CLITerminalAnimation.rows - shell.count
        }

        init(data: InteractiveData, shell: [TerminalScreenLine], opens phase: String, keys: [(TerminalKey, String)],
             last: TerminalKey) {
            self.shell = shell
            // As the loop starts: the data read, the terminal's size and the clock set.
            var state = InteractiveModel.initialState(data)
            state.now = CLITerminalAnimation.now
            state.viewHeight = CLITerminalAnimation.rows - shell.count
            state.viewWidth = CLITerminalAnimation.columns
            state.spinnerFrame = CLITerminalAnimation.spinnerFrame
            states[phase] = state
            for (key, phase) in keys {
                effectsBefore += InteractiveModel.handle(key, &state, now: CLITerminalAnimation.now)
                states[phase] = state
            }
            effects = InteractiveModel.handle(last, &state, now: CLITerminalAnimation.now)
        }
    }

    /// From Home to orbit-app's chat in Chats; the last ⏎ continues it at once with its owner in Workdeck's tmux
    /// (`.continueChat`), which the scene shows as Claude Code at work in the chat.
    static let firstVisit = Visit(
        data: data(afterReconnect: false),
        shell: [.text(localPrompt + ssh), .text(remotePrompt + workdeck)],
        opens: "home",
        keys: [(.character("/"), "menu"), (.enter, "chats"), (.down, "header"), (.down, "chat")],
        last: .enter
    )

    /// After the connection dropped: Home with the chat still running in Workdeck's tmux, ↑ to it; the last ⏎ attaches
    /// to it (`.attach`), which the scene shows as the chat's pane again.
    static let secondVisit = Visit(
        data: data(afterReconnect: true),
        shell: dropped + [.text(localPrompt + ssh), .text(remotePrompt + workdeck)],
        opens: "home2",
        keys: [(.up, "live")],
        last: .enter
    )

    /// The view's state at `phase`; `nil` where the shell or Claude Code shows.
    static func viewState(_ phase: String) -> InteractiveState? {
        firstVisit.states[phase] ?? secondVisit.states[phase]
    }

    // MARK: Frames

    static let localTitle = "dev — zsh"
    static let remoteTitle = "dev — ssh mac-mini"
    private static let localPrompt = "dev@macbook ~ % "
    private static let remotePrompt = "dev@mac-mini ~ % "
    private static let caret = "█"
    private static let ssh = "ssh mac-mini"
    private static let workdeck = "workdeck"

    private static let dropped: [TerminalScreenLine] = [
        .text("client_loop: send disconnect: Broken pipe"),
        .text("Connection to mac-mini closed."),
    ]

    /// Claude Code in the chat, in Workdeck's tmux (no status bar): at work when the connection drops.
    private static let working: [TerminalScreenLine] = [
        .agent("Picking up where we left off: the renderer still redraws every frame."),
        .agent("Batching the draw calls in OrbitRenderer.swift."),
        .agent("Running the orbit renderer's tests…"),
    ]

    /// The same pane attached again: the work done, Claude Code's prompt empty.
    private static let finished: [TerminalScreenLine] = [
        .agent("Done. The orbit renderer now batches draw calls; all 48 tests pass."),
        .text(""),
        .text("> " + caret),
    ]

    private static let localScreen = TerminalScreen(title: localTitle, lines: [.text(localPrompt + caret)])

    /// What the window shows at `frame`: its phase's screen, or within a dissolve the phase before's last screen
    /// fading into the next phase's first, at the frame's middle moment, so no frame shows either one alone.
    static func shown(at frame: SceneFrame) -> TerminalFrame {
        guard let (from, to) = dissolveNeighbours(frame.phase) else { return .screen(screen(at: frame)) }
        let progress = min(1, (frame.phaseTime + frame.delay / 2) / dissolveLength)
        return .dissolve(from: screen(of: from, progress: 1), to: screen(of: to, progress: 0), progress: progress)
    }

    private static func screen(of phase: String, progress: Double) -> TerminalScreen {
        screen(at: SceneFrame(time: 0, delay: 0, isLive: false, phase: phase, phaseTime: 0, progress: progress))
    }

    /// The screen of a phase other than a dissolve.
    static func screen(at frame: SceneFrame) -> TerminalScreen {
        for visit in [firstVisit, secondVisit] {
            guard let state = visit.states[frame.phase] else { continue }
            let lines = InteractiveModel.lines(state, width: columns, height: visit.viewHeight, now: now, calendar: calendar)
            return TerminalScreen(title: remoteTitle, lines: visit.shell + lines.map(TerminalScreenLine.styled))
        }
        let progress = frame.progress
        switch frame.phase {
        case "local", "end":
            // The end repeats the first frame, so the loop's seam holds.
            return localScreen
        case "ssh":
            // Typed, a pause, ⏎: the remote prompt.
            guard progress >= 0.75 else {
                return TerminalScreen(title: localTitle, lines: [.text(localPrompt + typed(ssh, progress, from: 0, to: 0.6) + caret)])
            }
            return TerminalScreen(title: remoteTitle, lines: [.text(localPrompt + ssh), .text(remotePrompt + caret)])
        case "workdeck":
            return TerminalScreen(title: remoteTitle, lines: [
                .text(localPrompt + ssh), .text(remotePrompt + typed(workdeck, progress, from: 0, to: 0.7) + caret),
            ])
        case "claude":
            return TerminalScreen(title: remoteTitle, lines: working)
        case "drop":
            return TerminalScreen(title: localTitle, lines: dropped + [.text(localPrompt + caret)])
        case "reconnect":
            guard progress >= 0.4 else {
                return TerminalScreen(title: localTitle, lines: dropped + [.text(localPrompt + typed(ssh, progress, from: 0, to: 0.3) + caret)])
            }
            return TerminalScreen(title: remoteTitle, lines: dropped + [
                .text(localPrompt + ssh), .text(remotePrompt + typed(workdeck, progress, from: 0.5, to: 0.8) + caret),
            ])
        case "attach":
            return TerminalScreen(title: remoteTitle, lines: working + finished)
        default:
            preconditionFailure("CLITerminalAnimation has no screen for the phase \(frame.phase)")
        }
    }

    /// The first characters of `text` typed between `start` and `end` of a phase's progress, evenly.
    private static func typed(_ text: String, _ progress: Double, from start: Double, to end: Double) -> String {
        let share = min(1, max(0, (progress - start) / (end - start)))
        return String(text.prefix(Int(share * Double(text.count) + 1e-9)))
    }

    // MARK: Data

    private static let home = URL(filePath: "/Users/dev")
    private static let instances = [ClaudeInstance.main(home: home), ClaudeInstance.extra(named: "personal", home: home)]

    /// orbit-app's "Fix the orbit renderer", owned by main: the chat the scene continues.
    private static let orbitChat = "3f6c1a2e-8b4d-4c7a-9e15-6d2b0a7f4c81"
    private static let apiChat = "9a4e2c71-5b3f-4d8e-a0c6-1e7f3b9d2a54"
    private static let siteChat = "c2d81f4a-7e6b-4a39-b5d0-8f1c3e6a9b27"

    private static let limits = [
        CLILimitsBlock(name: "main", age: 120, windows: [
            UsageWindow(kind: .fiveHour, usedPercent: 62, resetsAt: now.addingTimeInterval(80 * 60)),
            UsageWindow(kind: .sevenDay, usedPercent: 41, resetsAt: now.addingTimeInterval(3 * 86_400)),
        ]),
        CLILimitsBlock(name: "personal", age: 300, windows: [
            UsageWindow(kind: .fiveHour, usedPercent: 12, resetsAt: now.addingTimeInterval(185 * 60)),
            UsageWindow(kind: .sevenDay, usedPercent: 8, resetsAt: now.addingTimeInterval(5 * 86_400)),
        ]),
    ]

    /// What the view reads on mac-mini: workdeck-site waiting and api-server working, both accounts' limits, the chats
    /// newest first. After the connection dropped, orbit-app's chat runs too, in Workdeck's tmux, its transcript the
    /// newest.
    static func data(afterReconnect: Bool) -> InteractiveData {
        // The notch's order: waiting first, then working by the newest start.
        var sessions = [
            session(siteChat, project: "workdeck-site", status: .waiting, minutesAgo: 20, instance: "personal"),
            session(apiChat, project: "api-server", status: .working, minutesAgo: 1, action: "Edit RateLimiter.swift"),
        ]
        let chats = [
            chat(apiChat, "Add rate limiting", project: "api-server", age: 30),
            chat(orbitChat, "Fix the orbit renderer", project: "orbit-app", age: afterReconnect ? 10 : 8 * 60),
            chat(siteChat, "Tighten the hero copy", project: "workdeck-site", owner: "personal", age: 20 * 60),
            chat("e7b5d93c-2a1f-4e68-8c4b-0d9a6f3e1b72", "Speed up planet tests", project: "orbit-app", owner: "personal",
                 age: 3 * 3600),
            chat("58f0a3b6-9d2e-4c17-b8a5-3e6d1c0f7a49", "Tune the letter weights", project: "wordle-bot", age: 26 * 3600),
        ].sorted { $0.modifiedAt > $1.modifiedAt }
        var tmuxSessions: [TmuxSession] = []
        var parentPIDs: [Int32: Int32] = [:]
        if afterReconnect {
            // `claude` under the login shell that Workdeck's tmux session for the chat runs, matched by process
            // (`WorkdeckTmux.sessionName(runningProcess:parent:in:)`).
            var orbit = session(orbitChat, project: "orbit-app", status: .working, minutesAgo: 4, action: "Run the renderer's tests")
            orbit.pid = 4242
            sessions.append(orbit)
            parentPIDs[4242] = 4241
            tmuxSessions = [TmuxSession(name: orbitChat, panePID: 4241)]
        }
        return InteractiveData(
            macName: "mac-mini", home: home, instances: instances, chats: chats, sessions: sessions, limits: limits,
            tmux: URL(filePath: "/opt/homebrew/bin/tmux"), tmuxSessions: tmuxSessions, parentPIDs: parentPIDs, isSSH: true
        )
    }

    private static func session(_ id: String, project: String, status: SessionStatus, minutesAgo: Double,
                                instance: String? = nil, action: String? = nil) -> ClaudeSession {
        let since = now.addingTimeInterval(-minutesAgo * 60)
        var session = ClaudeSession(id: id, cwd: "/Users/dev/Projects/" + project, status: status, since: since, lastEventAt: since)
        session.instance = instance
        session.action = action
        return session
    }

    private static func chat(_ id: String, _ title: String, project: String, owner: String = "main",
                             age: TimeInterval) -> ChatSummary {
        ChatSummary(
            id: id,
            owner: owner,
            projectDirectoryName: "-Users-dev-Projects-" + project,
            cwd: "/Users/dev/Projects/" + project,
            title: title,
            modifiedAt: now.addingTimeInterval(-age),
            size: 1,
            projectExists: true
        )
    }
}

// MARK: Recording

@MainActor
extension CLITerminalAnimation {
    /// The drawn Terminal: `columns` by `rows` cells.
    static var windowSize: CGSize {
        StyledTerminal.size(columns: columns, rows: rows)
    }

    /// The window with room for its shadow on every side, on a clear canvas, as the other window scenes.
    var canvas: CGSize {
        let margin = AlertSessionAnimation.windowMargin
        return CGSize(width: (Self.windowSize.width + 2 * margin).rounded(.up), height: (Self.windowSize.height + 2 * margin).rounded(.up))
    }

    func write() async throws -> URL {
        let frames = SceneTimeline.frames(Self.phases, transitionRate: 30)
        let state = CLITerminalState(frame: Self.shown(at: frames[0]))
        return try await ScreenshotRenderer.writeAnimation(
            CLITerminalView(state: state, canvas: canvas), canvas: canvas, frames: frames, name: "cli-terminal-animated"
        ) { frame in
            let shown = Self.shown(at: frame)
            if state.frame != shown { state.frame = shown }
        }
    }

    /// The still for reduced motion: Home as the view opens, on the animation's canvas, so both show at one scale.
    func writeStill() throws -> URL {
        guard let home = SceneTimeline.frames(Self.phases).first(where: { $0.phase == "home" }) else {
            throw ScreenshotRenderer.Failure.noBitmap("cli-home: the scene has no home phase")
        }
        let view = CLITerminalView(state: CLITerminalState(frame: Self.shown(at: home)), canvas: canvas)
        return try ScreenshotRenderer.write(view, name: "cli-home", dark: true, width: canvas.width)
    }
}

/// What a frame of the CLI scene shows, set by the recorder before each capture.
@Observable
final class CLITerminalState {
    var frame: TerminalFrame

    init(frame: TerminalFrame) {
        self.frame = frame
    }
}

/// The CLI scene's canvas: the drawn Terminal in its middle, its shadow in the margin around it.
struct CLITerminalView: View {
    let state: CLITerminalState
    let canvas: CGSize

    var body: some View {
        StyledTerminal(frame: state.frame, columns: CLITerminalAnimation.columns, rows: CLITerminalAnimation.rows)
            .frame(width: canvas.width, height: canvas.height)
    }
}
