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
        terminal.flushInput()
        #expect(system.written == [ANSI.hideCursor])
        #expect(system.flushes == 1)
    }
}
