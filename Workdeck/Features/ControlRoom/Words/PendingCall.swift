import Foundation

/// The call a chat waits on, read from its transcript for display only: an `AskUserQuestion`'s questions or a shell
/// command. It is never stored or logged, and its descriptions and mirror leave the text out.
nonisolated enum PendingCall: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    case questions([AskedQuestion])
    case command(String)

    var description: String {
        switch self {
        case .questions(let questions): "PendingCall.questions(\(questions.count))"
        case .command(let text): "PendingCall.command(\(text.count) characters)"
        }
    }

    var customMirror: Mirror { Mirror(self, children: []) }
}

nonisolated struct AskedQuestion: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let header: String?
    let question: String
    let options: [AskedOption]
    let allowsSeveral: Bool

    var description: String { "AskedQuestion(\(options.count) options)" }
    var customMirror: Mirror { Mirror(self, children: []) }
}

nonisolated struct AskedOption: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let label: String
    let detail: String?

    var description: String { "AskedOption" }
    var customMirror: Mirror { Mirror(self, children: []) }
}
