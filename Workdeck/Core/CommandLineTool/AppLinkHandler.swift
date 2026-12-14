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

    /// The answer to a known request with a missing or wrong-typed field.
    nonisolated static let badRequest = "Bad request."

    private let lid: LidControlling
    private let tmux: @Sendable () async -> String?
    private let settings: (any SettingsControlling)?

    /// `tmux` starts Workdeck's tmux server off the main actor: `nil` when it runs, else the error line. Without
    /// `settings` the settings requests are unknown.
    init(lid: LidControlling, tmux: @escaping @Sendable () async -> String?, settings: (any SettingsControlling)? = nil) {
        self.lid = lid
        self.tmux = tmux
        self.settings = settings
    }

    /// `line` is the request line without its newline.
    func answer(_ line: String) async -> AppLinkResponse {
        guard let request = Self.requestName(in: line) else { return unknown() }
        if settings != nil || request.isLidOrTmux, Self.call(from: line) == nil { return bad(request) }
        switch request {
        case .lidStatus:
            logRequest(request)
            return AppLinkResponse(lid: lid.report)
        case .lidOn, .lidOff:
            logRequest(request)
            let error = await lid.set(request == .lidOn)
            return AppLinkResponse(error: error, lid: lid.report)
        case .startTmux:
            logRequest(request)
            return AppLinkResponse(error: await tmux())
        case .settings, .set, .review, .apply, .accountAdd, .accountRemove, .defaultAccount:
            guard let settings else { return unknown() }
            guard let call = Self.call(from: line) else { return bad(request) }
            return await answerSettings(call, settings)
        }
    }

    private func answerSettings(_ call: AppLinkCall, _ settings: any SettingsControlling) async -> AppLinkResponse {
        switch call.request {
        case .settings:
            logRequest(call)
            return AppLinkResponse(settings: await settings.report())
        case .set:
            guard let setting = call.setting, let value = call.value else { return bad(call.request) }
            logRequest(call)
            let error = await settings.set(setting, to: value)
            return AppLinkResponse(error: error, settings: await settings.report())
        case .review:
            guard let kind = call.kind, let action = call.action else { return bad(call.request) }
            logRequest(call)
            return await outcome(settings.review(kind, action), settings)
        case .apply:
            guard let kind = call.kind, let action = call.action, let digest = call.digest else {
                return bad(call.request)
            }
            logRequest(call)
            return await outcome(settings.apply(kind, action, digest: digest), settings)
        case .accountAdd:
            guard let name = call.name else { return bad(call.request) }
            logRequest(call)
            return await accountAnswer(await settings.addAccount(named: name), settings)
        case .accountRemove:
            guard let name = call.name else { return bad(call.request) }
            logRequest(call)
            return await accountAnswer(settings.removeAccount(named: name), settings)
        case .defaultAccount:
            guard let project = call.project else { return bad(call.request) }
            logRequest(call)
            let refusal = await settings.setDefaultAccount(call.account, forProject: project)
            return AppLinkResponse(error: refusal?.text, settings: await settings.report())
        case .lidStatus, .lidOn, .lidOff, .startTmux:
            // Never reached: only keeps the switch exhaustive.
            return unknown()
        }
    }

    private func outcome(_ outcome: LinkReviewOutcome, _ settings: any SettingsControlling) async -> AppLinkResponse {
        switch outcome {
        case .review(let review): return AppLinkResponse(review: review)
        case .done: return AppLinkResponse(settings: await settings.report())
        case .failed(let text): return AppLinkResponse(error: text)
        }
    }

    private func accountAnswer(
        _ result: Result<String?, LinkRefusal>, _ settings: any SettingsControlling
    ) async -> AppLinkResponse {
        switch result {
        case .success(let note): return AppLinkResponse(settings: await settings.report(), note: note)
        case .failure(let refusal): return AppLinkResponse(error: refusal.text, settings: await settings.report())
        }
    }

    /// The request's name alone: a line over `AppLink.maxRequestBytes`, an unknown name or something that is not
    /// one JSON object has none.
    nonisolated static func requestName(in line: String) -> AppLinkRequest? {
        struct Name: Decodable { var request: AppLinkRequest }
        guard line.utf8.count <= AppLink.maxRequestBytes else { return nil }
        return (try? JSONDecoder().decode(Name.self, from: Data(line.utf8)))?.request
    }

    /// The whole request a line carries; `nil` when a field has another type than the request's.
    nonisolated static func call(from line: String) -> AppLinkCall? {
        guard line.utf8.count <= AppLink.maxRequestBytes else { return nil }
        return try? JSONDecoder().decode(AppLinkCall.self, from: Data(line.utf8))
    }

    /// The request and its fixed fields; never `name`, `project`, `account` or `digest`.
    nonisolated static func logDescription(of call: AppLinkCall) -> String {
        var parts = ["request \(call.request.rawValue)"]
        if let setting = call.setting { parts.append("setting \(setting.rawValue)") }
        if let kind = call.kind { parts.append("kind \(kind.rawValue)") }
        if let action = call.action { parts.append("action \(action.rawValue)") }
        return parts.joined(separator: " ")
    }

    private func logRequest(_ call: AppLinkCall) {
        WorkdeckLog.cli.notice("\(Self.logDescription(of: call), privacy: .public)")
    }

    private func bad(_ request: AppLinkRequest) -> AppLinkResponse {
        WorkdeckLog.cli.notice("bad request \(request.rawValue, privacy: .public)")
        return AppLinkResponse(error: Self.badRequest)
    }

    private func logRequest(_ request: AppLinkRequest) {
        WorkdeckLog.cli.notice("request \(request.rawValue, privacy: .public)")
    }

    private func unknown() -> AppLinkResponse {
        WorkdeckLog.cli.notice("unknown request")
        return AppLinkResponse(error: Self.unknownRequest)
    }
}

private extension AppLinkRequest {
    var isLidOrTmux: Bool {
        switch self {
        case .lidStatus, .lidOn, .lidOff, .startTmux: true
        default: false
        }
    }
}
