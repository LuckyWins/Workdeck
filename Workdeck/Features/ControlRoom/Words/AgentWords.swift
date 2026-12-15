import Foundation

/// An agent's text at the end of a turn, read from its transcript for display only. It is never stored or logged, and
/// its descriptions and mirror leave the text out.
nonisolated struct AgentWords: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let text: String

    var description: String { "AgentWords(\(text.count) characters)" }
    var customMirror: Mirror { Mirror(self, children: []) }
}
