import Foundation

/// What a needs-you message offers to answer it from the feed (control room part 3 spec §5, artboard 0K panels 3–6,
/// C38–C41). The questions' text and the menu's lines are display-only: the description and the mirror leave them out.
nonisolated enum QuickAnswerOffer: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Nothing beyond part 1's look: an answered message, a Codex chat outside Workdeck's tmux, or a feed that does not
    /// know yet where its chats are (C28).
    case none
    /// A Claude Code chat outside Workdeck's tmux: its options shown for reading only, with help `Not in Workdeck's
    /// tmux` and no link (0K panel 6). `isPermission`: the prompt of a tool whose menu Workdeck knows (Bash, Edit,
    /// Write), which cannot be read there; else a question, whose options are its own. Other tools' prompts get none.
    case readOnly(isPermission: Bool)
    /// A permission menu being read (C39), or a question whose call is not read yet: nothing more for now.
    case reading
    /// Nothing to mark here, only the `Answer in the terminal` link: a Codex chat in Workdeck's tmux, a menu not
    /// recognized, a call Workdeck has no keys for.
    case terminal
    /// The questions' options to mark, then Submit.
    case questions([AskedQuestion])
    /// The menu's choices to mark, then Submit.
    case permission(PermissionMenu)

    var description: String {
        switch self {
        case .none: "QuickAnswerOffer.none"
        case .readOnly(let isPermission): "QuickAnswerOffer.readOnly(\(isPermission ? "permission" : "questions"))"
        case .reading: "QuickAnswerOffer.reading"
        case .terminal: "QuickAnswerOffer.terminal"
        case .questions(let questions): "QuickAnswerOffer.questions(\(questions.count))"
        case .permission(let menu): "QuickAnswerOffer.permission(\(menu))"
        }
    }

    var customMirror: Mirror { Mirror(self, children: []) }
}

/// What a click on a capsule marks or clears.
nonisolated enum QuickAnswerMark: Equatable, Sendable {
    /// An option of the question at `question` (0-based), by its number on screen (1-based; "Other" is
    /// `options.count + 1`, C12).
    case option(question: Int, number: Int)
    case permission(PermissionChoice)
}

/// A needs-you message's marks while the window is open (spec §5): per question the options marked and what "Other"
/// holds, or the permission choice marked; whether its answer is on its way (the options dim) and whether the last one
/// failed. In memory only: the description and the mirror leave the typed text out.
nonisolated struct QuickAnswer: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    var marks = AnswerMarks()
    var permission: PermissionChoice?
    /// Sent, and not shown as answered yet: the options and Submit are dimmed and do nothing.
    var isSending = false
    /// The last Submit could not answer: `Couldn't answer from here — answer in the terminal`.
    var failed = false

    /// A click (spec §5): within a single-choice question another option moves the mark, within a several-choice one
    /// marks gather, and a click on a marked option clears it; the same for a permission's choices. Nothing while
    /// sending, nor for a mark the offer does not have.
    mutating func toggle(_ mark: QuickAnswerMark, in offer: QuickAnswerOffer) {
        guard !isSending else { return }
        switch (mark, offer) {
        case let (.option(question, number), .questions(questions)):
            guard questions.indices.contains(question), (1...questions[question].options.count + 1).contains(number) else { return }
            marks.toggle(question: question, option: number, allowsSeveral: questions[question].allowsSeveral)
        case let (.permission(choice), .permission(menu)):
            guard menu.number(for: choice) != nil else { return }
            permission = permission == choice ? nil : choice
        default:
            return
        }
    }

    /// What "Other" holds for the question at `question`. Nothing while sending.
    mutating func setOther(_ text: String, question: Int) {
        guard !isSending, question >= 0 else { return }
        marks.other[question] = text
    }

    /// Submit's steps: `[]` while the marks are not complete (every question marked, each marked "Other" with text) or
    /// for an offer with nothing to mark. A permission's digit is followed by a check that its menu left the screen
    /// (C42): a digit that changed nothing is no answer.
    func steps(for offer: QuickAnswerOffer) -> [ChatStep] {
        switch offer {
        case let .questions(questions):
            return AnswerPlan.question(questions, marks: marks)
        case let .permission(menu):
            guard let permission else { return [] }
            let steps = AnswerPlan.permission(menu, choice: permission)
            return steps.isEmpty ? [] : steps + [.expect(.notPermission(menu))]
        case .none, .readOnly, .reading, .terminal:
            return []
        }
    }

    /// Submit is enabled: the marks are complete and nothing is on its way.
    func canSubmit(_ offer: QuickAnswerOffer) -> Bool {
        !isSending && !steps(for: offer).isEmpty
    }

    var description: String {
        "QuickAnswer(\(marks)\(permission.map { ", \($0)" } ?? "")\(isSending ? ", sending" : "")\(failed ? ", failed" : ""))"
    }

    var customMirror: Mirror { Mirror(self, children: []) }
}

