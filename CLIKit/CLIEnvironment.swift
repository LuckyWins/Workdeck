import Darwin
import Foundation
import SystemConfiguration

/// Everything `workdeck` reads from the Mac, gathered in one place so tests can point it at temporary folders.
struct CLIEnvironment {
    var home: URL
    /// The app's settings (`HelperConstants.appIdentifier`), read only.
    var appDefaults: UserDefaults
    var paths: WorkdeckPaths
    /// Claude Code's session event files, written by `workdeck-hook`.
    var sessionsDirectory: URL
    /// Codex's session event files, written by `workdeck-hook --agent codex`.
    var codexSessionsDirectory: URL
    /// Codex's own session files (`CodexSessionFiles.root`), where its limits are read.
    var codexRoot: URL
    var liveness: any ProcessLiveness
    var now: () -> Date
    /// Whether stdout is a terminal: chat titles are printed only then.
    var isTerminal: Bool
    /// Whether stderr is a terminal: a chat's title is part of a refusal only then.
    var isErrorTerminal: Bool
    /// The process's environment variables (`TERM`, `COLORTERM`, `NO_COLOR` pick the view's colors).
    var variables: [String: String]
    /// The Mac's name for the view's title, asked only when the view loads its data.
    var macName: () -> String

    static func standard() -> CLIEnvironment {
        let variables = ProcessInfo.processInfo.environment
        let home = homeFolder(variables: variables)
        return CLIEnvironment(
            home: home,
            // `nil` only inside the app itself, whose standard defaults are that domain.
            appDefaults: UserDefaults(suiteName: HelperConstants.appIdentifier) ?? .standard,
            paths: .standard(),
            sessionsDirectory: SessionsDirectory.standard(),
            codexSessionsDirectory: SessionsDirectory.codex(),
            codexRoot: CodexSessionFiles.root(home: home),
            liveness: SystemProcessLiveness(),
            now: { Date() },
            isTerminal: isatty(STDOUT_FILENO) == 1,
            isErrorTerminal: isatty(STDERR_FILENO) == 1,
            variables: variables,
            macName: localMacName
        )
    }

    /// The home folder: `WORKDECK_CLI_HOME` when set to an absolute path (a testing aid, see docs/testing.md), else the
    /// user's. `FileManager` ignores `HOME`, so the manual checks need this to keep real chats out of reach.
    nonisolated static func homeFolder(variables: [String: String]) -> URL {
        if let path = variables["WORKDECK_CLI_HOME"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// The Mac's local host name ("mac-mini", as Bonjour announces it), read from the system's configuration without
    /// asking a resolver, so it never waits on DNS; the kernel's host name otherwise.
    nonisolated static func localMacName() -> String {
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty {
            return macName(fromHostName: name)
        }
        var buffer = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        guard gethostname(&buffer, buffer.count - 1) == 0 else { return "" }
        return macName(fromHostName: buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
    }

    /// The name before the first dot: "mac-mini.local" and "mac-mini.example.com" → "mac-mini".
    nonisolated static func macName(fromHostName hostName: String) -> String {
        String(hostName.prefix { $0 != "." })
    }
}
