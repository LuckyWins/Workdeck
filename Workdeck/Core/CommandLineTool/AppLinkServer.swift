import Foundation
import OSLog

/// The app's end of the `workdeck` command's socket (CLI spec §7.3): one JSON request line per connection, answered
/// with one JSON line, written whole, then closed (settings spec §6.1). Sockets are accepted, checked, read and written
/// on a background queue; only the request line reaches the main actor, through the handler.
final class AppLinkServer {
    private let socketURL: URL
    private let verifier: PeerVerifying
    private let handler: AppLinkHandler
    private let timeout: Duration
    private var listener: AppLinkListener?
    /// The socket file this server bound: `stop` removes it only while it is still that file.
    private var boundFile: AppLinkSocket.FileIdentity?

    init(
        socketURL: URL,
        verifier: PeerVerifying = SignedPeerVerifier(requirement: .command),
        handler: AppLinkHandler,
        timeout: Duration = .seconds(2)
    ) {
        self.socketURL = socketURL
        self.verifier = verifier
        self.handler = handler
        self.timeout = timeout
    }

    /// Makes the folder `0700`, replaces a stale socket file, binds it `0600` and starts accepting.
    func start() throws {
        guard listener == nil else { return }
        let bound = try AppLinkSocket.listen(at: socketURL)
        let handler = self.handler
        let listener = AppLinkListener(
            descriptor: bound.descriptor,
            verifier: verifier,
            timeout: timeout,
            answer: { line in await handler.answer(line) }
        )
        listener.resume()
        self.listener = listener
        boundFile = bound.file
    }

    /// Stops accepting, closes open connections and removes the socket file.
    func stop() {
        guard let listener else { return }
        listener.cancel()
        self.listener = nil
        if let boundFile, AppLinkSocket.identity(of: socketURL) == boundFile {
            unlink(socketURL.path(percentEncoded: false))
        }
        boundFile = nil
    }
}

/// Creating the listening socket.
nonisolated enum AppLinkSocket {
    struct FileIdentity: Equatable {
        var device: dev_t
        var inode: ino_t
    }

    enum Failure: Error {
        case folder
        case pathTooLong
        /// Something other than a socket is at the socket's path: left alone.
        case occupied
        case socket
    }

    static let backlog: Int32 = 16

    static func listen(at url: URL) throws -> (descriptor: Int32, file: FileIdentity) {
        let path = url.path(percentEncoded: false)
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        // Room for the terminating zero.
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.pathTooLong }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // An existing folder is narrowed too; it must be a real folder of this user.
        var folderInfo = stat()
        guard lstat(folder.path(percentEncoded: false), &folderInfo) == 0,
              folderInfo.st_mode & S_IFMT == S_IFDIR,
              folderInfo.st_uid == getuid(),
              chmod(folder.path(percentEncoded: false), 0o700) == 0 else { throw Failure.folder }

        // A socket file left by an earlier run is replaced; anything else there is not removed.
        var existing = stat()
        if lstat(path, &existing) == 0 {
            guard existing.st_mode & S_IFMT == S_IFSOCK else { throw Failure.occupied }
            unlink(path)
        }

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure.socket }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        // The folder is 0700, so no other user reaches the file before its mode is narrowed; it accepts nothing
        // before `listen`.
        guard bound == 0, chmod(path, 0o600) == 0, let file = identity(of: url),
              fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK) == 0,
              Darwin.listen(descriptor, backlog) == 0 else {
            if bound == 0 { unlink(path) }
            close(descriptor)
            throw Failure.socket
        }
        return (descriptor, file)
    }

    static func identity(of url: URL) -> FileIdentity? {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else { return nil }
        return FileIdentity(device: info.st_dev, inode: info.st_ino)
    }
}

