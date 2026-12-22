import Foundation
@testable import Workdeck

/// `ChatStarting` that starts nothing: it records the requests and answers `results` in order, then with a session.
@MainActor
final class FakeChatStarter: ChatStarting {
    private(set) var requests: [NewChatRequest] = []
    var results: [Result<String, ChatStartError>] = []
    /// Holds each start, after it is recorded, until the test lets it go on.
    var gate: (() async -> Void)?

    func start(_ request: NewChatRequest) async -> Result<String, ChatStartError> {
        requests.append(request)
        await gate?()
        return results.isEmpty ? .success("session-\(requests.count)") : results.removeFirst()
    }
}