/// A permission answered from here (0K panel 5): the menu's digits and the rule its capsules draw, and the choice sent.
/// The menu's other screen lines are not kept (spec §7). The rule is display-only, out of the description and the
/// mirror.
nonisolated struct AnsweredPermission: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let menu: PermissionMenu
    let choice: PermissionChoice

    init(menu: PermissionMenu, choice: PermissionChoice) {
        var drawn = menu
        drawn.shown = []
        self.menu = drawn
        self.choice = choice
    }

    var description: String { "AnsweredPermission(\(choice))" }
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// The "Other" line that is to take the keyboard: its message and question.
nonisolated struct OtherLineFocus: Equatable, Sendable {
    let key: TurnKey
    let question: Int
}

/// Where reading a needs-you message's permission menu stands (C39).
nonisolated enum PermissionRead: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    case reading
    case menu(PermissionMenu)
    /// Not recognized after every try, or a tool whose menu Workdeck does not answer.
    case unknown

    var description: String {
        switch self {
        case .reading: "PermissionRead.reading"
        case .menu(let menu): "PermissionRead.menu(\(menu))"
        case .unknown: "PermissionRead.unknown"
        }
    }

    var customMirror: Mirror { Mirror(self, children: []) }
}

/// A permission menu's choice as a capsule (C38): the menu's own digit and its word, `1 · Yes`, `2 · Always: git push *`
/// and `3 · Yes + auto mode` (each only when the menu has that choice), `4 · No…`. The rule is screen text:
/// display-only.
nonisolated struct PermissionCapsule: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let choice: PermissionChoice
    let number: Int
    let label: String

    /// The capsules of `menu`, in the menu's order.
    static func capsules(_ menu: PermissionMenu) -> [PermissionCapsule] {
        var capsules = [PermissionCapsule(choice: .yes, number: menu.yes, label: ControlRoomText.permissionYes)]
        if let always = menu.always {
            capsules.append(PermissionCapsule(choice: .always, number: always, label: ControlRoomText.permissionAlways(rule: menu.alwaysRule)))
        }
        if let autoMode = menu.autoMode {
            capsules.append(PermissionCapsule(choice: .autoMode, number: autoMode, label: ControlRoomText.permissionAutoMode))
        }
        capsules.append(PermissionCapsule(choice: .no, number: menu.no, label: ControlRoomText.permissionNo))
        return capsules.sorted { $0.number < $1.number }
    }

    /// As `NeedsYouOption` draws it: "1 · Yes".
    var option: NeedsYouOption {
        NeedsYouOption(number: number, label: label, detail: nil)
    }

    /// The same, as the choice sent: orange with a check.
    var chosenOption: NeedsYouOption {
        NeedsYouOption(number: number, label: label, detail: nil, isChosen: true)
    }

    var description: String { "PermissionCapsule(\(number), \(choice))" }
    var customMirror: Mirror { Mirror(self, children: []) }
}
