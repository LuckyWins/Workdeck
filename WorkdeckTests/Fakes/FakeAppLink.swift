import Foundation
@testable import Workdeck

/// A Closed-Lid switch that records what the handler asks of it.
@MainActor
final class FakeLidControl: LidControlling {
    var current: LidReport
    private(set) var reportReads = 0
    private(set) var setCalls: [Bool] = []
    /// The report after a `set`.
    var afterSet: LidReport?
    /// What `set` answers: `nil` when applied.
    var setError: String?

    init(_ report: LidReport = FakeLidControl.sample) {
        current = report
    }

    var report: LidReport {
        reportReads += 1
        return current
    }

    func set(_ on: Bool) async -> String? {
        setCalls.append(on)
        if setError == nil, let afterSet { current = afterSet }
        return setError
    }

    var wasTouched: Bool { reportReads > 0 || !setCalls.isEmpty }

    static let sample = LidReport(
        isActive: false, isWanted: false, needsApproval: false, unavailable: nil, onBattery: true,
        batteryPercent: 64, threshold: 20, thermal: "nominal", notice: nil)
}

/// A tmux start that answers `result`, after `delay`, and counts its calls.
final class FakeTmuxStart: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    let result: String?
    let delay: Duration

    init(result: String? = nil, delay: Duration = .zero) {
        self.result = result
        self.delay = delay
    }

    var count: Int { lock.withLock { calls } }

    var closure: @Sendable () async -> String? {
        { [self] in
            lock.withLock { calls += 1 }
            if delay > .zero { try? await Task.sleep(for: delay) }
            return result
        }
    }
}

/// A peer check that answers `trusted` and counts its calls.
final class FakePeerVerifier: PeerVerifying, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    let trusted: Bool

    init(trusted: Bool) {
        self.trusted = trusted
    }

    var count: Int { lock.withLock { calls } }

    func isTrusted(_ socket: Int32) -> Bool {
        lock.withLock { calls += 1 }
        return trusted
    }
}

/// Other Macs as the socket brings them: records what was asked, and holds the channels it was given.
@MainActor
final class FakeVisitors: VisitorsControlling {
    static let hello = MacHello(
        id: MacID("0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50")!, name: "Mac mini", user: "sam", model: "Mac16,10", chip: "M5 Pro",
        version: "1.5.0", oldest: 2, newest: 2, addresses: ["mac-mini.local"], hostKeys: [SSHKeyPair(seed: Data(0..<32))!.publicKey])

    var refusal: LinkRefusal?
    private(set) var helloCount = 0
    private(set) var pairs: [MacPairRequest] = []
    private(set) var invitations: [String?] = []
    private(set) var links: [MacID] = []
    /// The keys they came by.
    private(set) var linkKeys: [String] = []
    private(set) var channels: [any LineChannel] = []
    /// The sessions terminals were asked for, and the terminals.
    private(set) var sessions: [String] = []
    private(set) var terminals: [any LineChannel] = []
    /// The last terminal's, while somebody has it.
    private(set) weak var place: TerminalPlace?

    var wasTouched: Bool { helloCount > 0 || !pairs.isEmpty || !links.isEmpty || !channels.isEmpty || !sessions.isEmpty || !terminals.isEmpty }

    func hello() async -> MacHello {
        helloCount += 1
        return Self.hello
    }

    func pair(_ request: MacPairRequest, invitation: String?) async -> LinkRefusal? {
        pairs.append(request)
        invitations.append(invitation)
        return refusal
    }

    func mayLink(_ id: MacID, key: String) -> LinkRefusal? {
        links.append(id)
        linkKeys.append(key)
        return refusal
    }

    func open(_ id: MacID, key: String, over channel: any LineChannel) {
        channels.append(channel)
    }

    func mayAttach(_ id: MacID, key: String, session: String) async -> Result<TerminalPlace, LinkRefusal> {
        links.append(id)
        linkKeys.append(key)
        sessions.append(session)
        if let refusal { return .failure(refusal) }
        let place = TerminalPlace()
        self.place = place
        return .success(place)
    }

    func openTerminal(_ place: TerminalPlace, over channel: any LineChannel) {
        terminals.append(channel)
    }
}

extension AppLinkHandler {
    /// For what is not about other Macs.
    convenience init(lid: LidControlling, tmux: @escaping @Sendable () async -> String?, settings: any SettingsControlling,
                     visitors: any VisitorsControlling = FakeVisitors()) {
        self.init(lid: lid, tmux: tmux, settings: settings, visitors: visitors, macs: FakeMacsControl())
    }

    /// What is answered; a stream reads as an error no request has.
    func response(to line: String) async -> AppLinkResponse {
        guard case .answer(let response) = await answer(line) else { return AppLinkResponse(error: "a stream") }
        return response
    }
}
