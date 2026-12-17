import Foundation

/// One question's options marked in the answer card (control room part 3 spec §5): per question, the digits as the
/// menu shows them (1-based; "Type something else" is `options.count + 1`), and the text typed for "Type something
/// else". The typed text stays out of the description.
nonisolated struct AnswerMarks: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    var chosen: [[Int]] = []
    var other: [Int: String] = [:]

    /// A single-choice question keeps one mark, and a click on the marked option clears it; a several-choice one
    /// marks and clears each option on its own. `option` is not bounded here: `isComplete` refuses a number the
    /// question does not have, and the question index is the card's own.
    mutating func toggle(question: Int, option: Int, allowsSeveral: Bool) {
        guard question >= 0, option >= 1 else { return }
        while chosen.count <= question { chosen.append([]) }
        var marks = chosen[question]
        if let index = marks.firstIndex(of: option) {
            marks.remove(at: index)
        } else if allowsSeveral {
            marks.append(option)
        } else {
            marks = [option]
        }
        chosen[question] = marks
    }

    /// Every question has marks that are options it has, exactly one for a single-choice question and no repeats
    /// for a several-choice one, and each marked "Type something else" has text that is not blank.
    func isComplete(for questions: [AskedQuestion]) -> Bool {
        guard !questions.isEmpty, chosen.count >= questions.count else { return false }
        for (index, question) in questions.enumerated() {
            let marks = chosen[index]
            guard !marks.isEmpty, marks.allSatisfy({ (1...question.options.count + 1).contains($0) }),
                  question.allowsSeveral ? Set(marks).count == marks.count : marks.count == 1 else { return false }
            if marks.contains(question.options.count + 1),
               other[index]?.contains(where: { !$0.isWhitespace }) != true { return false }
        }
        return true
    }

    var description: String { "AnswerMarks(\(chosen.count) questions, \(other.count) typed)" }
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// The screen a step expects before its keys go out; each is checked against a fresh capture.
nonisolated enum ScreenExpectation: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    case question(index: Int, count: Int, asked: AskedQuestion)
    case review(count: Int)
    case permission(PermissionMenu)
    /// Any screen but this permission menu: the menu left after its digit (C42).
    case notPermission(PermissionMenu)
    case promptEmpty

    func matches(_ screen: ChatScreen) -> Bool {
        switch (self, screen) {
        case (.question(let index, let count, let asked), .question(let menu)):
            return menu.index == index && menu.count == count && menu.shows(asked)
        case (.review(let count), .review(let review)):
            return review.count == count && review.unanswered == 0
        case (.permission(let expected), .permission(let menu)):
            return expected == menu
        case (.promptEmpty, .promptEmpty):
            return true
        case (.notPermission(let menu), _):
            return screen != .permission(menu)
        default:
            return false
        }
    }

    var description: String {
        switch self {
        case .question(let index, let count, _): "ScreenExpectation.question(\(index + 1) of \(count))"
        case .review(let count): "ScreenExpectation.review(\(count))"
        case .permission(let menu): "ScreenExpectation.permission(\(menu))"
        case .notPermission(let menu): "ScreenExpectation.notPermission(\(menu))"
        case .promptEmpty: "ScreenExpectation.promptEmpty"
        }
    }

    var customMirror: Mirror { Mirror(self, children: []) }
}

/// Where a pasted text waits for its Enter. The paste presses no Enter by itself: Enter goes out only once two captures
/// agree that the text sits there (C47), since a menu can open between the check before the paste and the paste.
nonisolated enum PasteField: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The prompt box (a message, the words after `No…`): no menu shows, and the box no longer reads as empty.
    case promptBox
    /// "Type something else" of this question: its menu still shows, the field highlighted and holding words (as
    /// verified on Claude Code 2.1.351; the words themselves are not compared).
    case otherField(index: Int, count: Int, asked: AskedQuestion)

    var description: String {
        switch self {
        case .promptBox: "PasteField.promptBox"
        case .otherField(let index, let count, _): "PasteField.otherField(\(index + 1) of \(count))"
        }
    }

    var customMirror: Mirror { Mirror(self, children: []) }
}

/// One step of an answer: check the screen, press keys (tmux key names, digits as themselves), or paste text and
/// press Enter once the screen shows it in its field (`ChatTerminal.paste`'s check before Enter). Descriptions count;
/// they never show the text.
nonisolated enum ChatStep: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    case expect(ScreenExpectation)
    case keys([String])
    case paste(String, into: PasteField)

    var description: String {
        switch self {
        case .expect(let expectation): "ChatStep.expect(\(expectation))"
        case .keys(let keys): "ChatStep.keys(\(keys.count))"
        case .paste(let text, let field): "ChatStep.paste(\(text.count) characters, \(field))"
        }
    }

    var customMirror: Mirror { Mirror(self, children: []) }
}

nonisolated enum PermissionChoice: Equatable, Sendable {
    case yes, always, no
}

/// The keys that answer a menu, from the behavior verified on Claude Code 2.1.349 (Task 1's report): digits are
/// absolute and a permission menu never gets arrows. Each digit goes out in a call of its own: 2.1.352 takes digits that
/// reach it together (`1 3` in one `send-keys`) as typed text, and none of them marks its option.
nonisolated enum AnswerPlan {
    /// `[]` when the marks are not complete.
    static func question(_ questions: [AskedQuestion], marks: AnswerMarks) -> [ChatStep] {
        guard marks.isComplete(for: questions),
              questions.allSatisfy({ $0.options.count + 1 <= 9 }) else { return [] }
        var steps: [ChatStep] = []
        for (index, asked) in questions.enumerated() {
            steps.append(.expect(.question(index: index, count: questions.count, asked: asked)))
            let otherNumber = asked.options.count + 1
            let chosen = marks.chosen[index]
            let text = marks.other[index] ?? ""
            let other = PasteField.otherField(index: index, count: questions.count, asked: asked)
            if asked.allowsSeveral {
                let digits = chosen.filter { $0 != otherNumber }.sorted().map(String.init)
                steps += digits.map { .keys([$0]) }
                if chosen.contains(otherNumber) {
                    // The paste's Enter moves to Submit (or Next); one more sends (or moves on).
                    steps.append(.keys(Array(repeating: "Down", count: asked.options.count)))
                    steps.append(.paste(text, into: other))
                    steps.append(.keys(["Enter"]))
                } else if questions.count == 1 {
                    steps.append(.keys(Array(repeating: "Down", count: asked.options.count + 1) + ["Enter"]))
                } else {
                    steps.append(.keys(["Right"]))
                }
            } else if chosen.contains(otherNumber) {
                steps.append(.keys([String(otherNumber)]))
                steps.append(.paste(text, into: other))
            } else if let pick = chosen.first {
                steps.append(.keys([String(pick)]))
            }
        }
        if questions.count > 1 {
            steps.append(.expect(.review(count: questions.count)))
            steps.append(.keys(["1"]))
        }
        return steps
    }

    /// `[]` for "don't ask again" when the menu has none. `.no` presses No only: the words go to the empty box after.
    static func permission(_ menu: PermissionMenu, choice: PermissionChoice) -> [ChatStep] {
        let digit: Int
        // A digit is one key: nothing above 9 goes out.
        guard (1...9).contains(menu.yes), (1...9).contains(menu.no), menu.always.map({ (1...9).contains($0) }) ?? true
        else { return [] }
        switch choice {
        case .yes: digit = menu.yes
        case .always:
            guard let always = menu.always else { return [] }
            digit = always
        case .no: digit = menu.no
        }
        return [.expect(.permission(menu)), .keys([String(digit)])]
    }
}
