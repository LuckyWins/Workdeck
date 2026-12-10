import Foundation
import Testing
@testable import Workdeck

struct KeyDecoderTests {
    private func keys(_ bytes: [UInt8]) -> [TerminalKey] {
        var decoder = KeyDecoder()
        return decoder.feed(bytes)
    }

    @Test func decodesKeys() {
        #expect(keys([0x1B, 0x5B, 0x41]) == [.up])
        #expect(keys([0x1B, 0x5B, 0x42]) == [.down])
        #expect(keys([0x1B, 0x5B, 0x43]) == [.right])
        #expect(keys([0x1B, 0x5B, 0x44]) == [.left])
        #expect(keys([0x1B, 0x5B, 0x5A]) == [.shiftTab])
        #expect(keys([0x1B, 0x4F, 0x41]) == [.up])
        #expect(keys([0x1B, 0x4F, 0x42]) == [.down])
        #expect(keys([0x1B, 0x5B, 0x35, 0x7E]) == [.pageUp])
        #expect(keys([0x1B, 0x5B, 0x36, 0x7E]) == [.pageDown])
        #expect(keys([0x1B, 0x5B, 0x48]) == [.home])
        #expect(keys([0x1B, 0x5B, 0x46]) == [.end])
        #expect(keys([0x1B, 0x4F, 0x48]) == [.home])
        #expect(keys([0x1B, 0x5B, 0x31, 0x7E]) == [.home])
        #expect(keys([0x1B, 0x5B, 0x34, 0x7E]) == [.end])
        #expect(keys([0x0D]) == [.enter])
        #expect(keys([0x0A]) == [.enter])
        #expect(keys([0x09]) == [.tab])
        #expect(keys([0x7F]) == [.backspace])
        #expect(keys([0x08]) == [.backspace])
        #expect(keys([0x01]) == [.controlA])
        #expect(keys([0x03]) == [.controlC])
        #expect(keys([0x04]) == [.controlD])
        #expect(keys(Array("/li".utf8)) == [.character("/"), .character("l"), .character("i")])
        #expect(keys([0x20]) == [.character(" ")])
    }

    @Test func modifiedArrowsDecodeAsArrows() {
        // Shift-Up and Ctrl-Right.
        #expect(keys(Array("\u{1B}[1;2A".utf8)) == [.up])
        #expect(keys(Array("\u{1B}[1;5C".utf8)) == [.right])
    }

    @Test func utf8CharacterSplitAcrossReads() {
        var decoder = KeyDecoder()
        let bytes = Array("é".utf8)
        #expect(decoder.feed([bytes[0]]) == [])
        #expect(!decoder.hasPendingEscape)
        #expect(decoder.feed([bytes[1]]) == [.character("é")])
        #expect(decoder.feed(Array("日🙂".utf8)) == [.character("日"), .character("🙂")])
    }

    @Test func loneEscapeWaitsForFlush() {
        var decoder = KeyDecoder()
        #expect(decoder.feed([0x1B]) == [])
        #expect(decoder.hasPendingEscape)
        #expect(decoder.flushPendingEscape() == [.escape])
        #expect(!decoder.hasPendingEscape)
        #expect(decoder.flushPendingEscape() == [])
    }

    @Test func escapeSequenceSplitAcrossReads() {
        var decoder = KeyDecoder()
        #expect(decoder.feed([0x1B]) == [])
        #expect(decoder.feed([0x5B]) == [])
        #expect(decoder.hasPendingEscape)
        #expect(decoder.feed([0x41, 0x61]) == [.up, .character("a")])
        #expect(!decoder.hasPendingEscape)
    }

    @Test func escapeFollowedByAKeyIsBoth() {
        #expect(keys([0x1B, 0x61]) == [.escape, .character("a")])
        var decoder = KeyDecoder()
        #expect(decoder.feed([0x1B, 0x1B]) == [.escape])
        #expect(decoder.flushPendingEscape() == [.escape])
    }

    @Test func unknownSequencesAreDropped() {
        // F1, Delete, Insert, F5 with a modifier, and a focus report: nothing, and no characters.
        #expect(keys(Array("\u{1B}OP".utf8)) == [])
        #expect(keys(Array("\u{1B}[3~".utf8)) == [])
        #expect(keys(Array("\u{1B}[2~".utf8)) == [])
        #expect(keys(Array("\u{1B}[15;2~".utf8)) == [])
        #expect(keys(Array("\u{1B}[I".utf8)) == [])
        #expect(keys(Array("\u{1B}[200~x\u{1B}[201~".utf8)) == [.character("x")])
    }

    @Test func c1AndBidirectionalControlsNeverBecomeCharacters() {
        // CSI and NEL as two-byte C1 controls; RLO, LRI and RLM.
        #expect(keys([0xC2, 0x9B, 0x61]) == [.character("a")])
        #expect(keys([0xC2, 0x85]) == [])
        #expect(keys(Array("\u{202E}\u{2066}\u{200F}b".utf8)) == [.character("b")])
        #expect(keys(Array("é".utf8)) == [.character("é")])
    }

    @Test func ss3TakesParameterBytesThenAFinalByte() {
        // `ESC O` and then a whole arrow: the arrow survives.
        #expect(keys(Array("\u{1B}O\u{1B}[A".utf8)) == [.up])
        // Shift-F1 as some terminals send it: one key, dropped, never the characters `2P`.
        #expect(keys(Array("\u{1B}O2P".utf8)) == [])
        #expect(keys(Array("\u{1B}O2Px".utf8)) == [.character("x")])
        // A modifier on an arrow is ignored, as with `ESC [`.
        #expect(keys(Array("\u{1B}O5A".utf8)) == [.up])
        // Not a sequence after all: `ESC O` and its parameters go, the byte is decoded on its own.
        #expect(keys(Array("\u{1B}O2\u{1B}[B".utf8)) == [.down])
        var decoder = KeyDecoder()
        #expect(decoder.feed(Array("\u{1B}O".utf8)) == [])
        #expect(decoder.hasPendingEscape)
        #expect(decoder.feed([0x42]) == [.down])
        #expect(decoder.feed(Array("\u{1B}O2".utf8)) == [])
        #expect(decoder.hasPendingEscape)
        #expect(decoder.feed([0x50]) == [])
        #expect(!decoder.hasPendingEscape)
    }

    @Test func flushingAPartialSequenceTypesNothing() {
        var decoder = KeyDecoder()
        #expect(decoder.feed(Array("\u{1B}[1;".utf8)) == [])
        #expect(decoder.hasPendingEscape)
        #expect(decoder.flushPendingEscape() == [])
        #expect(!decoder.hasPendingEscape)
        #expect(decoder.feed(Array("\u{1B}O".utf8)) == [])
        #expect(decoder.flushPendingEscape() == [])
        #expect(decoder.feed([0x61]) == [.character("a")])
    }

    @Test func otherControlBytesAndInvalidUTF8AreDropped() {
        #expect(keys([0x00, 0x02, 0x1A, 0x1C]) == [])
        #expect(keys([0xFF, 0x80, 0x61]) == [.character("a")])
        #expect(keys([0xC3, 0x28]) == [.character("(")])
    }
}
