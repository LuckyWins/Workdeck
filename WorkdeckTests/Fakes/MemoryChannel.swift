import Foundation
@testable import Workdeck

/// One end of a link in memory: what it sends comes out of the other end's `lines`, and closing either closes both.
nonisolated final class MemoryChannel: LineChannel {
    let lines: AsyncStream<Data>
    private let received: AsyncStream<Data>.Continuation
    private let other: AsyncStream<Data>.Continuation

    static func pair() -> (MemoryChannel, MemoryChannel) {
        let (a, b) = (AsyncStream.makeStream(of: Data.self), AsyncStream.makeStream(of: Data.self))
        return (MemoryChannel(lines: a.stream, received: a.continuation, other: b.continuation),
                MemoryChannel(lines: b.stream, received: b.continuation, other: a.continuation))
    }

    private init(lines: AsyncStream<Data>, received: AsyncStream<Data>.Continuation, other: AsyncStream<Data>.Continuation) {
        (self.lines, self.received, self.other) = (lines, received, other)
    }

    func send(_ line: Data) {
        other.yield(line)
    }

    func close() {
        received.finish()
        other.finish()
    }
}
