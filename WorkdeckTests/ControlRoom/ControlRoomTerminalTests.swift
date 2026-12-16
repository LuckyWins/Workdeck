import AppKit
import Observation
import SwiftTerm
import SwiftUI
import Testing
@testable import Workdeck

@MainActor
struct ControlRoomTerminalTests {
    let tmux = URL(filePath: "/opt/homebrew/bin/tmux")

    @Test func swiftTermDrawsFedText() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        view.feed(text: "hello grid")
        let text = String(data: view.getBufferAsData(), encoding: .utf8) ?? ""
        #expect(text.hasPrefix("hello grid"))
    }

    /// The pane's client is `workdeck attach`'s: Workdeck's server, never started (`-N`), the exact session by name and
    /// nothing else of the chat.
    @Test func aPaneAttachesWithTheSessionNameOnly() {
        let command = ControlRoomPaneClient.command(tmux: tmux, session: "abc")
        #expect(command.executable == "/usr/bin/env")
        #expect(command.arguments == ["-u", "TMUX", "-u", "TMUX_TMPDIR", tmux.path,
                                      "-N", "-u", "-L", "workdeck", "attach-session", "-t", "=abc"])
        #expect([command.executable] + command.arguments
            == WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.attach(name: "abc")))
        let test = ControlRoomPaneClient.command(tmux: tmux, session: "abc", socketName: "workdeck-test-1")
        #expect(Array(test.arguments.suffix(7)) == ["-N", "-u", "-L", "workdeck-test-1", "attach-session", "-t", "=abc"])
    }

    @Test func theEnvironmentDropsTmuxAndAsksForColor() {
        let lines = ControlRoomPaneClient.environment([
            "TMUX": "/tmp/tmux-501/default,1,0", "TMUX_TMPDIR": "/x", "TERM": "dumb", "HOME": "/Users/test", "LANG": "C",
        ])
        #expect(lines.sorted() == ["COLORTERM=truecolor", "HOME=/Users/test", "LANG=C", "TERM=xterm-256color"])
    }

    /// Artboard 0's pane: SF Mono 11.5 pt on a line 1.5 times as tall, near-black and light gray in the dark; Terminal's
    /// Basic profile (black on white) in the light; Option as Meta.
    @Test func aPaneDrawsAsTheArtboard() throws {
        let terminal = ControlRoomTerminal()
        #expect(terminal.font == NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular))
        // A row is the artboard's 17.25 pt line, rounded up to a whole point.
        #expect(terminal.getOptimalFrameSize().height / CGFloat(terminal.terminalDimensions.rows) == 18)
        #expect(terminal.optionAsMetaKey)

        func rgb(_ color: NSColor) throws -> [Int] {
            let srgb = try #require(color.usingColorSpace(.sRGB))
            return [srgb.redComponent, srgb.greenComponent, srgb.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        terminal.apply(dark: true)
        #expect(try rgb(terminal.nativeBackgroundColor) == [0x12, 0x12, 0x14])
        #expect(try rgb(terminal.nativeForegroundColor) == [0xC7, 0xC7, 0xCC])
        terminal.apply(dark: false)
        #expect(try rgb(terminal.nativeBackgroundColor) == [255, 255, 255])
        #expect(try rgb(terminal.nativeForegroundColor) == [0, 0, 0])
    }

    /// Clicks and drags stay in the pane: mouse reporting is off while any button is held and back on once every one is
    /// up, so a drag selects, a right or middle click never opens tmux's pane menu, and the wheel (which SwiftTerm checks
    /// against the flag on every event) still goes to tmux.
    @Test func clicksAndDragsStayInThePaneWhileTheWheelStaysWithTmux() throws {
        let terminal = ControlRoomTerminal()
        let window = Self.window(holding: terminal)
        defer { window.close() }
        #expect(terminal.allowMouseReporting)

        func event(_ type: NSEvent.EventType, x: CGFloat = 20) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: x, y: 100), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        // A left drag.
        terminal.mouseDown(with: try event(.leftMouseDown))
        #expect(!terminal.allowMouseReporting)
        terminal.mouseDragged(with: try event(.leftMouseDragged, x: 120))
        #expect(!terminal.allowMouseReporting)
        terminal.mouseUp(with: try event(.leftMouseUp, x: 120))
        #expect(terminal.allowMouseReporting)
        // A right click, and a middle one.
        terminal.rightMouseDown(with: try event(.rightMouseDown))
        #expect(!terminal.allowMouseReporting)
        terminal.rightMouseUp(with: try event(.rightMouseUp))
        #expect(terminal.allowMouseReporting)
        terminal.otherMouseDown(with: try event(.otherMouseDown))
        #expect(!terminal.allowMouseReporting)
        terminal.otherMouseUp(with: try event(.otherMouseUp))
        #expect(terminal.allowMouseReporting)
        // A right click during a left drag leaves the drag in the pane.
        terminal.mouseDown(with: try event(.leftMouseDown))
        terminal.rightMouseDown(with: try event(.rightMouseDown))
        terminal.rightMouseUp(with: try event(.rightMouseUp))
        #expect(!terminal.allowMouseReporting)
        terminal.mouseUp(with: try event(.leftMouseUp))
        #expect(terminal.allowMouseReporting)
        // A release that never comes (a modal session mid-drag): moving to another window starts over.
        terminal.mouseDown(with: try event(.leftMouseDown))
        #expect(!terminal.allowMouseReporting)
        window.contentView = nil
        #expect(terminal.allowMouseReporting)
    }

    /// A client that ends by itself, or never runs, is reported once: `/usr/bin/true` as tmux exits at once, a missing
    /// tmux makes `env` exit with 127 (SwiftTerm reports a failed `exec` as an end), and a failed fork comes through
    /// `processFailedToStart`.
    @Test(arguments: ["/usr/bin/true", "/nonexistent/workdeck-test/tmux"])
    func aClientThatEndsSaysSo(tmux: String) async {
        let terminal = ControlRoomTerminal()
        var ends = 0
        terminal.onProcessEnd = { ends += 1 }
        let window = Self.window(holding: terminal)
        defer { window.close() }
        terminal.attach(ControlRoomPaneClient.command(tmux: URL(filePath: tmux), session: "pane-test"),
                        environment: ControlRoomPaneClient.environment(ProcessInfo.processInfo.environment))
        let ended = await ControlRoomHosting.poll { ends > 0 }
        #expect(ended, "onProcessEnd did not fire within 5 s")
        await ControlRoomHosting.poll(timeout: .milliseconds(200)) { ends > 1 }
        #expect(ends == 1)
    }

    @Test func aClientThatFailsToStartSaysSo() {
        let terminal = ControlRoomTerminal()
        var ends = 0
        terminal.onProcessEnd = { ends += 1 }
        terminal.processFailedToStart(terminal.process, error: .forkFailed(EAGAIN))
        #expect(ends == 1)
    }

    /// `focusRequested` gives the pane the keyboard once, after SwiftUI's update, and the pane says so; a request that
    /// stays on does not take the keyboard back after it left. No tmux: the client is `/usr/bin/true`, which ends at once.
    @Test func aFocusRequestGivesThePaneTheKeyboardOnce() async {
        let model = PaneModel()
        model.focusRequested = true
        let host = NSHostingView(rootView: PaneHost(model: model, tmux: URL(filePath: "/usr/bin/true"), socketName: "workdeck"))
        let window = Self.window(holding: host)
        defer { window.close() }

        let focused = await ControlRoomHosting.poll { window.firstResponder is ControlRoomTerminal && model.focus == [true] }
        #expect(focused, "the pane did not take the keyboard within 5 s")
        window.makeFirstResponder(nil)
        await ControlRoomHosting.poll { model.focus == [true, false] }
        #expect(model.focus == [true, false])

        // A redraw with the request still on: the keyboard stays where it went.
        model.redraws += 1
        await ControlRoomHosting.poll(timeout: .milliseconds(300)) { false }
        #expect(!(window.firstResponder is ControlRoomTerminal))
        #expect(model.focus == [true, false])
    }

    /// A request the window refuses still ends, with `false`, so whoever asked is not left waiting.
    @Test func aRefusedFocusRequestStillEnds() async {
        let model = PaneModel()
        model.focusRequested = true
        let host = NSHostingView(rootView: PaneHost(model: model, tmux: URL(filePath: "/usr/bin/true"), socketName: "workdeck"))
        let window = RefusingWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 640, height: 360), styleMask: [.titled],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        let answered = await ControlRoomHosting.poll { model.focus == [false] }
        #expect(answered, "the refused request was not answered within 5 s")
        #expect(!(window.firstResponder is ControlRoomTerminal))
    }

    /// Gives the keyboard to no pane.
    private final class RefusingWindow: NSWindow {
        override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
            responder is ControlRoomTerminal ? false : super.makeFirstResponder(responder)
        }
    }

    /// An offscreen window that can take the keyboard, with `view` as its content.
    static func window(holding view: NSView, size: CGSize = CGSize(width: 640, height: 360)) -> NSWindow {
        let window = KeyWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: [.titled],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        window.makeKey()
        return window
    }

    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool {
            true
        }
    }
}

