import Darwin
import Foundation
import Testing
@testable import Workdeck

@MainActor
struct TerminalDeviceTests {
    /// Records what `SystemTerminal` asks of the system; the test process's own terminal is never touched.
    private final class FakeSystem {
        var attributes: termios?
        var setCalls: [termios] = []
        var written: [String] = []
        var flushes = 0
        var armed: [termios?] = []
        var windowSize: (columns: Int, rows: Int)?
        /// The input that arrives, one chunk per read; none left is a read that times out.
        var input: [[UInt8]] = []

        init(attributes: termios?) {
            self.attributes = attributes
        }

        var calls: SystemTerminal.Calls {
            SystemTerminal.Calls(
                getAttributes: { self.attributes },
                setAttributes: { self.setCalls.append($0); self.attributes = $0; return true },
                flushInput: { self.flushes += 1 },
                write: { self.written.append($0) },
                windowSize: { self.windowSize },
                read: { _ in self.input.isEmpty ? nil : self.input.removeFirst() },
                rawModeChanged: { self.armed.append($0) }
            )
        }
    }

    private static func cookedAttributes() -> termios {
        var attributes = termios()
        attributes.c_iflag = tcflag_t(ICRNL | IXON | BRKINT)
        attributes.c_oflag = tcflag_t(OPOST | ONLCR)
        attributes.c_lflag = tcflag_t(ICANON | ECHO | ISIG | IEXTEN | ECHOE)
        withUnsafeMutableBytes(of: &attributes.c_cc) { characters in
            characters[Int(VMIN)] = 4
            characters[Int(VTIME)] = 3
        }
        return attributes
    }

    private static func controlCharacter(_ attributes: termios, _ index: Int32) -> UInt8 {
        withUnsafeBytes(of: attributes.c_cc) { $0[Int(index)] }
    }

    @Test func rawModeFlags() {
        let raw = SystemTerminal.rawAttributes(from: Self.cookedAttributes())
        for flag in [ICANON, ECHO, ISIG, IEXTEN] {
            #expect(raw.c_lflag & tcflag_t(flag) == 0)
        }
        for flag in [IXON, ICRNL] {
            #expect(raw.c_iflag & tcflag_t(flag) == 0)
        }
        #expect(raw.c_oflag & tcflag_t(OPOST) != 0)
        #expect(raw.c_oflag & tcflag_t(ONLCR) != 0)
        #expect(raw.c_lflag & tcflag_t(ECHOE) != 0)
        #expect(Self.controlCharacter(raw, VMIN) == 1)
        #expect(Self.controlCharacter(raw, VTIME) == 0)
    }

    @Test func restoreIsIdempotentAndShowsTheCursor() throws {
        let system = FakeSystem(attributes: Self.cookedAttributes())
        let terminal: any TerminalDevice = SystemTerminal(calls: system.calls)

        try terminal.enterRawMode()
        #expect(system.setCalls.count == 1)
        #expect(system.setCalls[0].c_lflag & tcflag_t(ICANON) == 0)
        #expect(system.armed.count == 1)
        #expect(system.armed[0]?.c_lflag == Self.cookedAttributes().c_lflag)

        terminal.restore()
        terminal.restore()
        #expect(system.written == [ANSI.showCursor])
        #expect(system.setCalls.count == 2)
        #expect(system.setCalls[1].c_lflag == Self.cookedAttributes().c_lflag)
        #expect(system.setCalls[1].c_iflag == Self.cookedAttributes().c_iflag)
        #expect(system.armed.count == 2)
        #expect(system.armed[1] == nil)
    }

