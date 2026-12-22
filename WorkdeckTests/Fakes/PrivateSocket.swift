import Foundation
import Testing

/// A Unix socket of the test's own that listens as a tmux server's does and answers nothing; never Workdeck's.
final class PrivateSocket {
    /// Short: a socket's path has room for 103 bytes, and a test's temporary folder takes them all.
    let url = FileManager.default.temporaryDirectory.appending(path: "wd-\(UUID().uuidString.prefix(8))")
    private var descriptor: Int32?

    init() throws {
        try start()
    }

    deinit {
        end()
        try? FileManager.default.removeItem(at: url)
    }

    /// A server starts, on a new file in place of one that ended.
    func start() throws {
        end()
        unlink(url.path)
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        self.descriptor = descriptor
        // A process another test starts meanwhile would go on listening.
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        let bound = try withAddress { bind(descriptor, $0, $1) }
        try #require(bound == 0 && listen(descriptor, 5) == 0)
    }

    /// The server ends. The file stays, and a connection to it is refused.
    func end() {
        descriptor.map { _ = close($0) }
        descriptor = nil
    }

    /// The server hangs, and clients that gave up hold every place in its queue: a connection is refused all the same.
    func fill() throws {
        for _ in 0..<1000 {
            let client = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            try #require(client >= 0)
            defer { close(client) }
            _ = fcntl(client, F_SETFL, O_NONBLOCK)
            if try withAddress({ connect(client, $0, $1) }) != 0 {
                return try #require(errno == ECONNREFUSED)
            }
        }
        Issue.record("the queue never filled")
    }

    private func withAddress(_ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(url.path.utf8)
        try #require(path.count < MemoryLayout.size(ofValue: address.sun_path))
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}
