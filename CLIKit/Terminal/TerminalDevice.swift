import Darwin
import Foundation
import Synchronization

/// The terminal the view draws in and reads keys from, behind a protocol so the loop is tested with a fake.
nonisolated protocol TerminalDevice: AnyObject {
    /// Keys arrive byte by byte, unechoed, Ctrl-C included; output still turns `\n` into a new line.
    func enterRawMode() throws
    /// Puts back the attributes from before the first `enterRawMode()` and shows the cursor. Does nothing when raw
    /// mode is not on, so calling it twice is safe.
    func restore()
    /// Drops typed input not read yet; whether a Ctrl-C was among it, so the view can still quit on one typed while it
    /// waited.
    @discardableResult
    func flushInput() -> Bool
    func write(_ text: String)
    var size: (columns: Int, rows: Int) { get }
    /// The cursor's column, 1 at a line's start, asked of the terminal; `nil` when raw mode is off or no answer comes
    /// within `timeout` milliseconds. Keys typed meanwhile are dropped.
    func cursorColumn(timeout milliseconds: Int32) -> Int?
}

nonisolated enum TerminalDeviceError: Error, Equatable {
    /// Standard input is not a terminal.
    case notATerminal
    case rawModeRefused
}

/// The process's own terminal: keys and modes on standard input, the frame on standard output.
final class SystemTerminal: TerminalDevice {
    /// The system calls the terminal makes; tests pass fakes, so they never touch the real terminal.
    nonisolated struct Calls {
        var getAttributes: () -> termios?
        var setAttributes: (termios) -> Bool
        var flushInput: () -> Void
        var write: (String) -> Void
        var windowSize: () -> (columns: Int, rows: Int)?
        /// The input that arrives within the time, in milliseconds: empty when interrupted first (ask again), `nil`
        /// when none arrives or the input has ended.
        var read: (Int32) -> [UInt8]?
        /// Raw mode on, with the attributes a crash should put back, or off (`nil`).
        var rawModeChanged: (termios?) -> Void

        static var system: Calls {
            Calls(
                getAttributes: {
                    var attributes = termios()
                    return tcgetattr(STDIN_FILENO, &attributes) == 0 ? attributes : nil
                },
                setAttributes: { attributes in
                    var attributes = attributes
                    // In a background job (`bg` while `claude` was suspended) this stops on `SIGTTOU` until `fg`,
                    // then fails with `EINTR`; the second try succeeds.
                    while tcsetattr(STDIN_FILENO, TCSANOW, &attributes) != 0 {
                        guard errno == EINTR else { return false }
                    }
                    return true
                },
                flushInput: { _ = tcflush(STDIN_FILENO, TCIFLUSH) },
                write: { text in TerminalOutput.writeAll(Array(text.utf8)) },
                windowSize: {
                    var size = winsize()
                    guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0 else { return nil }
                    return (Int(size.ws_col), Int(size.ws_row))
                },
                read: { milliseconds in
                    var pending = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                    let ready = poll(&pending, 1, max(0, milliseconds))
                    if ready == -1, errno == EINTR { return [] }
                    guard ready > 0 else { return nil }
                    var buffer = [UInt8](repeating: 0, count: 64)
                    let count = Darwin.read(STDIN_FILENO, &buffer, buffer.count)
                    // A program that ran before may have left the terminal non-blocking.
                    if count == -1, errno == EINTR || errno == EAGAIN { return [] }
                    return count > 0 ? Array(buffer.prefix(count)) : nil
                },
                rawModeChanged: { attributes in
                    if let attributes {
                        TerminalRestore.arm(restoring: attributes)
                    } else {
                        TerminalRestore.disarm()
                    }
                }
            )
        }
    }

    private let calls: Calls
    /// The attributes before the first `enterRawMode()`: every restore goes back to these, so a child that left the
    /// terminal in another mode cannot make it stick.
    private var original: termios?
    private var isRaw = false

    init(calls: Calls = .system) {
        self.calls = calls
    }

    func enterRawMode() throws {
        guard let original = original ?? calls.getAttributes() else { throw TerminalDeviceError.notATerminal }
        self.original = original
        // Armed first and disarmed last, so a signal in between finds the terminal restorable.
        calls.rawModeChanged(original)
        guard calls.setAttributes(Self.rawAttributes(from: original)) else {
            if !isRaw { calls.rawModeChanged(nil) }
            throw TerminalDeviceError.rawModeRefused
        }
        isRaw = true
    }