/// What the hosted pane shows and what it said.
@MainActor
@Observable
private final class PaneModel {
    var isShown = true
    var focusRequested = false
    /// Changes nothing the pane shows: a new value only redraws it.
    var redraws = 0
    var focus: [Bool] = []
    var ends = 0
}

/// A pane's terminal in SwiftUI, there while `model.isShown`.
private struct PaneHost: View {
    let model: PaneModel
    let tmux: URL
    let socketName: String
    var session = "pane-test"

    var body: some View {
        let _ = model.redraws
        if model.isShown {
            ControlRoomTerminalView(
                session: session, tmux: tmux, socketName: socketName, focusRequested: model.focusRequested,
                onFirstResponder: { model.focus.append($0) }, onProcessEnd: { model.ends += 1 }
            )
        } else {
            Color.clear
        }
    }
}

extension ControlRoomTerminalTests {
    /// With a real tmux on a server of the test's own (`-f /dev/null`, never Workdeck's `workdeck` socket), killed at the
    /// end of each test. Skipped without tmux.
    @MainActor
    @Suite(.serialized, .enabled(if: WorkdeckTmuxController.installedTmux() != nil))
    struct RealTmux {
        let tmux = WorkdeckTmuxController.installedTmux() ?? URL(filePath: "/opt/homebrew/bin/tmux")
        let socket = "workdeck-test-" + String(format: "%08x", UInt32.random(in: .min ... .max))
        let session = "pane-test"

