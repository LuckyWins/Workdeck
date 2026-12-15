import Foundation

extension ClaudeSession {
    /// Where a live session runs, for the warning before continuing it elsewhere.
    nonisolated var hostName: String {
        if entrypoint == "claude-vscode" {
            return "VS Code"
        }
        switch termProgram {
        case "Apple_Terminal": return "Terminal"
        case "iTerm.app": return "iTerm"
        case "vscode": return "the VS Code terminal"
        case let program?: return program
        case nil: return "another window"
        }
    }
}