    func restore() {
        guard isRaw, let original else { return }
        isRaw = false
        _ = calls.setAttributes(original)
        calls.write(ANSI.showCursor)
        calls.rawModeChanged(nil)
    }

    /// Reads what is pending without waiting (at most `flushReadLimit` reads), then drops whatever is left.
    @discardableResult
    func flushInput() -> Bool {
        var pending: [UInt8] = []
        for _ in 0..<Self.flushReadLimit {
            guard let bytes = calls.read(0) else { break }
            pending += bytes
        }
        calls.flushInput()
        var decoder = KeyDecoder()
        return decoder.feed(pending).contains(.controlC)
    }

    /// Enough reads for anything typed during a wait; a larger paste is dropped unread.
    private static let flushReadLimit = 256

    func write(_ text: String) {
        calls.write(text)
    }

    /// Asks with `ESC[6n` and reads until the report (`ESC[row;columnR`) or the time is up.
    func cursorColumn(timeout milliseconds: Int32) -> Int? {
        guard isRaw else { return nil }
        calls.write(ANSI.reportCursorPosition)
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, milliseconds)) * 1_000_000
        var reply: [UInt8] = []
        while reply.count < 1024 {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline, let bytes = calls.read(Int32((deadline - now) / 1_000_000)) else { return nil }
            reply += bytes
            if let column = Self.cursorColumn(inReport: reply) { return column }
        }
        return nil
    }

    /// The column of the first cursor position report (`ESC [ row ; column R`) in `bytes`, which may hold typed keys
    /// before it.
    nonisolated static func cursorColumn(inReport bytes: [UInt8]) -> Int? {
        let escape: UInt8 = 0x1B
        for start in bytes.indices where bytes[start] == escape {
            var index = start + 1
            guard index < bytes.count, bytes[index] == UInt8(ascii: "[") else { continue }
            index += 1
            func number() -> Int? {
                var value = 0
                var digits = 0
                while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]), digits < 6 {
                    value = value * 10 + Int(bytes[index] - UInt8(ascii: "0"))
                    digits += 1
                    index += 1
                }
                return digits > 0 ? value : nil
            }
            guard number() != nil, index < bytes.count, bytes[index] == UInt8(ascii: ";") else { continue }
            index += 1
            guard let column = number(), column > 0, index < bytes.count, bytes[index] == UInt8(ascii: "R") else { continue }
            return column
        }
        return nil
    }

    /// The window's size, 80×24 for what the terminal does not report.
    var size: (columns: Int, rows: Int) {
        let reported = calls.windowSize()
        let columns = reported?.columns ?? 0
        let rows = reported?.rows ?? 0
        return (columns > 0 ? columns : 80, rows > 0 ? rows : 24)
    }

    /// No line editing, echo, signal keys, Ctrl-V, flow control or CR→NL; reads return each byte as it comes.
    /// Output processing stays, so `\n` still starts a new line at the left edge.
    nonisolated static func rawAttributes(from attributes: termios) -> termios {
        var raw = attributes
        raw.c_iflag &= ~tcflag_t(BRKINT | ICRNL | INPCK | ISTRIP | IXON)
        raw.c_lflag &= ~tcflag_t(ICANON | ECHO | ISIG | IEXTEN)
        withUnsafeMutableBytes(of: &raw.c_cc) { characters in
            characters[Int(VMIN)] = 1
            characters[Int(VTIME)] = 0
        }
        return raw
    }
}

/// Writing to standard output with `write(2)`, also from a signal handler.
private nonisolated enum TerminalOutput {
    static func writeAll(_ bytes: [UInt8]) {
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            writeAll(base, count: buffer.count)
        }
    }

    /// Only `write`, `poll` and `errno`: safe in a signal handler.
    static func writeAll(_ base: UnsafePointer<UInt8>, count: Int) {
        var offset = 0
        while offset < count {
            let written = Darwin.write(STDOUT_FILENO, base + offset, count - offset)
            if written > 0 {
                offset += written
            } else if written < 0, errno == EINTR {
                continue
            } else if written < 0, errno == EAGAIN {
                var target = pollfd(fd: STDOUT_FILENO, events: Int16(POLLOUT), revents: 0)
                _ = poll(&target, 1, 100)
            } else {
                return
            }
        }
    }
}

