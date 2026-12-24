import Foundation
import OSLog

/// Adds other Macs (other Macs spec §5): signs in there once, has Workdeck there let this Mac's key in, and adds the Mac when a
/// connection with that key worked. A cancelled call ends its `ssh` at once, but for `add` once that connection stands.
protocol MacAdding: AnyObject {
    /// With the user's own SSH keys.
    func look(_ target: MacTarget) async -> Result<MacLogin, MacAddError>
    func signIn(_ target: MacTarget, user: String, password: String) async -> Result<MacLogin, MacAddError>
    func redeem(_ invitation: MacInvitation) async -> Result<MacLogin, MacAddError>
    /// The user the SSH configuration has for it; `nil` for none.
    func configuredUser(of target: MacTarget) async -> String?
    /// Closes the login, also when it fails.
    func add(_ login: MacLogin) async -> Result<AddedMac, MacAddError>
}

/// Signed in to another Mac, with nothing changed there yet.
final class MacLogin {
    let hello: MacHello
    /// The jump hosts on the way; `nil` without one.
    let through: String?
    /// As it will be added.
    let mac: AddedMac
    fileprivate let ssh: PairingSSH
    fileprivate private(set) var isClosed = false

    init(hello: MacHello, through: String?, mac: AddedMac, ssh: PairingSSH) {
        self.hello = hello
        self.through = through
        self.mac = mac
        self.ssh = ssh
    }

    /// Ends its `ssh`, and an adding that has not come to its check yet. The check has an `ssh` of its own: only a cancelled task
    /// ends that, and nothing does from its hello on.
    func close() {
        isClosed = true
        ssh.close()
    }
}

nonisolated enum MacAddError: Error, Equatable, Sendable {
    /// None of the user's keys opens it.
    case needsPassword
    /// Whom it was tried for: for the screen only.
    case wrongPassword(user: String)
    case noAnswer
    case notInstalled
    case tooOld
    /// The older Workdeck is the one here.
    case updateHere
    case invitationEnded
    case otherKey
    /// The user's SSH configuration takes no key that is not known.
    case unknownKey
    /// One with the ID of a Mac in the list, and none of its keys.
    case differentKey
    /// Neither Workdeck there nor `ssh` told a key by which it would be known again.
    case noHostKey
    case nobodyLoggedIn
    /// macOS keeps Workdeck from the network.
    case localNetwork
    case thisMac
    case alreadyHere
    /// The same, but it had not been reached: it is tried again where it was found now.
    case foundAgain
    case keysRefused
    /// It could not be added, and did not say that it took this Mac's key out again.
    case keyStays
    case failed

    /// `mac` is the Mac's name.
    func message(_ mac: String) -> String {
        switch self {
        // Not told: a name and password are asked for.
        case .needsPassword: ""
        case .wrongPassword(let user): MacsText.refused(mac, user: user).joined(separator: "\n")
        case .noAnswer: "\(mac) doesn't answer. Is it awake, and on this network or VPN?"
        case .notInstalled: "Workdeck isn't on \(mac). Install it there, then add the Mac again."
        case .tooOld: "Workdeck on \(mac) is too old for this. Update it there first."
        case .updateHere: "Workdeck on this Mac is too old for this. Update it first."
        case .invitationEnded: "This invitation has ended. Make a new one on \(mac)."
        case .otherKey: "This is not the Mac you added: its key is different. Nothing was sent."
        case .unknownKey:
            "Your SSH configuration takes no new keys. Connect to \(mac) once with ssh -o StrictHostKeyChecking=ask, or add its key to known_hosts, then try again."
        case .differentKey: "\(mac) is already here with a different key. If this is right, remove it here first, then add it again."
        case .noHostKey: "Workdeck on \(mac) could not read that Mac's own key. Connect to it once with ssh, then try again."
        // The command's own text says "this Mac", the one it runs on there.
        case .nobodyLoggedIn: MacsText.nobodyLoggedIn(at: mac)
        case .localNetwork: "macOS keeps Workdeck from this network. Allow it in System Settings → Privacy & Security → Local Network."
        case .thisMac: "This is this Mac."
        case .alreadyHere: "\(mac) is already here."
        case .foundAgain: "\(mac) is already here. It is tried again at this address, which is kept once it works."
        case .keysRefused: "\(mac) does not take keys for this user."
        case .keyStays: "\(mac) could not be added, and this Mac's key stays there. Take it out there, in Workdeck's Settings → Macs."
        case .failed: "\(mac) could not be added. Try again."
        }
    }

    init(_ refusal: LinkRefusal) {
        self = switch refusal {
        case .notInstalled: .notInstalled
        case .nobodyLoggedIn: .nobodyLoggedIn
        case .invitationEnded: .invitationEnded
        case .notRunning, .notPaired, .remoteLoginOff, .tooMany, .noSession, .failed: .failed
        }
    }
}

