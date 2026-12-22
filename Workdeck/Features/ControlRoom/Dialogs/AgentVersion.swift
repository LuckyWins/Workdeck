import Foundation

/// The version of an installed agent, for the New chat card's Agent row: `<binary> --version`, off the main actor. `nil`
/// when it cannot be read (a script whose `node` is not on the app's `PATH`): the row then shows none.
nonisolated enum AgentVersion {
    static func read(_ binary: URL?, runner: any ProcessRunning = SystemProcessRunner()) async -> String? {
        guard let binary else { return nil }
        // Waits for the process: on a thread of its own, not one of the cooperative pool.
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runner.run(binary, arguments: ["--version"], timeout: 5))
            }
        }
        guard result.exitCode == 0, !result.timedOut else { return nil }
        // "2.1.354 (Claude Code)", "codex-cli 0.98.0".
        return String(decoding: result.stdout, as: UTF8.self).split(whereSeparator: \.isWhitespace).lazy.map(String.init)
            .first { $0.wholeMatch(of: /\d+(\.\d+)+(-[0-9A-Za-z.]+)?/) != nil }
    }

    /// The `claude` command where its installers put it: an app started from Finder has no shell `PATH`. Only its version
    /// is read here; chats start through the login shell, which finds its own.
    static func claude(home: URL, isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)) -> URL? {
        let paths = [".local/bin/claude", ".claude/local/claude"].map { home.appending(path: $0).path }
            + ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            + [".npm-global/bin/claude", ".volta/bin/claude"].map { home.appending(path: $0).path }
        return paths.first(where: isExecutable).map { URL(filePath: $0) }
    }
}
