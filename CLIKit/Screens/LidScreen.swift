import Foundation

/// What the app answered about Closed-Lid Mode, or why it could not be asked.
nonisolated enum LidView: Equatable, Sendable {
    case report(LidReport)
    /// The app does not run, did not answer or answered something unreadable: the text says so.
    case unreachable(String)

    /// The view an answer to a lid request makes; the text of a failure is the client's (already sanitized).
    static func from(_ result: Result<AppLinkResponse, AppLinkError>) -> LidView {
        switch result {
        case .success(let response):
            guard let lid = response.lid else { return .unreachable("Workdeck's answer was unreadable.") }
            return .report(lid)
        case .failure(let error):
            return .unreachable(error.message)
        }
    }

    /// Whether the switch is on: chosen, or still holding the Mac awake.
    var isOn: Bool {
        if case .report(let report) = self { return report.isWanted || report.isActive }
        return false
    }

    /// Whether ⏎ can turn it on: the helper is ready.
    var canTurnOn: Bool {
        if case .report(let report) = self { return !report.needsApproval && report.unavailable == nil }
        return false
    }

    /// Why a request to turn it `on` (or off) did not take, when the state the app reports afterwards is not the one
    /// asked for (a safeguard refused it): the report's notice, else that it is unchanged. `nil` when the state
    /// matches or there is no report. `workdeck lid`'s stderr and the view's message line.
    func refusal(ofRequest on: Bool) -> String? {
        guard case .report(let report) = self, isOn != on else { return nil }
        if let notice = report.notice.map(CLIText.sanitized), !notice.isEmpty { return notice }
        return on ? "Closed-Lid Mode is still off." : "Closed-Lid Mode is still on."
    }
}

/// `/lid` (spec §5.8): the switch, the power and heat lines, the hints. The same rows, unmarked, are what `workdeck lid`
/// prints.
nonisolated enum LidScreen {
    nonisolated enum RowKind: Equatable, Sendable {
        /// The switch line: it carries the `›` marker in the view.
        case toggle
        /// Instead of the switch line: not running, needs approval, unavailable.
        case problem
        /// A notice under the switch, and the power and heat lines.
        case detail
    }

    nonisolated struct Row: Equatable, Sendable {
        var kind: RowKind
        var spans: [StyledSpan]
    }

    static let title = "Closed-Lid Mode"
    static let onText = "stays on after restarts until you turn it off"
    static let approvalText = "Approve Workdeck's helper in System Settings › General › Login Items on this Mac."
    static let reading = "Asking Workdeck…"
    static let warningTitle = "Turn off Closed-Lid Mode?"
    static let warningText = "If the lid is closed, this Mac sleeps right away and this connection drops."
    static let offChoices = ["Turn off", "Cancel"]

    /// The words for the Mac's thermal state; a state this version does not know reads as hot, never as normal.
    static func heatWord(_ thermal: String) -> String {
        switch thermal {
        case "nominal": "normal"
        case "fair": "warm"
        case "critical": "too hot"
        default: "hot"
        }
    }

    static func powerText(_ report: LidReport) -> String {
        guard report.onBattery else { return "power adapter" }
        let level = report.batteryPercent.map { " \($0)%" } ?? ""
        return "battery\(level) · turns off below \(report.threshold)%"
    }

    static func rows(_ view: LidView) -> [Row] {
        let report: LidReport
        switch view {
        case .unreachable(let text): return [Row(kind: .problem, spans: [StyledSpan(CLIText.sanitized(text), .error)])]
        case .report(let value): report = value
        }
        var rows: [Row] = []
        if report.needsApproval {
            rows.append(Row(kind: .problem, spans: [StyledSpan(approvalText, .waiting)]))
        } else if let unavailable = report.unavailable {
            rows.append(Row(kind: .problem, spans: [StyledSpan(CLIText.sanitized(unavailable), .error)]))
        } else if view.isOn {
            rows.append(Row(kind: .toggle, spans: [StyledSpan("● On", .working), StyledSpan(" · " + onText, .dim)]))
        } else {
            rows.append(Row(kind: .toggle, spans: [StyledSpan("○ Off", .plain)]))
        }
        if let notice = report.notice, !notice.isEmpty {
            rows.append(Row(kind: .detail, spans: [StyledSpan(CLIText.sanitized(notice), .waiting)]))
        }
        rows.append(Row(kind: .detail, spans: [StyledSpan("Power   ", .dim), StyledSpan(powerText(report))]))
        let heat = heatWord(report.thermal)
        let heatRole: StyleRole = heat == "normal" ? .plain : (heat == "too hot" ? .error : .waiting)
        rows.append(Row(kind: .detail, spans: [StyledSpan("Heat    ", .dim), StyledSpan(heat, heatRole)]))
        return rows
    }

    /// The lines `workdeck lid` prints: the title and the rows, unmarked.
    static func plainLines(_ view: LidView) -> [String] {
        [title] + rows(view).map { $0.spans.map(\.text).joined() }
    }

    private static func hint(_ view: LidView) -> StyledLine {
        guard case .report = view else { return ScreenParts.hint([("esc", "back")]) }
        if view.isOn { return ScreenParts.hint([("⏎", "turn off"), ("esc", "back")]) }
        if view.canTurnOn { return ScreenParts.hint([("⏎", "turn on"), ("esc", "back")]) }
        return ScreenParts.hint([("esc", "back")])
    }

    static func lines(_ state: InteractiveState, width: Int, height: Int) -> [StyledLine] {
        var lines = [StyledLine([ScreenParts.spaces(1), StyledSpan(title, .bold)])]
        guard let view = state.data.lid else {
            lines.append(StyledLine([ScreenParts.spaces(3), StyledSpan(reading, .dim)]))
            return lines + ScreenParts.footer(hint: ScreenParts.hint([("esc", "back")]), state: state)
        }
        for row in rows(view) {
            let indent = row.kind == .toggle ? ScreenParts.marker(isSelected: true) : [ScreenParts.spaces(row.kind == .problem ? 1 : 3)]
            let room = max(10, width - 1 - ScreenParts.width(indent))
            // Wrapping would squeeze the label's spaces: only a row too wide for the terminal is wrapped.
            let pieces = ScreenParts.width(row.spans) <= room ? [row.spans] : QuestionBox.wrap(row.spans, to: room)
            for (index, piece) in pieces.enumerated() {
                let lead = index == 0 ? indent : [ScreenParts.spaces(ScreenParts.width(indent))]
                lines.append(StyledLine(lead + piece))
            }
        }
        return lines + ScreenParts.footer(hint: hint(view), state: state)
    }

    /// The warning box before turning it off (spec §5.8): orange border, the sentence orange.
    static func offLines(_ state: InteractiveState, width: Int, height: Int) -> [StyledLine] {
        let message = ScreenParts.messageLines(state)
        return QuestionBox.lines(
            titleLines: [[StyledSpan("! ", .waiting), StyledSpan(warningTitle)], [StyledSpan(warningText, .waiting)]],
            choices: offChoices.map { [StyledSpan($0)] }, selected: state.selection,
            hint: QuestionBox.hint(choiceCount: offChoices.count), border: .waiting,
            width: QuestionBox.width(forTerminal: width), height: height - 1 - message.count
        ) + message
    }
}
