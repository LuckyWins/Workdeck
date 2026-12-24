import Foundation

/// Why nothing was done, as the command shows it.
nonisolated struct MacsRefusal: Error, Equatable, DescribedByType {
    var text: String
    /// A Mac to add did not take the name or the password.
    var isPasswordRefused = false

    var type: String { "MacsRefusal" }
}

/// Other Macs as the command shows, adds and removes them (other Macs spec §5).
@MainActor
protocol MacsControlling: AnyObject {
    func report() async -> MacsReport
    /// The report has it then. The success value says that an earlier one is over.
    func invite() async -> Result<String?, MacsRefusal>
    func cancelInvitation()
    /// Looks for Macs to add, for `AppMacsLink.lookingLimit` from now.
    func look()
    /// `target` is an invitation, `user@host` or a candidate's ID. The success value is a line for the user.
    func add(_ target: String, user: String?, password: String?) async -> Result<String?, MacsRefusal>
    func tryNow(_ id: MacID)
    /// The success value says what is left to do there.
    func remove(seen id: MacID) async -> Result<String?, MacsRefusal>
    func remove(visitor id: MacID) -> Result<String?, MacsRefusal>
}

/// The app's own Macs for the command: the controllers, the adder and the finder that Settings and Control Room use.
final class AppMacsLink: MacsControlling {
    /// How long Macs are looked for after the last ask.
    static let lookingLimit: Duration = .seconds(10)
    /// The list is asked for every two seconds, and each look at Remote Login runs a program.
    static let refreshLimit: TimeInterval = 10
    static let earlierEnded = "The earlier invitation no longer works."

    private let visitors: VisitorsController
    private let macs: MacsController
    private let adder: any MacAdding
    private let finder: MacFinder
    private let added: () -> [AddedMac]
    private let isCardLooking: () -> Bool
    private let clock: any Clock<Duration>
    private let now: () -> Date
    private var refreshedAt: Date?
    private var looking: Task<Void, Never>?
    /// Macs being added: the finder runs all the while, as only it learns that macOS keeps Workdeck from the network.
    private var adding = 0
    /// The command looks for Macs or adds one: Control Room's card leaves the finder running as it closes.
    var isLooking: Bool { looking != nil || adding > 0 }

    /// `added` are not offered again. `isCardLooking`: Control Room's card runs the finder, and ends it.
    init(visitors: VisitorsController, macs: MacsController, adder: any MacAdding, finder: MacFinder, added: @escaping () -> [AddedMac],
         isCardLooking: @escaping () -> Bool, clock: any Clock<Duration> = ContinuousClock(), now: @escaping () -> Date = { Date() }) {
        self.visitors = visitors
        self.macs = macs
        self.adder = adder
        self.finder = finder
        self.added = added
        self.isCardLooking = isCardLooking
        self.clock = clock
        self.now = now
    }

    func report() async -> MacsReport {
        if refreshedAt.map({ abs(now().timeIntervalSince($0)) >= Self.refreshLimit }) ?? true {
            refreshedAt = now()
            await visitors.refresh()
        }
        // One that sees this Mac too is called the same in both lists.
        let short = Dictionary(macs.macs.filter { $0.name != $0.fullName }.map { ($0.id, $0.name) }) { first, _ in first }
        return MacsReport(
            visitors: visitors.visitors.map { visitor in
                let status = visitor.connectedSince.map { MacStatus.connected(since: $0) } ?? .offline(.noAnswer, since: visitor.lastSeen)
                return row(MacsReport.Row.id(ofVisitor: visitor.id), visitor.name, short[visitor.id], status)
            },
            macs: macs.macs.map { row(MacsReport.Row.id(ofSeen: $0.id), $0.fullName, short[$0.id], $0.status) },
            invitation: visitors.invitation.map { MacsReport.Invitation(text: $0.text, until: $0.until) },
            isRemoteLoginOn: visitors.isRemoteLoginOn,
            candidates: isLooking ? finder.candidates : [])
    }

    private func row(_ id: String, _ name: String, _ shortName: String?, _ status: MacStatus) -> MacsReport.Row {
        // The time goes by itself: the view and the command say it each in their own way.
        let (state, isConnected, since): (MacStatus, Bool, Date?) = switch status {
        case .connected(let since): (status, true, since)
        case .offline(.noAnswer, let since): (.offline(.noAnswer, since: nil), false, since)
        default: (status, false, nil)
        }
        return MacsReport.Row(id: id, name: name, shortName: shortName, state: MacsText.state(state, now: now()), isConnected: isConnected, since: since)
    }

