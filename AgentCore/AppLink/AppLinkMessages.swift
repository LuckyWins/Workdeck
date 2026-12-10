import Foundation

/// What the command may ask the app over its socket: four requests, none with arguments.
nonisolated enum AppLinkRequest: String, Codable, Sendable, CaseIterable {
    case lidStatus = "lid-status"
    case lidOn = "lid-on"
    case lidOff = "lid-off"
    case startTmux = "start-tmux"
}

nonisolated struct LidReport: Codable, Equatable, Sendable {
    var isActive: Bool
    var isWanted: Bool
    var needsApproval: Bool
    var unavailable: String?
    var onBattery: Bool
    var batteryPercent: Int?
    var threshold: Int
    /// "nominal", "fair", "serious" or "critical".
    var thermal: String
    /// The subtitle's text when it explains a refusal, a cut-off or an error.
    var notice: String?
}

nonisolated struct AppLinkResponse: Codable, Equatable, Sendable {
    var error: String?
    var lid: LidReport?
}

nonisolated enum AppLink {
    static func socketURL(supportDirectory: URL) -> URL {
        supportDirectory.appending(path: "cli.sock")
    }

    static let maxRequestBytes = 64
}
