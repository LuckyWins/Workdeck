import Foundation

/// Continuing a chat from the view (spec §5.4): which account, whether a live session has the chat open.
nonisolated enum ContinueFlow {
    /// The project's Default Account while it names an instance, otherwise the chat's owner.
    static func defaultTarget(for chat: ChatSummary, data: InteractiveData) -> String {
        if let account = data.defaultAccounts[chat.projectDirectoryName], data.instances.contains(where: { $0.name == account }) {
            return account
        }
        return chat.owner
    }

    /// Continues `chat` in `target`: the effect at once, or the warning box while a live session has the chat's ID.
    /// A chat whose folder is gone gives a message and nothing else.
    static func start(_ chat: ChatSummary, target: String, state: inout InteractiveState) -> [InteractiveEffect] {
        guard chat.projectExists, chat.cwd != nil else {
            state.message = StyledLine("This chat's project folder no longer exists.", .error)
            return []
        }
        if let session = state.data.sessions.first(where: { $0.id == chat.id }) {
            InteractiveModel.push(.confirm(Confirmation(chat: chat, target: target, host: session.hostName)), &state)
            return []
        }
        return launch(chat, target: target, state: &state)
    }

    /// The effect, marking the launch so a second ⏎ is ignored until the loop has run `claude`.
    static func launch(_ chat: ChatSummary, target: String, state: inout InteractiveState) -> [InteractiveEffect] {
        state.isLaunching = true
        return [.continueChat(chat, target)]
    }
}
