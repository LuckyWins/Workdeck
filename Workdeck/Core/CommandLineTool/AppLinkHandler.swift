import Foundation
import OSLog

/// Closed-Lid Mode as the command sees it: the switch's state and the switch's own path (CLI spec §7.3).
@MainActor
protocol LidControlling: AnyObject {
    var report: LidReport { get }
    /// Switches as the switch would; `nil` once applied, else why nothing was applied.
    func set(_ on: Bool) async -> String?
}

/// Answers the command's requests: one JSON `AppLinkCall` per line (settings spec §6.1); the four Closed-Lid and tmux
/// requests run, nothing else does (CLI spec §7.3).
@MainActor
final class AppLinkHandler {
    /// The answer to anything that is not a request this handler answers.
    nonisolated static let unknownRequest = "Unknown request."

    private let lid: LidControlling
    private let tmux: @Sendable () async -> String?

    /// `tmux` starts Workdeck's tmux server off the main actor: `nil` when it runs, else the error line.
    init(lid: LidControlling, tmux: @escaping @Sendable () async -> String?) {
        self.lid = lid
        self.tmux = tmux
    }

    /// `line` is the request line without its newline.
    func answer(_ line: String) async -> AppLinkResponse {
        guard let call = Self.call(from: line) else { return unknown() }
        switch call.request {
        case .lidStatus:
            logRequest(call.request)
            return AppLinkResponse(lid: lid.report)
        case .lidOn, .lidOff:
            logRequest(call.request)
            let error = await lid.set(call.request == .lidOn)
            return AppLinkResponse(error: error, lid: lid.report)
        case .startTmux:
            logRequest(call.request)
            return AppLinkResponse(error: await tmux())
        case .settings, .set, .review, .apply, .accountAdd, .accountRemove, .defaultAccount:
            return unknown()
        }
    }

    /// The request a line carries: one JSON object of at most `AppLink.maxRequestBytes` that decodes into a call.
    nonisolated static func call(from line: String) -> AppLinkCall? {
        guard line.utf8.count <= AppLink.maxRequestBytes else { return nil }
        return try? JSONDecoder().decode(AppLinkCall.self, from: Data(line.utf8))
    }

    private func logRequest(_ request: AppLinkRequest) {
        WorkdeckLog.cli.notice("request \(request.rawValue, privacy: .public)")
    }

    private func unknown() -> AppLinkResponse {
        WorkdeckLog.cli.notice("unknown request")
        return AppLinkResponse(error: Self.unknownRequest)
    }
}
