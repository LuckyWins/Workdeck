import Foundation

/// A key the view understands (spec §5).
nonisolated enum TerminalKey: Equatable, Sendable {
    case character(Character)
    case enter
    case escape
    case tab
    case shiftTab
    case backspace
    case up
    case down
    case left
    case right
    case pageUp
    case pageDown
    case home
    case end
    case controlA
    case controlC
    case controlD
}

/// Turns the bytes read from a raw-mode terminal into keys. A sequence or a UTF-8 character split across reads waits
/// for the rest. A lone Escape also waits, since it may start a sequence: the caller flushes it after a short pause.
nonisolated struct KeyDecoder {
    private var pending: [UInt8] = []

    /// Whether an Escape waits for the bytes that would make it a sequence.
    var hasPendingEscape: Bool {
        pending.first == Self.escapeByte
    }

    mutating func feed(_ bytes: [UInt8]) -> [TerminalKey] {
        pending += bytes
        return decodePending()
    }

    /// The waiting Escape as a key. A sequence cut short (`ESC [ 1 ;`) is dropped whole, so it types nothing.
    mutating func flushPendingEscape() -> [TerminalKey] {
        guard hasPendingEscape else { return [] }
        // Whatever waits behind an Escape belongs to its unfinished sequence: `decodePending` stops only there.
        let isLoneEscape = pending.count == 1
        pending.removeAll()
        return isLoneEscape ? [.escape] : []
    }

    private static let escapeByte: UInt8 = 0x1B
    /// A sequence longer than this without its final byte is garbage, not a key.
    private static let longestSequence = 32

    private enum Step {
        /// The key, if any, and how many bytes it used.
        case decoded(TerminalKey?, length: Int)
        /// The bytes so far start something longer.
        case incomplete
    }

    private mutating func decodePending() -> [TerminalKey] {
        var keys: [TerminalKey] = []
        var index = 0
        while index < pending.count {
            switch Self.step(pending[index...]) {
            case .decoded(let key, let length):
                if let key { keys.append(key) }
                index += length
            case .incomplete:
                pending.removeFirst(index)
                return keys
            }
        }
        pending.removeAll()
        return keys
    }

    private static func step(_ bytes: ArraySlice<UInt8>) -> Step {
        let first = bytes[bytes.startIndex]
        switch first {
        case escapeByte: return escapeSequence(bytes)
        case 0x0D, 0x0A: return .decoded(.enter, length: 1)
        case 0x09: return .decoded(.tab, length: 1)
        case 0x7F, 0x08: return .decoded(.backspace, length: 1)
        case 0x01: return .decoded(.controlA, length: 1)
        case 0x03: return .decoded(.controlC, length: 1)
        case 0x04: return .decoded(.controlD, length: 1)
        case 0x00...0x1F: return .decoded(nil, length: 1)
        default: return character(bytes)
        }
    }

    private static func escapeSequence(_ bytes: ArraySlice<UInt8>) -> Step {
        let start = bytes.startIndex
        guard bytes.count > 1 else { return .incomplete }
        switch bytes[start + 1] {
        case UInt8(ascii: "["):
            return controlSequence(bytes)
        case UInt8(ascii: "O"):
            return singleShift(bytes)
        default:
            // Escape followed by anything else (another Escape, or Alt with a key): the Escape alone, then the rest.
            return .decoded(.escape, length: 1)
        }
    }

    /// `ESC O`, parameter bytes (a modifier, as in `ESC O 2 P` for Shift-F1), a final byte. Arrows and Home/End
    /// decode with their modifier ignored; any other key is dropped whole. A byte that is neither drops `ESC O` and
    /// what came after it, and is decoded on its own.
    private static func singleShift(_ bytes: ArraySlice<UInt8>) -> Step {
        let start = bytes.startIndex
        var index = start + 2
        while index < bytes.endIndex {
            let byte = bytes[index]
            switch byte {
            case 0x30...0x3F:
                index += 1
            case 0x40...0x7E:
                let key: TerminalKey? = switch byte {
                case UInt8(ascii: "A"): .up
                case UInt8(ascii: "B"): .down
                case UInt8(ascii: "C"): .right
                case UInt8(ascii: "D"): .left
                case UInt8(ascii: "H"): .home
                case UInt8(ascii: "F"): .end
                default: nil
                }
                return .decoded(key, length: index - start + 1)
            default:
                return .decoded(nil, length: index - start)
            }
        }
        return bytes.count > longestSequence ? .decoded(nil, length: bytes.count) : .incomplete
    }

    /// `ESC [`, parameter bytes, intermediate bytes, a final byte. Modifiers on arrows and Home/End are ignored;
    /// any other sequence is dropped whole.
    private static func controlSequence(_ bytes: ArraySlice<UInt8>) -> Step {
        let start = bytes.startIndex
        var index = start + 2
        while index < bytes.endIndex {
            let byte = bytes[index]
            switch byte {
            case 0x20...0x3F:
                index += 1
            case 0x40...0x7E:
                let parameters = String(decoding: bytes[(start + 2)..<index], as: UTF8.self)
                return .decoded(controlKey(final: byte, parameters: parameters), length: index - start + 1)
            default:
                // Not a sequence after all: drop what was read and decode this byte on its own.
                return .decoded(nil, length: index - start)
            }
        }
        return bytes.count > longestSequence ? .decoded(nil, length: bytes.count) : .incomplete
    }

    private static func controlKey(final: UInt8, parameters: String) -> TerminalKey? {
        switch final {
        case UInt8(ascii: "A"): return .up
        case UInt8(ascii: "B"): return .down
        case UInt8(ascii: "C"): return .right
        case UInt8(ascii: "D"): return .left
        case UInt8(ascii: "H"): return .home
        case UInt8(ascii: "F"): return .end
        case UInt8(ascii: "Z"): return .shiftTab
        case UInt8(ascii: "~"):
            switch parameters.split(separator: ";").first {
            case "1", "7": return .home
            case "4", "8": return .end
            case "5": return .pageUp
            case "6": return .pageDown
            default: return nil
            }
        default: return nil
        }
    }

    /// One UTF-8 encoded scalar; a byte that cannot start or continue one is dropped, and so is a scalar
    /// `CLIText.sanitized` drops (C1 and bidirectional controls), which never becomes a character.
    private static func character(_ bytes: ArraySlice<UInt8>) -> Step {
        let start = bytes.startIndex
        let length = switch bytes[start] {
        case 0x20...0x7E: 1
        case 0xC2...0xDF: 2
        case 0xE0...0xEF: 3
        case 0xF0...0xF4: 4
        default: 0
        }
        guard length > 0 else { return .decoded(nil, length: 1) }
        for offset in 1..<length {
            guard start + offset < bytes.endIndex else { return .incomplete }
            guard (0x80...0xBF).contains(bytes[start + offset]) else { return .decoded(nil, length: 1) }
        }
        guard let text = String(validating: bytes[start..<(start + length)], as: UTF8.self) else {
            return .decoded(nil, length: 1)
        }
        let kept = CLIText.sanitized(text)
        return .decoded(kept.isEmpty ? nil : .character(Character(kept)), length: length)
    }
}
