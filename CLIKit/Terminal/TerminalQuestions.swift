import Darwin
import Foundation

/// Lines a command asks for: a question's answer, or a secret that is not shown.
nonisolated protocol TerminalAsking {
    /// Whether someone can answer.
    var isTerminal: Bool { get }
    /// The next line, seen as it is typed, also between `hide` and `show`; `nil` at the input's end.
    func line() -> String?
    /// The same without showing it. While `isUnfinished` and more is already there, the line's end does not end it: what a
    /// terminal wrapped is pasted with line breaks.
    func secret(isUnfinished: (String) -> Bool) -> String?
    /// Nothing typed shows from here to `show`, which drops what was typed and not read.
    func hide()
    func show()
}

/// Reads them from standard input. Echo is off from `hide` to `show`, or while a secret is read, and comes back on every way out:
/// the signal handlers of `TerminalRestore` have the attributes meanwhile.
nonisolated final class TerminalQuestions: TerminalAsking {
    /// How long the rest of a paste may take to come.
    static let pasteWait: Int32 = 1000

    private let input: Int32
    /// The attributes a signal must put back, or `nil`.
    private let arm: (termios?) -> Void
    /// The terminal's own attributes while nothing typed shows.
    private var original: termios?

    init(input: Int32 = STDIN_FILENO, arm: @escaping (termios?) -> Void = { attributes in
        guard let attributes else { return TerminalRestore.disarm() }
        TerminalRestore.install()
        TerminalRestore.arm(restoring: attributes)
    }) {
        self.input = input
        self.arm = arm
    }

    var isTerminal: Bool { isatty(input) == 1 }

    func line() -> String? {
        guard var original else { return readLine() }
        // What was typed before the question may be a password.
        tcflush(input, TCIFLUSH)
        tcsetattr(input, TCSANOW, &original)
        defer { setHidden(original) }
        return readLine()
    }

    private func readLine() -> String? {
        var bytes: [UInt8] = []
        while let byte = next() {
            if byte == UInt8(ascii: "\n") { return String(decoding: bytes, as: UTF8.self) }
            bytes.append(byte)
        }
        return bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self)
    }

    func secret(isUnfinished: (String) -> Bool) -> String? {
        guard let original else {
            hide()
            defer { show() }
            return self.original == nil ? nil : secret(isUnfinished: isUnfinished)
        }
        // Once more: a shell may have reset the terminal of a command that was stopped and goes on.
        setHidden(original)
        var (text, decoder) = ("", KeyDecoder())
        while let byte = next() {
            for key in decoder.feed([byte]) {
                switch key {
                case .character(let character): text.append(character)
                case .backspace: _ = text.popLast()
                case .controlC: return nil
                case .controlD where text.isEmpty: return nil
                case .enter where !(isUnfinished(text) && hasMore()): return text
                default: break
                }
            }
        }
        return nil
    }

    func hide() {
        var attributes = termios()
        guard original == nil, tcgetattr(input, &attributes) == 0 else { return }
        original = attributes
        arm(attributes)
        if !setHidden(attributes) { show() }
    }

    func show() {
        guard var attributes = original else { return }
        // The rest of a slow paste would be the shell's.
        tcflush(input, TCIFLUSH)
        tcsetattr(input, TCSANOW, &attributes)
        original = nil
        arm(nil)
    }

    /// Byte by byte: a terminal's own line holds 1024 bytes and cuts a longer one. Ctrl-C still ends the command.
    @discardableResult
    private func setHidden(_ attributes: termios) -> Bool {
        var hidden = attributes
        hidden.c_lflag &= ~tcflag_t(ECHO | ECHONL | ICANON)
        withUnsafeMutableBytes(of: &hidden.c_cc) { characters in
            characters[Int(VMIN)] = 1
            characters[Int(VTIME)] = 0
        }
        return tcsetattr(input, TCSANOW, &hidden) == 0
    }

    private func hasMore() -> Bool {
        var waiting = pollfd(fd: input, events: Int16(POLLIN), revents: 0)
        return poll(&waiting, 1, Self.pasteWait) > 0
    }

    private func next() -> UInt8? {
        var byte: UInt8 = 0
        while true {
            let count = read(input, &byte, 1)
            if count == 1 { return byte }
            if count < 0, errno == EINTR { continue }
            return nil
        }
    }
}
