import Foundation
@testable import Workdeck

/// `WorkdeckTmuxing` answering as told, recording what it was asked.
@MainActor
final class FakeWorkdeckTmux: WorkdeckTmuxing {
    var isAvailable = true
    /// The tmux session name by session ID; a session not listed is not in Workdeck's tmux.
    var names: [String: String] = [:]
    var attachResult = true
    private(set) var refreshes = 0
    private(set) var attached: [String] = []

    func refresh() async { refreshes += 1 }
    func sessionName(for session: ClaudeSession) -> String? { names[session.id] }
    /// Set to hold `attach` until the test resumes it.
    var attachGate: (() async -> Void)?

    func attach(name: String) async -> Bool {
        attached.append(name)
        await attachGate?()
        return attachResult
    }
    func run(_ command: String, baseName: String, in directory: URL) async -> String? { nil }
}