    func invite() async -> Result<String?, MacsRefusal> {
        let hadOne = visitors.invitation != nil
        return switch await visitors.invite() {
        case .success: .success(hadOne ? Self.earlierEnded : nil)
        case .failure(.remoteLoginOff): .failure(MacsRefusal(text: "Other Macs connect through Remote Login. Turn it on first."))
        case .failure: .failure(MacsRefusal(text: "The invitation could not be made. Try again."))
        }
    }

    func cancelInvitation() { visitors.cancelInvitation() }

    func look() {
        finder.start(leavingOut: added())
        looking?.cancel()
        looking = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: Self.lookingLimit)) != nil, !Task.isCancelled else { return }
            self?.looking = nil
            self?.stopUnlessNeeded()
        }
    }

    private func stopUnlessNeeded() {
        if looking == nil, adding == 0, !isCardLooking() { finder.stop() }
    }

    func add(_ target: String, user: String?, password: String?) async -> Result<String?, MacsRefusal> {
        let line = MacLine(target)
        if case .unusable(let text) = line { return .failure(MacsRefusal(text: text)) }
        if password != nil, let problem = user.flatMap(MacsText.userProblem) { return .failure(MacsRefusal(text: problem)) }
        adding += 1
        finder.start(leavingOut: added())
        defer {
            adding -= 1
            // The list stays for another try.
            look()
        }
        let name: String, login: Result<MacLogin, MacAddError>
        switch line {
        case .invitation(let invitation):
            name = invitation.name.allSatisfy(\.isWhitespace) ? MacName.none : invitation.name
            login = await adder.redeem(invitation)
        case .unusable(let text): return .failure(MacsRefusal(text: text))
        case .address(let typed, let address):
            name = address.host
            login = await signIn(.address(user: typed, address), user: user ?? typed, password: password)
        case .other:
            guard let mac = finder.candidates.first(where: { $0.id == target }), let found = finder.target(target) else {
                return .failure(MacsRefusal(text: "This Mac is not in the list any more. Try again."))
            }
            name = mac.name
            login = await signIn(found, user: user, password: password)
        }
        switch login {
        case .failure(.needsPassword): return .failure(MacsRefusal(text: AppLink.needsPassword))
        case .failure(let error):
            let isPasswordRefused = if case .wrongPassword = error { true } else { false }
            return .failure(MacsRefusal(text: text(error, of: name), isPasswordRefused: isPasswordRefused))
        case .success(let login):
            // The command went away: nothing was changed there yet.
            guard !Task.isCancelled else {
                login.close()
                return .failure(MacsRefusal(text: text(.failed, of: name)))
            }
            return await adder.add(login).map { "Added \(shownName($0))." }.mapError { MacsRefusal(text: text($0, of: name)) }
        }
    }

    /// As Control Room's card says it.
    private func text(_ error: MacAddError, of mac: String) -> String {
        error.message(mac)
    }

    private func signIn(_ target: MacTarget, user: String?, password: String?) async -> Result<MacLogin, MacAddError> {
        guard let password else { return await adder.look(target) }
        guard let user, !user.allSatisfy(\.isWhitespace) else { return .failure(.needsPassword) }
        return await adder.signIn(target, user: user, password: password)
    }

    private func shownName(_ mac: AddedMac) -> String {
        let name = macs.macs.first { $0.id == mac.id }?.fullName ?? mac.name
        return name.allSatisfy(\.isWhitespace) ? MacName.none : name
    }

    func tryNow(_ id: MacID) { macs.tryNow(id) }

    func remove(seen id: MacID) async -> Result<String?, MacsRefusal> {
        guard let mac = macs.macs.first(where: { $0.id == id }) else { return .success(nil) }
        if await macs.remove(id) { return .success(nil) }
        // There it is gone already.
        if case .offline(.removedThere, _) = mac.status { return .success(nil) }
        return .success(MacsReport.keyStays(mac.fullName))
    }

    func remove(visitor id: MacID) -> Result<String?, MacsRefusal> {
        visitors.remove(id) ? .success(nil) : .failure(MacsRefusal(text: "Workdeck could not change authorized_keys."))
    }
}
