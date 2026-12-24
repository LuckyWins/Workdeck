import Foundation

/// The keys this Mac's own `sshd` answers with (other Macs spec §5).
nonisolated protocol HostKeyReading: Sendable {
    /// `nil` when nothing answers on the loopback: Remote Login is off. Throws when it could not be found out.
    func read() async throws -> [SSHPublicKey]?
}

/// Neither the keys nor that nothing answers: the scan ran out of its time or did not start, or something else has the port.
nonisolated struct HostKeysUnread: Error {}

/// `sshd` is asked, not its files: macOS makes the keys as someone connects, so this has them made on a Mac no one has
/// connected to yet. Only a key that is in its files too counts: while Remote Login is off any user of this Mac may listen on
/// its port, and the key of whatever answers there would go into an invitation.
nonisolated struct LoopbackHostKeys: HostKeyReading {
    var runner: any ProcessRunning = SystemProcessRunner()
    /// Only root writes there.
    var folder = URL(filePath: "/etc/ssh")
    /// Whether the loopback's port refuses a connection: nothing listens there.
    var refuses: @Sendable () -> Bool = { Self.refuses(port: 22) }

    func read() async throws -> [SSHPublicKey]? {
        // Waits for the process and the port: on a thread of its own, not one of the cooperative pool and never the caller's actor.
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try scan() }) }
        }
    }

    private func scan() throws -> [SSHPublicKey]? {
        let result = runner.run(URL(filePath: "/usr/bin/ssh-keyscan"), arguments: ["-T", "3", "127.0.0.1"], timeout: 10)
        // Read after the scan, which may have had them made.
        let own = ownKeys(), keys = Self.keys(in: String(decoding: result.stdout, as: UTF8.self))?.filter(own.contains) ?? []
        guard keys.isEmpty else { return keys }
        guard refuses() else { throw HostKeysUnread() }
        return nil
    }

    /// Only a refusal says that nothing listens. On the loopback either answer comes at once; a port that gives none does not
    /// refuse.
    static func refuses(port: UInt16) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else { return false }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = in_addr_t(INADDR_LOOPBACK).bigEndian
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if result == 0 { return false }
        guard errno == EINPROGRESS else { return errno == ECONNREFUSED }
        var waiting = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        guard poll(&waiting, 1, 1000) == 1 else { return false }
        var (error, size) = (Int32(0), socklen_t(MemoryLayout<Int32>.size))
        return getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &size) == 0 && error == ECONNREFUSED
    }

    private func ownKeys() -> Set<SSHPublicKey> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Set(names.filter { $0.hasPrefix("ssh_host_") && $0.hasSuffix("_key.pub") }.compactMap { name in
            (try? String(contentsOf: folder.appending(path: name), encoding: .utf8)).flatMap {
                SSHPublicKey(line: $0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        })
    }

    /// Lines of `<host> <type> <key>`; one that starts with `#` only names the server.
    static func keys(in output: String) -> [SSHPublicKey]? {
        let keys = output.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }.compactMap { line in
            line.firstIndex(of: " ").flatMap { SSHPublicKey(line: String(line[$0...])) }
        }
        return keys.isEmpty ? nil : keys
    }
}
