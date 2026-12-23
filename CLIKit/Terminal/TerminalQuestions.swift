import Darwin
import Foundation

/// Lines a command asks for: a question's answer, or a secret that is not shown.
nonisolated protocol TerminalAsking {
    /// Whether someone can answer.
    var isTerminal: Bool { get }
    /// The next line as it is typed; `nil` at the input's end.
    func line() -> String?
    /// The same without showing it. While `isUnfinished` and more is already there, the line's end does not end it: what a
    /// terminal wrapped is pasted with line breaks.
    func secret(isUnfinished: (String) -> Bool) -> String?
}

/// Reads them from standard input. Echo is off only while a secret is read, and comes back on every way out: the signal
/// handlers of `TerminalRestore` have the attributes meanwhile.
nonisolated struct TerminalQuestions: TerminalAsking {
    /// How long the rest of a paste may take to come.
    static let pasteWait: Int32 = 300

    var input = STDIN_FILENO
    /// The attributes a signal must put back, or `nil`.
    var arm: (termios?) -> Void = { attributes in
        guard let attributes else { return TerminalRestore.disarm() }
        TerminalRestore.install()
        TerminalRestore.arm(restoring: attributes)
    }

    var isTerminal: Bool { isatty(input) == 1 }

    func line() -> String? {
        var bytes: [UInt8] = []
        while let byte = next() {
            if byte == UInt8(ascii: "\n") { return String(decoding: bytes, as: UTF8.self) }
            bytes.append(byte)
        }
        return bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self)
    }

    func secret(isUnfinished: (String) -> Bool) -> String? {
        var original = termios()
        guard tcgetattr(input, &original) == 0 else { return nil }
        // Byte by byte: a terminal's own line holds 1024 bytes and cuts a longer one. Ctrl-C still ends the command.
        var hidden = original
        hidden.c_lflag &= ~tcflag_t(ECHO | ECHONL | ICANON)
        withUnsafeMutableBytes(of: &hidden.c_cc) { characters in
            characters[Int(VMIN)] = 1
            characters[Int(VTIME)] = 0
        }
        arm(original)
        defer {
            tcsetattr(input, TCSANOW, &original)
            arm(nil)
        }
        guard tcsetattr(input, TCSANOW, &hidden) == 0 else { return nil }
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
