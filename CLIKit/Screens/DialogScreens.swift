import Foundation

/// The warning before continuing a chat that is open elsewhere, and a note of a few lines.
nonisolated enum DialogScreens {
    static let confirmChoices = ["Continue anyway", "Cancel"]
    static let tmuxConfirmChoices = ["Attach to it", "Continue anyway", "Cancel"]

    static func confirmChoices(inTmux: Bool) -> [String] {
        inTmux ? tmuxConfirmChoices : confirmChoices
    }

    /// The warning box of spec §5.4 without tmux: orange border, the last sentence orange; with the message line, in
    /// a terminal `height` rows tall less its spare row.
    static func confirmationLines(_ state: InteractiveState, confirmation: Confirmation, width: Int, height: Int) -> [StyledLine] {
        let title = [
            StyledSpan("! ", .waiting),
            StyledSpan("\"\(CLIChats.displayTitle(confirmation.chat))\" is open in \(confirmation.inTmux ? "Workdeck's tmux" : CLIText.sanitized(confirmation.host)) on this Mac. "),
            StyledSpan("Writing to it from two places corrupts it.", .waiting),
        ]
        let message = ScreenParts.messageLines(state)
        let choices = confirmChoices(inTmux: confirmation.inTmux)
        return QuestionBox.lines(
            title: title, choices: choices.map { [StyledSpan($0)] }, selected: state.selection,
            hint: QuestionBox.hint(choiceCount: choices.count), border: .waiting,
            width: QuestionBox.width(forTerminal: width), height: height - 1 - message.count
        ) + message
    }

    static let endChoices = [ChatEnd.confirm, ChatEnd.cancel]

    /// The question before a chat is ended: its title, what ends, `1. End Chat` red.
    static func endLines(_ state: InteractiveState, question: ChatEndQuestion, width: Int, height: Int) -> [StyledLine] {
        let message = ScreenParts.messageLines(state)
        return QuestionBox.lines(
            titleLines: [[StyledSpan(ChatEnd.title)], [StyledSpan(CLIChats.displayTitle(question.chat), .bold)], [StyledSpan(question.end.text)]],
            choices: [[StyledSpan(ChatEnd.confirm, .error)], [StyledSpan(ChatEnd.cancel)]], selected: state.selection,
            hint: QuestionBox.hint(choiceCount: endChoices.count), border: .waiting,
            width: QuestionBox.width(forTerminal: width), height: height - 1 - message.count
        ) + message
    }

    static let runHereChoices = ["Run here", "Install tmux first", "Cancel"]
    static let installChoices = ["Install", "Cancel"]
    static let sshLines = ["Over SSH, Claude Code can't reach its login", "unless you run security unlock-keychain first."]
    static let homebrewMissing = "Install Homebrew from https://brew.sh, then run: brew install tmux"

    /// The Run here question of spec §5.5: accent border, the two SSH lines after the title over SSH.
    static func runHereLines(_ state: InteractiveState, question: RunHereQuestion, width: Int, height: Int) -> [StyledLine] {
        var title = [[StyledSpan(question.title)], [StyledSpan("It ends when this connection closes.")]]
        if state.data.isSSH { title += sshLines.map { [StyledSpan($0)] } }
        let message = ScreenParts.messageLines(state)
        return QuestionBox.lines(
            titleLines: title, choices: runHereChoices.map { [StyledSpan($0)] }, selected: state.selection,
            hint: QuestionBox.hint(choiceCount: runHereChoices.count), border: .accent,
            width: QuestionBox.width(forTerminal: width), height: height - 1 - message.count
        ) + message
    }

    /// `Install tmux with Homebrew?`
    static func installLines(_ state: InteractiveState, width: Int, height: Int) -> [StyledLine] {
        let message = ScreenParts.messageLines(state)
        return QuestionBox.lines(
            titleLines: [[StyledSpan("Install tmux with Homebrew?")], [StyledSpan("Runs: brew install tmux", .dim)]],
            choices: installChoices.map { [StyledSpan($0)] }, selected: state.selection,
            hint: QuestionBox.hint(choiceCount: installChoices.count), border: .accent,
            width: QuestionBox.width(forTerminal: width), height: height - 1 - message.count
        ) + message
    }

    /// `Update Workdeck A → B?` (settings spec §5.6): what restarts and what keeps running, `1. Update` / `2. Cancel`.
    static func updateLines(_ state: InteractiveState, from: String, to: String, width: Int, height: Int) -> [StyledLine] {
        let message = ScreenParts.messageLines(state)
        return QuestionBox.lines(
            titleLines: [[StyledSpan(CLIUpdate.question(from: from, to: to))], [StyledSpan(CLIUpdate.restartText)]],
            choices: CLIUpdate.choices.map { [StyledSpan($0)] }, selected: state.selection,
            hint: QuestionBox.hint(choiceCount: CLIUpdate.choices.count), border: .accent,
            width: QuestionBox.width(forTerminal: width), height: height - 1 - message.count
        ) + message
    }

    /// A note's lines, then `esc back`.
    static func noteLines(_ text: String, state: InteractiveState) -> [StyledLine] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { StyledLine(" " + CLIText.sanitized(String($0))) }
            + ScreenParts.footer(hint: ScreenParts.hint([("esc", "back")]), state: state)
    }
}
