import Foundation

/// The keys this Mac's own `sshd` answers with (other Macs spec §5).
nonisolated protocol HostKeyReading: Sendable {
    /// `nil` when nothing answers on the loopback: Remote Login is off.
    func read() async -> [SSHPublicKey]?
}

/// `sshd` is asked, not its files: macOS makes the keys as someone connects, so this has them made on a Mac no one has
/// connected to yet. Only a key that is in its files too counts: while Remote Login is off any user of this Mac may listen on
/// its port, and the key of whatever answers there would go into an invitation.
nonisolated struct LoopbackHostKeys: HostKeyReading {
    var runner: any ProcessRunning = SystemProcessRunner()
    /// Only root writes there.
    var folder = URL(filePath: "/etc/ssh")

    func read() async -> [SSHPublicKey]? {
        // Waits for the process: on a thread of its own, not one of the cooperative pool.
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runner.run(URL(filePath: "/usr/bin/ssh-keyscan"), arguments: ["-T", "3", "127.0.0.1"], timeout: 10))
            }
        }
        // Read after the scan, which may have had them made.
        let own = ownKeys(), keys = Self.keys(in: String(decoding: result.stdout, as: UTF8.self))?.filter(own.contains) ?? []
        return keys.isEmpty ? nil : keys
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
