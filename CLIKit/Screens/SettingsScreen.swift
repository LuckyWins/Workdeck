import Foundation

/// `/settings` (settings spec §5.1): Workdeck's settings and accounts as the app answered them, with `›` on the row ⏎
/// changes, and the question boxes of §5.2. Every string from the answer has its control characters removed here.
nonisolated enum SettingsScreen {
    static let title = "Settings"
    static let hint = ScreenParts.hint([("↑↓", "move"), ("⏎", "change"), ("esc", "back")])
    /// The column the rows' values end at, as in spec §5.1's mockup; a narrower terminal's content width.
    static let valueEdge = 52

    static let launchAtLogin = "Launch at login"
    static let batteryFloor = "Closed-Lid Mode: turn off below"
    static let helper = "Helper"
    static let statusLine = "Status line"
    static let sessionHooks = "Session hooks"
    static let fetchUsage = "Fetch usage from Anthropic (unofficial)"
    static let tmuxChats = "Run Terminal chats in tmux"
    static let addAccount = "+ Add account…"

    static let on = "● on"
    static let off = "○ off"
    static let connected = "connected"
    static let notConnected = "not connected"
    static let helperApproved = "✓ approved"
    static let helperNeedsApproval = "needs approval"
    static let helperNotRegistered = "installed on first use"
    static let notSignedIn = "not signed in"
    static let codexNotFound = "not found"

    /// The label of the row a `set` request changes.
    static func label(for setting: LinkSetting) -> String {
        switch setting {
        case .launchAtLogin: launchAtLogin
        case .batteryFloor: batteryFloor
        case .fetchUsage: fetchUsage
        case .tmuxChats: tmuxChats
        }
    }

    /// The message line while the app changes `setting`: it can take seconds, an app start more.
    static func changingNotice(_ setting: LinkSetting) -> StyledLine {
        StyledLine("Changing \(label(for: setting))…", .dim)
    }

    /// After the battery floor's current value in its box.
    static let currentMark = "current"
    static let fetchUsageChoices = ["Turn on", "Cancel"]

    // MARK: Rows

    /// Every row in the order drawn.
    static func rows(_ report: SettingsReport) -> [SettingsRow] {
        [.launchAtLogin, .batteryFloor, .helper, .statusLine, .claudeHooks, .fetchUsage, .tmuxChats]
            + report.accounts.map { .account($0.name) }
            + [.addAccount, .codexHooks, .version]
    }

    /// The rows ↑↓ move through: all but the ones that only show.
    static func selectableRows(_ report: SettingsReport) -> [SettingsRow] {
        rows(report).filter(\.isSelectable)
    }

    /// The selectable rows' keys; none while the app is asked or cannot be reached.
    static func itemKeys(_ state: InteractiveState) -> [String] {
        guard let report = state.data.settings?.report else { return [] }
        return selectableRows(report).map(\.key)
    }

    /// The row `state.selection` is on.
    static func selectedRow(_ state: InteractiveState) -> SettingsRow? {
        guard let report = state.data.settings?.report else { return nil }
        let rows = selectableRows(report)
        return rows.indices.contains(state.selection) ? rows[state.selection] : nil
    }

    // MARK: The screen

    static func lines(_ state: InteractiveState, width: Int, height: Int) -> [StyledLine] {
        let head = StyledLine([ScreenParts.spaces(1), StyledSpan(title, .bold)])
        let back = ScreenParts.hint([("esc", "back")])
        guard let load = state.data.settings else {
            let text = state.isStartingApp ? TmuxRunner.startingApp : LidScreen.reading
            return [head, StyledLine([ScreenParts.spaces(3), StyledSpan(text, .dim)])]
                + ScreenParts.footer(hint: back, state: state)
        }
        guard case .report(let report) = load else {
            let problem = [StyledSpan(CLIText.sanitized(load.unreachableText), .error)]
            return [head] + wrapped(problem, indent: 1, width: width) + ScreenParts.footer(hint: back, state: state)
        }
        let footer = ScreenParts.footer(hint: hint, state: state)
        let blocks = blocks(report, state: state, width: width)
        let body = blocks.flatMap(\.lines)
        let visible = max(1, height - 1 - 1 - footer.count)
        guard body.count > visible else { return [head] + body + footer }
        // Scrolled just enough to show the selected row with the lines under it.
        let selected = selectedRow(state)
        var start = 0
        var end = 0
        for block in blocks {
            end += block.lines.count
            if block.row != nil, block.row == selected {
                start = end - block.lines.count
                break
            }
        }
        let first = min(start, max(0, end - visible))
        return [head] + body[first..<min(body.count, first + visible)] + footer
    }

    /// A row's lines, or a heading's or a blank line's (`row` is `nil` then).
    private struct Block {
        var row: SettingsRow?
        var lines: [StyledLine]
    }

    private static func blocks(_ report: SettingsReport, state: InteractiveState, width: Int) -> [Block] {
        let selected = selectedRow(state)
        func heading(_ text: String) -> [Block] {
            [Block(row: nil, lines: [ScreenParts.blank]),
             Block(row: nil, lines: [StyledLine([ScreenParts.spaces(1), StyledSpan(text, .bold)])])]
        }
        func entry(_ row: SettingsRow, _ label: String, _ value: [StyledSpan], under: [StyledSpan]? = nil,
                   isEnabled: Bool = true) -> Block {
            let isSelected = row == selected
            let role: StyleRole = !isEnabled ? .dim : (isSelected ? .bold : .plain)
            var lines = valueRow([StyledSpan(label, role)], value: value, isSelected: isSelected, width: width)
            if let under { lines += wrapped(under, indent: 3, width: width) }
            return Block(row: row, lines: lines + noteLines(for: row, state: state, width: width))
        }

        var blocks = heading("General")
        blocks.append(entry(.launchAtLogin, launchAtLogin, switchValue(report.launchAtLogin)))
        blocks.append(entry(.batteryFloor, batteryFloor, [StyledSpan("\(report.batteryFloor)%")]))
        let approval = report.helper.state == .needsApproval ? [StyledSpan(LidScreen.approvalText, .waiting)] : nil
        blocks.append(entry(.helper, helper, helperValue(report.helper), under: approval))

        blocks += heading("Claude Code")
        blocks.append(entry(.statusLine, statusLine, connectionValue(report.statusLine), under: errorSpans(report.statusLine)))
        blocks.append(entry(.claudeHooks, sessionHooks, connectionValue(report.claudeHooks), under: errorSpans(report.claudeHooks)))
        blocks.append(entry(.fetchUsage, fetchUsage, switchValue(report.fetchUsage)))
        let tmuxEnabled = TmuxSettingText.isEnabled(tmuxAvailable: report.tmuxInstalled)
        blocks.append(entry(
            .tmuxChats, tmuxChats, switchValue(report.tmuxChats, isEnabled: tmuxEnabled),
            under: tmuxEnabled ? nil : [StyledSpan(TmuxSettingText.caption(tmuxAvailable: false), .dim)],
            isEnabled: tmuxEnabled))

        blocks += heading("Accounts")
        let nameWidth = report.accounts.map { CLIText.displayWidth(CLIText.sanitized($0.name)) }.max() ?? 0
        for (index, account) in report.accounts.enumerated() {
            let row = SettingsRow.account(account.name)
            let isSelected = row == selected
            var lines = valueRow(accountLabel(account, index: index, nameWidth: nameWidth, isSelected: isSelected),
                                 value: accountValue(account), isSelected: isSelected, width: width)
            if let note = account.note.map(CLIText.sanitized), !note.isEmpty {
                lines += wrapped([StyledSpan(note, .waiting)], indent: 3, width: width)
            }
            blocks.append(Block(row: row, lines: lines + noteLines(for: row, state: state, width: width)))
        }
        blocks.append(entry(.addAccount, addAccount, []))

        blocks += heading("Codex")
        var codex = connectionValue(report.codexHooks)
        if !report.codexFound { codex = [StyledSpan(codexNotFound, .dim), StyledSpan(" · ", .dim)] + codex }
        blocks.append(entry(.codexHooks, sessionHooks, codex, under: errorSpans(report.codexHooks)))
        blocks.append(Block(row: nil, lines: [ScreenParts.blank]))
        let version = StyledLine([ScreenParts.spaces(1), StyledSpan(versionText(report.version, available: state.data.availableUpdate), .dim)])
        blocks.append(Block(row: .version, lines: wrappedVersion(version, width: width)))
        blocks.append(Block(row: nil, lines: [ScreenParts.blank]))
        return blocks
    }

    /// `Workdeck 1.8.0`, then `· 1.9.0 is available · /update` while the app remembers a newer version (§5.1, §5.6).
    static func versionText(_ version: String, available: AvailableUpdate?) -> String {
        let installed = "Workdeck " + CLIText.sanitized(version)
        guard let available else { return installed }
        return installed + " · " + CLIText.sanitized(available.version) + " is available · /update"
    }

    /// The version line, broken at spaces on a narrow terminal like the lines under the rows.
    private static func wrappedVersion(_ line: StyledLine, width: Int) -> [StyledLine] {
        guard ScreenParts.width(line.spans) > max(10, width - 1) else { return [line] }
        return wrapped(Array(line.spans.dropFirst()), indent: 1, width: width)
    }

    /// The marker, the label, and the value ending at `valueEdge`; two spaces after the label when it ends later, and
    /// under the row when it does not fit beside the label at all.
    private static func valueRow(_ label: [StyledSpan], value: [StyledSpan], isSelected: Bool, width: Int) -> [StyledLine] {
        let marker = ScreenParts.marker(isSelected: isSelected)
        let content = ScreenParts.contentWidth(width)
        let edge = min(valueEdge, content)
        let used = ScreenParts.width(marker) + ScreenParts.width(label)
        let valueWidth = ScreenParts.width(value)
        guard valueWidth > 0 else { return [StyledLine(marker + label)] }
        if used + 2 + valueWidth <= edge {
            return [StyledLine(marker + label + [ScreenParts.spaces(edge - used - valueWidth)] + value)]
        }
        if used + 2 + valueWidth <= content {
            return [StyledLine(marker + label + [ScreenParts.spaces(2)] + value)]
        }
        return [StyledLine(marker + label)] + wrapped(value, indent: 3, width: width)
    }

    /// Text under a row, broken at spaces to the terminal's width.
    private static func wrapped(_ spans: [StyledSpan], indent: Int, width: Int) -> [StyledLine] {
        QuestionBox.wrap(spans, to: max(10, width - 1 - indent)).map { StyledLine([ScreenParts.spaces(indent)] + $0) }
    }

    /// The app's answer about this row, until the next change; its detail on lines of its own, as it is.
    private static func noteLines(for row: SettingsRow, state: InteractiveState, width: Int) -> [StyledLine] {
        guard let note = state.settingsNote, note.row == row else { return [] }
        let lines = wrapped([StyledSpan(CLIText.sanitized(note.text), .error)], indent: 3, width: width)
        guard let detail = note.detail.map(CLIText.sanitized), !detail.isEmpty else { return lines }
        return lines + verbatim(detail, indent: 3, width: width)
    }

    /// A line to copy, such as the alias line to delete from `~/.zshrc`: never wrapped at its spaces, which would
    /// change them, only broken where the terminal ends.
    private static func verbatim(_ text: String, indent: Int, width: Int) -> [StyledLine] {
        let room = max(10, width - 1 - indent)
        var pieces: [String] = []
        var piece = ""
        var used = 0
        for character in text {
            let columns = CLIText.displayWidth(String(character))
            if used + columns > room, !piece.isEmpty {
                pieces.append(piece)
                piece = ""
                used = 0
            }
            piece.append(character)
            used += columns
        }
        if !piece.isEmpty { pieces.append(piece) }
        return pieces.map { StyledLine([ScreenParts.spaces(indent), StyledSpan($0)]) }
    }

    private static func switchValue(_ isOn: Bool, isEnabled: Bool = true) -> [StyledSpan] {
        [StyledSpan(isOn ? on : off, !isEnabled ? .dim : (isOn ? .working : .dim))]
    }

    private static func connectionValue(_ connection: ConnectionReport) -> [StyledSpan] {
        [connection.connected ? StyledSpan(connected) : StyledSpan(notConnected, .dim)]
    }

    private static func errorSpans(_ connection: ConnectionReport) -> [StyledSpan]? {
        guard let error = connection.error.map(CLIText.sanitized), !error.isEmpty else { return nil }
        return [StyledSpan(error, .error)]
    }

    /// The window's Helper row in four states (settings spec §5.1).
    private static func helperValue(_ helper: HelperReport) -> [StyledSpan] {
        switch helper.state {
        case .approved: [StyledSpan(helperApproved)]
        case .needsApproval: [StyledSpan(helperNeedsApproval, .waiting)]
        case .notRegistered: [StyledSpan(helperNotRegistered, .dim)]
        case .unavailable: [StyledSpan(CLIText.sanitized(helper.message ?? "unavailable"), .error)]
        }
    }

    /// `dev    dev@example.com`: the name in the account's color, padded to the widest, then the email, bold on the
    /// selected row as every selected label, or `not signed in`, dim.
    private static func accountLabel(_ account: AccountReport, index: Int, nameWidth: Int, isSelected: Bool) -> [StyledSpan] {
        let name = CLIText.sanitized(account.name)
        let email = account.email.map(CLIText.sanitized).flatMap { $0.isEmpty ? nil : $0 }
        return [StyledSpan(name, .account(index)), ScreenParts.spaces(nameWidth - CLIText.displayWidth(name) + 3),
                email.map { StyledSpan($0, isSelected ? .bold : .plain) } ?? StyledSpan(notSignedIn, .dim)]
    }

    /// The app's connection line, for the extra accounts only (as in the window): secondary when all is connected,
    /// orange otherwise.
    private static func accountSummary(_ account: AccountReport) -> [StyledSpan] {
        guard account.name != ClaudeInstance.mainName,
              let summary = account.summary.map(CLIText.sanitized), !summary.isEmpty else { return [] }
        return [StyledSpan(summary, summary.hasSuffix("✓") ? .secondary : .waiting)]
    }

    /// `on` or `off`, then the connection line while the account is on (an account that is off is only hidden: its
    /// connections are not the row's news).
    private static func accountValue(_ account: AccountReport) -> [StyledSpan] {
        guard account.isOn else { return [StyledSpan(off, .dim)] }
        let summary = accountSummary(account)
        return [StyledSpan(on, .working)] + (summary.isEmpty ? [] : [StyledSpan(" · ", .dim)] + summary)
    }

    // MARK: Questions

    /// The battery floor's values in a box, the current one marked; the selection starts on it.
    static func batteryFloorLines(_ state: InteractiveState, width: Int, height: Int) -> [StyledLine] {
        let current = state.data.settings?.report?.batteryFloor
        let choices = BatteryFloor.options.map { value -> [StyledSpan] in
            value == current
                ? [StyledSpan("\(value)%"), ScreenParts.spaces(3), StyledSpan(currentMark, .dim)]
                : [StyledSpan("\(value)%")]
        }
        let message = ScreenParts.messageLines(state)
        return QuestionBox.lines(
            title: [StyledSpan(batteryFloor)], choices: choices, selected: state.selection,
            hint: QuestionBox.hint(choiceCount: choices.count), border: .accent,
            width: QuestionBox.width(forTerminal: width), height: height - 1 - message.count
        ) + message
    }

    /// The window's text beside Fetch usage before it turns on: a warning box, `1. Turn on` / `2. Cancel`.
    static func fetchUsageLines(_ state: InteractiveState, width: Int, height: Int) -> [StyledLine] {
        let message = ScreenParts.messageLines(state)
        return QuestionBox.lines(
            titleLines: [[StyledSpan("! ", .waiting), StyledSpan(fetchUsage)], [StyledSpan(LimitsText.apiDisclaimer)]],
            choices: fetchUsageChoices.map { [StyledSpan($0)] }, selected: state.selection,
            hint: QuestionBox.hint(choiceCount: fetchUsageChoices.count), border: .waiting,
            width: QuestionBox.width(forTerminal: width), height: height - 1 - message.count
        ) + message
    }
}

private nonisolated extension SettingsLoad {
    var unreachableText: String {
        if case .unreachable(let text) = self { return text }
        return ""
    }
}
