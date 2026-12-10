import Foundation

/// The question box that picks an account (spec §5.4).
nonisolated enum AccountPickerScreen {
    /// `Continue "Fix due date colors" with which account?`
    static func question(_ purpose: AccountPicker.Purpose) -> String {
        switch purpose {
        case .continueChat(let chat): "Continue \"\(CLIChats.displayTitle(chat))\" with which account?"
        case .newChat(_, let project): "Start a new chat in \(CLIText.sanitized(project)) with which account?"
        case .link(let chat): "Link \"\(CLIChats.displayTitle(chat))\" into which account?"
        case .unlink(let chat): "Unlink \"\(CLIChats.displayTitle(chat))\" from which account?"
        }
    }

    /// `main   5h 92% · wk 61%   owner`: the name in its color, the account's limits in level colors, and for a
    /// chat what picking it does (`owner`, `linked`, `links it in`).
    static func choice(_ name: String, nameWidth: Int, purpose: AccountPicker.Purpose, data: InteractiveData) -> [StyledSpan] {
        let shown = CLIText.sanitized(name)
        var spans = [StyledSpan(shown, ScreenParts.accountRole(name, instances: data.instances)),
                     ScreenParts.spaces(nameWidth - CLIText.displayWidth(shown) + 3)]
        spans += limits(of: name, data: data)
        if case .continueChat(let chat) = purpose {
            let note = name == chat.owner ? "owner" : (chat.linkedInto.contains(name) ? "linked" : "links it in")
            spans += [ScreenParts.spaces(3), StyledSpan(note, .dim)]
        }
        return spans
    }

    /// `5h 92% · wk 61%`, or `no data yet` for an account without figures.
    private static func limits(of name: String, data: InteractiveData) -> [StyledSpan] {
        guard let windows = data.limits.first(where: { $0.name == name })?.windows else {
            return [StyledSpan("no data yet", .dim)]
        }
        let fiveHour = windows.first { $0.kind == .fiveHour }
        let week = windows.first { $0.kind == .sevenDay }
        return [StyledSpan("5h", .dim)]
            + ScreenParts.percent(fiveHour, level: LimitsLevel.of(fiveHour, thresholds: data.thresholds))
            + [StyledSpan(" · ", .dim), StyledSpan("wk", .dim)]
            + ScreenParts.percent(week, level: LimitsLevel.of(week, thresholds: data.thresholds))
    }

    /// The box and the message line in a terminal `height` rows tall, less its spare row.
    static func lines(_ state: InteractiveState, picker: AccountPicker, width: Int, height: Int) -> [StyledLine] {
        let nameWidth = picker.choices.map { CLIText.displayWidth(CLIText.sanitized($0)) }.max() ?? 0
        let choices = picker.choices.map { choice($0, nameWidth: nameWidth, purpose: picker.purpose, data: state.data) }
        let message = ScreenParts.messageLines(state)
        return QuestionBox.lines(
            title: [StyledSpan(question(picker.purpose))], choices: choices, selected: state.selection,
            hint: QuestionBox.hint(choiceCount: choices.count), border: .accent,
            width: QuestionBox.width(forTerminal: width), height: height - 1 - message.count
        ) + message
    }
}
