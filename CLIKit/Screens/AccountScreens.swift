import Foundation

/// An account's action in `/settings`, as the window's buttons on its row (settings spec §5.4).
nonisolated enum AccountAction: Equatable, Sendable {
    case signIn
    case turnOff
    case turnOn
    case remove

    var label: String {
        switch self {
        case .signIn: "Sign In"
        case .turnOff: InstanceText.turnOffAction
        case .turnOn: InstanceText.turnOnAction
        case .remove: InstanceText.removeAction
        }
    }

    /// Its identity among the screen's items (`InteractiveModel.itemKeys`).
    var key: String {
        switch self {
        case .signIn: "account-action:sign-in"
        case .turnOff: "account-action:turn-off"
        case .turnOn: "account-action:turn-on"
        case .remove: "account-action:remove"
        }
    }
}

/// `/settings`'s account screens (settings spec §5.4): an account's actions, the box that names a new one and the
/// window's Remove question. The window's texts come from `InstanceText` and `InstanceNameError`; names, emails and
/// every text from the app have their control characters removed here.
nonisolated enum AccountScreens {
    static let actionsHint = ScreenParts.hint([("esc", "back")])
    /// The window's Remove alert's buttons.
    static let removeChoices = [InstanceText.removeButton, "Cancel"]
    /// The name box's title: the row's label without its marks.
    static let addTitle = "Add account"
    /// Why nothing runs over SSH without tmux: an SSH login has no login Keychain, Workdeck's tmux server has the
    /// Mac's (CLI spec §3.3).
    static let sshRefusal = [
        "Signing in over SSH needs tmux on this Mac: brew install tmux",
        "A login made in an SSH session can't be saved to the Keychain.",
    ]

    // MARK: Actions

    /// Sign In for an extra account that is not signed in, Turn off or Turn on for every account, Remove… for every
    /// extra one, as the window's row; a name the app no longer reports has none.
    static func actions(for name: String, report: SettingsReport?) -> [AccountAction] {
        guard let account = report?.accounts.first(where: { $0.name == name }) else { return [] }
        let isMain = name == ClaudeInstance.mainName
        return (isMain || isSignedIn(account) ? [] : [.signIn]) + [account.isOn ? .turnOff : .turnOn]
            + (isMain ? [] : [.remove])
    }

    /// Whether `name` is the last account on: it cannot be turned off, and the actions say so.
    static func isLastOn(_ name: String, report: SettingsReport?) -> Bool {
        guard let accounts = report?.accounts else { return false }
        return accounts.filter(\.isOn).map(\.name) == [name]
    }

    /// Whether the app read an email for the account; an empty one is none, as the row shows it.
    static func isSignedIn(_ account: AccountReport) -> Bool {
        !(account.email ?? "").isEmpty
    }

    /// `dev · not signed in`, then the actions with `›` on the selected one (spec §5.4's mockup).
    static func actionsLines(_ state: InteractiveState, name: String, width: Int, height: Int) -> [StyledLine] {
        let report = state.data.settings?.report
        let index = report?.accounts.firstIndex { $0.name == name }
        let email = index.flatMap { report?.accounts[$0].email }.map(CLIText.sanitized).flatMap { $0.isEmpty ? nil : $0 }
        var lines = [StyledLine([
            ScreenParts.spaces(1), StyledSpan(CLIText.sanitized(name), index.map { .account($0) } ?? .bold),
            StyledSpan(" · ", .dim), email.map { StyledSpan($0) } ?? StyledSpan(SettingsScreen.notSignedIn, .dim),
        ])]
        for (position, action) in actions(for: name, report: report).enumerated() {
            let isSelected = position == state.selection
            lines.append(StyledLine(ScreenParts.marker(isSelected: isSelected)
                + [StyledSpan(action.label, isSelected ? .bold : .plain)]))
            // The window's help for the switch of the last account on, as the action's note.
            if action == .turnOff, isLastOn(name, report: report) {
                lines.append(StyledLine([ScreenParts.spaces(3), StyledSpan(InstanceText.lastOnHelp, .dim)]))
            }
        }
        return lines + ScreenParts.footer(hint: actionsHint, state: state)
    }

    // MARK: Adding

    /// The window's message for the typed name (`InstanceNameError.check` against the accounts the app reported);
    /// none while nothing is typed, as the window shows none then.
    static func nameProblem(_ name: String, report: SettingsReport?) -> InstanceNameError? {
        guard !name.isEmpty else { return nil }
        return InstanceNameError.check(name, existing: report?.accounts.map(\.name) ?? [])
    }

    /// Whether ⏎ adds the typed name: as the window's Add button, enabled for a name it does not complain about.
    static func canAdd(_ name: String, report: SettingsReport?) -> Bool {
        !name.isEmpty && nameProblem(name, report: report) == nil
    }

    static let addHint = [
        StyledSpan("⏎", .key), StyledSpan(" add · ", .dim), StyledSpan("esc", .key), StyledSpan(" cancel", .dim),
    ]

    /// The box with a text line (spec §5.4): `Name`, the typed name or the window's prompt `work` dimmed, and the
    /// window's message under it while the name is not one the window would add.
    static func addLines(_ state: InteractiveState, width: Int, height: Int) -> [StyledLine] {
        let boxWidth = QuestionBox.width(forTerminal: width)
        let name = CLIText.sanitized(state.filter)
        let field: [StyledSpan] = name.isEmpty
            ? [StyledSpan("▏", .accent), StyledSpan(InstanceText.namePrompt, .dim)]
            : [StyledSpan(name), StyledSpan("▏", .accent)]
        var body: [[StyledSpan]] = [[StyledSpan(addTitle)], [], [StyledSpan(InstanceText.nameLabel, .bold), ScreenParts.spaces(2)] + field]
        if let problem = nameProblem(state.filter, report: state.data.settings?.report) {
            body += QuestionBox.wrap([StyledSpan(problem.message, .error)], to: max(1, boxWidth - 4))
        }
        body += [[], addHint]
        return ScreenParts.box(title: "", lines: body, width: boxWidth, border: .accent) + ScreenParts.messageLines(state)
    }

    // MARK: Removing

    /// The window's Remove alert as a question box: its title, its text with the account's alias and folder,
    /// `1. Remove` / `2. Cancel`.
    static func removeLines(_ state: InteractiveState, name: String, width: Int, height: Int) -> [StyledLine] {
        let home = state.data.home
        let text = InstanceText.removeMessage(.extra(named: name, home: home), home: home)
        let message = ScreenParts.messageLines(state)
        return QuestionBox.lines(
            titleLines: [[StyledSpan(CLIText.sanitized(InstanceText.removeTitle(name)))], [StyledSpan(CLIText.sanitized(text))]],
            choices: removeChoices.map { [StyledSpan($0)] }, selected: state.selection,
            hint: QuestionBox.hint(choiceCount: removeChoices.count), border: .accent,
            width: QuestionBox.width(forTerminal: width), height: height - 1 - message.count
        ) + message
    }

    // MARK: Messages

    /// The two lines said instead of signing in over SSH without tmux.
    static var sshRefusalMessage: StyledLine {
        StyledLine(sshRefusal.joined(separator: "\n"), .error)
    }

    /// The message line while the app adds the account (and the sign-in after it starts).
    static func addingNotice(_ name: String) -> StyledLine {
        StyledLine("Adding \(CLIText.sanitized(name))…", .dim)
    }

    static func removingNotice(_ name: String) -> StyledLine {
        StyledLine("Removing \(CLIText.sanitized(name))…", .dim)
    }

    /// While the app turns the account off or on.
    static func poweringNotice(_ name: String, on: Bool) -> StyledLine {
        StyledLine("Turning \(CLIText.sanitized(name)) \(on ? "on" : "off")…", .dim)
    }

    /// While the app and Workdeck's tmux start the sign-in.
    static func signingInNotice(_ name: String) -> StyledLine {
        StyledLine("Signing in to \(CLIText.sanitized(name))…", .dim)
    }
}
