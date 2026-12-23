import Foundation

/// The agent tools that show in the notch (Codex spec §3.1).
nonisolated enum AgentKind: String, CaseIterable, Codable, Sendable {
    case claudeCode
    case codex

    /// The menu bar text's mark (no notch screen): plain template text cannot hold the colored icon (agent marks
    /// spec §2).
    var menuBarMark: String {
        switch self {
        case .claudeCode: "✳"
        case .codex: "◎"
        }
    }

    var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        }
    }

    /// The name in the recap's split line.
    var shortName: String {
        switch self {
        case .claudeCode: "Claude"
        case .codex: "Codex"
        }
    }
}