/// Accepts and checks connections on its own serial queue. All its state, and its connections', lives on that queue.
nonisolated final class AppLinkListener: @unchecked Sendable {
    /// Connections being read or answered at once; more are closed at once.
    static let maxConnections = 16

    private let queue = DispatchQueue(label: "com.appcreators.workdeck.app-link")
    private let descriptor: Int32
    private let verifier: PeerVerifying
    private let timeout: Duration
    private let answer: @Sendable (String) async -> AppLinkResponse
    private var source: DispatchSourceRead?
    /// The accept source is suspended for a moment after the process ran out of descriptors.
    private var isAcceptPaused = false
    private var connections: [ObjectIdentifier: AppLinkConnection] = [:]

    init(
        descriptor: Int32,
        verifier: PeerVerifying,
        timeout: Duration,
        answer: @escaping @Sendable (String) async -> AppLinkResponse
    ) {
        self.descriptor = descriptor
        self.verifier = verifier
        self.timeout = timeout
        self.answer = answer
    }

    /// Released without `cancel`: no block on the queue holds the listener any more, so its state is safe to touch.
    /// A suspended source must be resumed before it is released, or libdispatch crashes.
    deinit {
        if let source {
            source.cancel()
            if isAcceptPaused {
                source.resume()
            }
        }
        for connection in connections.values {
            connection.close()
        }
    }

    func resume() {
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptPending() }
        source.setCancelHandler { [descriptor] in close(descriptor) }
        self.source = source
        source.resume()
    }

    /// Closes the listening socket and every open connection; an answer still on its way is dropped.
    func cancel() {
        queue.sync {
            if let source {
                source.cancel()
                // A suspended source runs its cancel handler (which closes the socket) only once resumed.
                if isAcceptPaused {
                    isAcceptPaused = false
                    source.resume()
                }
            }
            source = nil
            let open = Array(connections.values)
            connections.removeAll()
            for connection in open {
                connection.close()
            }
        }
    }

    /// At most a backlog's worth per event: the source fires again for the rest, so a flood never holds the queue
    /// (or `cancel`, which waits for it) for long.
    private func acceptPending() {
        guard source != nil, !isAcceptPaused else { return }
        for _ in 0..<AppLinkSocket.backlog {
            let client = accept(descriptor, nil, nil)
            if client >= 0 {
                serve(client)
                continue
            }
            switch errno {
            case EINTR, ECONNABORTED:
                continue
            case EMFILE, ENFILE:
                // The waiting connection keeps the source readable: pause instead of spinning.
                pauseAccepting()
                return
            default:
                return
            }
        }
    }

    static let acceptPause = DispatchTimeInterval.milliseconds(100)

    private func pauseAccepting() {
        guard let source, !isAcceptPaused else { return }
        isAcceptPaused = true
        source.suspend()
        queue.asyncAfter(deadline: .now() + Self.acceptPause) { [weak self] in self?.resumeAccepting() }
    }

    /// The back-off taken when the process is out of descriptors, which tests cannot cause safely.
    func pauseAcceptingForTests() {
        queue.sync { pauseAccepting() }
    }

    private func resumeAccepting() {
        guard isAcceptPaused, let source else { return }
        isAcceptPaused = false
        source.resume()
    }

    private func serve(_ client: Int32) {
        _ = fcntl(client, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        guard connections.count < Self.maxConnections else {
            WorkdeckLog.cli.notice("too many connections")
            close(client)
            return
        }
        // Nothing is read from a peer before it is checked.
        guard verifier.isTrusted(client) else {
            WorkdeckLog.cli.notice("peer refused")
            close(client)
            return
        }
        guard fcntl(client, F_SETFL, fcntl(client, F_GETFL) | O_NONBLOCK) == 0 else {
            close(client)
            return
        }
        let connection = AppLinkConnection(
            descriptor: client,
            queue: queue,
            timeout: timeout,
            answer: answer,
            onClose: { [weak self] connection in
                self?.connections[ObjectIdentifier(connection)] = nil
            }
        )
        connections[ObjectIdentifier(connection)] = connection
        connection.start()
    }
}

