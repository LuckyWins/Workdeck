import Foundation

/// The command's turn to start a chat again (`ChatStartLocks`): Workdeck may be doing so at this moment, from Control Room or
/// another `workdeck`, and until that `claude` tells of itself nothing else shows it.
enum ChatStartTurn {
    /// Control Room may wait 10 s for the chat's last process to leave and 3 s for one it does not know, and the new one
    /// takes a moment to report.
    nonisolated static let longestWait: Duration = .seconds(20)
    nonisolated static let interval: Duration = .milliseconds(200)
    /// `claude` in this terminal has told of itself long before; the terminal may be its for days, and the chat another's
    /// by then (after `/clear`).
    nonisolated static let hereLimit: Duration = .seconds(30)

    /// Said while it waits.
    nonisolated static let waiting = "Workdeck is opening this chat…"
    nonisolated static let stillStarting = "This chat is still being opened in Workdeck. Try again in a moment."

    enum Outcome {
        /// Nobody else starts it. With its lock, to give back once others can see that it runs; `nil` where none can be had.
        case ours(ChatStartLock?)
        /// It came up during the wait, and is open now.
        case opened
        case stillStarting
    }

    /// `waits: false` asks once. `onWait` runs before the first wait.
    static func take(_ id: String, in environment: CLIEnvironment, waits: Bool = true, onWait: () -> Void) async -> Outcome {
        let locks = ChatStartLocks(supportDirectory: environment.paths.supportDirectory)
        var waited = Duration.zero
        while true {
            switch locks.take(id) {
            case .taken(let lock):
                // The start that was waited for is over, and most likely the chat runs.
                guard waited > .zero, isOpen(id, in: environment) else { return .ours(lock) }
                return .opened
            case .unavailable:
                return .ours(nil)
            case .busy:
                if waited > .zero, isOpen(id, in: environment) { return .opened }
            }
            guard waits, waited < longestWait else { return .stillStarting }
            if waited == .zero { onWait() }
            await environment.sleep(interval)
            waited += interval
        }
    }

    private static func isOpen(_ id: String, in environment: CLIEnvironment) -> Bool {
        CLISessions.open(in: environment).contains { $0.id == id }
    }
}
