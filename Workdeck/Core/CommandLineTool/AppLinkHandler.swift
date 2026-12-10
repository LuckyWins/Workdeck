import Foundation
import OSLog

/// Closed-Lid Mode as the command sees it: the switch's state and the switch's own path (CLI spec §7.3).
@MainActor
protocol LidControlling: AnyObject {
    var report: LidReport { get }
    /// Switches as the switch would; `nil` once applied, else why nothing was applied.
    func set(_ on: Bool) async -> String?
}

/// Answers the command's requests: four known lines, nothing else runs (CLI spec §7.3).
@MainActor
final class AppLinkHandler {
    /// The answer to anything that is not one of the four requests.
    nonisolated static let unknownRequest = "Unknown request."

    private let lid: LidControlling
    private let tmux: @Sendable () async -> String?

    /// `tmux` starts Workdeck's tmux server off the main actor: `nil` when it runs, else the error line.
    init(lid: LidControlling, tmux: @escaping @Sendable () async -> String?) {
        self.lid = lid
        self.tmux = tmux
    }

    func answer(_ request: String) async -> AppLinkResponse {
        guard let known = AppLinkRequest(rawValue: request) else {
            WorkdeckLog.cli.notice("unknown request")
            return AppLinkResponse(error: Self.unknownRequest)
        }
        WorkdeckLog.cli.notice("request \(known.rawValue, privacy: .public)")
        switch known {
        case .lidStatus:
            return AppLinkResponse(lid: lid.report)
        case .lidOn, .lidOff:
            let error = await lid.set(known == .lidOn)
            return AppLinkResponse(error: error, lid: lid.report)
        case .startTmux:
            return AppLinkResponse(error: await tmux())
        }
    }
}
