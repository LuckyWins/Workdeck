import Foundation
import Testing
@testable import Workdeck

@MainActor
extension CLIEnvironment {
    /// Every folder inside a fresh temporary home, none of them created; nothing alive, no process parents,
    /// `fixedNow`, a terminal with 256 colors on a Mac named `mac-mini`, without tmux.
    static func test() -> CLIEnvironment {
        let home = makeTemporaryDirectory()
        let support = home.appending(path: "Library/Application Support/Workdeck")
        return CLIEnvironment(
            home: home,
            appDefaults: makeTestDefaults(),
            paths: WorkdeckPaths(supportDirectory: support),
            sessionsDirectory: support.appending(path: "sessions"),
            codexSessionsDirectory: support.appending(path: "sessions-codex"),
            codexRoot: CodexSessionFiles.root(home: home),
            liveness: FakeLiveness(),
            now: { fixedNow },
            isTerminal: true,
            isErrorTerminal: false,
            variables: ["TERM": "xterm-256color"],
            macName: { "mac-mini" },
            isSSH: false,
            appBundle: nil,
            consoleUserIsMe: { true },
            openApp: { _ in false },
            openAppInBackground: { _ in false },
            appIsRunning: { _ in false },
            // No process's parent is read: a test that needs one answers it.
            parentPID: { _ in nil },
            tmux: nil,
            // A test that sets `tmux` sets this too (`FakeTmux.call`): no tmux process runs by accident.
            tmuxCall: { arguments in
                Issue.record("CLIEnvironment.test() runs no tmux: set tmuxCall too. Called with \(arguments)")
                return nil
            },
            // Nothing is installed: a test that wants tmux or Homebrew says where.
            isExecutable: { _ in false }
        )
    }
}
