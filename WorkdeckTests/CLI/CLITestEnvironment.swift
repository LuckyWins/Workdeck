import Foundation
@testable import Workdeck

@MainActor
extension CLIEnvironment {
    /// Every folder inside a fresh temporary home, none of them created; nothing alive, `fixedNow`, a terminal.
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
            isTerminal: true
        )
    }
}
