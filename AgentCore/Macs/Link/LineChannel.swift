import Foundation

/// Lines both ways between two Workdecks.
nonisolated protocol LineChannel: AnyObject, Sendable {
    /// What the other side sends, without the newlines; it ends with the channel. For one reader. A line over
    /// `LinkLine.maxBytes` comes cut one byte past it, as the last one.
    var lines: AsyncStream<Data> { get }
    /// Returns at once; nothing goes out once the channel has ended.
    func send(_ line: Data)
    /// What the other side has not taken by now is dropped.
    func close()
}

/// A channel over descriptors: `ssh`'s two pipes, or a socket as both. Its state lives on its queue.
nonisolated final class DescriptorChannel: LineChannel, @unchecked Sendable {
    /// More than this waiting ends the channel: for a peer that does not read, or here for a reader that does not.
    static let maxWaiting = 4 * LinkLine.maxBytes
    /// About what an unread line takes beside its bytes, or a flood of tiny ones would hardly count.
    private static let lineCost = 128
    private static let marker = Data(LinkLine.marker.utf8)

    let lines: AsyncStream<Data>
    private let received: AsyncStream<Data>.Continuation
    private let onClose: (@Sendable () -> Void)?
    private let queue = DispatchQueue(label: "com.appcreators.workdeck.link")
    private let input: SourcedDescriptor
    private let output: SourcedDescriptor
    private let reader: DispatchSourceRead
    /// Only while something waits: fires as the descriptor has room again.
    private var writer: DispatchSourceWrite?
    /// The line that is coming in.
    private var line = Data()
    /// What the lines in `lines` take, the oldest first; those read since the last one came are still in it.
    private var unread: [Int] = []
    /// How many of them nobody had read as the last one came.
    private var unreadCount = 0
    private var waitsForMarker: Bool
    /// How much went by before the marker.
    private var dropped = 0
    private var waiting = Data()
    private var isClosed = false

    /// Takes over the descriptors, which may be the same one, and closes them. With `waitsForMarker` the first line is the
    /// first one that starts with `LinkLine.marker`, without it. `onClose` is told once, whichever side ended the channel.
    init(read: Int32, write: Int32, waitsForMarker: Bool, onClose: (@Sendable () -> Void)? = nil) {
        self.waitsForMarker = waitsForMarker
        self.onClose = onClose
        // No limit, but with one the stream says how many lines it holds.
        (lines, received) = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(.max))
        input = SourcedDescriptor(read)
        output = write == read ? input : SourcedDescriptor(write)
        reader = DispatchSource.makeReadSource(fileDescriptor: read, queue: queue)
        for descriptor in [read, write] {
            _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        }
        // A write to a peer that left is an error then, not a signal that ends the process.
        _ = fcntl(write, F_SETNOSIGPIPE, 1)
        input.retain()
        // The channel's own hold, as a writing source comes and goes.
        output.retain()
        reader.setCancelHandler { [input] in input.release() }
        reader.setEventHandler { [weak self] in self?.readAvailable() }
        reader.resume()
    }

    /// Released without `close`: no block on the queue holds the channel any more, so its state is safe to touch.
    deinit {
        shut()
    }

    /// Whether the marker has come; so too where none is waited for.
    var isMarked: Bool { queue.sync { !waitsForMarker } }

    func send(_ line: Data) {
        queue.async { [self] in
            guard !isClosed else { return }
            waiting += line
            waiting.append(UInt8(ascii: "\n"))
            if writer == nil { writeWaiting() }
            if waiting.count > Self.maxWaiting { shut() }
        }
    }

    func close() {
        queue.async { [self] in shut() }
    }

    private func shut() {
        guard !isClosed else { return }
        isClosed = true
        waiting = Data()
        line = Data()
        reader.cancel()
        writer?.cancel()
        writer = nil
        queue.async { [output] in output.release() }
        received.finish()
        onClose?()
    }

    private func readAvailable() {
        guard !isClosed else { return }
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let count = read(input.descriptor, &chunk, chunk.count)
        if count > 0 {
            take(Data(chunk[..<count]))
            unread.removeFirst(unread.count - unreadCount)
            if unread.reduce(0, +) > Self.maxWaiting { shut() }
        } else if count == 0 || errno != EAGAIN && errno != EINTR {
            shut()
        }
    }

    private func take(_ bytes: Data) {
        var rest = bytes
        while !rest.isEmpty {
            let end = rest.firstIndex(of: UInt8(ascii: "\n"))
            line += rest[..<(end ?? rest.endIndex)]
            rest = end.map { rest[($0 + 1)...] } ?? Data()
            if waitsForMarker, line.starts(with: Self.marker) {
                waitsForMarker = false
                dropped = 0
                line = Data(line.dropFirst(Self.marker.count))
            }
            guard dropped + line.count <= LinkLine.maxBytes else {
                if !waitsForMarker { received.yield(line.prefix(LinkLine.maxBytes + 1)) }
                return shut()
            }
            guard end != nil else { return }
            if waitsForMarker {
                dropped += line.count + 1
            } else {
                unread.append(line.count + Self.lineCost)
                if case .enqueued(let room) = received.yield(line) { unreadCount = .max - room }
            }
            line = Data()
        }
    }

    private func writeWaiting() {
        guard !isClosed else { return }
        var rest = waiting
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { write(output.descriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                rest = rest.dropFirst(count)
            } else if count < 0, errno == EINTR {
                continue
            } else if count < 0, errno == EAGAIN {
                break
            } else {
                return shut()
            }
        }
        // A copy: a slice would keep what is out already.
        waiting = Data(rest)
        if waiting.isEmpty {
            writer?.cancel()
            writer = nil
        } else if writer == nil {
            waitForRoom()
        }
    }

    private func waitForRoom() {
        let writer = DispatchSource.makeWriteSource(fileDescriptor: output.descriptor, queue: queue)
        output.retain()
        writer.setCancelHandler { [output] in output.release() }
        writer.setEventHandler { [weak self] in self?.writeWaiting() }
        self.writer = writer
        writer.resume()
    }
}
