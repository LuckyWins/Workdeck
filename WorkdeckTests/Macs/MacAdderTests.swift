import Foundation
import Testing
@testable import Workdeck

/// Signing in to another Mac once and adding it (other Macs spec §5).
@MainActor
@Suite(.hangGuard)
final class MacAdderTests {
    private struct Facts: MacFacts {
        var computerName = "MacBook Pro"
        var userName = "sam"
        var model = "Mac16,7"
        var chip = "M5 Pro"
        var hardwareID = "HARDWARE-ONE"
        var appVersion = "1.5.0"
        var addresses = ["macbook-pro.local"]
    }

    private final class Network: NetworkChanges {
        var onChange: (() -> Void)?
        func start() {}
    }

    private let ssh = FakeSSH()
    private let folder = MacsFolder.made()
    /// Where the files of a login go.
    private let temporary = makeTemporaryDirectory()
    private let home = makeTemporaryDirectory()
    private let store: MacsStore
    private let macs: MacsController
    /// The links'.
    private let clock = ManualClock()

    private let mini = MacTarget.found(name: "Mac mini", address: SSHAddress("mac-mini.local")!)
    private let key = SSHKeyPair().publicKey

    init() {
        store = MacsStore(folder: folder, facts: Facts())
        macs = MacsController(store: store, folder: folder, facts: Facts(), ssh: ssh, resolver: SSHResolver(ssh: ssh, configuration: nil),
                              network: Network(), clock: clock)
        ssh.routes = ["mac-mini.local": "hostname mac-mini.local\nport 22\nuser sam\n"]
        ssh.password = "s3cret"
    }

    deinit {
        for url in [folder.url, temporary, home] { try? FileManager.default.removeItem(at: url) }
    }

    private func adder(clock: any Clock<Duration> = ContinuousClock(), resolver: SSHResolver? = nil, isNetworkRefused: Bool = false) -> MacAdder {
        MacAdder(store: store, facts: Facts(), macs: macs, ssh: ssh, resolver: resolver ?? SSHResolver(ssh: ssh, configuration: nil), clock: clock,
                 home: home, temporary: temporary) { isNetworkRefused }
    }

    private func hello() -> MacHello { .made(hostKeys: [key]) }

    private func invitation(_ addresses: String...) -> MacInvitation {
        MacInvitation(mac: .mini, name: "Mac mini", user: "sam", addresses: addresses.map { SSHAddress($0)! }, hostKey: key, key: SSHKeyPair(),
                      until: Date() + 600)
    }

