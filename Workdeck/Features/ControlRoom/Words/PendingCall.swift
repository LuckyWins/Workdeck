import Foundation

/// The call a chat waits on, read from its transcript for display only: an `AskUserQuestion`'s questions, a shell
/// command, or the name of the file an `Edit` or `Write` changes (which a permission menu is matched with, part 3
/// C21). It is never stored or logged, and its descriptions and mirror leave the text out.
nonisolated enum PendingCall: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    case questions([AskedQuestion])
    case command(String)
    /// The base name of an `Edit`'s or a `Write`'s `file_path`.
    case file(String)

    var description: String {
        switch self {
        case .questions(let questions): "PendingCall.questions(\(questions.count))"
        case .command(let text): "PendingCall.command(\(text.count) characters)"
        case .file: "PendingCall.file"
        }
    }

    var customMirror: Mirror { Mirror(self, children: []) }
}

nonisolated struct AskedQuestion: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let header: String?
    let question: String
    let options: [AskedOption]
    let allowsSeveral: Bool
    /// What the user answered, once they did and Claude Code wrote it.
    var answer: AskedAnswer? = nil

    var description: String { "AskedQuestion(\(options.count) options)" }
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// The user's answer to a question, for display only: the options they chose, what they typed instead of or besides
/// them, and a note they added. Its description and mirror leave the text out.
nonisolated struct AskedAnswer: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The chosen options' indices among the question's options, in their order.
    let chosen: [Int]
    /// Text that is no option's label: what the user typed.
    let typed: String?
    let note: String?

    /// Claude Code's answer to a question: one option's label, the labels joined by ", " for a question that takes
    /// several, or typed text; the rest of a several-option answer that is no label is typed text. `nil` when there is
    /// nothing to show.
    static func from(text: String, note: String?, options: [AskedOption], allowsSeveral: Bool) -> AskedAnswer? {
        let separator = ", "
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var chosen: [Int] = []
        var rest = trimmed
        if let exact = options.firstIndex(where: { $0.label == trimmed }) {
            chosen = [exact]
            rest = ""
        } else if allowsSeveral {
            var joined = separator + trimmed + separator
            // Longer labels first, so a label holding another's text is taken whole.
            for index in options.indices.sorted(by: { options[$0].label.count > options[$1].label.count }) {
                guard let range = joined.range(of: separator + options[index].label + separator) else { continue }
                joined.replaceSubrange(range, with: separator)
                chosen.append(index)
            }
            chosen.sort()
            rest = joined.trimmingCharacters(in: CharacterSet(charactersIn: ",").union(.whitespacesAndNewlines))
        }
        let typed = rest.isEmpty ? nil : rest
        let note = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let shownNote = note?.isEmpty == false ? note : nil
        guard !chosen.isEmpty || typed != nil || shownNote != nil else { return nil }
        return AskedAnswer(chosen: chosen, typed: typed, note: shownNote)
    }

    var description: String { "AskedAnswer(\(chosen.count) chosen)" }
    var customMirror: Mirror { Mirror(self, children: []) }
}

nonisolated struct AskedOption: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let label: String
    let detail: String?

    var description: String { "AskedOption" }
    var customMirror: Mirror { Mirror(self, children: []) }
}
