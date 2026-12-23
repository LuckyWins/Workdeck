import Foundation
import OSLog

/// Closed-Lid Mode as the command sees it: the switch's state and the switch's own path (CLI spec §7.3).
@MainActor
protocol LidControlling: AnyObject {
    var report: LidReport { get }
    /// Switches as the switch would; `nil` once applied, else why nothing was applied.
    func set(_ on: Bool) async -> String?
}

/// Other Macs as the command brings them: who this Mac is to them, adding one's key, and a link's own say (other Macs spec
/// §4, §5).
@MainActor
protocol VisitorsControlling: AnyObject {
    func hello() async -> MacHello
    /// `nil` once its key is let in. `invitation` is the one it came by; without one it was signed in to this Mac.
    func pair(_ request: MacPairRequest, invitation: String?) async -> LinkRefusal?
    /// `nil` when it may.
    func mayLink(_ id: MacID) -> LinkRefusal?
    func open(_ id: MacID, over channel: any LineChannel)
}

/// What a request gets.
nonisolated enum AppLinkReply: Sendable {
    /// Takes the connection over, for as long as the channel lives.
    typealias Stream = @MainActor (any LineChannel) -> Void

    case answer(AppLinkResponse)
    /// An empty answer, then the connection is the stream's.
    case stream(Stream)
}

/// Answers the command's requests: one JSON `AppLinkCall` per line (settings spec §6.1). Only the requests of
/// `AppLinkRequest` run (settings spec §6.2): Closed-Lid Mode, Workdeck's tmux server, the settings and accounts
/// through `SettingsControlling`, and other Macs through `VisitorsControlling`; a new request needs its own security review.
@MainActor
final class AppLinkHandler {
    /// The answer to anything that is not a request this handler answers.
    nonisolated static let unknownRequest = AppLink.unknownRequest

    /// The answer to a known request with a missing or wrong-typed field.
    nonisolated static let badRequest = "Bad request."

    private let lid: LidControlling
    private let tmux: @Sendable () async -> String?
    private let settings: any SettingsControlling
    private let visitors: any VisitorsControlling

    /// `tmux` starts Workdeck's tmux server off the main actor: `nil` when it runs, else the error line.
    init(
        lid: LidControlling, tmux: @escaping @Sendable () async -> String?, settings: any SettingsControlling,
        visitors: any VisitorsControlling
    ) {
        self.lid = lid
        self.tmux = tmux
        self.settings = settings
        self.visitors = visitors
    }

    /// `line` is the request line without its newline.
    func answer(_ line: String) async -> AppLinkReply {
        guard let request = Self.requestName(in: line) else { return .answer(unknown()) }
        // A known request with a field of another type runs nothing, whichever request it is.
        guard let call = Self.call(from: line) else { return .answer(bad(request)) }
        switch request {
        case .lidStatus:
            logRequest(request)
            return .answer(AppLinkResponse(lid: lid.report))
        case .lidOn, .lidOff:
            logRequest(request)
            let error = await lid.set(request == .lidOn)
            return .answer(AppLinkResponse(error: error, lid: lid.report))
        case .startTmux:
            logRequest(request)
            return .answer(AppLinkResponse(error: await tmux()))
        case .settings, .set, .review, .apply, .accountAdd, .accountRemove, .defaultAccount, .accountPower:
            return .answer(await answerSettings(call))
        case .macHello:
            logRequest(request)
            return .answer(AppLinkResponse(hello: await visitors.hello()))
        case .macPair:
            guard let mac = call.mac, let id = mac.id.flatMap(MacID.init(rawValue:)), let name = mac.name,
                  let key = mac.key.flatMap(SSHPublicKey.init(line:)) else { return .answer(bad(request)) }
            logRequest(request)
            let refusal = await visitors.pair(MacPairRequest(id: id, name: name, key: key), invitation: mac.invitation)
            return .answer(AppLinkResponse(refusal: refusal))
        case .macLink:
            guard let id = call.mac?.id.flatMap(MacID.init(rawValue:)) else { return .answer(bad(request)) }
            logRequest(request)
            if let refusal = visitors.mayLink(id) { return .answer(AppLinkResponse(refusal: refusal)) }
            return .stream { [visitors] in visitors.open(id, over: $0) }
        }
    }

    private func answerSettings(_ call: AppLinkCall) async -> AppLinkResponse {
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
            return await outcome(settings.review(kind, action))
        case .apply:
            guard let kind = call.kind, let action = call.action, let digest = call.digest else {
                return bad(call.request)
            }
            logRequest(call)
            return await outcome(settings.apply(kind, action, digest: digest))
        case .accountAdd:
            guard let name = call.name else { return bad(call.request) }
            logRequest(call)
            return await accountAnswer(await settings.addAccount(named: name))
        case .accountRemove:
            guard let name = call.name else { return bad(call.request) }
            logRequest(call)
            return await accountAnswer(settings.removeAccount(named: name))
        case .defaultAccount:
            guard let project = call.project else { return bad(call.request) }
            logRequest(call)
            let refusal = await settings.setDefaultAccount(call.account, forProject: project)
            return AppLinkResponse(error: refusal?.text, settings: await settings.report())
        case .accountPower:
            // Refused before the app acts: a name that is not an account's, or a value that is not a bool.
            guard let power = call.accountPower else { return bad(call.request) }
            logRequest(call)
            let refusal = settings.setAccountPower(name: power.name, on: power.on)
            return AppLinkResponse(error: refusal?.text, settings: await settings.report())
        case .lidStatus, .lidOn, .lidOff, .startTmux, .macHello, .macPair, .macLink:
            // Never reached: only keeps the switch exhaustive.
            return unknown()
        }
    }

    private func outcome(_ outcome: LinkReviewOutcome) async -> AppLinkResponse {
        switch outcome {
        case .review(let review): return AppLinkResponse(review: review)
        case .done: return AppLinkResponse(settings: await settings.report())
        case .failed(let text): return AppLinkResponse(error: text)
        }
    }

    private func accountAnswer(_ result: Result<String?, SettingsRefusal>) async -> AppLinkResponse {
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

    /// The request and its fixed fields; never `name`, `project`, `account`, `digest` or `mac`.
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
