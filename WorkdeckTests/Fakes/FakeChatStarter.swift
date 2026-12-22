import Foundation
@testable import Workdeck

/// `ChatStarting` that starts nothing: it records the requests and answers `results` in order, then with a session.
@MainActor
final class FakeChatStarter: ChatStarting {
    private(set) var requests: [NewChatRequest] = []
    var results: [Result<String, ChatStartError>] = []
    /// What each start tells the card it is at, before `gate`.
    var steps: [ChatStartStep] = []
    /// Holds each start, after it is recorded, until the test lets it go on.
    var gate: (() async -> Void)?

    func start(_ request: NewChatRequest, onStep: (ChatStartStep) -> Void) async -> Result<String, ChatStartError> {
        requests.append(request)
        steps.forEach(onStep)
        await gate?()
        return results.isEmpty ? .success("session-\(requests.count)") : results.removeFirst()
    }
}

extension ChatStarting {
    /// A start no card follows.
    func start(_ request: NewChatRequest) async -> Result<String, ChatStartError> {
        await start(request) { _ in }
    }
}
