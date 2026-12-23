import Foundation
import Testing
@testable import Workdeck

/// Lines over the descriptors of `ssh`'s pipes or of a socket.
@Suite(.timeLimit(.minutes(1)))
struct LineChannelTests {
    /// Two connected sockets.
    private func sockets() throws -> (Int32, Int32) {
        var ends: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
        return (ends[0], ends[1])
    }

    private func pipes() throws -> (read: Int32, write: Int32) {
        var ends: [Int32] = [0, 0]
        try #require(pipe(&ends) == 0)
        return (ends[0], ends[1])
    }

    private func channels(waitsForMarker: Bool = false) throws -> (DescriptorChannel, DescriptorChannel) {
        let (a, b) = try sockets()
        return (DescriptorChannel(read: a, write: a, waitsForMarker: false),
                DescriptorChannel(read: b, write: b, waitsForMarker: waitsForMarker))
    }

    private func all(_ channel: DescriptorChannel) async -> [Data] {
        await channel.lines.reduce(into: []) { $0.append($1) }
    }

    /// Waits for what the channel does on its queue.
    private func waitFor(_ condition: () -> Bool) async -> Bool {
        var time = OwnTime(.seconds(10))
        while !condition() {
            guard time.isLeft() else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    @Test func whatAShellPrintsFirstIsDropped() async throws {
        let shell = try pipes(), unused = try pipes()
        defer { close(unused.read) }
        let channel = DescriptorChannel(read: shell.read, write: unused.write, waitsForMarker: true)
        // A banner without a newline, a line that only mentions the marker, and the first message on a line of its own.
        for part in ["Welcome to Studio", "\nsays WORKDECK-LINK {}\nWORKDECK", "\nWORKDECK-",
                     "LINK {\"type\":", "\"alive\"}\nWORKDECK-LINK 2\n", "cut off"] {
            #expect(write(shell.write, part, part.utf8.count) == part.utf8.count)
            try await Task.sleep(for: .milliseconds(5))
        }
        close(shell.write)
        // The marker is said once: what follows is as it came, and a line without its end is none.
        #expect(await all(channel).map { String(decoding: $0, as: UTF8.self) } == [#"{"type":"alive"}"#, "WORKDECK-LINK 2"])
    }

    @Test func aShellThatPrintsWithoutEndIsLeft() async throws {
        let (shell, channel) = try channels(waitsForMarker: true)
        for _ in 0..<3 { shell.send(Data(repeating: UInt8(ascii: "y"), count: 400_000)) }
        shell.send(Data((LinkLine.marker + "{}").utf8))
        #expect(await all(channel).isEmpty)
        #expect(await all(shell).isEmpty)
    }

    @Test func aLongLineEndsTheChannel() async throws {
        let (there, here) = try channels()
        let longest = Data((0..<LinkLine.maxBytes).map { UInt8(ascii: "a") + UInt8($0 % 26) })
        there.send(longest)
        there.send(longest + Data("bc".utf8))
        there.send(Data("after".utf8))
        // The one too long comes a byte over the limit, so that it can be told from an end.
        let lines = await all(here)
        #expect(lines.map(\.count) == [LinkLine.maxBytes, LinkLine.maxBytes + 1])
        #expect(lines.first == longest)
        #expect(await all(there).isEmpty)
    }

    @Test func aPeerThatReadsLateGetsAllOfIt() async throws {
        let (raw, socket) = try sockets()
        let channel = DescriptorChannel(read: socket, write: socket, waitsForMarker: false)
        for part in 0..<3 { channel.send(Data(repeating: UInt8(ascii: "a") + UInt8(part), count: 1_000_000)) }
        try await Task.sleep(for: .milliseconds(50))
        let peer = DescriptorChannel(read: raw, write: raw, waitsForMarker: false)
        var lines = peer.lines.makeAsyncIterator()
        for part in 0..<3 {
            #expect(await lines.next() == Data(repeating: UInt8(ascii: "a") + UInt8(part), count: 1_000_000))
        }
        // Room again: it goes on as before.
        channel.send(Data("more".utf8))
        #expect(await lines.next() == Data("more".utf8))
    }

    @Test func aPeerThatDoesNotReadIsClosed() async throws {
        let (raw, socket) = try sockets()
        defer { close(raw) }
        let channel = DescriptorChannel(read: socket, write: socket, waitsForMarker: false)
        for _ in 0..<5 { channel.send(Data(repeating: UInt8(ascii: "x"), count: LinkLine.maxBytes)) }
        #expect(await all(channel).isEmpty)
    }

    /// As before the hello, when nobody reads yet.
    @Test func aFloodNobodyReadsEndsTheChannel() async throws {
        let (a, b) = try sockets()
        let isEnded = LockedValue(false)
        let there = DescriptorChannel(read: a, write: a, waitsForMarker: false)
        let here = DescriptorChannel(read: b, write: b, waitsForMarker: false) { isEnded.value = true }
        // Far fewer bytes than may wait.
        there.send(Data(String(repeating: "x\n", count: 500_000).utf8))
        #expect(await waitFor { isEnded.value })
        let kept = await all(here).count
        #expect(kept > 1000 && kept < 200_000)
        #expect(await all(there).isEmpty)
    }

    @Test func aReaderThatKeepsUpGetsAllOfIt() async throws {
        let (there, here) = try channels()
        var lines = here.lines.makeAsyncIterator()
        var count = 0
        for _ in 0..<20 {
            there.send(Data(String(repeating: "x\n", count: 9_999).utf8) + Data("x".utf8))
            for _ in 0..<10_000 where await lines.next() == Data("x".utf8) { count += 1 }
        }
        for _ in 0..<6 {
            there.send(Data(repeating: UInt8(ascii: "y"), count: 1_000_000))
            if await lines.next()?.count == 1_000_000 { count += 1 }
        }
        #expect(count == 200_006)
    }

    /// Without a word to the kernel the write would end this whole process.
    @Test func aPipeWhoseReaderIsGoneEndsTheChannel() async throws {
        let coming = try pipes(), going = try pipes()
        defer { close(coming.write) }
        let channel = DescriptorChannel(read: coming.read, write: going.write, waitsForMarker: false)
        #expect(fcntl(going.write, F_GETNOSIGPIPE) == 1)
        close(going.read)
        // More than once: a program another test starts holds a copy of every descriptor for a moment, also of the reading
        // end, and what is written then goes nowhere without an error.
        let asking = Task {
            while !Task.isCancelled {
                channel.send(Data("anyone?".utf8))
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        #expect(await all(channel).isEmpty)
        asking.cancel()
    }

    @Test(arguments: [true, false]) func bothPipesAreClosedWithIt(byHand: Bool) async throws {
        let coming = try pipes(), going = try pipes()
        defer { close(coming.write); close(going.read) }
        _ = fcntl(coming.write, F_SETNOSIGPIPE, 1)
        _ = fcntl(going.read, F_SETFL, O_NONBLOCK)
        var channel: DescriptorChannel? = DescriptorChannel(read: coming.read, write: going.write, waitsForMarker: false)
        channel?.send(Data("bye".utf8))
        if byHand { channel?.close() } else { channel = nil }
        var byte = UInt8(ascii: "\n"), said = ""
        // What was sent before the end still arrives.
        #expect(await waitFor {
            var count = read(going.read, &byte, 1)
            while count == 1 {
                said.unicodeScalars.append(Unicode.Scalar(byte))
                count = read(going.read, &byte, 1)
            }
            return count == 0
        })
        #expect(said == "bye\n")
        #expect(await waitFor { write(coming.write, &byte, 1) == -1 && errno == EPIPE })
        channel?.close()
    }
}