/// Puts the terminal back when the process ends without the view's own restore: `exit`, `SIGTERM`, `SIGHUP` (an SSH
/// connection dropped), `SIGINT` and `SIGQUIT` sent with `kill` (raw mode turns the keys off) and crash signals.
/// Nothing happens until `install()`; after it, only while raw mode is on.
nonisolated enum TerminalRestore {
    /// `HereLauncher` ignores `SIGINT` and `SIGQUIT` while `claude` runs and puts these handlers back afterwards.
    static let signals: [Int32] = [SIGTERM, SIGHUP, SIGINT, SIGQUIT, SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGTRAP, SIGFPE]

    /// Prepares the storage the handlers read, registers an `atexit` restore and installs the signal handlers. Call
    /// it once when the view opens, before the first `enterRawMode()`; later calls do nothing.
    ///
    /// It saves no attributes itself: the ones to put back come from `arm(restoring:)`, which `SystemTerminal` calls
    /// with the attributes from before its first raw mode, every time it enters raw mode and before it does. Nothing
    /// reads them while disarmed, so a save here would only be overwritten, or, made after raw mode, would be raw.
    static func install() {
        guard !installed.exchange(true, ordering: .sequentiallyConsistent) else { return }
        // The handlers may not allocate or initialize anything, so every piece of storage they read is touched here,
        // before any handler exists.
        _ = armed.load(ordering: .sequentiallyConsistent)
        _ = savedAttributes
        _ = showCursorBytes.count
        atexit { TerminalRestore.restoreNow() }
        let onAlternateStack = installAlternateStack()
        for number in signals {
            var action = sigaction()
            action.__sigaction_u = __sigaction_u(__sa_handler: { TerminalRestore.handle($0) })
            sigemptyset(&action.sa_mask)
            action.sa_flags = onAlternateStack ? SA_ONSTACK : 0
            sigaction(number, &action, nil)
        }
    }

    /// Restores the saved attributes and shows the cursor if raw mode is on; at most once until raw mode is on again.
    /// The attributes only while `workdeck` is the foreground job: in the background, `tcsetattr` would stop it with
    /// `SIGTTOU` and would overwrite the settings of the shell that holds the terminal. Calls only async-signal-safe
    /// functions.
    static func restoreNow() {
        guard armed.exchange(false, ordering: .sequentiallyConsistent) else { return }
        if tcgetpgrp(STDIN_FILENO) == getpgrp() {
            tcsetattr(STDIN_FILENO, TCSANOW, savedAttributes)
        }
        TerminalOutput.writeAll(showCursorBytes.baseAddress!, count: showCursorBytes.count)
    }

    /// Raw mode is on: a crash puts `attributes` back.
    static func arm(restoring attributes: termios) {
        armed.store(false, ordering: .sequentiallyConsistent)
        savedAttributes.pointee = attributes
        armed.store(true, ordering: .sequentiallyConsistent)
    }

    /// Raw mode is off: the view restored the terminal itself, or handed it to a child.
    static func disarm() {
        armed.store(false, ordering: .sequentiallyConsistent)
    }

    private static let installed = Atomic<Bool>(false)
    private static let armed = Atomic<Bool>(false)
    // A signal handler can run on any thread at any moment, and can neither allocate nor take a lock, so the
    // attributes and the bytes it writes live in memory allocated once by `install()` (or `arm`), never freed, and
    // the attributes are written only while `armed` is false: hence `nonisolated(unsafe)`.
    private nonisolated(unsafe) static let savedAttributes = UnsafeMutablePointer<termios>.allocate(capacity: 1)
    private nonisolated(unsafe) static let showCursorBytes: UnsafeBufferPointer<UInt8> = {
        let bytes = Array(ANSI.showCursor.utf8)
        let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: bytes.count)
        _ = buffer.initialize(from: bytes)
        return UnsafeBufferPointer(buffer)
    }()

    /// Restores, then lets the signal do what it would have done: the default action, raised again.
    private static func handle(_ number: Int32) {
        restoreNow()
        signal(number, SIG_DFL)
        raise(number)
    }

    /// A stack of its own for the handlers on this thread, so a stack overflow's `SIGSEGV` can still restore.
    private static func installAlternateStack() -> Bool {
        var current = stack_t()
        guard sigaltstack(nil, &current) == 0 else { return false }
        if current.ss_flags & SS_DISABLE == 0 { return true }
        let size = Int(SIGSTKSZ)
        var stack = stack_t(ss_sp: UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16), ss_size: size, ss_flags: 0)
        return sigaltstack(&stack, nil) == 0
    }
}
