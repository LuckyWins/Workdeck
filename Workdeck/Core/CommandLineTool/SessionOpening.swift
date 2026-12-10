import Foundation

/// What a click on a session does: attach to its chat when it runs in Workdeck's tmux, else bring its window forward.
@MainActor
enum SessionOpening {
    static func open(_ session: ClaudeSession, tmux: any WorkdeckTmuxing, activator: any WindowActivating) async {
        await tmux.refresh()
        if let name = tmux.sessionName(for: session), await tmux.attach(name: name) { return }
        activator.activate(session)
    }
}