/// By its case alone, as the log has it: whom a password was tried for is for the screen.
nonisolated extension MacAddError: DescribedByType {
    var type: String {
        switch self {
        case .needsPassword: "needsPassword"
        case .wrongPassword: "wrongPassword"
        case .noAnswer: "noAnswer"
        case .notInstalled: "notInstalled"
        case .tooOld: "tooOld"
        case .updateHere: "updateHere"
        case .invitationEnded: "invitationEnded"
        case .otherKey: "otherKey"
        case .unknownKey: "unknownKey"
        case .differentKey: "differentKey"
        case .noHostKey: "noHostKey"
        case .nobodyLoggedIn: "nobodyLoggedIn"
        case .localNetwork: "localNetwork"
        case .thisMac: "thisMac"
        case .alreadyHere: "alreadyHere"
        case .foundAgain: "foundAgain"
        case .keysRefused: "keysRefused"
        case .keyStays: "keyStays"
        case .failed: "failed"
        }
    }
}

/// An `ssh` with `workdeck remote` at its other end, which says hello, may be asked to pair, answers and leaves.
struct PairingSSH {
    /// What an `ssh` signs in with, by which its end is read.
    nonisolated enum Means: DescribedByType {
        case keys, password(user: String), invitation

        var type: String {
            switch self {
            case .keys: "keys"
            case .password: "password"
            case .invitation: "invitation"
            }
        }
    }

    /// For each of the two things it says: Workdeck there may have to start first.
    static let limit: Duration = .seconds(60)

    let process: any SSHProcess
    let channel: any LineChannel
    let clock: any Clock<Duration>
    let means: Means

    /// What it says next, or why nothing comes.
    func next() async -> Result<LinkMessage, MacAddError> {
        let limit = Task {
            guard (try? await clock.sleep(for: Self.limit)) != nil else { return false }
            process.terminate()
            return true
        }
        let said = await withTaskCancellationHandler { await hear() } onCancel: { process.terminate() }
        limit.cancel()
        return await limit.value ? .failure(.noAnswer) : said
    }

    func close() {
        channel.close()
        process.terminate()
    }

    private func hear() async -> Result<LinkMessage, MacAddError> {
        for await line in channel.lines {
            switch LinkMessage(line: line) {
            case nil: return .failure(.failed)
            case .refused(let refusal): return .failure(MacAddError(refusal))
            // A newer Workdeck's.
            case .unknown: continue
            case let message?: return .success(message)
            }
        }
        return .failure(error(await process.ended()))
    }

    private func error(_ outcome: SSHOutcome) -> MacAddError {
        switch (SSHFailure.read(outcome), means) {
        case (.refusedKey, .keys), (.refusedWithoutKeys, .keys): .needsPassword
        case (.refusedKey, .password(let user)), (.refusedWithoutKeys, .password(let user)): .wrongPassword(user: user)
        case (.refusedKey, .invitation): .invitationEnded
        case (.refusedWithoutKeys, .invitation): .keysRefused
        case (.otherKey, _): .otherKey
        case (.unknownKey, _): .unknownKey
        case (.tooManyTries, .keys): .needsPassword
        case (.tooManyTries, .password(let user)): .wrongPassword(user: user)
        case (.noAnswer, _), (.tooManyTries, _): .noAnswer
        case (.noCommand, _): .notInstalled
        // The words of a `workdeck` from before other Macs.
        case (.other, _) where outcome.errors.contains("Unknown command \"remote\""): .tooOld
        // A device that is no Mac has one of its addresses now.
        case (.other, .invitation) where outcome.status == 255: .noAnswer
        case (.other, _): .failed
        }
    }
}

