import AppKit
import Observation
import SwiftTerm
import SwiftUI
import Testing
@testable import Workdeck

/// One at a time: the hosted tests share the app's windows and spawn processes, and on a Mac loaded by the whole suite
/// they must not wait on each other.
@MainActor
@Suite(.serialized)
struct ControlRoomTerminalTests {
    let tmux = URL(filePath: "/opt/homebrew/bin/tmux")

    /// How long a pane test waits for something to happen: enough for a Mac loaded by the whole suite, over as soon as
    /// it happens.
    static let patience: Duration = .seconds(10)

    /// `ControlRoomHosting.poll` with `patience`: it spins the main run loop, where the pane's process delivers.
    @discardableResult
    static func waitFor(_ condition: () -> Bool) async -> Bool {
        await ControlRoomHosting.poll(timeout: patience, until: condition)
    }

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
        // The menu's tracking would run until it closes: recorded instead, with the flag while it shows.
        var menus: [(titles: [String], reporting: Bool)] = []
        terminal.presentMenu = { menu, _, _ in menus.append((menu.items.map(\.title), terminal.allowMouseReporting)) }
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
        // A right click opens the pane's menu, never SwiftTerm's reporting; the menu took the release.
        terminal.rightMouseDown(with: try event(.rightMouseDown))
        #expect(menus.count == 1)
        #expect(menus.first?.titles == ["Copy", "Paste"])
        #expect(menus.first?.reporting == false)
        #expect(terminal.allowMouseReporting)
        terminal.rightMouseUp(with: try event(.rightMouseUp))
        #expect(terminal.allowMouseReporting)
        // A middle click.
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
        let ended = await Self.waitFor { ends > 0 }
        #expect(ended, "onProcessEnd did not fire within 10 s")
        await ControlRoomHosting.poll(timeout: .milliseconds(200)) { ends > 1 }
        #expect(ends == 1)
    }

    @Test func aClientThatFailsToStartSaysSo() {
        let terminal = ControlRoomTerminal()
        var ends = 0
        terminal.onProcessEnd = { ends += 1 }
        terminal.clientFailedToStart(.forkFailed(EAGAIN))
        #expect(ends == 1)
    }

    /// The pseudo-terminal has the pane's rows and columns when the client starts and after every resize: here a shell
    /// that prints `stty size` then, and on each `SIGWINCH`. No tmux.
    @Test func thePseudoTerminalFollowsThePanesSize() async throws {
        let terminal = ControlRoomTerminal()
        let window = Self.window(holding: terminal)
        defer {
            terminal.terminate()
            window.close()
        }
        let script = "trap 'stty size' WINCH; stty size; while :; do sleep 0.05; done"
        terminal.attach((executable: "/bin/sh", arguments: ["-c", script]), environment: ["TERM=xterm-256color"])
        func reported() -> String {
            "\(terminal.terminalDimensions.rows) \(terminal.terminalDimensions.cols)"
        }
        func shows(_ size: String) -> Bool {
            (String(data: terminal.getBufferAsData(), encoding: .utf8) ?? "").contains(size)
        }
        let started = await Self.waitFor { shows(reported()) }
        try #require(started, "the shell did not report the pane's size within 10 s")

        let before = reported()
        window.setContentSize(CGSize(width: 900, height: 540))
        let resized = await Self.waitFor { reported() != before && shows(reported()) }
        #expect(resized, "the shell did not get the new size within 10 s (\(before) → \(reported()))")
    }

    /// The pane's context menu: Copy, only with a selection, and Paste, both the terminal's own actions.
    @Test func aRightClickOffersCopyAndPaste() throws {
        let terminal = ControlRoomTerminal()
        let window = Self.window(holding: terminal)
        defer { window.close() }
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: CGPoint(x: 20, y: 100), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let menu = try #require(terminal.menu(for: click))
        #expect(menu.items.map(\.title) == ["Copy", "Paste"])
        #expect(menu.items.map(\.action) == [#selector(TerminalView.copy(_:)), #selector(TerminalView.paste(_:))])
        #expect(menu.items.allSatisfy { $0.target === terminal })
        menu.update()
        #expect(menu.items.map(\.isEnabled) == [false, true])

        terminal.feed(text: "hello pane")
        terminal.selectAll(nil)
        menu.update()
        #expect(menu.items.map(\.isEnabled) == [true, true])
    }

    /// The client's output is drawn until it leaves the alternate screen; nothing after, in that read or a later one.
    @Test(arguments: ControlRoomScreenFreeze.leaveSequences)
    func aLeftScreenFreezesThePane(sequence: [UInt8]) {
        var screen = ControlRoomScreenFreeze()
        #expect(screen.pass(Array("one".utf8)[...]) == Array("one".utf8))
        #expect(screen.pass((Array("two".utf8) + sequence + Array("[exited]".utf8))[...]) == Array("two".utf8))
        #expect(screen.isFrozen)
        #expect(screen.pass(Array("three".utf8)[...]).isEmpty)
    }

    /// A sequence split across two reads, at every place: the first read's possible start waits for the second.
    @Test(arguments: ControlRoomScreenFreeze.leaveSequences)
    func aSplitSequenceStillFreezes(sequence: [UInt8]) {
        for cut in 1..<sequence.count {
            var screen = ControlRoomScreenFreeze()
            let first = screen.pass((Array("abc".utf8) + sequence[..<cut])[...])
            let second = screen.pass((Array(sequence[cut...]) + Array("[exited]".utf8))[...])
            #expect(first + second == Array("abc".utf8), "cut at \(cut)")
            #expect(screen.isFrozen)
        }
    }

    /// Other escapes pass whole, even split where a sequence could have begun: what was held comes with the next read.
    @Test func otherEscapesPassWhole() {
        let input = Array("a\u{1B}[?1000h\u{1B}[?1049h\u{1B}[?25lb\u{1B}[?47h".utf8)
        for cut in [3, 9, 12, 17] {
            var screen = ControlRoomScreenFreeze()
            let output = screen.pass(input[..<cut]) + screen.pass(input[cut...])
            #expect(output == input, "cut at \(cut)")
            #expect(!screen.isFrozen)
        }
    }

    /// How tmux 3.8a ends a client, captured from real clients: the last screen's bytes (some resets that change
    /// nothing on screen at their end), then the ending from the clear on.
    nonisolated struct TmuxEnding: Sendable, CustomTestStringConvertible {
        let name: String
        let lastScreen: [UInt8]
        let ending: [UInt8]
        var testDescription: String { name }
    }

    nonisolated static let tmuxEndings = [
        // `-f /dev/null`, `kill-session`.
        TmuxEnding(
            name: "plain",
            lastScreen: Array("hello pane\u{1B}[1;24r\u{1B}(B\u{1B}[m\u{1B}[?1l\u{1B}>".utf8),
            ending: Array(("\u{1B}[H\u{1B}[2J\u{1B}[?12l\u{1B}[?25h\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l\u{1B}[?1006l"
                + "\u{1B}[?1005l\u{1B}[?2004l\u{1B}[?1004l\u{1B}[?1049l\u{1B}[23;0;0t\u{1B}[?2031l[exited]\r\n").utf8)),
        // Workdeck's configuration (extended keys: `ESC [ > 4 m` before the leave), `kill-session`.
        TmuxEnding(
            name: "Workdeck's tmux, killed",
            lastScreen: Array(("hello pane\u{1B}[K\r\n\u{1B}[K\u{1B}[?12l\u{1B}[?25h\u{1B}[1;11H\u{1B}[?25l\u{1B}[?12l"
                + "\u{1B}[?25h\u{1B}[1;24r\u{1B}(B\u{1B}[m\u{1B}[?1l\u{1B}>").utf8),
            ending: Array(("\u{1B}[H\u{1B}[2J\u{1B}[?12l\u{1B}[?25h\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l\u{1B}[?1006l"
                + "\u{1B}[?1005l\u{1B}[?2004l\u{1B}[?1004l\u{1B}[>4m\u{1B}[?1049l\u{1B}[23;0;0t\u{1B}[?2031l[exited]\r\n").utf8)),
        // Workdeck's configuration with a session that set a cursor shape (`ESC [ 2 SP q` after the clear), detached.
        TmuxEnding(
            name: "Workdeck's tmux, detached, cursor shape",
            lastScreen: Array(("hello pane\u{1B}[K\u{1B}[?12l\u{1B}[?25h\u{1B}[5 q\u{1B}[1;11H\u{1B}[?25l\u{1B}[?12l"
                + "\u{1B}[?25h\u{1B}[5 q\u{1B}[1;24r\u{1B}(B\u{1B}[m\u{1B}[?1l\u{1B}>").utf8),
            ending: Array(("\u{1B}[H\u{1B}[2J\u{1B}[2 q\u{1B}[?12l\u{1B}[?25h\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l"
                + "\u{1B}[?1006l\u{1B}[?1005l\u{1B}[?2004l\u{1B}[?1004l\u{1B}[>4m\u{1B}[?1049l\u{1B}[23;0;0t\u{1B}[?2031l"
                + "[detached (from session p)]\r\n").utf8)),
        // Workdeck's configuration, the client answering tmux's queries as SwiftTerm does (`ESC [ ? 69 l` before the
        // leave), killed.
        TmuxEnding(
            name: "Workdeck's tmux, answered, killed",
            lastScreen: Array(("\u{1B}[?2026h\u{1B}[H\u{1B}[J\u{1B}[?25l\u{1B}[?2026lend\u{1B}[1;24r\u{1B}(B\u{1B}[m"
                + "\u{1B}[?1l\u{1B}>").utf8),
            ending: Array(("\u{1B}[H\u{1B}[2J\u{1B}[2 q\u{1B}[?12l\u{1B}[?25h\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l"
                + "\u{1B}[?1006l\u{1B}[?1005l\u{1B}[?2004l\u{1B}[?1004l\u{1B}[>4m\u{1B}[?69l\u{1B}[?1049l\u{1B}[23;0;0t"
                + "\u{1B}[?2031l[exited]\r\n").utf8)),
        // The same, the server killed.
        TmuxEnding(
            name: "Workdeck's tmux, answered, server killed",
            lastScreen: Array(("hello pane\u{1B}[?2026h\u{1B}[?25l\u{1B}[?12l\u{1B}[?25h\u{1B}[5 q\u{1B}[?2026l"
                + "\u{1B}[1;24r\u{1B}(B\u{1B}[m\u{1B}[?1l\u{1B}>").utf8),
            ending: Array(("\u{1B}[H\u{1B}[2J\u{1B}[2 q\u{1B}[?12l\u{1B}[?25h\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l"
                + "\u{1B}[?1006l\u{1B}[?1005l\u{1B}[?2004l\u{1B}[?1004l\u{1B}[>4m\u{1B}[?69l\u{1B}[?1049l\u{1B}[23;0;0t"
                + "\u{1B}[?2031l[server exited]\r\n").utf8)),
        // The same, the client sent SIGTERM (a pane that closes).
        TmuxEnding(
            name: "Workdeck's tmux, answered, client terminated",
            lastScreen: Array(("\u{1B}[K\r\n\u{1B}[K\u{1B}[?12l\u{1B}[?25h\u{1B}[5 q\u{1B}[1;11H\u{1B}[?2026l\u{1B}[1;24r"
                + "\u{1B}(B\u{1B}[m\u{1B}[?1l\u{1B}>").utf8),
            ending: Array(("\u{1B}[H\u{1B}[2J\u{1B}[2 q\u{1B}[?12l\u{1B}[?25h\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l"
                + "\u{1B}[?1006l\u{1B}[?1005l\u{1B}[?2004l\u{1B}[?1004l\u{1B}[>4m\u{1B}[?69l\u{1B}[?1049l\u{1B}[23;0;0t"
                + "\u{1B}[?2031l[terminated]\r\n").utf8)),
    ]

    /// tmux clears the screen before it leaves the alternate one: the pane stops at that clear, wherever two reads
    /// split the ending, and when every byte is a read of its own.
    @Test(arguments: tmuxEndings)
    func tmuxsEndingStopsThePaneAtItsClear(_ tmux: TmuxEnding) {
        let input = tmux.lastScreen + tmux.ending
        for cut in 0...input.count {
            var screen = ControlRoomScreenFreeze()
            let output = screen.pass(input[..<cut]) + screen.pass(input[cut...])
            #expect(output == tmux.lastScreen, "cut at \(cut)")
            #expect(screen.isFrozen)
        }
        var screen = ControlRoomScreenFreeze()
        let output = input.indices.flatMap { screen.pass(input[$0...$0]) }
        #expect(output == tmux.lastScreen, "one byte a read")
        #expect(screen.isFrozen)
    }

    /// A clear that a redraw follows (tmux on attach or a resize), with text or a control character after its escape
    /// sequences, is drawn, wherever the reads split it.
    @Test func aRedrawsClearIsDrawn() {
        let input = Array(("one\u{1B}[H\u{1B}[2J\u{1B}[?25lredrawn\u{1B}[H\u{1B}[2J\u{1B}[?1049htwo"
            + "\u{1B}[H\u{1B}[2J\u{1B}[2 q\u{1B}]10;?\u{1B}\\\u{1B}[>4m\r\nthree").utf8)
        for cut in 0...input.count {
            var screen = ControlRoomScreenFreeze()
            let output = screen.pass(input[..<cut]) + screen.pass(input[cut...])
            #expect(output == input, "cut at \(cut)")
            #expect(!screen.isFrozen)
        }
    }

    /// A clear followed by an escape sequence that never ends is drawn once it is longer than an ending can be.
    @Test func anEndlessSequenceAfterAClearIsDrawn() {
        let input = Array("a".utf8) + ControlRoomScreenFreeze.clear + Array("\u{1B}]0;".utf8)
            + Array(repeating: UInt8(ascii: "x"), count: ControlRoomScreenFreeze.holdLimit)
        var screen = ControlRoomScreenFreeze()
        #expect(screen.pass(input[...]) == input)
        #expect(!screen.isFrozen)
    }

    /// With a button held, a wheel over tmux's alternate screen (its mouse on) sends nothing to the client: SwiftTerm's
    /// Alternate Scroll Mode would turn it into ↑↓ keys for the agent. Without a button it goes to tmux, as a report.
    @Test func aWheelWhileAButtonIsHeldSendsNothing() async throws {
        let terminal = ControlRoomTerminal()
        let window = Self.window(holding: terminal)
        defer { window.close() }
        let sent = SentBytes()
        terminal.terminalDelegate = sent
        terminal.feed(text: "\u{1B}[?1049h\u{1B}[?1000h\u{1B}[?1002h\u{1B}[?1006h")

        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: 20, y: 100), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        func wheel() throws -> NSEvent {
            let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3,
                                              wheel2: 0, wheel3: 0))
            return try #require(NSEvent(cgEvent: scroll))
        }
        terminal.mouseDown(with: try event(.leftMouseDown))
        terminal.scrollWheel(with: try wheel())
        await ControlRoomHosting.poll(timeout: .milliseconds(300)) { !sent.bytes.isEmpty }
        #expect(sent.bytes.isEmpty)
        terminal.mouseUp(with: try event(.leftMouseUp))

        terminal.scrollWheel(with: try wheel())
        let reported = await Self.waitFor { String(decoding: sent.bytes, as: UTF8.self).contains("\u{1B}[<6") }
        #expect(reported, "a wheel without a button did not reach tmux within 10 s")
    }

    /// A plain click reaches the chat when it asks for the mouse, as in a terminal: an agent's menu (Claude Code's
    /// questions) takes clicks. The pane handles the click first and SwiftTerm then sends its press and release at the
    /// click's cell. A drag stays the pane's selection, a click with a modifier stays the pane's, and a chat that does
    /// not ask for the mouse gets nothing.
    @Test func aPlainClickReachesTheChatADragDoesNot() async throws {
        let terminal = ControlRoomTerminal()
        let window = Self.window(holding: terminal)
        defer { window.close() }
        let sent = SentBytes()
        terminal.terminalDelegate = sent
        func text() -> String { String(decoding: sent.bytes, as: UTF8.self) }

        func event(_ type: NSEvent.EventType, x: CGFloat = 20, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: x, y: 100), modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        func click(x: CGFloat = 20, modifiers: NSEvent.ModifierFlags = []) throws {
            terminal.mouseDown(with: try event(.leftMouseDown, x: x, modifiers: modifiers))
            terminal.mouseUp(with: try event(.leftMouseUp, x: x, modifiers: modifiers))
        }
        func expectNothingSent(_ comment: Comment) async {
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { !sent.bytes.isEmpty }
            #expect(sent.bytes.isEmpty, comment)
        }

        try click()
        await expectNothingSent("a click reached a chat that does not ask for the mouse")
        // tmux asks for the mouse, SGR, as it does for Claude Code.
        terminal.feed(text: "\u{1B}[?1049h\u{1B}[?1000h\u{1B}[?1002h\u{1B}[?1006h")
        terminal.mouseDown(with: try event(.leftMouseDown, x: 20))
        terminal.mouseDragged(with: try event(.leftMouseDragged, x: 120))
        terminal.mouseUp(with: try event(.leftMouseUp, x: 120))
        await expectNothingSent("a drag reached the chat")
        #expect(terminal.selectionActive, "a drag did not select")
        try click(modifiers: .command)
        await expectNothingSent("a ⌘-click reached the chat")

        try click(x: 120)
        let reached = await Self.waitFor { text().hasSuffix("m") && text().contains("M") }
        #expect(reached, "a plain click did not reach the chat within 10 s: \(text().debugDescription)")
        // One press and its release, at the same cell.
        let reports = text().split(separator: "\u{1B}").map { String($0) }
        #expect(reports.count == 2, "\(reports)")
        if reports.count == 2 {
            #expect(reports[0].hasPrefix("[<0;") && reports[0].hasSuffix("M"), "\(reports)")
            #expect(reports[1] == String(reports[0].dropLast()) + "m", "\(reports)")
        }
        #expect(terminal.allowMouseReporting)
    }

    /// The client cannot read the pasteboard: an OSC 52 read (ended by ST or BEL) gets no answer from the pane. With
    /// content to give, the same read is answered, so the recorder sees an answer when there is one.
    @Test func thePaneAnswersNoPasteboardRead() async {
        let terminal = ControlRoomTerminal()
        let window = Self.window(holding: terminal)
        defer { window.close() }
        let sent = SentBytes()
        sent.pasteboard = { [weak terminal] source in terminal?.clipboardRead(source: source) }
        terminal.terminalDelegate = sent
        terminal.feed(text: "\u{1B}]52;c;?\u{1B}\\")
        terminal.feed(text: "\u{1B}]52;c;?\u{07}")
        await ControlRoomHosting.poll(timeout: .milliseconds(500)) { !sent.bytes.isEmpty }
        #expect(sent.bytes.isEmpty)

        sent.pasteboard = { _ in Data("x".utf8) }
        terminal.feed(text: "\u{1B}]52;c;?\u{1B}\\")
        let answered = await Self.waitFor { String(decoding: sent.bytes, as: UTF8.self).contains("\u{1B}]52;c;eA==") }
        #expect(answered, "a read with content to give was not answered within 10 s")
    }

    /// `focusRequested` gives the pane the keyboard once, after SwiftUI's update, and the pane says so; a request that
    /// stays on does not take the keyboard back after it left. No tmux: the client is `/usr/bin/true`, which ends at once.
    @Test func aFocusRequestGivesThePaneTheKeyboardOnce() async {
        let model = PaneModel()
        model.focusRequested = true
        let host = NSHostingView(rootView: PaneHost(model: model, tmux: URL(filePath: "/usr/bin/true"), socketName: "workdeck"))
        let window = Self.window(holding: host)
        defer { window.close() }

        let focused = await Self.waitFor { window.firstResponder is ControlRoomTerminal && model.focus == [true] }
        #expect(focused, "the pane did not take the keyboard within 10 s")
        window.makeFirstResponder(nil)
        await Self.waitFor { model.focus == [true, false] }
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
        let answered = await Self.waitFor { model.focus == [false] }
        #expect(answered, "the refused request was not answered within 10 s")
        #expect(!(window.firstResponder is ControlRoomTerminal))
    }

    /// Gives the keyboard to no pane.
    private final class RefusingWindow: KeyWindow {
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

    /// Key whatever the app and the other tests' windows do, as `ControlRoomHosting`'s keyboard window.
    private class KeyWindow: OffscreenWindow {
        override var canBecomeKey: Bool {
            true
        }

        override var isKeyWindow: Bool {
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

/// What a terminal sends to its client, in place of the pane's own delegate.
@MainActor
private final class SentBytes: TerminalViewDelegate {
    var bytes: [UInt8] = []
    /// The answer to an OSC 52 read; `nil` sends none.
    var pasteboard: (TerminalView) -> Data? = { _ in nil }

    func clipboardRead(source: TerminalView) -> Data? {
        pasteboard(source)
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        bytes += data
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

extension ControlRoomTerminalTests {
    /// With a real tmux on a server of the test's own, with Workdeck's configuration (`WorkdeckTmux.configuration`
    /// written to a temporary file) but never Workdeck's `workdeck` socket, killed at the end of each test. Skipped
    /// without tmux.
    @MainActor
    @Suite(.serialized, .enabled(if: WorkdeckTmuxController.installedTmux() != nil))
    struct RealTmux {
        let tmux = WorkdeckTmuxController.installedTmux() ?? URL(filePath: "/opt/homebrew/bin/tmux")
        let socket = "workdeck-test-" + String(format: "%08x", UInt32.random(in: .min ... .max))
        let session = "pane-test"
        /// Holds the server's configuration; removed with the server.
        let folder = makeTemporaryDirectory()

        /// A tmux call on the test's server; `-N` so it never starts one.
        private func call(_ command: [String]) -> TmuxCallResult? {
            TmuxSessions.runProcess(WorkdeckTmux.clientArguments(tmux, command, socketName: socket))
        }

        /// Starts the test's server, with Workdeck's configuration, and a session running `command`.
        private func startSession(running command: String = "printf 'hello pane'; sleep 30") throws {
            #expect(socket != WorkdeckTmux.socketName)
            let configuration = folder.appending(path: "tmux.conf")
            try WorkdeckTmux.configuration.write(to: configuration, atomically: true, encoding: .utf8)
            let start = ["/usr/bin/env", "-u", "TMUX", "-u", "TMUX_TMPDIR", tmux.path, "-u", "-L", socket,
                         "-f", configuration.path, "new-session", "-d", "-s", session, "-x", "80", "-y", "24", command]
            let result = try #require(TmuxSessions.runProcess(start))
            try #require(result.status == 0, "the test's tmux session did not start")
        }

        /// Ends the test's server and removes its socket, which tmux leaves behind (every call drops `TMUX_TMPDIR`, so
        /// it is under `/tmp`).
        private func killServer() {
            _ = call(["kill-server"])
            try? FileManager.default.removeItem(at: folder)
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

            let shown = await ControlRoomTerminalTests.waitFor { text(of: terminal).contains("hello pane") }
            #expect(shown, "the pane did not show its session within 10 s")
            #expect(clientCount == 1)

            terminal.terminate()
            await ControlRoomTerminalTests.waitFor { ended }
        }

        /// The client is as large as the pane, before and after the pane is resized (tmux 3.8 also takes SwiftTerm's
        /// in-band size report; `thePseudoTerminalFollowsThePanesSize` covers the pseudo-terminal's own size).
        @Test func theClientFollowsThePanesSize() async throws {
            defer { killServer() }
            try startSession()
            let terminal = ControlRoomTerminal()
            let window = ControlRoomTerminalTests.window(holding: terminal)
            defer { window.close() }
            terminal.attach(ControlRoomPaneClient.command(tmux: tmux, session: session, socketName: socket),
                            environment: ControlRoomPaneClient.environment(ProcessInfo.processInfo.environment))
            func clientSize() -> String? {
                call(["list-clients", "-F", "#{client_width}x#{client_height}"])?.output
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            func paneSize() -> String {
                "\(terminal.terminalDimensions.cols)x\(terminal.terminalDimensions.rows)"
            }
            let sized = await ControlRoomTerminalTests.waitFor { clientSize() == paneSize() }
            try #require(sized, "the client did not take the pane's size within 10 s")

            let before = paneSize()
            window.setContentSize(CGSize(width: 900, height: 540))
            let resized = await ControlRoomTerminalTests.waitFor { paneSize() != before && clientSize() == paneSize() }
            #expect(resized, "the client did not follow the resize within 10 s (\(before) → \(paneSize()))")
        }

        /// What is typed in the pane reaches the session (here `cat`, whose terminal echoes it).
        @Test func whatIsTypedReachesTheSession() async throws {
            defer { killServer() }
            try startSession(running: "cat")
            let terminal = ControlRoomTerminal()
            let window = ControlRoomTerminalTests.window(holding: terminal)
            defer { window.close() }
            terminal.attach(ControlRoomPaneClient.command(tmux: tmux, session: session, socketName: socket),
                            environment: ControlRoomPaneClient.environment(ProcessInfo.processInfo.environment))
            let attached = await ControlRoomTerminalTests.waitFor { clientCount == 1 }
            try #require(attached, "the pane's client did not attach within 10 s")

            terminal.send(txt: "typed in the pane\r")
            let echoed = await ControlRoomTerminalTests.waitFor { text(of: terminal).contains("typed in the pane") }
            #expect(echoed, "the typing did not reach the session within 10 s")
        }

        /// A click in the pane reaches a program that asks for the mouse, through tmux with Workdeck's configuration
        /// (mouse on): its press and its release, as an agent's menu needs them.
        @Test func aClickReachesAProgramThatAsksForTheMouse() async throws {
            defer { killServer() }
            let input = folder.appending(path: "input")
            try startSession(running: "printf '\\033[?1000h\\033[?1006h'; stty raw -echo; cat > '\(input.path)'")
            let terminal = ControlRoomTerminal()
            let window = ControlRoomTerminalTests.window(holding: terminal)
            defer { window.close() }
            terminal.attach(ControlRoomPaneClient.command(tmux: tmux, session: session, socketName: socket),
                            environment: ControlRoomPaneClient.environment(ProcessInfo.processInfo.environment))
            func paneAsksForTheMouse() -> Bool {
                call(["list-panes", "-t", "=" + session, "-F", "#{mouse_standard_flag}#{mouse_sgr_flag}"])?.output
                    .trimmingCharacters(in: .whitespacesAndNewlines) == "11"
            }
            let ready = await ControlRoomTerminalTests.waitFor {
                clientCount == 1 && paneAsksForTheMouse() && terminal.currentMouseMode != .off
            }
            try #require(ready, "the client did not attach with the mouse on within 10 s: clients \(String(describing: clientCount)), pane \(String(describing: call(["list-panes", "-t", "=" + session, "-F", "#{mouse_standard_flag}#{mouse_sgr_flag}"]).map { $0.output + " " + String($0.status) })), pane terminal \(terminal.currentMouseMode)")

            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: 40, y: 200), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1
                ))
                if type == .leftMouseDown {
                    terminal.mouseDown(with: event)
                } else {
                    terminal.mouseUp(with: event)
                }
            }
            func received() -> String { (try? String(contentsOf: input, encoding: .utf8)) ?? "" }
            let clicked = await ControlRoomTerminalTests.waitFor {
                received().contains("\u{1B}[<0;") && received().hasSuffix("m")
            }
            #expect(clicked, "the program did not get the click within 10 s: \(received().debugDescription)")
            #expect(received().contains("M\u{1B}[<0;"), "no press before the release: \(received().debugDescription)")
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
            let attached = await ControlRoomTerminalTests.waitFor { clientCount == 1 }
            try #require(attached, "the pane's client did not attach within 10 s")

            terminal.terminate()
            let didEnd = await ControlRoomTerminalTests.waitFor { ended }
            #expect(didEnd, "onProcessEnd did not fire within 10 s")
            #expect(clientCount == 0)
            #expect(hasSession)
        }

        /// A client that ends (its session killed) or is detached keeps the chat's last screen: tmux's ending (with
        /// Workdeck's configuration and a cursor shape the session set) and its `[exited]` or `[detached …]` line are
        /// not drawn.
        @Test(arguments: [["kill-session", "-t", "=pane-test"], ["detach-client", "-s", "=pane-test"]])
        func anEndedClientLeavesTheLastScreen(end: [String]) async throws {
            defer { killServer() }
            try startSession(running: "printf '\\033[5 q'; printf 'hello pane'; sleep 30")
            let terminal = ControlRoomTerminal()
            var ended = false
            terminal.onProcessEnd = { ended = true }
            let window = ControlRoomTerminalTests.window(holding: terminal)
            defer { window.close() }
            terminal.attach(ControlRoomPaneClient.command(tmux: tmux, session: session, socketName: socket),
                            environment: ControlRoomPaneClient.environment(ProcessInfo.processInfo.environment))
            let shown = await ControlRoomTerminalTests.waitFor { text(of: terminal).contains("hello pane") }
            try #require(shown, "the pane did not show its session within 10 s")

            _ = call(end)
            let didEnd = await ControlRoomTerminalTests.waitFor { ended }
            #expect(didEnd, "the client did not end within 10 s")
            let last = text(of: terminal)
            #expect(last.contains("hello pane"))
            #expect(!last.contains("[exited]"))
            #expect(!last.contains("[detached"))
            #expect(!last.contains("[server exited]"))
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
            let attached = await ControlRoomTerminalTests.waitFor { clientCount == 1 }
            try #require(attached, "the pane's client did not attach within 10 s")
            // Held here, so only `dismantleNSView` can end the client, not the view's deallocation.
            let held = try #require(Self.terminal(in: host))

            model.isShown = false
            let detached = await ControlRoomTerminalTests.waitFor { clientCount == 0 }
            #expect(detached, "the client did not end within 10 s")
            #expect(hasSession)
            #expect(held.superview == nil)
            // The client's end reached the view and went no further.
            let reaped = await ControlRoomTerminalTests.waitFor { !held.process.running && !held.process.windingDown }
            #expect(reaped, "the client was not reaped within 10 s")
            await ControlRoomHosting.poll(timeout: .milliseconds(300)) { model.ends > 0 }
            #expect(model.ends == 0)
        }

        private static func terminal(in view: NSView) -> ControlRoomTerminal? {
            (view as? ControlRoomTerminal) ?? view.subviews.lazy.compactMap(terminal(in:)).first
        }
    }
}
