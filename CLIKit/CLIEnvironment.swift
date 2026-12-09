import Darwin
import Foundation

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
    /// The process's environment variables (`TERM`, `COLORTERM`, `NO_COLOR` pick the view's colors).
    var variables: [String: String]
    /// The Mac's name for the view's title: its host name without `.local`.
    var macName: String

    static func standard() -> CLIEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser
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
            variables: ProcessInfo.processInfo.environment,
            macName: macName(fromHostName: ProcessInfo.processInfo.hostName)
        )
    }

    /// "mac-mini.local" → "mac-mini".
    nonisolated static func macName(fromHostName hostName: String) -> String {
        hostName.hasSuffix(".local") ? String(hostName.dropLast(".local".count)) : hostName
    }
}