        /// A tmux call on the test's server; `-N` so it never starts one.
        private func call(_ command: [String]) -> TmuxCallResult? {
            TmuxSessions.runProcess(WorkdeckTmux.clientArguments(tmux, command, socketName: socket))
        }

        /// Starts the test's server with a session running `printf 'hello pane'; sleep 30`.
        private func startSession() throws {
            #expect(socket != WorkdeckTmux.socketName)
            let start = ["/usr/bin/env", "-u", "TMUX", "-u", "TMUX_TMPDIR", tmux.path, "-u", "-L", socket, "-f", "/dev/null",
                         "new-session", "-d", "-s", session, "-x", "80", "-y", "24", "printf 'hello pane'; sleep 30"]
            let result = try #require(TmuxSessions.runProcess(start))
            try #require(result.status == 0, "the test's tmux session did not start")
        }

        /// Ends the test's server and removes its socket, which tmux leaves behind (every call drops `TMUX_TMPDIR`, so
        /// it is under `/tmp`).
        private func killServer() {
            _ = call(["kill-server"])
            guard socket.hasPrefix("workdeck-test-") else { return }
            try? FileManager.default.removeItem(atPath: "/tmp/tmux-\(getuid())/\(socket)")
        }

        private var hasSession: Bool {
            call(["has-session", "-t", "=" + session])?.status == 0
        }

