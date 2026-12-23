import Foundation
import Observation

/// What the Add a Mac card finds, signs in to and adds other Macs with: the app's own, or a test's.
struct AddMacSources {
    let finder: MacFinder
    let adder: any MacAdding
    /// The Macs added already, which are not offered.
    let added: () -> [AddedMac]
    /// The command looks for Macs with the same finder, and ends it.
    let isCommandLooking: () -> Bool
    /// This Mac's user, most often the one there too.
    let userName: String
    var now: () -> Date = { Date() }
    var clock: any Clock<Duration> = ContinuousClock()
}

/// The Add a Mac card (other Macs spec §5): the Mac that was picked, typed or invited to, the way in there, and adding it. The
/// password, an invitation and the open login live here only, and go as the card closes or another Mac is meant.
@MainActor @Observable
final class AddMacModel: CustomStringConvertible, CustomReflectable {
    /// How one gets in there, with the Mac's name as the card says it.
    nonisolated enum Way: Equatable, Sendable {
        case nothing, looking, password(String), key(String, through: String?), invitation(String, minutes: Int)
    }

    /// The Mac to add, as it is called until it is added.
    private struct Aim {
        let name: String
        let target: MacTarget
    }

    /// How long typing rests before the Mac is looked for.
    static let rest: Duration = .milliseconds(600)

    let finder: MacFinder
    /// The picked row's ID; none while something is typed.
    var picked: String? {
        didSet {
            guard picked != oldValue, let picked else { return }
            // Taken now: the row goes when its Mac leaves the network.
            guard let mac = finder.candidates.first(where: { $0.id == picked }), let target = finder.target(picked) else { return self.picked = nil }
            line = ""
            forget()
            aim = Aim(name: mac.name, target: target)
            look()
        }
    }
    /// An invitation, or `user@host`.
    var line = "" {
        didSet {
            // A picked row empties it.
            guard line != oldValue, picked == nil || !line.isEmpty else { return }
            picked = nil
            forget()
            readLine()
        }
    }
    /// On that Mac.
    var user: String { didSet { if user != oldValue { error = nil } } }
    var password = "" { didSet { if password != oldValue { error = nil } } }
    private(set) var error: MacAddError?
    private(set) var isAdding = false

    private var aim: Aim?
    private var invitation: MacInvitation?
    /// What looking with the user's keys found.
    private var found = Way.nothing
    /// Open, with nothing changed there yet; good for one try to add.
    @ObservationIgnored private var login: MacLogin?
    /// Ends the look or the adding under way.
    @ObservationIgnored private var end: () -> Void = {}
    @ObservationIgnored private let sources: AddMacSources

    init(sources: AddMacSources) {
        self.sources = sources
        finder = sources.finder
        user = sources.userName
        finder.start(leavingOut: sources.added())
    }

    var way: Way {
        guard let invitation else { return found }
        // The two Macs' clocks differ: more than there can be, or none left, says nothing.
        let left = Int(invitation.until.timeIntervalSince(sources.now()) / 60)
        return .invitation(invitation.name, minutes: min(max(left, 1), 10))
    }

    /// The Mac's, in the card's sentences.
    var name: String { invitation?.name ?? aim?.name ?? "" }

    /// The line has an invitation that lost a part on its way.
    var isInvitationCut: Bool { invitation == nil && Self.isInvitation(line) }

    var canAdd: Bool {
        guard !isAdding else { return false }
        return switch way {
        case .nothing, .looking: false
        case .password: !Self.trimmed(user).isEmpty && !password.isEmpty
        case .key, .invitation: true
        }
    }

    /// `true` once the Mac is added. After a failure what was typed stays, and the next try signs in anew.
    func add() async -> Bool {
        guard canAdd else { return false }
        (isAdding, error) = (true, nil)
        let adding = Task { await signInAndAdd() }
        end = adding.cancel
        let result = await adding.value
        // The card closed, or another Mac is meant.
        guard !adding.isCancelled else { return false }
        isAdding = false
        guard case .failure(let error) = result else { return true }
        failed(error)
        return false
    }

    /// Looks for the Mac now: again after it was not found, or before typing has rested.
    func tryAgain() {
        if way == .nothing { look() }
    }

    func close() {
        picked = nil
        line = ""
        forget()
        if !sources.isCommandLooking() { finder.stop() }
    }

    // MARK: Parts

    /// Another Mac is meant, or none: a password is never tried on a Mac it was not typed for.
    private func forget() {
        end()
        login?.close()
        (login, aim, invitation, found, error, isAdding) = (nil, nil, nil, .nothing, nil, false)
        (user, password) = (sources.userName, "")
    }

    private func readLine() {
        if case .success(let read) = MacInvitation.read(line) { return invitation = read }
        // One that is cut is as secret as a whole one: never taken for a name, which `ssh` and name servers get.
        guard !Self.isInvitation(line), let login = SSHAddress.login(Self.trimmed(line)),
              login.address.host.split(separator: ".").allSatisfy({ $0.utf8.count <= 63 }) else { return }
        user = login.user ?? user
        aim = Aim(name: login.address.host, target: .address(user: login.user, login.address))
        look(after: Self.rest)
    }

    private func look(after rest: Duration? = nil) {
        guard let aim else { return }
        end()
        error = nil
        let looking = Task.immediate { [clock = sources.clock, adder = sources.adder] in
            if let rest, (try? await clock.sleep(for: rest)) == nil { return }
            found = .looking
            let result = await adder.look(aim.target)
            guard !Task.isCancelled else {
                if case .success(let login) = result { login.close() }
                return
            }
            found = .nothing
            switch result {
            case .success(let login):
                self.login = login
                found = .key(aim.name, through: login.through)
            case .failure(let error): failed(error)
            }
        }
        end = looking.cancel
    }

    private func signInAndAdd() async -> Result<AddedMac, MacAddError> {
        switch await signIn() {
        case .success(let login):
            guard !Task.isCancelled else {
                login.close()
                return .failure(.failed)
            }
            return await sources.adder.add(login)
        case .failure(let error): return .failure(error)
        }
    }

    private func signIn() async -> Result<MacLogin, MacAddError> {
        if let invitation { return await sources.adder.redeem(invitation) }
        guard let aim else { return .failure(.failed) }
        if case .password = found { return await sources.adder.signIn(aim.target, user: Self.trimmed(user), password: password) }
        guard let login else { return await sources.adder.look(aim.target) }
        self.login = nil
        return .success(login)
    }

    private func failed(_ error: MacAddError) {
        if error == .needsPassword, let aim {
            found = .password(aim.name)
        } else {
            self.error = error
        }
    }

    private static func isInvitation(_ line: String) -> Bool { line.filter { !$0.isWhitespace }.hasPrefix(MacInvitation.prefix) }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    // What was typed and which Macs there are is for the card only.
    var description: String { "AddMacModel" }
    var customMirror: Mirror { Mirror(self, children: ["isAdding": isAdding]) }
}
