import Foundation
import OSLog

/// The app's end of the `workdeck` command's socket (CLI spec §7.3): one request line per connection, answered with one
/// JSON line, then closed. Sockets are accepted, checked and read on a background queue; only the request line reaches
/// the main actor, through the handler.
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

/// One accepted, trusted connection: reads one line within the timeout, asks the handler, writes one JSON line, closes.
/// Lives on its listener's queue.
nonisolated final class AppLinkConnection: @unchecked Sendable {
    private enum State {
        case reading
        /// The request is with the handler; the read source is suspended meanwhile.
        case answering
        case closed
    }

    private let descriptor: Int32
    private let queue: DispatchQueue
    private let timeout: Duration
    private let answer: @Sendable (String) async -> AppLinkResponse
    private let onClose: (AppLinkConnection) -> Void
    private let reader: DispatchSourceRead
    private let timer: DispatchSourceTimer
    private var buffer: [UInt8] = []
    private var state = State.reading

    init(
        descriptor: Int32,
        queue: DispatchQueue,
        timeout: Duration,
        answer: @escaping @Sendable (String) async -> AppLinkResponse,
        onClose: @escaping (AppLinkConnection) -> Void
    ) {
        self.descriptor = descriptor
        self.queue = queue
        self.timeout = timeout
        self.answer = answer
        self.onClose = onClose
        reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        timer = DispatchSource.makeTimerSource(queue: queue)
    }

    func start() {
        // The descriptor is closed only once the read source is cancelled, so it is never reused under the source.
        reader.setCancelHandler { [descriptor] in Darwin.close(descriptor) }
        reader.setEventHandler { [weak self] in self?.readAvailable() }
        timer.setEventHandler { [weak self] in self?.timedOut() }
        timer.schedule(deadline: .now() + Self.interval(timeout))
        reader.resume()
        timer.resume()
    }

    func close() {
        guard state != .closed else { return }
        let wasSuspended = state == .answering
        state = .closed
        timer.cancel()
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

    private func beginAnswering() {
        state = .answering
        timer.cancel()
        reader.suspend()
    }

    private func finish(_ response: AppLinkResponse) {
        guard state == .answering else { return }
        var data = (try? JSONEncoder().encode(response)) ?? Data()
        data.append(UInt8(ascii: "\n"))
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if written < 0, errno == EINTR { continue }
                // A peer that left or does not read gets nothing more.
                guard written > 0 else { break }
                offset += written
            }
        }
        close()
    }

    private func timedOut() {
        guard state == .reading else { return }
        WorkdeckLog.cli.notice("request timed out")
        close()
    }

    private static func interval(_ duration: Duration) -> DispatchTimeInterval {
        let parts = duration.components
        return .nanoseconds(Int(parts.seconds) * 1_000_000_000 + Int(parts.attoseconds / 1_000_000_000))
    }
}
