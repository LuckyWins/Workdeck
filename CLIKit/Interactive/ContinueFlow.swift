import Foundation

/// Continuing a chat from the view (spec §5.4): which account, whether a live session has the chat open.
nonisolated enum ContinueFlow {
    /// The project's Default Account while it names an account that is on, otherwise where the chat opens without asking
    /// (`ChatAccounts.openAccount`: its owner while on, else the first account it is linked into that is on), and the
    /// owner when none is.
    static func defaultTarget(for chat: ChatSummary, data: InteractiveData) -> String {
        data.defaultAccount(forProject: chat.projectDirectoryName)
            ?? ChatAccounts.openAccount(owner: chat.owner, linkedInto: chat.linkedInto, enabled: data.enabledInstances)?.name
            ?? chat.owner
    }

    /// Continues `chat` in `target`: the effect at once, or the warning box while a live session has the chat's ID.
    /// A chat whose folder is gone gives a message and nothing else.
    static func start(_ chat: ChatSummary, target: String, state: inout InteractiveState) -> [InteractiveEffect] {
        guard chat.projectExists, chat.cwd != nil else {
            state.message = StyledLine("This chat's project folder no longer exists.", .error)
            return []
        }
        if let session = state.data.sessions.first(where: { $0.id == chat.id }) {
            let tmuxName = state.data.tmuxName(for: session)
            InteractiveModel.push(
                .confirm(Confirmation(chat: chat, target: target, host: session.hostName, tmuxName: tmuxName)), &state
            )
            return []
        }
        return launch(chat, target: target, state: &state)
    }

    /// The effect, marking the launch so a second ⏎ is ignored until the loop has run `claude`. Without tmux the
    /// Run here question comes first (spec §5.5) and nothing is marked until it is answered.
    static func launch(_ chat: ChatSummary, target: String, state: inout InteractiveState) -> [InteractiveEffect] {
        guard state.data.tmux != nil else {
            let title = "Run \"\(CLIChats.displayTitle(chat))\" in this terminal?"
            return ask(RunHereQuestion(title: title, then: .continueChat(chat, target, here: true)), &state)
        }
        state.isLaunching = true
        return [.continueChat(chat, target, here: false)]
    }

    /// A new chat in `folder` of the project labelled `project`, with `account`, handled like `launch`.
    static func launchNew(in folder: URL, project: String, account: String, state: inout InteractiveState) -> [InteractiveEffect] {
        guard state.data.tmux != nil else {
            let title = "Start a chat in \(CLIText.sanitized(project)) in this terminal?"
            return ask(RunHereQuestion(title: title, then: .newChat(folder, account, here: true)), &state)
        }
        state.isLaunching = true
        return [.newChat(folder, account, here: false)]
    }

    /// `brew install tmux` in this terminal, marked like a launch since it takes the terminal too.
    static func install(_ state: inout InteractiveState) -> [InteractiveEffect] {
        state.isLaunching = true
        return [.installTmux]
    }

    private static func ask(_ question: RunHereQuestion, _ state: inout InteractiveState) -> [InteractiveEffect] {
        InteractiveModel.push(.runHere(question), &state)
        // Over SSH a chat run here cannot reach Claude Code's login: installing tmux is the way.
        if state.data.isSSH { state.selection = 1 }
        return []
    }
}