    /// The report may come in pieces and after typed keys; without an answer, or without raw mode, there is no column.
    @Test func cursorColumnAsksAndReadsTheReport() throws {
        let system = FakeSystem(attributes: Self.cookedAttributes())
        let terminal = SystemTerminal(calls: system.calls)
        #expect(terminal.cursorColumn(timeout: 100) == nil)
        #expect(system.written.isEmpty)

        try terminal.enterRawMode()
        system.input = [Array("x\u{1B}[2".utf8), Array("4;17R".utf8)]
        #expect(terminal.cursorColumn(timeout: 1000) == 17)
        #expect(system.written == [ANSI.reportCursorPosition])
        system.input = []
        #expect(terminal.cursorColumn(timeout: 100) == nil)
        // An interrupted read is asked again; a report cut off by the time running out gives no column.
        system.input = [[], Array("\u{1B}[3;9R".utf8)]
        #expect(terminal.cursorColumn(timeout: 1000) == 9)
        system.input = [Array("\u{1B}[3;".utf8)]
        #expect(terminal.cursorColumn(timeout: 100) == nil)
    }

    @Test func cursorReportParsing() {
        func column(_ text: String) -> Int? { SystemTerminal.cursorColumn(inReport: Array(text.utf8)) }
        #expect(column("\u{1B}[1;1R") == 1)
        #expect(column("ab\u{1B}[A\u{1B}[30;120R") == 120)
        #expect(column("\u{1B}[24;") == nil)
        #expect(column("\u{1B}[24;0R") == nil)
        #expect(column("\u{1B}[;5R") == nil)
        #expect(column("[24;5R") == nil)
    }

    @Test func restoreWithoutRawModeDoesNothing() {
        let system = FakeSystem(attributes: Self.cookedAttributes())
        SystemTerminal(calls: system.calls).restore()
        #expect(system.written.isEmpty)
        #expect(system.setCalls.isEmpty)
    }

    @Test func reenteringRawModeKeepsTheFirstAttributes() throws {
        let system = FakeSystem(attributes: Self.cookedAttributes())
        let terminal = SystemTerminal(calls: system.calls)
        try terminal.enterRawMode()
        terminal.restore()
        // A child left the terminal in another mode.
        system.attributes?.c_lflag = 0
        try terminal.enterRawMode()
        terminal.restore()
        #expect(system.setCalls.count == 4)
        #expect(system.setCalls[3].c_lflag == Self.cookedAttributes().c_lflag)
        #expect(system.written == [ANSI.showCursor, ANSI.showCursor])
    }

    @Test func enterRawModeFailsWithoutATerminal() {
        let system = FakeSystem(attributes: nil)
        let terminal = SystemTerminal(calls: system.calls)
        #expect(throws: TerminalDeviceError.notATerminal) { try terminal.enterRawMode() }
        terminal.restore()
        #expect(system.written.isEmpty)
        #expect(system.armed.isEmpty)
    }

    @Test func sizeFallsBackTo80By24() {
        let system = FakeSystem(attributes: nil)
        let terminal = SystemTerminal(calls: system.calls)
        #expect(terminal.size == (80, 24))
        system.windowSize = (120, 0)
        #expect(terminal.size == (120, 24))
        system.windowSize = (100, 40)
        #expect(terminal.size == (100, 40))
    }

    /// `kill -INT` and `kill -QUIT` restore too: raw mode turns the keys off, not the signals.
    @Test func restoreCoversInterruptAndQuit() {
        for number in [SIGTERM, SIGHUP, SIGINT, SIGQUIT, SIGSEGV, SIGABRT] {
            #expect(TerminalRestore.signals.contains(number))
        }
    }

    @Test func writesAndFlushesThroughTheSystem() {
        let system = FakeSystem(attributes: nil)
        let terminal = SystemTerminal(calls: system.calls)
        terminal.write(ANSI.hideCursor)
        #expect(terminal.flushInput() == false)
        #expect(system.written == [ANSI.hideCursor])
        #expect(system.flushes == 1)
    }

    /// A flush reads what is pending first, so a Ctrl-C typed during a wait is still seen; then the rest is dropped.
    @Test func aFlushSaysWhetherACtrlCWasTyped() {
        let system = FakeSystem(attributes: nil)
        let terminal = SystemTerminal(calls: system.calls)
        system.input = [Array("ab".utf8), [], [0x03, 0x0D]]
        #expect(terminal.flushInput())
        #expect(system.input.isEmpty)
        #expect(system.flushes == 1)
        system.input = [Array("\r\u{1B}[A".utf8)]
        #expect(terminal.flushInput() == false)
        #expect(system.flushes == 2)
    }
}