    private func waitFor(_ condition: () -> Bool) async -> Bool {
        var time = OwnTime(.seconds(10))
        while !condition() {
            guard time.isLeft() else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    private func error<Value>(_ result: Result<Value, MacAddError>) -> MacAddError? {
        if case .failure(let error) = result { error } else { nil }
    }

    private var files: [String] { (try? FileManager.default.subpathsOfDirectory(atPath: temporary.path)) ?? [] }

    /// Signed in, with the test at the other end of the `ssh`.
    private func login() -> (MacLogin, there: MemoryChannel) {
        let (here, there) = MemoryChannel.pair()
        let pairing = PairingSSH(process: FakeSSH.Process(read: -1, write: -1) {}, channel: here, clock: ContinuousClock(), means: .keys)
        return (MacLogin(hello: hello(), through: nil, mac: .made(), ssh: pairing), there)
    }

    // MARK: Signing in

    @Test func ownKeysOpenItWithoutAPassword() async throws {
        ssh.doors = ["mac-mini.local": .mac(hello())]
        let login = try await adder().look(mini).get()
        #expect(login.hello == hello())
        #expect(login.through == nil)
        let started = try #require(ssh.logins.first)
        #expect(started.arguments.contains("-oBatchMode=yes"))
        #expect(!started.arguments.contains("-F") && !started.arguments.contains("-l"))
        #expect(Array(started.arguments.suffix(4)) == ["-T", "--", "mac-mini.local", MacAdder.command])
        #expect(!started.environment.keys.contains { $0.hasPrefix("SSH_ASKPASS") })
        #expect(started.environment["PATH"]?.contains("/opt/homebrew/bin") == true)
        // Nothing was asked of the Mac there, and nothing is here.
        #expect(ssh.isRunning)
        #expect(macs.macs.isEmpty)
        login.close()
    }

    @Test func withoutThemAPasswordIsAsked() async throws {
        ssh.doors = ["mac-mini.local": .refusedKey]
        #expect(await error(adder().look(mini)) == .needsPassword)
        ssh.doors = ["mac-mini.local": .mac(hello())]
        ssh.questions = ["(sam@mac-mini.local) Password:"]
        let login = try await adder().signIn(mini, user: "sam", password: "s3cret").get()
        #expect(ssh.given == ["s3cret"])
        let arguments = try #require(ssh.logins.last).arguments
        for option in ["-oPubkeyAuthentication=no", "-oPreferredAuthentications=keyboard-interactive,password", "-oNumberOfPasswordPrompts=1"] {
            #expect(arguments.contains(option))
        }
        login.close()
    }

    @Test func aWrongPasswordIsSaid() async {
        ssh.doors = ["mac-mini.local": .mac(hello())]
        ssh.questions = ["(sam@mac-mini.local) Password:", "sam@mac-mini.local's password: "]
        #expect(await error(adder().signIn(mini, user: "sam", password: "secret")) == .wrongPassword(user: "sam"))
        // The second one is not waited for.
        #expect(ssh.given == ["secret", nil])
        // No name of a user: nothing is sent.
        #expect(await error(adder().signIn(mini, user: "-oProxyCommand=id", password: "s3cret")) == .wrongPassword(user: "-oProxyCommand=id"))
        #expect(ssh.logins.count == 1)
        #expect(files.isEmpty)
    }

    /// The user's configuration has one for that Mac; `ssh` names this Mac's where it has none.
    @Test func whomTheConfigurationHasThere() async {
        ssh.routes["office-mini"] = "hostname 10.0.0.9\nport 22\nuser kim\n"
        #expect(await adder().configuredUser(of: .configHost("office-mini")) == "kim")
        ssh.routes["office-mini"] = "hostname 10.0.0.9\nport 22\nuser \(Facts().userName)\n"
        #expect(await adder().configuredUser(of: .configHost("office-mini")) == nil)
        #expect(await adder().configuredUser(of: .configHost("nowhere")) == nil)
        #expect(ssh.logins.isEmpty)
    }

    /// The log has the error as it describes itself.
    @Test func theNameIsInNoDescription() {
        let error = MacAddError.wrongPassword(user: "kimberly")
        var shown = "\(error) \(String(reflecting: error)) "
        dump(error, to: &shown)
        #expect(!shown.contains("kimberly") && String(describing: error) == "wrongPassword")
        #expect(String(describing: MacAddError.noAnswer) == "noAnswer" && String(describing: MacAddError.keyStays) == "keyStays")
    }

    /// The password was right, and it was not enough.
    @Test func aSecondFactorIsNotAnswered() async {
        ssh.doors = ["mac-mini.local": .refusedKey]
        ssh.questions = ["(sam@mac-mini.local) Password:", "(sam@mac-mini.local) Verification code: "]
        #expect(await error(adder().signIn(mini, user: "sam", password: "s3cret")) == .wrongPassword(user: "sam"))
        #expect(ssh.given == ["s3cret", nil])
    }

    @Test func thePasswordIsInNoArgumentVariableOrFile() async throws {
        ssh.doors = ["mac-mini.local": .mac(hello())]
        ssh.questions = ["sam@mac-mini.local's password: "]
        var looked = 0
        ssh.onLogin = { [unowned self] login in
            let made = files.map { temporary.appending(path: $0).path }
            for path in made {
                var info = stat()
                #expect(lstat(path, &info) == 0)
                #expect(info.st_mode & 0o077 == 0, "\(path)")
                if info.st_mode & S_IFMT == S_IFREG {
                    #expect((try? String(contentsOfFile: path, encoding: .utf8))?.contains("s3cret") == false)
                }
                looked += 1
            }
            #expect(!(login.arguments + login.environment.map { "\($0)=\($1)" } + made).contains { $0.contains("s3cret") })
        }
        let login = try await adder().signIn(mini, user: "sam", password: "s3cret").get()
        #expect(looked == 2, "The folder and the pipe")
        #expect(ssh.given == ["s3cret"])
        #expect(files.isEmpty)
        login.close()
        ssh.password = "other"
        let refused = await adder().signIn(mini, user: "sam", password: "s3cret")
        #expect(!"\(refused)".contains("s3cret"))
    }

    // MARK: The way there

    /// What `ssh` itself makes of the arguments a login was given.
    private func read(_ arguments: [String]) async throws -> [String: String] {
        let outcome = try #require(await SystemSSH().run(["-G"] + arguments, limit: .seconds(50)))
        #expect(outcome.status == 0, "\(outcome.errors)")
        return Dictionary(outcome.output.split(separator: "\n").map { line in
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            return (parts[0], parts.count > 1 ? parts[1] : "")
        }, uniquingKeysWith: { "\($0)\n\($1)" })
    }

    /// A key the user knows must match. One that is new goes to a file of the login's own; the user's is only read.
    private func checksTheMacsKey(_ values: [String: String], known user: String? = nil) throws {
        #expect(values["stricthostkeychecking"] == "accept-new")
        let known = try #require(values["userknownhostsfile"]).split(separator: " ")
        #expect(known.count == 2)
        #expect(known.first?.hasPrefix(temporary.path) == true && known.first?.hasSuffix("/known_hosts") == true)
        #expect(known.last ?? "" == user ?? home.appending(path: ".ssh/known_hosts").path)
    }

    private func configured(_ text: String) throws -> SSHResolver {
        let file = home.appending(path: "config")
        try Data("\(text)\nHost *\n  UserKnownHostsFile \(home.path)/.ssh/known_hosts\n".utf8).write(to: file)
        return SSHResolver(ssh: SystemSSH(), configuration: file)
    }

    /// `ssh` would start a jump's with all its own variables, and that one would ask with them.
    @Test func noSSHOnTheWayGetsThePassword() async throws {
        let resolver = try configured("""
        Host studio
          HostName 10.0.0.9
          Port 2222
          User lee
          HostKeyAlias Studio-Key
          ProxyJump gate,sam@gate2.example.com
          LocalCommand id
          PermitLocalCommand yes
        Host lab
          HostName 10.0.0.8
          ProxyCommand nc -X 5 %h %p
        """)
        ssh.doors = ["10.0.0.9:2222": .mac(hello()), "10.0.0.8": .mac(hello())]
        ssh.questions = ["(sam@studio-key) Password:"]
        let studio = try await adder(resolver: resolver).signIn(.configHost("studio"), user: "sam", password: "s3cret").get()
        #expect(ssh.given == ["s3cret"])
        #expect(studio.through == "gate, gate2.example.com")
        let arguments = try #require(ssh.logins.last).arguments
        // First, as one after it could be of the user's configuration.
        #expect(arguments.prefix(2) == ["-F", "none"])
        var values = try await read(arguments)
        try checksTheMacsKey(values)
        #expect(values["proxycommand"] == "/usr/bin/env -u SSH_ASKPASS -u SSH_ASKPASS_REQUIRE /usr/bin/ssh -oBatchMode=yes -J gate -l sam -W [%h]:%p gate2.example.com")
        #expect(values["proxyjump"] == nil)
        for (key, value) in ["hostname": "10.0.0.9", "port": "2222", "user": "sam", "hostkeyalias": "studio-key", "permitlocalcommand": "no",
                             "pubkeyauthentication": "false", "numberofpasswordprompts": "1"] {
            #expect(values[key] == value, "\(key)")
        }
        #expect(values["localcommand"] == nil)
        // Asked again at each connect, it is for this user.
        #expect(studio.mac.configHost == "sam@studio")
        let again = await resolver.route("sam@studio")
        #expect(again?.user == "sam" && again?.host == "10.0.0.9" && again?.through == studio.through)
        #expect(studio.mac.user == "sam")
        #expect(studio.mac.addresses.map(\.text) == ["mac-mini.local", "10.0.0.2"], "Not there without the jump")
        studio.close()

        ssh.questions = ["sam@10.0.0.8's password: "]
        let lab = try await adder(resolver: resolver).signIn(.configHost("lab"), user: "sam", password: "s3cret").get()
        #expect(ssh.given == ["s3cret"])
        values = try await read(#require(ssh.logins.last).arguments)
        #expect(values["proxycommand"] == "/usr/bin/env -u SSH_ASKPASS -u SSH_ASKPASS_REQUIRE nc -X 5 %h %p")
        lab.close()
    }

    /// What a host's entry has for a tunnel or a terminal does not come along.
    @Test func theUsersConfigurationOnlyFindsTheMacAndItsKeys() async throws {
        let resolver = try configured("""
        Host studio
          HostName 10.0.0.9
          User lee
          IdentityFile /Users/sam/.ssh/studio
          ProxyJump gate
          RemoteCommand tmux attach
          RequestTTY yes
          ControlMaster auto
          ControlPath /tmp/%C
          ForwardAgent yes
          LocalForward 8080 localhost:80
          LocalCommand id
          PermitLocalCommand yes
          SessionType none
          StdinNull yes
          ForkAfterAuthentication yes
          StrictHostKeyChecking no
          UserKnownHostsFile /dev/null
          UpdateHostKeys yes
          LogLevel QUIET
        """)
        ssh.doors = ["studio": .mac(hello())]
        let login = try await adder(resolver: resolver).look(.configHost("studio")).get()
        #expect(login.through == "gate")
        #expect(login.mac.configHost == "studio")
        #expect(login.mac.user == "lee")
        let arguments = try #require(ssh.logins.last).arguments
        let values = try await read(arguments)
        for (key, value) in [
            "hostname": "10.0.0.9", "user": "lee", "identityfile": "/Users/sam/.ssh/studio", "batchmode": "yes", "requesttty": "false",
            "forwardagent": "no", "permitlocalcommand": "no", "clearallforwardings": "yes", "sessiontype": "default", "stdinnull": "no",
            "forkafterauthentication": "no", "updatehostkeys": "false", "connecttimeout": "5", "loglevel": "INFO",
            "proxycommand": "/usr/bin/env -u SSH_ASKPASS -u SSH_ASKPASS_REQUIRE /usr/bin/ssh -oBatchMode=yes -W [%h]:%p gate",
        ] {
            #expect(values[key] == value, "\(key)")
        }
        for key in ["remotecommand", "controlpath", "localforward", "proxyjump"] { #expect(values[key] == nil, "\(key)") }
        try checksTheMacsKey(values, known: "/dev/null")
        login.close()
    }

    /// A key that a plain `ssh` refuses is no better here, and the password would go there.
    @Test func whatTheUserSaysOfKeysCounts() async throws {
        let resolver = try configured("""
        Host studio
          HostName 10.0.0.9
          UserKnownHostsFile "\(home.path)/my keys 100%%/known" /dev/null
          GlobalKnownHostsFile "\(home.path)/the system's 100%/known"
          StrictHostKeyChecking yes
          KnownHostsCommand /usr/bin/printf "a b" %H
          RevokedHostKeys "\(home.path)/my keys 100%%/revoked"
        Host lab
          HostName 10.0.0.8
          KnownHostsCommand /usr/bin/printf %n
        """)
        ssh.doors = ["studio": .mac(hello()), "10.0.0.9": .mac(hello()), "10.0.0.8": .mac(hello())]
        for isPassword in [false, true] {
            let adder = adder(resolver: resolver), target = MacTarget.configHost("studio")
            let login = try await (isPassword ? adder.signIn(target, user: "sam", password: "s3cret") : adder.look(target)).get()
            let values = try await read(#require(ssh.logins.last).arguments)
            #expect(values["stricthostkeychecking"] == "true")
            #expect(values["userknownhostsfile"]?.hasPrefix(temporary.path) == true)
            #expect(values["userknownhostsfile"]?.hasSuffix("/known_hosts \(home.path)/my keys 100%/known /dev/null") == true)
            #expect(values["globalknownhostsfile"] == "\(home.path)/the system's 100%/known")
            #expect(values["revokedhostkeys"] == "\(home.path)/my keys 100%/revoked")
            // `ssh` runs it with its own variables.
            #expect(values["knownhostscommand"] == (isPassword ? "/usr/bin/env -u SSH_ASKPASS -u SSH_ASKPASS_REQUIRE " : "") + #"/usr/bin/printf "a b" %H"#)
            login.close()
        }
        // It would not be asked for the same Mac: a key that is new to the files alone may be one it refuses.
        try await adder(resolver: resolver).signIn(.configHost("lab"), user: "sam", password: "s3cret").get().close()
        #expect(try await read(#require(ssh.logins.last).arguments)["stricthostkeychecking"] == "true")
    }

    @Test func aNewKeyThatTheUserDoesNotTakeIsSaid() async {
        ssh.doors = ["mac-mini.local": .ends(255, errors: """
        No ED25519 host key is known for mac-mini.local and you have requested strict checking.\r\nHost key verification failed.\r\n
        """)]
        #expect(await error(adder().look(mini)) == .unknownKey)
        #expect(await error(adder().signIn(mini, user: "sam", password: "s3cret")) == .unknownKey)
    }

    /// With many keys in an agent, `sshd` hangs up before the last.
    @Test func afterTooManyKeysAPasswordIsAsked() async {
        ssh.doors = ["mac-mini.local": .ends(255, errors: "Received disconnect from 10.0.0.2 port 22:2: Too many authentication failures\r\n")]
        #expect(await error(adder().look(mini)) == .needsPassword)
        #expect(await error(adder().signIn(mini, user: "sam", password: "s3cret")) == .wrongPassword(user: "sam"))
    }

    @Test func aTypedUserAndPortAreUsed() async throws {
        ssh.routes = ["10.0.0.2": "hostname 10.0.0.2\nport 22\nuser sam\n"]
        ssh.doors = ["10.0.0.2:2222": .mac(hello())]
        let target = MacTarget.address(user: "lee", SSHAddress("10.0.0.2:2222")!)
        let login = try await adder().look(target).get()
        #expect(login.mac.user == "lee")
        #expect(login.mac.addresses.map(\.text) == ["10.0.0.2:2222", "mac-mini.local", "10.0.0.2"])
        #expect(login.mac.configHost == nil)
        login.close()
        // The name in the box is the one that counts.
        try await adder().signIn(target, user: "kim", password: "s3cret").get().close()
        #expect(ssh.logins.last?.environment["WORKDECK_LOGIN"] == "kim@10.0.0.2")
    }

    /// The link asks for the way again at each connect, and it has to end at the same port.
    @Test(arguments: ["sam", nil]) func aTypedPortBehindAJumpIsKept(user: String?) async throws {
        let resolver = try configured("""
        Host *.example.com
          Port 2200
          User lee
          ProxyJump gate
        """)
        ssh.doors = ["mini.example.com:2222": .mac(hello())]
        let target = MacTarget.address(user: user, SSHAddress("mini.example.com:2222")!)
        let login = try await adder(resolver: resolver).look(target).get()
        #expect(login.through == "gate")
        let host = try #require(login.mac.configHost)
        let again = await resolver.route(host)
        #expect(again?.host == "mini.example.com" && again?.port == 2222 && again?.user == user ?? "lee" && again?.way == .jumps(["gate"]))
        login.close()
    }

    // MARK: Invitations

    @Test func anInvitationNeedsNoPassword() async throws {
        // At some of its addresses is something else by now, and not always a Mac.
        ssh.doors = [
            "10.0.0.7": .otherKey, "10.0.0.2:2222": .mac(hello()),
            "10.0.0.8": .ends(255, errors: "Unable to negotiate with 10.0.0.8 port 22: no matching host key type found. Their offer: ssh-rsa\r\n"),
            "10.0.0.9": .ends(255, errors: "banner exchange: Connection to 10.0.0.9 port 22: invalid format\r\n"),
        ]
        let invitation = invitation("mac-mini.local", "10.0.0.7", "10.0.0.8", "10.0.0.9", "10.0.0.2:2222")
        ssh.onLogin = { [key] login in
            let configuration = (try? String(contentsOfFile: login.arguments[1], encoding: .utf8)) ?? ""
            let files = MacsFolder(url: URL(filePath: login.arguments[1]).deletingLastPathComponent())
            #expect(configuration.contains("IdentityFile \"\(files.keyURL.path)\"") && configuration.contains("StrictHostKeyChecking yes"))
            #expect(try! String(contentsOf: files.keyURL, encoding: .utf8) == invitation.key.privateFile())
            #expect(try! String(contentsOf: files.knownHostsURL, encoding: .utf8) == "\(MacID.mini.text) \(key.line)\n")
            #expect(try! FileManager.default.attributesOfItem(atPath: files.keyURL.path)[.posixPermissions] as? Int == 0o600)
            #expect(try! FileManager.default.attributesOfItem(atPath: files.url.path)[.posixPermissions] as? Int == 0o700)
        }
        let login = try await adder().redeem(invitation).get()
        #expect(ssh.logins.count == 5)
        #expect(login.mac.addedAddress?.text == "10.0.0.2:2222")
        #expect(ssh.logins.allSatisfy { $0.arguments.last == "pair" && $0.environment["SSH_AUTH_SOCK"] == nil })
        #expect(login.mac.addresses.map(\.text) == ["10.0.0.2:2222", "mac-mini.local", "10.0.0.2"])
        #expect(login.mac.user == "sam")
        #expect(files.isEmpty)
        login.close()
    }

    @Test(arguments: ["key", "hello", "answer"]) func anEndedInvitationIsSaid(where place: String) async throws {
        ssh.doors = ["mac-mini.local": place == "key" ? .refusedKey : place == "hello" ? .refusal(.invitationEnded) : .mac(hello()),
                     "10.0.0.2": .mac(hello())]
        ssh.refusesToPair = .invitationEnded
        let adder = adder()
        let result = await adder.redeem(invitation("mac-mini.local", "10.0.0.2"))
        if place == "answer" {
            #expect(try await error(adder.add(result.get())) == .invitationEnded)
        } else {
            #expect(error(result) == .invitationEnded)
        }
        // It was that Mac: its other addresses would say the same.
        #expect(ssh.logins.count == 1)
        #expect(!ssh.isRunning)
        #expect(macs.macs.isEmpty)
    }

    // MARK: What goes wrong

    @Test func aMacWithAnotherKnownKeyGetsNothing() async {
        ssh.doors = ["mac-mini.local": .otherKey]
        #expect(await error(adder().look(mini)) == .otherKey)
        #expect(await error(adder().signIn(mini, user: "sam", password: "s3cret")) == .otherKey)
        #expect(await error(adder().redeem(invitation("mac-mini.local", "10.0.0.2"))) == .otherKey)
    }

    /// `sshd` there is set so, or the Mac's disk is still locked.
    @Test func aMacThatTakesOnlyPasswordsIsNotAway() async {
        ssh.doors = ["mac-mini.local": .ends(255, errors: "sam@mac-mini.local: Permission denied (password,keyboard-interactive).\r\n")]
        #expect(await error(adder().look(mini)) == .needsPassword)
        #expect(await error(adder().signIn(mini, user: "sam", password: "secret")) == .wrongPassword(user: "sam"))
        #expect(await error(adder().redeem(invitation("mac-mini.local", "10.0.0.2"))) == .keysRefused)
        #expect(ssh.logins.count == 3)
    }

    @Test func whyNothingWorksIsSaid() async {
        for (door, reason) in [
            (FakeSSH.Answer.refusal(.notInstalled), MacAddError.notInstalled),
            (.refusal(.nobodyLoggedIn), .nobodyLoggedIn),
            (.refusal(.notRunning), .failed),
            (.ends(2, errors: "Unknown command \"remote\". See workdeck --help.\n"), .tooOld),
            (.ends(127, errors: "sh: /bin/sh: not found\n"), .notInstalled),
            (.ends(1, errors: "This account is currently not available.\n", output: "Welcome\n"), .failed),
            (.ends(0, output: "WORKDECK-LINK what\n"), .failed),
            (.mac(.made(versions: 0...0)), .tooOld),
            (.mac(.made(versions: 3...4)), .updateHere),
            (.ends(255, errors: "ssh: connect to host mac-mini.local port 22: No route to host\r\n"), .noAnswer),
        ] {
            ssh.doors = ["mac-mini.local": door]
            #expect(await error(adder().look(mini)) == reason)
            #expect(!ssh.isRunning)
        }
        #expect(await error(adder(isNetworkRefused: true).look(mini)) == .localNetwork)
        ssh.doors = ["mac-mini.local": .refusedKey]
        #expect(await error(adder(isNetworkRefused: true).look(mini)) == .needsPassword)
        // `ssh` cannot say where it is.
        #expect(await error(adder().look(.configHost("studio"))) == .failed)
        #expect(files.isEmpty)
    }

    @Test func aMacThatSaysNothingIsNotWaitedForForever() async {
        ssh.doors = ["mac-mini.local": .nothing]
        let signingIn = Task { await adder(clock: clock).signIn(mini, user: "sam", password: "s3cret") }
        #expect(await clock.holds([SSHPassword.interval, PairingSSH.limit]))
        clock.advance(by: PairingSSH.limit)
        #expect(await error(signingIn.value) == .noAnswer)
        #expect(!ssh.isRunning)
        #expect(files.isEmpty)
        #expect(await clock.holds([]))
    }

    // MARK: Adding

    @Test func itIsAddedOnceItsKeyWorked() async throws {
        ssh.doors = ["mac-mini.local": .mac(hello())]
        ssh.answers = ["mac-mini.local": .mac(hello())]
        var asked: [LinkRequest] = []
        ssh.onAsk = { [unowned macs, unowned ssh] request in
            asked.append(request)
            #expect(macs.macs.isEmpty && ssh.tried.isEmpty)
            return .done
        }
        let adder = adder()
        let login = try await adder.look(mini).get()
        #expect(asked.isEmpty)
        let mac = try await adder.add(login).get()
        #expect(asked == [.pair(MacPairRequest(id: store.id, name: "MacBook Pro", key: store.publicKey))])
        #expect(mac == AddedMac(id: .mini, name: "Mac mini", chip: "M5 Pro", user: "sam", version: "1.5.0",
                                addresses: ["mac-mini.local", "10.0.0.2"].map { SSHAddress($0)! },
                                addedAddress: SSHAddress("mac-mini.local"), hostKeys: [key]))
        #expect(ssh.tried.first == "mac-mini.local link")
        #expect(ssh.knownHosts == "\(MacID.mini.text) \(key.line)\n")
        #expect(macs.macs.map(\.id) == [.mini])
        #expect(store.macs.map(\.id) == [.mini])
        #expect(ssh.logins.allSatisfy { $0.process.hasEnded })
        macs.stop()
    }

    @Test func aKeyThatDoesNotWorkAddsNothing() async throws {
        ssh.doors = ["mac-mini.local": .mac(hello())]
        ssh.answers = ["mac-mini.local": .refusedKey]
        #expect(try await error(adder().add(adder().look(mini).get())) == .keysRefused)
        #expect(ssh.tried == ["mac-mini.local link"])
        // Workdeck there could not let it in.
        ssh.onAsk = { _ in .failed("No") }
        #expect(try await error(adder().add(adder().look(mini).get())) == .failed)
        #expect(ssh.tried.count == 1)
        #expect(macs.macs.isEmpty && store.macs.isEmpty)
        #expect(!ssh.isRunning)
    }

    @Test func thisMacAndOneAlreadyHereAreRefused() async throws {
        ssh.onAsk = { request in
            #expect(request == .forget)
            return .done
        }
        ssh.doors = ["mac-mini.local": .mac(.made("MacBook Pro", id: store.id))]
        #expect(try await error(adder().add(adder().look(mini).get())) == .thisMac)
        // Offline it is here all the same.
        try macs.add(.made())
        ssh.doors = ["mac-mini.local": .mac(.made(hostKeys: [AddedMac.madeKey]))]
        #expect(try await error(adder().add(adder().look(mini).get())) == .alreadyHere)
        #expect(ssh.logins.allSatisfy { $0.process.hasEnded })
        #expect(macs.macs.count == 1)
        macs.stop()
    }

    @Test func aMacThatRemovedThisOneIsAddedAnew() async throws {
        ssh.answers = ["mac-mini.local": .refusedKey]
        try macs.add(.made())
        #expect(await waitFor { macs.macs.first?.status == .offline(.removedThere, since: nil) })
        // Which other keys it says it has is no proof.
        ssh.doors = ["mac-mini.local": .mac(.made(hostKeys: [key, AddedMac.madeKey]))]
        ssh.onAsk = { [ssh] _ in
            ssh.answers = ["mac-mini.local": .mac(.made())]
            return .done
        }
        _ = try await adder().add(adder().look(mini).get()).get()
        #expect(await waitFor { if case .connected = macs.macs.first?.status { true } else { false } })
        #expect(macs.macs.count == 1)
        #expect(ssh.knownHosts == "\(MacID.mini.text) \(AddedMac.madeKey.line)\n")
        macs.stop()
    }

    /// An ID is anyone's to claim.
    @Test(arguments: [FakeSSH.Answer.refusedKey, .otherKey]) func anotherMacDoesNotTakeAMacsPlace(answer: FakeSSH.Answer) async throws {
        ssh.answers = ["mac-mini.local": answer]
        try macs.add(.made(addresses: ["mac-mini.local"]))
        #expect(await waitFor { if case .offline = macs.macs.first?.status { true } else { false } })
        ssh.onAsk = { _ in
            Issue.record("Nothing is asked of it")
            return .done
        }
        ssh.doors = ["mac-mini.local": .mac(.made("Studio", hostKeys: [key]))]
        let kept = store.macs
        #expect(try await error(adder().add(adder().look(mini).get())) == .differentKey)
        #expect(store.macs == kept)
        #expect(macs.macs.map(\.fullName) == ["Mac mini"])
        macs.stop()
    }

    @Test func aMacWithANewAddressIsFoundAgain() async throws {
        ssh.answers = ["10.0.0.7": .mac(.made(addresses: ["10.0.0.7"]))]
        try macs.add(.made(addresses: ["10.0.0.2"], addedAddress: "10.0.0.2"))
        #expect(await waitFor { macs.macs.first?.status == .offline(.noAnswer, since: nil) })
        ssh.routes["10.0.0.7"] = "hostname 10.0.0.7\nport 22\nuser sam\n"
        ssh.doors = ["10.0.0.7": .mac(.made(hostKeys: [AddedMac.madeKey]))]
        let adder = adder()
        #expect(try await error(adder.add(adder.look(.address(user: nil, SSHAddress("10.0.0.7")!)).get())) == .foundAgain)
        #expect(await waitFor { if case .connected = macs.macs.first?.status { true } else { false } })
        #expect(store.macs.first?.addresses.map(\.text) == ["10.0.0.7", "10.0.0.2"])
        #expect(store.macs.first?.addedAddress?.text == "10.0.0.2")
        macs.stop()
    }

    /// As with an `sshd` on another port, which Workdeck there does not ask: `ssh` notes no key that the user has already.
    @Test(arguments: [22, 2222]) func aMacThatNamesNoKeyIsKnownByTheUsersFiles(port: Int) async throws {
        let known = home.appending(path: ".ssh/known_hosts"), other = SSHKeyPair().publicKey
        try FileManager.default.createDirectory(at: known.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "mac-mini.local \((port == 22 ? key : other).line)\n[mac-mini.local]:2222 \((port == 22 ? other : key).line) sam\n"
            .write(to: known, atomically: true, encoding: .utf8)
        let address = SSHAddress("mac-mini.local:\(port)")!
        ssh.doors = [address.text: .mac(.made())]
        for isPassword in [false, true] {
            let adder = adder(), target = MacTarget.address(user: nil, address)
            let login = try await (isPassword ? adder.signIn(target, user: "sam", password: "s3cret") : adder.look(target)).get()
            #expect(login.mac.hostKeys == [key])
            login.close()
        }
    }

    @Test func aRevokedKeyIsNotTheMacs() async throws {
        let known = home.appending(path: ".ssh/known_hosts"), old = SSHKeyPair().publicKey
        try FileManager.default.createDirectory(at: known.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "mac-mini.local \(old.line)\nmac-mini.local \(key.line)\n@revoked  mac-mini.local\t\(old.line) old\n"
            .write(to: known, atomically: true, encoding: .utf8)
        ssh.doors = ["mac-mini.local": .mac(.made())]
        let login = try await adder().look(mini).get()
        #expect(login.mac.hostKeys == [key])
        login.close()
    }

    /// Without one the link would be refused each time, as if the Mac there took no keys.
    @Test func aMacThatNamesNoKeyIsKnownByTheOneSeen() async throws {
        ssh.answers = ["mac-mini.local": .mac(.made())]
        ssh.doors = ["mac-mini.local": .mac(.made())]
        #expect(try await adder().redeem(invitation("mac-mini.local")).get().mac.hostKeys == [key])
        var asked = 0
        ssh.onAsk = { _ in
            asked += 1
            return .done
        }
        #expect(try await error(adder().add(adder().look(mini).get())) == .noHostKey)
        #expect(asked == 0)
        // As `ssh` notes one that is new.
        ssh.onLogin = { [unowned self] _ in
            let folder = files.first { !$0.contains("/") }!
            try! Data("mac-mini.local \(key.line)\n".utf8).write(to: temporary.appending(path: "\(folder)/known_hosts"))
        }
        #expect(try await adder().add(adder().look(mini).get()).get().hostKeys == [key])
        macs.stop()
    }

    /// The Mac there takes a key as good once it has linked: from then on it has to be here too, or nobody could take it out.
    @Test func fromTheHelloOnItIsAdded() async throws {
        ssh.doors = ["mac-mini.local": .mac(hello())]
        ssh.answers = ["mac-mini.local": .mac(hello())]
        // Its `ssh` takes its time.
        ssh.staysOpen = true
        let adder = adder()
        let login = try await adder.look(mini).get()
        let adding = Task { await adder.add(login) }
        #expect(await clock.holds([MacConnection.patience]))
        // Workdeck may quit now.
        #expect(store.macs.map(\.id) == [.mini])
        adding.cancel()
        login.close()
        clock.advance(by: MacConnection.patience)
        #expect(try await adding.value.get().id == .mini)
        #expect(macs.macs.map(\.id) == [.mini])
        macs.stop()
    }

    /// The Mac there takes the key out by itself.
    @Test func cancelledBeforeTheHelloNothingIsAdded() async throws {
        ssh.doors = ["mac-mini.local": .mac(hello())]
        ssh.answers = ["mac-mini.local": .nothing, "10.0.0.2": .mac(hello())]
        let adder = adder()
        let login = try await adder.look(mini).get()
        let adding = Task { await adder.add(login) }
        #expect(await waitFor { !ssh.tried.isEmpty })
        adding.cancel()
        #expect(await error(adding.value) != nil)
        #expect(ssh.tried == ["mac-mini.local link"])
        #expect(macs.macs.isEmpty && store.macs.isEmpty)
        #expect(!ssh.isRunning)
    }

    @Test func cancelledBeforeItBeginsNothingIsAsked() async throws {
        let (adder, (login, there)) = (adder(), login())
        let adding = Task { await adder.add(login) }
        adding.cancel()
        #expect(await error(adding.value) == .failed)
        there.close()
        for await _ in there.lines { Issue.record("A key was sent") }
        #expect(ssh.tried.isEmpty)
    }

    @Test func cancelledWhileTheOtherMacDecidesNothingIsAdded() async throws {
        ssh.doors = ["mac-mini.local": .mac(hello())]
        ssh.answers = ["mac-mini.local": .mac(hello())]
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        var isAsked = false
        ssh.onAsk = { _ in
            isAsked = true
            for await _ in held {}
            return .done
        }
        let adder = adder()
        let login = try await adder.look(mini).get()
        let adding = Task { await adder.add(login) }
        #expect(await waitFor { isAsked })
        adding.cancel()
        // Also when Workdeck quits, which runs nothing after this.
        #expect(!ssh.isRunning)
        #expect(await error(adding.value) != nil)
        #expect(ssh.tried.isEmpty && macs.macs.isEmpty && store.macs.isEmpty)
    }

    @Test func aLoginClosedAsTheAnswerComesIsNotGoneOnWith() async throws {
        ssh.answers = ["mac-mini.local": .mac(hello())]
        let (adder, (login, there)) = (adder(), login())
        let adding = Task { await adder.add(login) }
        for await _ in there.lines { break }
        there.send(LinkMessage.answer(id: "1", .done).line)
        login.close()
        #expect(await error(adding.value) == .failed)
        #expect(ssh.tried.isEmpty && macs.macs.isEmpty)
    }

    @Test(arguments: [true, false]) func aMacThatCannotBeSavedIsToForgetThisOne(answers: Bool) async throws {
        // A folder in its place: the list cannot be written.
        try FileManager.default.createDirectory(at: folder.listURL, withIntermediateDirectories: true)
        ssh.doors = ["mac-mini.local": .mac(hello())]
        ssh.answers = ["mac-mini.local": .mac(hello())]
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        var asked: [LinkRequest] = []
        ssh.onAsk = { request in
            asked.append(request)
            if request == .forget, !answers { for await _ in held {} }
            return .done
        }
        let adder = adder()
        let login = try await adder.look(mini).get()
        let adding = Task { await adder.add(login) }
        if !answers {
            #expect(await waitFor { clock.left.contains(MacsController.forgetLimit) })
            // Closing the card does not cut it short.
            adding.cancel()
            try await Task.sleep(for: .milliseconds(30))
            #expect(clock.left.contains(MacsController.forgetLimit))
            clock.advance(by: MacsController.forgetLimit)
        }
        #expect(await error(adding.value) == (answers ? .failed : .keyStays))
        #expect(asked == [.pair(MacPairRequest(id: store.id, name: "MacBook Pro", key: store.publicKey)), .forget])
        #expect(ssh.tried == ["mac-mini.local link"], "Over the link that is there")
        #expect(macs.macs.isEmpty && store.macs.isEmpty)
        #expect(!ssh.isRunning)
        #expect(await clock.holds([]))
    }

    // MARK: The end

    @Test func closingEndsTheLogin() async throws {
        ssh.doors = ["mac-mini.local": .mac(hello())]
        ssh.onAsk = { _ in
            Issue.record("Nothing is asked of the Mac there")
            return .done
        }
        let adder = adder()
        let login = try await adder.look(mini).get()
        login.close()
        #expect(!ssh.isRunning)
        // It is good for nothing then.
        #expect(await error(adder.add(login)) == .failed)
        #expect(macs.macs.isEmpty && ssh.tried.isEmpty)
    }

    @Test func aCancelledSignInEndsAtOnce() async {
        ssh.doors = ["mac-mini.local": .nothing]
        let signingIn = Task { await adder(clock: clock).signIn(mini, user: "sam", password: "s3cret") }
        #expect(await clock.holds([SSHPassword.interval, PairingSSH.limit]))
        signingIn.cancel()
        // Also when Workdeck quits, which runs nothing after this.
        #expect(!ssh.isRunning)
        _ = await signingIn.value
        #expect(files.isEmpty)
        #expect(await clock.holds([]), "Nothing waits for the script any more")
        #expect(ssh.logins.count == 1)
    }

    @Test func noFileIsLeftBehind() async throws {
        let adder = adder()
        for door in [FakeSSH.Answer.mac(hello()), .refusedKey, .otherKey, .refusal(.failed)] {
            ssh.doors = ["mac-mini.local": door]
            var made = 0
            ssh.onLogin = { [unowned self] _ in made += files.isEmpty ? 0 : 1 }
            let results = [await adder.look(mini), await adder.signIn(mini, user: "sam", password: "s3cret"),
                           await adder.redeem(invitation("mac-mini.local"))]
            #expect(made == 3)
            // Also while a login is open.
            #expect(files.isEmpty, "\(files)")
            results.forEach { try? $0.get().close() }
        }
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: ".ssh").path))
    }

    /// An invitation's key may be in one.
    @Test func whatACrashLeftGoesAtTheNextLaunch() throws {
        let manager = FileManager.default
        func name() -> String { "workdeck-login-\(UUID().uuidString)" }
        func folder(_ name: String) throws { try manager.createDirectory(at: temporary.appending(path: name), withIntermediateDirectories: false) }
        let (left, file, link) = (name(), name(), name())
        for name in [left, "workdeck-login-notes", "other"] { try folder(name) }
        try Data("key".utf8).write(to: temporary.appending(path: left).appending(path: "id_ed25519"))
        try Data().write(to: temporary.appending(path: file))
        try Data().write(to: home.appending(path: "kept"))
        try manager.createSymbolicLink(at: temporary.appending(path: link), withDestinationURL: home)
        MacAdder.removeLeftBehind(in: temporary)
        #expect(try Set(manager.contentsOfDirectory(atPath: temporary.path)) == ["workdeck-login-notes", "other", file, link])
        #expect(manager.fileExists(atPath: home.appending(path: "kept").path))
    }

    // MARK: Texts

    /// The login's command, under each shell a Mac may have, where there is no Workdeck.
    @Test(arguments: ["/bin/zsh", "/bin/bash", "/bin/tcsh"]) func aMacWithoutWorkdeckSaysSo(shell: String) async throws {
        let command = MacAdder.command.replacing("/Applications/", with: "\(home.path)/")
        let process = try SystemSSH(program: URL(filePath: shell)).start(["-c", command], environment: ["HOME": home.path])
        let channel = DescriptorChannel(read: process.read, write: process.write, waitsForMarker: true)
        var lines: [Data] = []
        for await line in channel.lines { lines.append(line) }
        #expect(lines.map { LinkMessage(line: $0) } == [.refused(.notInstalled)])
        #expect(await process.ended().status == 0)
    }

    @Test func messagesReadAsWritten() {
        for (error, text) in [
            (MacAddError.wrongPassword(user: "sam"), """
                Mac mini did not let “sam” in.
                Check the name: `whoami` in Terminal there prints it.
                System Settings → General → Sharing → Remote Login → ⓘ: this user is allowed.
                """),
            (.noAnswer, "Mac mini doesn't answer. Is it awake, and on this network or VPN?"),
            (.notInstalled, "Workdeck isn't on Mac mini. Install it there, then add the Mac again."),
            (.tooOld, "Workdeck on Mac mini is too old for this. Update it there first."),
            (.updateHere, "Workdeck on this Mac is too old for this. Update it first."),
            (.invitationEnded, "This invitation has ended. Make a new one on Mac mini."),
            (.otherKey, "This is not the Mac you added: its key is different. Nothing was sent."),
            (.nobodyLoggedIn, "Workdeck's chats need someone logged in at Mac mini's screen (or automatic login)."),
            (.localNetwork, "macOS keeps Workdeck from this network. Allow it in System Settings → Privacy & Security → Local Network."),
            (.thisMac, "This is this Mac."),
            (.alreadyHere, "Mac mini is already here."),
            (.foundAgain, "Mac mini is already here. It is tried again at this address, which is kept once it works."),
            (.noHostKey, "Workdeck on Mac mini could not read that Mac's own key. Connect to it once with ssh, then try again."),
            (.keysRefused, "Mac mini does not take keys for this user."),
            (.failed, "Mac mini could not be added. Try again."),
        ] {
            #expect(error.message("Mac mini") == text)
        }
    }
}
