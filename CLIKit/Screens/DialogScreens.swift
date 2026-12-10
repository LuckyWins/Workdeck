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

    /// A note's lines, then `esc back`.
    static func noteLines(_ text: String, state: InteractiveState) -> [StyledLine] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { StyledLine(" " + CLIText.sanitized(String($0))) }
            + ScreenParts.footer(hint: ScreenParts.hint([("esc", "back")]), state: state)
    }
}