        private var clientCount: Int? {
            call(WorkdeckTmux.listClients).map { WorkdeckTmux.clients(fromList: $0.output).count }
        }

        private func text(of terminal: ControlRoomTerminal) -> String {
            String(data: terminal.getBufferAsData(), encoding: .utf8) ?? ""
        }

        @Test func aPaneShowsItsSession() async throws {
            defer { killServer() }
            try startSession()
            let terminal = ControlRoomTerminal()
            var ended = false
            terminal.onProcessEnd = { ended = true }
            let window = ControlRoomTerminalTests.window(holding: terminal)
            defer { window.close() }
            terminal.attach(ControlRoomPaneClient.command(tmux: tmux, session: session, socketName: socket),
                            environment: ControlRoomPaneClient.environment(ProcessInfo.processInfo.environment))

            let shown = await ControlRoomHosting.poll { text(of: terminal).contains("hello pane") }
            #expect(shown, "the pane did not show its session within 5 s")
            #expect(clientCount == 1)

            terminal.terminate()
            await ControlRoomHosting.poll { ended }
        }

        /// Closing a pane ends its client, which detaches; the session and its process keep running.
        @Test func closingAPaneEndsItsClientNotItsSession() async throws {
            defer { killServer() }
            try startSession()
            let terminal = ControlRoomTerminal()
            var ended = false
            terminal.onProcessEnd = { ended = true }
            let window = ControlRoomTerminalTests.window(holding: terminal)
            defer { window.close() }
            terminal.attach(ControlRoomPaneClient.command(tmux: tmux, session: session, socketName: socket),
                            environment: ControlRoomPaneClient.environment(ProcessInfo.processInfo.environment))
            let attached = await ControlRoomHosting.poll { clientCount == 1 }
            try #require(attached, "the pane's client did not attach within 5 s")

            terminal.terminate()
            let didEnd = await ControlRoomHosting.poll { ended }
            #expect(didEnd, "onProcessEnd did not fire within 5 s")
            #expect(clientCount == 0)
            #expect(hasSession)
        }

        /// A pane's view that SwiftUI takes away (the window closes, the pane empties or shows another chat) ends its
        /// client and leaves the session, even while something still holds the view; the ended client is no news for
        /// the pane that went.
        @Test func aPaneViewThatGoesEndsItsClient() async throws {
            defer { killServer() }
            try startSession()
            let model = PaneModel()
            let host = NSHostingView(rootView: PaneHost(model: model, tmux: tmux, socketName: socket, session: session))
            let window = ControlRoomTerminalTests.window(holding: host)
            defer { window.close() }
            let attached = await ControlRoomHosting.poll { clientCount == 1 }
            try #require(attached, "the pane's client did not attach within 5 s")
            // Held here, so only `dismantleNSView` can end the client, not the view's deallocation.
            let held = try #require(Self.terminal(in: host))

            model.isShown = false
            let detached = await ControlRoomHosting.poll { clientCount == 0 }
            #expect(detached, "the client did not end within 5 s")
            #expect(hasSession)
            #expect(held.superview == nil)
            // The client's end reached the view and went no further.
            let reaped = await ControlRoomHosting.poll { !held.process.running && !held.process.windingDown }
            #expect(reaped, "the client was not reaped within 5 s")
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { model.ends > 0 }
            #expect(model.ends == 0)
        }

        private static func terminal(in view: NSView) -> ControlRoomTerminal? {
            (view as? ControlRoomTerminal) ?? view.subviews.lazy.compactMap(terminal(in:)).first
        }
    }
}
