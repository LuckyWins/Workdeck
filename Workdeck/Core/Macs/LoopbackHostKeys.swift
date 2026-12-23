import Foundation

/// The keys this Mac's own `sshd` answers with (other Macs spec §5).
nonisolated protocol HostKeyReading: Sendable {
    /// `nil` when nothing answers on the loopback: Remote Login is off.
    func read() async -> [SSHPublicKey]?
}

/// `sshd` is asked, not its files: macOS makes the keys as someone connects, so this has them made on a Mac no one has
/// connected to yet.
nonisolated struct LoopbackHostKeys: HostKeyReading {
    var runner: any ProcessRunning = SystemProcessRunner()

    func read() async -> [SSHPublicKey]? {
        // Waits for the process: on a thread of its own, not one of the cooperative pool.
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runner.run(URL(filePath: "/usr/bin/ssh-keyscan"), arguments: ["-T", "3", "127.0.0.1"], timeout: 10))
            }
        }
        return Self.keys(in: String(decoding: result.stdout, as: UTF8.self))
    }

    /// Lines of `<host> <type> <key>`; one that starts with `#` only names the server.
    static func keys(in output: String) -> [SSHPublicKey]? {
        let keys = output.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }.compactMap { line in
            line.firstIndex(of: " ").flatMap { SSHPublicKey(line: String(line[$0...])) }
        }
        return keys.isEmpty ? nil : keys
    }
}
