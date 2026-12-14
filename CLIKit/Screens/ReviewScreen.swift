import Foundation

/// The diff `/settings` shows before Connect or Disconnect writes anything (settings spec §5.3), and the question
/// asked after it. The diff is the app's masked `LinkReview`; every string from it has its control characters
/// removed here. ↑↓ scroll: `state.selection` is the first row of the body shown.
nonisolated enum ReviewScreen {
    /// The width notes and the explanation break at on a terminal `width` columns wide: complete lines, never cut.
    static func wrapWidth(_ width: Int) -> Int {
        max(10, min(ScreenParts.maxWidth - 4, width - 4))
    }

    static let cancel = "Cancel"

    /// `Connect the status line`, `Disconnect session hooks`, … (the box's question adds `?`).
    static func title(_ kind: LinkReviewKind, _ action: SettingsReviewAction) -> String {
        let verb = SettingsReviewText.confirmTitle(action)
        return switch kind {
        case .statusLine: "\(verb) the status line"
        case .claudeHooks: "\(verb) session hooks"
        case .codexHooks: "\(verb) Codex session hooks"
        }
    }

    static func question(_ kind: LinkReviewKind, _ action: SettingsReviewAction) -> String {
        title(kind, action) + "?"
    }

    static func hint(_ action: SettingsReviewAction) -> StyledLine {
        ScreenParts.hint([("↑↓", "scroll"), ("⏎", SettingsReviewText.confirmTitle(action).lowercased()), ("esc", "cancel")])
    }

    /// The box's choices: the window's button title, then `Cancel`.
    static func choices(_ action: SettingsReviewAction) -> [String] {
        [SettingsReviewText.confirmTitle(action), cancel]
    }

    /// The line over the diff after the file changed since it was shown.
    static func changedLine(_ review: LinkReview) -> String {
        let name = review.files.first.map { ($0.path as NSString).lastPathComponent } ?? ""
        return SettingsReviewText.changedSinceShown(fileName: name.isEmpty ? "settings.json" : CLIText.sanitized(name))
    }

    // MARK: The diff

    /// Everything under the title, one part per file in the app's order, then the explanation once.
    static func rows(_ review: LinkReview, instances: [ClaudeInstance], width: Int) -> [StyledLine] {
        var rows: [StyledLine] = []
        if review.changedSinceShown {
            rows += wrapped(changedLine(review), role: .waiting, width: width)
            rows.append(ScreenParts.blank)
        }
        for file in review.files {
            let name = CLIText.sanitized(file.account)
            rows.append(StyledLine([
                ScreenParts.spaces(1), StyledSpan(name, ScreenParts.accountRole(file.account, instances: instances)),
                StyledSpan(" · " + CLIText.sanitized(file.path), .dim),
            ]))
            if file.reformatted { rows += wrapped(SettingsReviewText.reformatted, role: .dim, width: width) }
            guard let blocks = file.blocks else {
                rows += wrapped(SettingsReviewText.tooLarge, role: .dim, width: width)
                continue
            }
            for block in blocks {
                switch block {
                case .lines(let lines): rows += lines.map(line)
                case .unchanged(let count):
                    rows.append(StyledLine([ScreenParts.spaces(5), StyledSpan(SettingsReviewText.unchanged(count), .dim)]))
                }
            }
        }
        if let explanation = review.explanation.map(CLIText.sanitized), !explanation.isEmpty {
            rows.append(ScreenParts.blank)
            rows += wrapped(explanation, role: .plain, width: width)
        }
        return rows
    }

    private static func line(_ line: DiffLine) -> StyledLine {
        let role: StyleRole = switch line.kind {
        case .added: .level(.normal)
        case .removed: .error
        case .context: .plain
        }
        return StyledLine([ScreenParts.spaces(1), StyledSpan(SettingsReviewText.prefix(line.kind) + CLIText.sanitized(line.text), role)])
    }

    private static func wrapped(_ text: String, role: StyleRole, width: Int) -> [StyledLine] {
        QuestionBox.wrap([StyledSpan(text, role)], to: wrapWidth(width)).map { StyledLine([ScreenParts.spaces(1)] + $0) }
    }

    // MARK: Screens

    static func lines(_ state: InteractiveState, review: LinkReview, width: Int, height: Int) -> [StyledLine] {
        let footer = ScreenParts.footer(hint: hint(review.action), state: state)
        let body = rows(review, instances: state.data.instances, width: width)
        let visible = ScreenParts.visibleRows(height: height, state: state)
        let start = min(max(0, state.selection), max(0, body.count - visible))
        return [StyledLine([ScreenParts.spaces(1), StyledSpan(title(review.kind, review.action), .bold)]), ScreenParts.blank]
            + body[start..<min(body.count, start + max(0, visible))] + [ScreenParts.blank] + footer
    }

    static func confirmLines(_ state: InteractiveState, review: LinkReview, width: Int, height: Int) -> [StyledLine] {
        let message = ScreenParts.messageLines(state)
        let choices = choices(review.action)
        return QuestionBox.lines(
            title: [StyledSpan(question(review.kind, review.action))], choices: choices.map { [StyledSpan($0)] },
            selected: state.selection, hint: QuestionBox.hint(choiceCount: choices.count), border: .accent,
            width: QuestionBox.width(forTerminal: width), height: height - 1 - message.count
        ) + message
    }

    // MARK: Waiting

    static let reading = "Reading the changes…"

    static func applying(_ action: SettingsReviewAction) -> String {
        action == .connect ? "Connecting…" : "Disconnecting…"
    }
}

nonisolated extension SettingsRow {
    /// The row a review of `kind` is about.
    init(_ kind: LinkReviewKind) {
        switch kind {
        case .statusLine: self = .statusLine
        case .claudeHooks: self = .claudeHooks
        case .codexHooks: self = .codexHooks
        }
    }
}
