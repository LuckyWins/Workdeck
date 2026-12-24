import Foundation

/// `/macs` as drawn (artboard 0S): the two lists with an open invitation, Add a Mac with its sign-in box, a Mac's box and
/// Remove's question. Names come without control characters (`AppLinking.macs`).
nonisolated enum MacsScreen {
    static let title = "Macs"
    static let invite = "+ Invite another Mac…"
    static let add = "+ Add a Mac…"
    static let addTitle = "Add a Mac"
    static let placeholder = "Paste an invitation, or type user@host"
    static let remoteLoginOff = "Other Macs connect through Remote Login. Turn it on first."
    static let tryNow = "Try Now"
    static let remove = "Remove…"
    static let removeChoices = ["Remove", "Cancel"]

    static let inviteKey = "macs:invite"
    static let addKey = "macs:add"
    static let lineKey = "macs:line"

    /// The names' column, its gap included.
    private static let nameWidth = 19
    private static let caret = StyledSpan("▍")

    // MARK: Rows

    static func rows(_ state: InteractiveState) -> [MacsReport.Row] {
        guard let report = state.data.macs?.report else { return [] }
        return report.visitors + report.macs
    }

    static func itemKeys(_ state: InteractiveState) -> [String] {
        guard let report = state.data.macs?.report else { return [] }
        return report.visitors.map(\.id) + (canInvite(report) ? [inviteKey] : []) + report.macs.map(\.id) + [addKey]
    }

    static func addKeys(_ state: InteractiveState) -> [String] {
        (state.data.macs?.report?.candidates ?? []).map { "macs:candidate:" + $0.id } + [lineKey]
    }

    private static func canInvite(_ report: MacsReport) -> Bool { report.isRemoteLoginOn != false }

    /// The open invitation while it is on screen.
    static func shownInvitation(_ state: InteractiveState) -> MacsReport.Invitation? {
        guard !state.macs.hidesInvitation, let invitation = state.data.macs?.report?.invitation, invitation.until > state.now else { return nil }
        return invitation
    }

    private static func day(_ date: Date, now: Date, calendar: Calendar, today: String) -> String {
        calendar.isDate(date, inSameDayAs: now) ? today : LimitsText.formatted(date, "MMM d", calendar: calendar)
    }

    private static func time(_ date: Date, now: Date, calendar: Calendar) -> String {
        day(date, now: now, calendar: calendar, today: LimitsText.formatted(date, "HH:mm", calendar: calendar))
    }

    /// What `workdeck macs` says after the state.
    static func detail(_ row: MacsReport.Row, now: Date, calendar: Calendar) -> String {
        guard let since = row.since else { return "" }
        return row.isConnected ? "since " + day(since, now: now, calendar: calendar, today: "today")
            : "last seen " + time(since, now: now, calendar: calendar)
    }

    private static func state(_ row: MacsReport.Row, now: Date, calendar: Calendar) -> [StyledSpan] {
        if row.isConnected {
            let detail = detail(row, now: now, calendar: calendar)
            return [StyledSpan("● " + row.state, .level(.normal))] + (detail.isEmpty ? [] : [StyledSpan("  " + detail, .dim)])
        }
        return [StyledSpan("○ " + row.state + (row.since.map { " · " + time($0, now: now, calendar: calendar) } ?? ""), .dim)]
    }

    // MARK: The lists

    static func lines(_ state: InteractiveState, width: Int, height: Int, calendar: Calendar = .current) -> [StyledLine] {
        let head = [StyledLine([ScreenParts.spaces(1), StyledSpan(title, .bold)])]
        let back = ScreenParts.hint([("esc", "back")])
        guard let load = state.data.macs else {
            let text = state.isStartingApp ? TmuxRunner.startingApp : LidScreen.reading
            return head + [StyledLine([ScreenParts.spaces(3), StyledSpan(text, .dim)])] + ScreenParts.footer(hint: back, state: state)
        }
        let report: MacsReport
        switch load {
        case .report(let value): report = value
        case .unreachable(let text):
            return head + wrapped([StyledSpan(CLIText.sanitized(text), .error)], indent: 1, width: width) + ScreenParts.footer(hint: back, state: state)
        }
        let selected = InteractiveModel.selectedKey(state)
        var body = List()
        func rows(_ rows: [MacsReport.Row]) {
            // Every state starts in one column, as long as there is room for it.
            let widest = (report.visitors + report.macs).map { CLIText.displayWidth($0.names) }.max() ?? 0
            let names = max(4, min(max(nameWidth, widest + 2), width - 1 - 3 - 18))
            for row in rows {
                body.add(self.row(row.names, self.state(row, now: state.now, calendar: calendar), names: names, isSelected: row.id == selected, width: width), isSelected: row.id == selected)
            }
        }
        body.heading(CLIMacs.visitorsTitle)
        rows(report.visitors)
        if canInvite(report) {
            body.add([label(invite, isSelected: selected == inviteKey)], isSelected: selected == inviteKey)
        } else {
            body.add(wrapped([StyledSpan(remoteLoginOff, .waiting)], indent: 3, width: width))
        }
        body.heading(CLIMacs.seenTitle)
        rows(report.macs)
        body.add([label(add, isSelected: selected == addKey)], isSelected: selected == addKey)

        let invitation = shownInvitation(state).map { invitationLines($0, now: state.now, width: width) } ?? []
        let hint = invitation.isEmpty ? ScreenParts.hint([("↑↓", "move"), ("⏎", "open"), ("esc", "back")])
            : ScreenParts.hint([("⏎", "done"), ("x", "cancel the invitation")])
        let foot = invitation + [ScreenParts.blank] + ScreenParts.footer(hint: hint, state: state)
        return head + body.fitted(to: height - 1 - head.count - foot.count) + foot
    }

    private static func label(_ text: String, isSelected: Bool) -> StyledLine {
        StyledLine(ScreenParts.marker(isSelected: isSelected) + [StyledSpan(text, isSelected ? .bold : .plain)])
    }

    /// The name and what is said of it, under the name where it does not fit beside it.
    private static func row(_ name: String, _ value: [StyledSpan], names: Int, isSelected: Bool, width: Int) -> [StyledLine] {
        let marker = ScreenParts.marker(isSelected: isSelected)
        let role: StyleRole = isSelected ? .bold : .plain
        if 3 + names + ScreenParts.width(value) <= width - 1 {
            return [StyledLine(marker + ScreenParts.fitted([StyledSpan(CLIText.truncated(name, to: names - 2), role)], to: names) + value)]
        }
        return [StyledLine(marker + [StyledSpan(CLIText.truncated(name, to: max(1, width - 4)), role)])] + wrapped(value, indent: 3, width: width)
    }

    /// Under a blank line, broken at the box's width: the other Mac leaves the breaks out.
    private static func invitationLines(_ invitation: MacsReport.Invitation, now: Date, width: Int) -> [StyledLine] {
        let seconds = max(0, Int(invitation.until.timeIntervalSince(now).rounded()))
        let left = "\(seconds / 60):" + String(format: "%02d", seconds % 60)
        let room = max(1, min(QuestionBox.preferredWidth, width - 2))
        let characters = Array(invitation.text)
        let pieces = stride(from: 0, to: characters.count, by: room).map { String(characters[$0..<min($0 + room, characters.count)]) }
        return [ScreenParts.blank, StyledLine([ScreenParts.spaces(1), StyledSpan("Invitation", .bold), StyledSpan(" · works once, for \(left) more", .dim)])]
            + pieces.map { StyledLine([ScreenParts.spaces(1), StyledSpan($0)]) }
            + [StyledLine([ScreenParts.spaces(1), StyledSpan("Paste it in Add a Mac on the other Mac.", .dim)])]
    }

    // MARK: Add a Mac

    static func addLines(_ state: InteractiveState, width: Int, height: Int) -> [StyledLine] {
        let candidates = state.data.macs?.report?.candidates ?? []
        var body = List()
        for (title, kind) in [("On this network", MacCandidate.Kind.network), ("From your SSH config", .config)] {
            let macs = candidates.enumerated().filter { $0.element.kind == kind }
            guard !macs.isEmpty else { continue }
            body.heading(title)
            for (index, mac) in macs {
                let names = max(4, min(max(nameWidth, CLIText.displayWidth(mac.name) + 2), width - 1 - 3 - 18))
                body.add(row(mac.name, [StyledSpan(mac.detail, .dim)], names: names, isSelected: index == state.selection, width: width),
                         isSelected: index == state.selection)
            }
        }
        body.heading("Not in the list")
        let isOnLine = state.selection == candidates.count
        body.add([StyledLine(ScreenParts.marker(isSelected: isOnLine) + lineSpans(state.macs.line, isSelected: isOnLine && state.macs.signIn == nil, width: width))],
                 isSelected: isOnLine)

        let head = [StyledLine([ScreenParts.spaces(1), StyledSpan(addTitle, .bold)])]
        let hint = state.macs.signIn == nil ? ScreenParts.hint([("↑↓", "move"), ("⏎", "add"), ("esc", "back")])
            : ScreenParts.hint([("⏎", "add"), ("esc", "back")])
        let foot = [ScreenParts.blank] + ScreenParts.footer(hint: hint, state: state)
        guard let signIn = state.macs.signIn else { return head + body.fitted(to: height - 1 - head.count - foot.count) + foot }
        let box = signInBox(signIn, width: width)
        let room = height - 1 - head.count - foot.count - box.count
        let gap = Array(repeating: ScreenParts.blank, count: max(0, min(2, room - 1)))
        return head + body.fitted(to: room - gap.count) + gap + box + foot
    }

    /// What was typed, its end when it is longer than the row; an invitation as dots.
    private static func lineSpans(_ line: String, isSelected: Bool, width: Int) -> [StyledSpan] {
        guard !line.isEmpty else { return (isSelected ? [caret] : []) + [StyledSpan(placeholder, .dim)] }
        let shown = MacLine.isInvitation(line) ? dots(line) : CLIText.sanitized(line)
        return [StyledSpan(String(shown.suffix(max(1, width - 1 - 4))))] + (isSelected ? [caret] : [])
    }

    private static func dots(_ secret: String) -> String { String(repeating: "•", count: secret.count) }

    private static func signInBox(_ signIn: MacSignIn, width: Int) -> [StyledLine] {
        // One column in, as the lists.
        let box = max(0, min(QuestionBox.preferredWidth, width - 2))
        func field(_ label: String, _ value: String, isOn: Bool) -> [StyledSpan] {
            [StyledSpan(label), StyledSpan(String(value.suffix(max(1, box - 4 - 11 - 1))))] + (isOn ? [caret] : [])
        }
        return ScreenParts.box(title: "Sign in to \(signIn.name)", lines: [
            field("User name  ", CLIText.sanitized(signIn.user), isOn: !signIn.isOnPassword),
            field("Password   ", dots(signIn.password), isOn: signIn.isOnPassword),
        ] + QuestionBox.wrap([StyledSpan(MacsText.userHint, .dim)], to: max(10, box - 4)) + [
            [StyledSpan("Used once, not saved.", .dim)],
        ], width: box).map { StyledLine([ScreenParts.spaces(1)] + $0.spans) }
    }

    // MARK: Questions

    /// Try Now only for one seen from here that is not connected.
    static func actions(_ row: MacsReport.Row) -> [String] {
        (row.isSeen && !row.isConnected ? [tryNow] : []) + [remove, "Cancel"]
    }

    static func actionLines(_ state: InteractiveState, row: MacsReport.Row, width: Int, height: Int) -> [StyledLine] {
        question(state, title: [[StyledSpan(row.names, .bold), StyledSpan(" · " + row.state, .dim)]], choices: actions(row), width: width, height: height)
    }

    static func removeLines(_ state: InteractiveState, row: MacsReport.Row, width: Int, height: Int) -> [StyledLine] {
        let text = CLIMacs.removal(of: row).split(separator: "\n").enumerated().map { [StyledSpan(String($1), $0 == 0 ? .plain : .waiting)] }
        return question(state, title: [[StyledSpan("Remove \(row.names)?")]] + text, choices: removeChoices, width: width, height: height)
    }

    private static func question(_ state: InteractiveState, title: [[StyledSpan]], choices: [String], width: Int, height: Int) -> [StyledLine] {
        let message = ScreenParts.messageLines(state)
        return QuestionBox.lines(
            titleLines: title, choices: choices.map { [StyledSpan($0)] }, selected: state.selection,
            hint: QuestionBox.hint(choiceCount: choices.count), border: .accent,
            width: QuestionBox.width(forTerminal: width), height: height - 1 - message.count
        ) + message
    }

    // MARK: Parts

    /// A message line broken to the terminal: these texts say what to do at their end.
    static func message(_ text: String, _ role: StyleRole, width: Int) -> StyledLine {
        let lines = QuestionBox.wrap([StyledSpan(CLIText.sanitized(text))], to: max(10, width - 2)).map { $0.map(\.text).joined() }
        return StyledLine(lines.joined(separator: "\n"), role)
    }

    private static func wrapped(_ spans: [StyledSpan], indent: Int, width: Int) -> [StyledLine] {
        QuestionBox.wrap(spans, to: max(10, width - 1 - indent)).map { StyledLine([ScreenParts.spaces(indent)] + $0) }
    }

    /// Lines of which the selected ones stay in view.
    private struct List {
        var lines: [StyledLine] = []
        var selectedEnd: Int?

        mutating func heading(_ text: String) {
            lines += [ScreenParts.blank, StyledLine([ScreenParts.spaces(1), StyledSpan(text, .bold)])]
        }

        mutating func add(_ new: [StyledLine], isSelected: Bool = false) {
            lines += new
            if isSelected { selectedEnd = lines.count - 1 }
        }

        func fitted(to visible: Int) -> [StyledLine] {
            Array(lines[ScreenParts.visibleRange(count: lines.count, selected: selectedEnd, visible: visible)])
        }
    }
}
