import Foundation
@testable import Workdeck

/// `ChatMoving` with made-up chats: nothing is read or linked. It records what it was asked, in order.
@MainActor
final class FakeChatMoving: ChatMoving {
    /// The chats the accounts have; `linkedInto` tells which others have one.
    var summaries: [ChatSummary] = []
    /// What keeps a chat from being linked.
    var failure: ChatLaunchError?
    /// Called with each step, `find` and `link`, as it happens.
    var onStep: (String) -> Void = { _ in }
    private(set) var linked: [String] = []
    private(set) var moving: Set<String> = []

    func chat(_ id: String, on account: String) async -> ChatSummary? {
        onStep("find")
        return summaries.first { $0.id == id && ($0.owner == account || $0.linkedInto.contains(account)) }
    }

    func prepare(_ chat: ChatSummary, toContinueOn target: ClaudeInstance) -> ChatLaunchError? {
        onStep("link")
        if let failure { return failure }
        linked.append("\(target.name)/\(chat.id)")
        return nil
    }

    /// The Chats window is opening the chat.
    var isOpening = false

    func beginMoving(_ id: String) -> Bool {
        guard !isOpening else { return false }
        moving.insert(id)
        return true
    }

    func finishMoving(_ id: String) { moving.remove(id) }
}

/// `AccountSwitching` that moves nothing: it records the moves and answers `results` in order, then with success.
@MainActor
final class FakeAccountSwitcher: AccountSwitching {
    private(set) var moves: [(chat: ChatToMove, account: String)] = []
    var results: [Result<Void, SwitchError>] = []
    /// Holds each move, after it is recorded, until the test lets it go on.
    var gate: (() async -> Void)?

    func move(_ chat: ChatToMove, to account: String) async -> Result<Void, SwitchError> {
        moves.append((chat, account))
        await gate?()
        return results.isEmpty ? .success(()) : results.removeFirst()
    }
}
