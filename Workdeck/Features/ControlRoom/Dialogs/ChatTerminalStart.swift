import Foundation

/// Starts a chat's agent in a new session of Workdeck's tmux, for the New chat card, a move to another account and a chat that
/// goes on, and finds out what came of it. `WorkdeckTmuxing.run` gives no name when nothing started, and also when tmux took too long
/// to say that something did: a chat that runs after all must not be started again beside it.
@MainActor
struct ChatTerminalStart {
    enum Outcome {
        /// The name of the session the chat runs in.
        case started(String)
        case notStarted
        /// tmux does not list its sessions either. `isListed`: whether its last listing has one that may be the chat's.
        case unknown(isListed: () -> Bool)
    }

    /// The looks for a session tmux did not answer about: 2 s at most, however long tmux takes.
    static let looks = 3
    static let lookLimit: Duration = .milliseconds(500)
    static let lookPause: Duration = .milliseconds(250)

    let tmux: any WorkdeckTmuxing
    let panes: any PaneReserving
    let sleep: (Duration) async -> Void

    func run(_ command: String, baseName: String, in directory: URL) async -> Outcome {
        // After `/clear` a session of the chat's name runs another chat. Its pane's process tells it from a new one.
        await tmux.refresh()
        let before = tmux.panes
        if let session = await tmux.run(command, baseName: baseName, in: directory) { return .started(session) }

        let newSession = { [tmux] in
            tmux.panes.first { WorkdeckTmux.isSessionName($0.name, forChat: baseName) && !before.contains($0) }?.name
        }
        var found: String?
        for look in 0..<Self.looks {
            if look > 0 { await sleep(Self.lookPause) }
            guard await listsPanes() else { continue }
            guard let session = newSession() else { return .notStarted }
            if session == found { break }
            // Seen once more: one that came after its script was removed ends at once.
            found = session
        }
        guard let found else { return .unknown { newSession() != nil } }
        if !panes.show(session: found, isNew: true) { _ = await tmux.openInTerminal(name: found) }
        return .started(found)
    }

    /// Whether tmux listed its panes within `lookLimit`; a listing that takes longer goes on by itself.
    private func listsPanes() async -> Bool {
        let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
        Task { answer.yield(await tmux.refresh()) }
        Task {
            await sleep(Self.lookLimit)
            answer.yield(false)
        }
        for await isListed in answers { return isListed }
        return false
    }
}
