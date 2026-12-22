import Foundation
@testable import Workdeck

/// `ChatContinuing` that starts nothing: it records what it was asked and answers `results` in order, then with success.
@MainActor
final class FakeChatContinuer: ChatContinuing {
    private(set) var asked: [(chat: ChatToContinue, target: PaneTarget, takesKeyboard: Bool)] = []
    var results: [Result<Void, ChatContinueError>] = []
    /// Holds each start, after it is recorded, until the test lets it go on.
    var gate: (() async -> Void)?

    func continueChat(_ chat: ChatToContinue, in target: PaneTarget, takesKeyboard: Bool) async -> Result<Void, ChatContinueError> {
        asked.append((chat, target, takesKeyboard))
        await gate?()
        return results.isEmpty ? .success(()) : results.removeFirst()
    }
}

/// `ClaudeProcessLooking` that reads no process: it records what it was asked and answers as told, else that none may run the
/// chat.
@MainActor
final class FakeClaudeProcesses: ClaudeProcessLooking {
    private(set) var asked: [(id: String, folder: String, known: Set<Int32>, panes: [TmuxSession])] = []
    var mayRun: () -> Bool = { false }

    @MainActor func mayRun(chat id: String, in folder: String, besides known: Set<Int32>, startedIn panes: [TmuxSession]) async -> Bool {
        asked.append((id, folder, known, panes))
        return mayRun()
    }
}
