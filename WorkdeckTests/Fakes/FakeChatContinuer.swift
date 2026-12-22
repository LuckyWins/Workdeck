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