/// One accepted, trusted connection: reads one line within the timeout, asks the handler (which is not cut off), writes
/// one JSON line, closes. The answer goes out as the client reads it, within `writeTimeout`. Lives on its listener's
/// queue.
nonisolated final class AppLinkConnection: @unchecked Sendable {
    private enum State {
        case reading
        /// The request is with the handler; the read source is suspended meanwhile.
        case answering
        /// The answer is going out as the socket drains; the read source stays suspended.
        case writing
        case closed
    }

    /// How long a whole answer may take to go out: a client that does not read cannot hold its connection.
    static let writeTimeout: Duration = .seconds(5)

    private let sourced: SourcedDescriptor
    private var descriptor: Int32 { sourced.descriptor }
    private let queue: DispatchQueue
    private let timeout: Duration
    private let answer: @Sendable (String) async -> AppLinkResponse
    private let onClose: (AppLinkConnection) -> Void
    private let reader: DispatchSourceRead
    /// Made when the socket first takes no more of the answer; fires each time it has room again (`POLLOUT`).
    private var writer: DispatchSourceWrite?
    private let timer: DispatchSourceTimer
    private var buffer: [UInt8] = []
    private var state = State.reading
    private var pending: [UInt8] = []
    private var written = 0
    /// When the answer must be out; set as writing begins.
    private var writeDeadline: DispatchTime?

    init(
        descriptor: Int32,
        queue: DispatchQueue,
        timeout: Duration,
        answer: @escaping @Sendable (String) async -> AppLinkResponse,
        onClose: @escaping (AppLinkConnection) -> Void
    ) {
        sourced = SourcedDescriptor(descriptor)
        self.queue = queue
        self.timeout = timeout
        self.answer = answer
        self.onClose = onClose
        reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        timer = DispatchSource.makeTimerSource(queue: queue)
    }

    func start() {
        sourced.retain()
        reader.setCancelHandler { [sourced] in sourced.release() }
        reader.setEventHandler { [weak self] in self?.readAvailable() }
        timer.setEventHandler { [weak self] in self?.timedOut() }
        timer.schedule(deadline: .now() + Self.interval(timeout))
        reader.resume()
        timer.resume()
    }

    func close() {
        guard state != .closed else { return }
        let wasSuspended = state == .answering || state == .writing
        state = .closed
        // An answer still going out is dropped now, not when the connection is released.
        pending = []
        timer.cancel()
        writer?.cancel()
        writer = nil
        reader.cancel()
        if wasSuspended {
            reader.resume()
        }
        onClose(self)
    }

    private func readAvailable() {
        guard state == .reading else { return }
        // At most one byte past the limit is ever read.
        var chunk = [UInt8](repeating: 0, count: AppLink.maxRequestBytes + 1 - buffer.count)
        let count = read(descriptor, &chunk, chunk.count)
        if count < 0 {
            if errno == EAGAIN || errno == EINTR { return }
            close()
            return
        }
        guard count > 0 else {
            // The peer stopped writing before a whole line.
            if buffer.isEmpty {
                close()
            } else {
                refuse()
            }
            return
        }
        buffer.append(contentsOf: chunk[..<count])
        if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            handle(String(decoding: buffer[..<newline], as: UTF8.self))
        } else if buffer.count > AppLink.maxRequestBytes {
            refuse()
        }
    }

    /// Not a request line: the error answer, and nothing runs.
    private func refuse() {
        WorkdeckLog.cli.notice("unknown request")
        beginAnswering()
        finish(AppLinkResponse(error: AppLinkHandler.unknownRequest))
    }

    private func handle(_ line: String) {
        beginAnswering()
        let answer = self.answer
        let queue = self.queue
        Task {
            let response = await answer(line)
            queue.async { self.finish(response) }
        }
    }

    /// The read timeout is over once the line is in: working out the answer takes as long as the handler needs (a
    /// Closed-Lid switch may wait 10 s); the client's own timeout bounds it. The timer waits for `finish`'s deadline.
    private func beginAnswering() {
        state = .answering
        timer.schedule(deadline: .distantFuture)
        reader.suspend()
    }

    private func finish(_ response: AppLinkResponse) {
        guard state == .answering else { return }
        var data = (try? JSONEncoder().encode(response)) ?? Data()
        data.append(UInt8(ascii: "\n"))
        pending = Array(data)
        written = 0
        state = .writing
        let deadline = DispatchTime.now() + Self.interval(Self.writeTimeout)
        writeDeadline = deadline
        timer.schedule(deadline: deadline)
        writePending()
    }

    /// Writes as much of the answer as the socket takes; when it takes no more, waits until it has room again. Closes
    /// once everything is out, or at once when the peer left.
    private func writePending() {
        guard state == .writing else { return }
        while written < pending.count {
            let offset = written
            let count = pending.withUnsafeBytes { bytes in
                write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
            }
            if count > 0 {
                written += count
            } else if count < 0, errno == EINTR {
                continue
            } else if count < 0, errno == EAGAIN {
                waitForRoom()
                return
            } else {
                // A peer that left gets nothing more.
                break
            }
        }
        close()
    }

    private func waitForRoom() {
        guard writer == nil else { return }
        let writer = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: queue)
        sourced.retain()
        writer.setCancelHandler { [sourced] in sourced.release() }
        writer.setEventHandler { [weak self] in self?.writePending() }
        self.writer = writer
        writer.resume()
    }

    private func timedOut() {
        switch state {
        case .reading:
            WorkdeckLog.cli.notice("request timed out")
            close()
        case .writing:
            guard let writeDeadline else { return }
            // An event that is not this deadline's waits for it.
            guard DispatchTime.now() >= writeDeadline else {
                timer.schedule(deadline: writeDeadline)
                return
            }
            WorkdeckLog.cli.notice("answer not read in time")
            close()
        case .answering, .closed:
            break
        }
    }

    private static func interval(_ duration: Duration) -> DispatchTimeInterval {
        let parts = duration.components
        return .nanoseconds(Int(parts.seconds) * 1_000_000_000 + Int(parts.attoseconds / 1_000_000_000))
    }
}

/// A connection's socket, watched by one dispatch source or two (reading, then writing). It is closed only once every
/// source on it has been cancelled, so it is never reused under one. Used on the listener's queue only.
nonisolated private final class SourcedDescriptor: @unchecked Sendable {
    let descriptor: Int32
    private var sources = 0

    init(_ descriptor: Int32) {
        self.descriptor = descriptor
    }

    func retain() {
        sources += 1
    }

    func release() {
        sources -= 1
        if sources == 0 {
            Darwin.close(descriptor)
        }
    }
}