final class MacAdder: MacAdding {
    /// What a login runs there, whatever the user's shell is. An invitation's key has its own command.
    static let command = #"""
        exec /bin/sh -c 'for w in /Applications/Workdeck.app/Contents/Helpers/workdeck "$HOME/.local/bin/workdeck"; do [ -x "$w" ] && exec "$w" remote pair; done; printf "\nWORKDECK-LINK %s\n" "{\"type\":\"refused\",\"reason\":\"not-installed\"}"'
        """#

    private static let folderPrefix = "workdeck-login-"

    private let store: MacsStore
    private let facts: any MacFacts
    private let macs: MacsController
    private let ssh: any SSHRunning
    private let resolver: SSHResolver
    private let clock: any Clock<Duration>
    private let home: URL
    private let temporary: URL
    private let isNetworkRefused: () -> Bool

    /// `resolver` names the user's configuration, and `home` has their `known_hosts`, which is only read. `isNetworkRefused`:
    /// macOS keeps Workdeck from the local network, as `MacFinder` learns.
    init(store: MacsStore, facts: any MacFacts, macs: MacsController, ssh: any SSHRunning, resolver: SSHResolver,
         clock: any Clock<Duration> = ContinuousClock(), home: URL, temporary: URL = FileManager.default.temporaryDirectory,
         isNetworkRefused: @escaping () -> Bool) {
        self.store = store
        self.facts = facts
        self.macs = macs
        self.ssh = ssh
        self.resolver = resolver
        self.clock = clock
        self.home = home
        self.temporary = temporary
        self.isNetworkRefused = isNetworkRefused
    }

    /// The folders of logins that a crash or a quit cut short: an invitation's key may be in one. For the launch, when no login runs.
    static func removeLeftBehind(in temporary: URL = FileManager.default.temporaryDirectory) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? [] {
            guard name.hasPrefix(folderPrefix), UUID(uuidString: String(name.dropFirst(folderPrefix.count))) != nil else { continue }
            let url = temporary.appending(path: name)
            var info = stat()
            // Not a link, nor another user's.
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    func look(_ target: MacTarget) async -> Result<MacLogin, MacAddError> {
        await told(withFolder { folder in
            guard let way = await self.way(to: target), let options = options(way.route, folder: folder, withPassword: false) else { return .failure(.failed) }
            // The user's configuration goes by the name they gave, and has the keys.
            let arguments = (resolver.configuration.map { ["-F", $0.path] } ?? []) + ["-oBatchMode=yes"] + options
                + (way.user.map { ["-l", $0] } ?? []) + (way.port.map { ["-p", String($0)] } ?? []) + ["-T", "--", way.host, Self.command]
            let result = await login(arguments, environment: SSHEnvironment.variables(usersConfiguration: true), means: .keys)
            return await signedIn(result, by: way, folder: folder)
        })
    }

    /// `ssh` reads nothing of the user's configuration here, as a program named in it would get the variables that `ssh` asks for
    /// the password with. What it says of the way there is asked before, without them.
    func signIn(_ target: MacTarget, user: String, password: String) async -> Result<MacLogin, MacAddError> {
        guard SSHAddress.isUser(user) else { return .failure(.wrongPassword(user: user)) }
        return await told(withFolder { folder in
            guard let way = await self.way(to: target, as: user), let options = options(way.route, folder: folder, withPassword: true),
                  let pipe = try? SSHPassword.makePipe(in: folder) else { return .failure(.failed) }
            let route = way.route
            let arguments = ["-F", "none", "-oPubkeyAuthentication=no", "-oPreferredAuthentications=keyboard-interactive,password",
                             "-oNumberOfPasswordPrompts=1"] + options + (route.keyAlias.map { ["-oHostKeyAlias=\($0)"] } ?? [])
                + ["-l", route.user, "-p", String(route.port), "-T", "--", route.host, Self.command]
            let answering = SSHPassword.environment(user: route.user, host: route.keyAlias ?? route.host, pipe: pipe)
            let handing = Task { [clock] in await SSHPassword.handOver(password, through: pipe, clock: clock) }
            defer { handing.cancel() }
            let result = await login(arguments, environment: SSHEnvironment.variables(usersConfiguration: true).merging(answering) { $1 },
                                     means: .password(user: user))
            return await signedIn(result, by: way, folder: folder)
        })
    }

    /// Nothing of the user's is asked or read: the invitation has the key, and the Mac's.
    func redeem(_ invitation: MacInvitation) async -> Result<MacLogin, MacAddError> {
        await told(withFolder { folder in
            let (files, id) = (MacsFolder(url: folder), invitation.mac)
            guard (try? PrivateFile.write(Data(invitation.key.privateFile().utf8), to: files.keyURL)) != nil,
                  (try? PrivateFile.write(Data("\(id.text) \(invitation.hostKey.line)\n".utf8), to: files.knownHostsURL)) != nil
            else { return .failure(.failed) }
            var found = MacAddError.noAnswer
            for address in invitation.addresses where !Task.isCancelled {
                let route = SSHRoute(host: address.host, port: address.port, user: invitation.user, way: .direct)
                guard let configuration = SSHConfiguration.text(route, id: id, folder: files),
                      (try? PrivateFile.write(Data(configuration.utf8), to: files.configURL(id))) != nil else { return .failure(.failed) }
                let arguments = ["-F", files.configURL(id).path, "-oControlPath=none", "-oLogLevel=INFO", "-T", id.text, "pair"]
                switch await login(arguments, environment: SSHEnvironment.variables(usersConfiguration: false), means: .invitation) {
                case .success((let hello, let ssh)): return .success(login(hello, ssh, over: route, configHost: nil, seen: [invitation.hostKey]))
                case .failure(.noAnswer): continue
                // Another Mac has this address where this one is now.
                case .failure(.otherKey): found = .otherKey
                case .failure(let error): return .failure(error)
                }
            }
            return .failure(found)
        })
    }

    /// `ssh` names this Mac's user where the configuration has none.
    func configuredUser(of target: MacTarget) async -> String? {
        guard let user = await way(to: target)?.route.user, user != facts.userName, SSHAddress.isUser(user) else { return nil }
        return user
    }

    func add(_ login: MacLogin) async -> Result<AddedMac, MacAddError> {
        defer { login.close() }
        var mac = login.mac
        guard mac.id != store.id else { return told(.failure(.thisMac)) }
        if let kept = store.macs.first(where: { $0.id == mac.id }) {
            // Any Mac can say this ID, and these keys too: only those kept count, and the link that follows has to prove one.
            mac.hostKeys = mac.hostKeys.filter(kept.hostKeys.contains)
            guard !mac.hostKeys.isEmpty else { return told(.failure(.differentKey)) }
            guard case .offline(.removedThere, _)? = macs.macs.first(where: { $0.id == mac.id })?.status else {
                return told(.failure(macs.tryNow(at: mac) ? .foundAgain : .alreadyHere))
            }
        }
        guard !mac.hostKeys.isEmpty else { return told(.failure(.noHostKey)) }
        guard !Task.isCancelled else { return told(.failure(.failed)) }
        let request = MacPairRequest(id: store.id, name: MacName.clean(facts.computerName), key: store.publicKey)
        login.ssh.channel.send(LinkMessage.ask(id: UUID().uuidString, .pair(request)).line)
        switch await login.ssh.next() {
        case .success(.answer(_, .done)): break
        case .success: return told(.failure(.failed))
        case .failure(let error): return told(.failure(error))
        }
        // Without a link the Mac there takes the key out by itself.
        guard !login.isClosed, !Task.isCancelled else { return told(.failure(.failed)) }
        do {
            return told(try await macs.addOnceLinked(mac) ? .success(mac) : .failure(.keysRefused))
        } catch {
            return told(.failure(error as? MacAddError ?? .failed))
        }
    }

    // MARK: Parts

    /// The way to a target, and what of it was given with the target.
    private struct Way {
        var host: String
        var user: String?
        var port: Int?
        var route: SSHRoute
        /// By which its configuration is asked again at each connect; `nil` when the address alone is enough.
        var configHost: String?
    }

    /// As the user's configuration has it, but for what was given.
    private func way(to target: MacTarget, as user: String? = nil) async -> Way? {
        // Port 22 may just be one that was not given.
        func given(_ address: SSHAddress) -> Int? { address.port == 22 ? nil : address.port }
        let (host, typed, port): (String, String?, Int?) = switch target {
        case .found(_, let address): (address.host, nil, given(address))
        case .configHost(let host): (host, nil, nil)
        case .address(let user, let address): (address.host, user, given(address))
        }
        let user = user ?? typed
        guard var route = await resolver.route(host) else { return nil }
        // `ssh` takes a user with the host's name too.
        let destination = user.map { $0 == route.user ? host : "\($0)@\(host)" } ?? host
        route.user = user ?? route.user
        route.port = port ?? route.port
        // The port as well, but `ssh` takes no IPv6 address in that form.
        let named = port.map { host.contains(":") ? destination : "ssh://\(destination):\($0)" } ?? destination
        let isNamed = if case .configHost = target { true } else { route.way != .direct }
        return Way(host: host, user: user, port: port, route: route, configHost: isNamed ? named : nil)
    }

    /// For every login but an invitation's: nothing of the user's configuration that would do more than sign in, and what is new
    /// of the Macs' keys noted in the folder, while what is known must match, by the user's own files and rules. `nil` for a value
    /// that cannot be written.
    private func options(_ route: SSHRoute, folder: URL, withPassword: Bool) -> [String]? {
        let check = keyCheck(route)
        let files = ([folder.appending(path: "known_hosts").path] + check.files).compactMap { SSHConfiguration.quoted($0, hasTokens: true) }
        guard files.count == check.files.count + 1 else { return nil }
        var (isStrict, rest) = (check.isStrict, [String]())
        // That `ssh` reads no configuration to find these in.
        if withPassword, route.keyCheck != nil {
            let system = check.systemFiles.compactMap { SSHConfiguration.quoted($0, hasTokens: false) }
            guard system.count == check.systemFiles.count else { return nil }
            if let revoked = check.revoked {
                guard let file = SSHConfiguration.quoted(revoked, hasTokens: true) else { return nil }
                rest.append("-oRevokedHostKeys=\(file)")
            }
            rest.append("-oGlobalKnownHostsFile=\(system.isEmpty ? "none" : system.joined(separator: " "))")
            if let command = check.command {
                rest.append("-oKnownHostsCommand=\(SSHPassword.withoutAsking)\(command)")
                // What it is told by these is not the same here, so its silence does not make a key a new one.
                isStrict = isStrict || ["%n", "%k", "%C", "%j"].contains { command.contains($0) }
            }
        }
        let proxy: String?
        switch route.way {
        case .direct: proxy = nil
        case .jumps(let jumps):
            guard let command = SSHConfiguration.jumpCommand(jumps) else { return nil }
            proxy = command
        case .command(let command): proxy = command
        }
        // The command before the jump: an older `ssh` takes only the first of the two.
        return (proxy.map { ["-oProxyCommand=\(SSHPassword.withoutAsking)\($0)"] } ?? []) + [
            "-oProxyJump=none", "-oRemoteCommand=none", "-oRequestTTY=no", "-oControlPath=none", "-oForwardAgent=no",
            "-oClearAllForwardings=yes", "-oPermitLocalCommand=no", "-oStrictHostKeyChecking=\(isStrict ? "yes" : "accept-new")",
            // With it `ssh` would also take keys out of the user's file.
            "-oUserKnownHostsFile=\(files.joined(separator: " "))", "-oUpdateHostKeys=no",
            // A host made for a tunnel has these.
            "-oSessionType=default", "-oStdinNull=no", "-oForkAfterAuthentication=no",
            "-oConnectTimeout=5", "-oLogLevel=INFO",
        ] + rest
    }

    private func keyCheck(_ route: SSHRoute) -> SSHRoute.KeyCheck {
        route.keyCheck ?? SSHRoute.KeyCheck(files: [home.appending(path: ".ssh/known_hosts").path], systemFiles: [])
    }

    private func signedIn(_ result: Result<(MacHello, PairingSSH), MacAddError>, by way: Way, folder: URL) async -> Result<MacLogin, MacAddError> {
        switch result {
        case .failure(let error): return .failure(error)
        case .success((let hello, let ssh)):
            var seen = Self.newKeys(in: folder)
            if hello.hostKeys.isEmpty, seen.isEmpty { seen = await knownKeys(way.route) }
            return .success(login(hello, ssh, over: way.route, configHost: way.configHost, seen: seen))
        }
    }

    /// What the user's files have for the Mac, by the name `ssh` looked it up by.
    private func knownKeys(_ route: SSHRoute) async -> [SSHPublicKey] {
        let name = (route.keyAlias ?? (route.port == 22 ? route.host : "[\(route.host)]:\(route.port)")).lowercased()
        var found = ""
        for file in keyCheck(route).files {
            let keygen = SystemSSH(program: URL(filePath: "/usr/bin/ssh-keygen"))
            found += await keygen.run(["-F", name, "-f", file], limit: .seconds(2))?.output ?? ""
        }
        let revoked = Self.keys(in: found, marked: "@revoked")
        return Self.keys(in: found).filter { !revoked.contains($0) }
    }

    /// Those that `ssh` noted there: one that the user's files have is not among them.
    private static func newKeys(in folder: URL) -> [SSHPublicKey] {
        keys(in: (try? String(contentsOf: folder.appending(path: "known_hosts"), encoding: .utf8)) ?? "")
    }

    /// Of lines as in `known_hosts`, with this marker before the name, or with none.
    private static func keys(in lines: String, marked marker: String? = nil) -> [SSHPublicKey] {
        lines.split(separator: "\n").compactMap { line in
            var fields = line.split { $0 == " " || $0 == "\t" }
            if let marker, fields.first.map(String.init) != marker { return nil }
            fields = Array(fields.dropFirst(marker == nil ? 1 : 2))
            return SSHPublicKey(line: fields.joined(separator: " "))
        }
    }

    /// Runs `ssh` until Workdeck there has said hello. When it does not, `ssh` has ended.
    private func login(_ arguments: [String], environment: [String: String],
                       means: PairingSSH.Means) async -> Result<(MacHello, PairingSSH), MacAddError> {
        guard let process = try? ssh.start(arguments, environment: environment) else { return .failure(.failed) }
        let channel = DescriptorChannel(read: process.read, write: process.write, waitsForMarker: true)
        let ssh = PairingSSH(process: process, channel: channel, clock: clock, means: means)
        let said = await ssh.next()
        var error = MacAddError.failed
        switch said {
        case .success(.hello(let hello)) where !Task.isCancelled:
            let ours = MacHello.versions
            if hello.newest < ours.lowerBound {
                error = .tooOld
            } else if hello.oldest <= ours.upperBound {
                return .success((hello, ssh))
            } else {
                error = .updateHere
            }
        case .success: break
        case .failure(let reason): error = reason
        }
        ssh.close()
        _ = await process.ended()
        return .failure(error)
    }

    /// `seen` are keys this `ssh` checked, for a Mac that names none.
    private func login(_ hello: MacHello, _ ssh: PairingSSH, over route: SSHRoute, configHost: String?, seen: [SSHPublicKey]) -> MacLogin {
        // The address that worked is tried first from now on, also when the Mac there does not know of it.
        let worked = route.way == .direct ? SSHAddress("[\(route.host)]:\(route.port)") : nil
        let addresses = (worked.map { [$0] } ?? []) + hello.addresses.compactMap { SSHAddress($0) }.filter { $0 != worked }
        return MacLogin(hello: hello, through: route.through, mac: AddedMac(
            id: hello.id, name: hello.name, chip: hello.chip, user: route.user, version: hello.version, addresses: addresses,
            configHost: configHost, addedAddress: worked, hostKeys: hello.hostKeys.isEmpty ? seen : hello.hostKeys), ssh: ssh)
    }

    /// A folder of one login's own, gone when `body` returns: a connected `ssh` needs its files no more.
    private func withFolder(_ body: (URL) async -> Result<MacLogin, MacAddError>) async -> Result<MacLogin, MacAddError> {
        let folder = temporary.appending(path: "\(Self.folderPrefix)\(UUID().uuidString)")
        guard mkdir(folder.path, 0o700) == 0 else { return .failure(.failed) }
        defer { try? FileManager.default.removeItem(at: folder) }
        return await body(folder)
    }

    /// Notes how it went, and why nothing answers when macOS is the reason.
    private func told<Value>(_ result: Result<Value, MacAddError>) -> Result<Value, MacAddError> {
        guard case .failure(let error) = result else { return result }
        let told = error == .noAnswer && isNetworkRefused() ? .localNetwork : error
        WorkdeckLog.macs.notice("a Mac to add: \(String(describing: told), privacy: .public)")
        return .failure(told)
    }
}
