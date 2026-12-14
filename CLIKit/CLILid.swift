import Foundation

nonisolated enum LidAction: Equatable, Sendable {
    case on, off, status
}

extension AppLinking {
    /// `send` on a dispatch queue when the link is the real client, which waits on a socket for up to ~30 s: never on
    /// the main actor (the view stays alive meanwhile) nor on a thread of the cooperative pool. A link of tests answers
    /// where it is.
    func sendOffMainActor(_ call: AppLinkCall, timeout: Duration) async -> Result<AppLinkResponse, AppLinkError> {
        if let client = self as? AppLinkClient {
            return await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: client.send(call, timeout: timeout))
                }
            }
        }
        return send(call, timeout: timeout)
    }

    /// The switch's state by a `lid-status` request.
    func lidStatus() async -> LidView {
        LidView.from(await sendOffMainActor(AppLinkCall(.lidStatus), timeout: AppLinkClient.statusTimeout))
    }

    /// Turns the switch on or off, then the state the app is in: a request that timed out or failed midway is followed
    /// by a status read, so the view never claims nothing changed. A failure carries its text for the message line.
    func setLid(_ on: Bool) async -> (view: LidView, error: String?) {
        switch await sendOffMainActor(AppLinkCall(on ? .lidOn : .lidOff), timeout: AppLinkClient.lidTimeout) {
        case .success(let response): return (LidView.from(.success(response)), nil)
        case .failure(.notRunning): return (.unreachable(AppLinkError.notRunning.message), nil)
        case .failure(let error): return (await lidStatus(), error.message)
        }
    }
}

/// `workdeck lid [on|off|status] [--yes]` (spec §5.8, §5.9): Closed-Lid Mode through the running app, which it never
/// starts.
enum CLILid {
    static func run(_ action: LidAction?, yes: Bool, environment: CLIEnvironment, appLink: (any AppLinking)? = nil) -> CLIResult {
        let link = appLink ?? AppLinkClient.standard(environment)
        switch action ?? .status {
        case .status:
            switch link.send(AppLinkCall(.lidStatus), timeout: AppLinkClient.statusTimeout) {
            case .success(let response): return answered(response)
            case .failure(let error): return CLIResult(out: "", err: error.message + "\n", code: 1)
            }
        case .off where !yes:
            return CLIResult(out: "", err: """
                \(LidScreen.warningTitle)
                \(LidScreen.warningText)
                Run workdeck lid off --yes to turn it off.

                """, code: 1)
        case let change:
            let on = change == .on
            switch link.send(AppLinkCall(on ? .lidOn : .lidOff), timeout: AppLinkClient.lidTimeout) {
            case .success(let response): return answered(response, requested: on)
            case .failure(.notRunning): return CLIResult(out: "", err: AppLinkError.notRunning.message + "\n", code: 1)
            case .failure(let error):
                // The state after a request that failed midway, so nothing is claimed about what did not change.
                var result = CLIResult(out: "", err: error.message + "\n", code: 1)
                if case .success(let response) = link.send(AppLinkCall(.lidStatus), timeout: AppLinkClient.statusTimeout),
                   response.lid != nil {
                    result.out = printed(LidView.from(.success(response)), code: 1).out
                }
                return result
            }
        }
    }

    /// The state an answer carries; one without a state is a failure. After `on` or `off`, a state other than the one
    /// asked for (a safeguard refused it) exits 1 with the reason on stderr (`LidView.refusal(ofRequest:)`).
    private static func answered(_ response: AppLinkResponse, requested on: Bool? = nil) -> CLIResult {
        if response.lid == nil {
            return CLIResult(out: "", err: "Workdeck's answer was unreadable.\n", code: 1)
        }
        let view = LidView.from(.success(response))
        if let on, let refusal = view.refusal(ofRequest: on) {
            var result = printed(view, code: 1)
            result.err = refusal + "\n"
            return result
        }
        return printed(view, code: 0)
    }

    private static func printed(_ view: LidView, code: Int32) -> CLIResult {
        CLIResult(out: LidScreen.plainLines(view).joined(separator: "\n") + "\n", err: "", code: code)
    }
}
