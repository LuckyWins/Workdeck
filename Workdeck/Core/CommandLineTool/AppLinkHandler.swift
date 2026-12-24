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
    /// `nil` when it may. `key` is the fingerprint of the key its connection was opened with.
    func mayLink(_ id: MacID, key: String) -> LinkRefusal?
    func open(_ id: MacID, key: String, over channel: any LineChannel)
    /// Whether it may show the tmux session `session` in a terminal of its own.
    func mayAttach(_ id: MacID, key: String, session: String) async -> Result<TerminalPlace, LinkRefusal>
    /// The terminal ends with `channel`, whichever side closes it.
    func openTerminal(_ place: TerminalPlace, over channel: any LineChannel)
}

/// Of a terminal that may open: it counts among its Mac's from the answer on. Let go before it opened, it is free again.
final class TerminalPlace {}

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
/// through `SettingsControlling`, and other Macs through `VisitorsControlling` and `MacsControlling`; a new request needs its own security review.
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
    private let macs: any MacsControlling

    /// `tmux` starts Workdeck's tmux server off the main actor: `nil` when it runs, else the error line.
    init(
        lid: LidControlling, tmux: @escaping @Sendable () async -> String?, settings: any SettingsControlling,
        visitors: any VisitorsControlling, macs: any MacsControlling
    ) {
        self.lid = lid
        self.tmux = tmux
        self.settings = settings
        self.visitors = visitors
        self.macs = macs
    }

    /// `line` is the request line without its newline.
    func answer(_ line: String) async -> AppLinkReply {
        guard let request = Self.requestName(in: line) else { return .answer(unknown()) }
        // A known request with a field of another type runs nothing, whichever request it is.
        guard let call = Self.call(from: line) else { return .answer(bad(request)) }
        switch request {
        case .lidStatus:
            logRequest(call)
            return .answer(AppLinkResponse(lid: lid.report))
        case .lidOn, .lidOff:
            logRequest(call)
            let error = await lid.set(request == .lidOn)
            return .answer(AppLinkResponse(error: error, lid: lid.report))
        case .startTmux:
            logRequest(call)
            return .answer(AppLinkResponse(error: await tmux()))
        case .settings, .set, .review, .apply, .accountAdd, .accountRemove, .defaultAccount, .accountPower:
            return .answer(await answerSettings(call))
        case .macHello:
            logRequest(call)
            return .answer(AppLinkResponse(hello: await visitors.hello()))
        case .macPair:
            guard let mac = call.mac, let id = mac.id.flatMap(MacID.init(rawValue:)), let name = mac.name,
                  let key = mac.key.flatMap(SSHPublicKey.init(line:)) else { return .answer(bad(request)) }
            logRequest(call)
            let refusal = await visitors.pair(MacPairRequest(id: id, name: name, key: key), invitation: mac.invitation)
            return .answer(AppLinkResponse(refusal: refusal))
        case .macLink:
            guard let id = call.mac?.id.flatMap(MacID.init(rawValue:)), let key = call.mac?.key, SSHPublicKey.isFingerprint(key) else {
                return .answer(bad(request))
            }
            logRequest(call)
            if let refusal = visitors.mayLink(id, key: key) { return .answer(AppLinkResponse(refusal: refusal)) }
            return .stream { [visitors] in visitors.open(id, key: key, over: $0) }
        case .macAttach:
            guard let mac = call.mac, let id = mac.id.flatMap(MacID.init(rawValue:)), let key = mac.key, SSHPublicKey.isFingerprint(key),
                  let session = mac.session, WorkdeckTmux.sessionName(forChat: session) == session else { return .answer(bad(request)) }
            logRequest(call)
            switch await visitors.mayAttach(id, key: key, session: session) {
            case .success(let place): return .stream { [visitors] in visitors.openTerminal(place, over: $0) }
            case .failure(let refusal): return .answer(AppLinkResponse(refusal: refusal))
            }
        case .macs, .macInvite, .macInviteCancel, .macLook, .macAdd, .macTry, .macRemove:
            return .answer(await answerMacs(call))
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
        case .lidStatus, .lidOn, .lidOff, .startTmux, .macHello, .macPair, .macLink, .macAttach, .macs, .macInvite, .macInviteCancel, .macLook,
             .macAdd, .macTry, .macRemove:
            // Never reached: only keeps the switch exhaustive.
            return unknown()
        }
    }

    private func answerMacs(_ call: AppLinkCall) async -> AppLinkResponse {
        let mac = call.mac ?? MacCall()
        switch call.request {
        case .macInvite:
            logRequest(call)
            return await macAnswer(await macs.invite())
        case .macInviteCancel:
            logRequest(call)
            macs.cancelInvitation()
        case .macAdd:
            guard let target = mac.target else { return bad(call.request) }
            logRequest(call)
            return await macAnswer(await macs.add(target, user: mac.user, password: mac.password))
        case .macTry, .macRemove:
            guard let (id, isSeen) = mac.id.flatMap(MacsReport.Row.read) else { return bad(call.request) }
            if call.request == .macTry, !isSeen { return bad(call.request) }
            logRequest(call)
            if call.request == .macRemove { return await macAnswer(await isSeen ? macs.remove(seen: id) : macs.remove(visitor: id)) }
            macs.tryNow(id)
        // Asked every two seconds while the list shows, so not logged.
        case .macLook: macs.look()
        default: break
        }
        return AppLinkResponse(macs: await macs.report())
    }

    private func macAnswer(_ result: Result<String?, MacsRefusal>) async -> AppLinkResponse {
        switch result {
        case .success(let note): AppLinkResponse(note: note, macs: await macs.report())
        case .failure(let refusal): AppLinkResponse(error: refusal.text, macs: await macs.report(), isPasswordRefused: refusal.isPasswordRefused ? true : nil)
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

    /// Whether a request's work ends when the command that asked for it does. Every other one is finished.
    nonisolated static func endsWithCommand(_ line: String) -> Bool { requestName(in: line) == .macAdd }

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

    private func unknown() -> AppLinkResponse {
        WorkdeckLog.cli.notice("unknown request")
        return AppLinkResponse(error: Self.unknownRequest)
    }
}
