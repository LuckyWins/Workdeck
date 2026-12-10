import Foundation

/// Continuing a chat from the view (spec §5.4): which account, whether a live session has the chat open.
nonisolated enum ContinueFlow {
    /// The project's Default Account while it names an instance, otherwise the chat's owner.
    static func defaultTarget(for chat: ChatSummary, data: InteractiveData) -> String {
        data.defaultAccount(forProject: chat.projectDirectoryName) ?? chat.owner
    }

    /// Continues `chat` in `target`: the effect at once, or the warning box while a live session has the chat's ID.
    /// A chat whose folder is gone gives a message and nothing else.
    static func start(_ chat: ChatSummary, target: String, state: inout InteractiveState) -> [InteractiveEffect] {
        guard chat.projectExists, chat.cwd != nil else {
            state.message = StyledLine("This chat's project folder no longer exists.", .error)
            return []
        }
        if let session = state.data.sessions.first(where: { $0.id == chat.id }) {
            let inTmux = state.data.isInWorkdecksTmux(session)
            InteractiveModel.push(
                .confirm(Confirmation(chat: chat, target: target, host: session.hostName, inTmux: inTmux)), &state
            )
            return []
        }
        return launch(chat, target: target, state: &state)
    }

    /// The effect, marking the launch so a second ⏎ is ignored until the loop has run `claude`.
    static func launch(_ chat: ChatSummary, target: String, state: inout InteractiveState) -> [InteractiveEffect] {
        state.isLaunching = true
        return [.continueChat(chat, target, here: runsHere(state.data))]
    }

    /// A new chat in `folder` with `account`, marked like `launch`.
    static func launchNew(in folder: URL, account: String, state: inout InteractiveState) -> [InteractiveEffect] {
        state.isLaunching = true
        return [.newChat(folder, account, here: runsHere(state.data))]
    }

    /// Whether a chat runs in this terminal instead of Workdeck's tmux. Interim, until the view asks first when tmux
    /// is missing (the Run here question, spec §5.5): with tmux installed it runs there, without it here, as before.
    static func runsHere(_ data: InteractiveData) -> Bool {
        data.tmux == nil
    }
}
