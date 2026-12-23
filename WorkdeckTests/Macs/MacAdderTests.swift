import Foundation
import Testing
@testable import Workdeck

/// Signing in to another Mac once and adding it (other Macs spec §5).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MacAdderTests {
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

    private let mini = MacTarget.found(name: "Mac mini", address: SSHAddress("mac-mini.local")!)
    private let key = SSHKeyPair().publicKey

    init() {
        store = MacsStore(folder: folder, facts: Facts())
        macs = MacsController(store: store, folder: folder, facts: Facts(), ssh: ssh, resolver: SSHResolver(ssh: ssh, configuration: nil),
                              network: Network())
        ssh.routes = ["mac-mini.local": "hostname mac-mini.local\nport 22\nuser sam\n"]
        ssh.password = "s3cret"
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
        #expect(await error(adder().signIn(mini, user: "sam", password: "secret")) == .wrongPassword)
        // The second one is not waited for.
        #expect(ssh.given == ["secret", nil])
        // No name of a user: nothing is sent.
        #expect(await error(adder().signIn(mini, user: "-oProxyCommand=id", password: "s3cret")) == .wrongPassword)
        #expect(ssh.logins.count == 1)
        #expect(files.isEmpty)
    }

    /// The password was right, and it was not enough.
    @Test func aSecondFactorIsNotAnswered() async {
        ssh.doors = ["mac-mini.local": .refusedKey]
        ssh.questions = ["(sam@mac-mini.local) Password:", "(sam@mac-mini.local) Verification code: "]
        #expect(await error(adder().signIn(mini, user: "sam", password: "s3cret")) == .wrongPassword)
        #expect(ssh.given == ["s3cret", nil])
    }

    @Test func thePasswordIsInNoArgumentVariableOrFile() async throws {
        ssh.doors = ["mac-mini.local": .mac(hello())]
        ssh.questions = ["sam@mac-mini.local's password: "]
        var looked = 0
        ssh.onLogin = { login in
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

    private func configured(_ text: String) throws -> SSHResolver {
        let file = home.appending(path: "config")
        try Data(text.utf8).write(to: file)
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
        var values = try await read(#require(ssh.logins.last).arguments)
        #expect(values["proxycommand"] == "/usr/bin/env -u SSH_ASKPASS -u SSH_ASKPASS_REQUIRE /usr/bin/ssh -oBatchMode=yes -J gate -l sam -W [%h]:%p gate2.example.com")
        #expect(values["proxyjump"] == nil)
        for (key, value) in ["hostname": "10.0.0.9", "port": "2222", "user": "sam", "hostkeyalias": "studio-key", "permitlocalcommand": "no",
                             "pubkeyauthentication": "false", "numberofpasswordprompts": "1"] {
            #expect(values[key] == value, "\(key)")
        }
        #expect(values["localcommand"] == nil, "Nothing of the user's configuration is read here")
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
            "forkafterauthentication": "no", "stricthostkeychecking": "accept-new", "updatehostkeys": "false", "connecttimeout": "5",
            "loglevel": "INFO", "proxycommand": "/usr/bin/env -u SSH_ASKPASS -u SSH_ASKPASS_REQUIRE /usr/bin/ssh -oBatchMode=yes -W [%h]:%p gate",
        ] {
            #expect(values[key] == value, "\(key)")
        }
        for key in ["remotecommand", "controlpath", "localforward", "proxyjump"] { #expect(values[key] == nil, "\(key)") }
        // What is new goes to the first; the user's is only read.
        let known = try #require(values["userknownhostsfile"]).split(separator: " ")
        #expect(known.count == 2)
        #expect(known.first?.hasPrefix(temporary.path) == true && known.first?.hasSuffix("/known_hosts") == true)
        #expect(known.last ?? "" == home.appending(path: ".ssh/known_hosts").path)
        login.close()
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

    // MARK: Invitations

    @Test func anInvitationNeedsNoPassword() async throws {
        ssh.doors = ["10.0.0.7": .otherKey, "10.0.0.2:2222": .mac(hello())]
        let invitation = invitation("mac-mini.local", "10.0.0.7", "10.0.0.2:2222")
        ssh.onLogin = { login in
            let configuration = (try? String(contentsOfFile: login.arguments[1], encoding: .utf8)) ?? ""
            let files = MacsFolder(url: URL(filePath: login.arguments[1]).deletingLastPathComponent())
            #expect(configuration.contains("IdentityFile \"\(files.keyURL.path)\"") && configuration.contains("StrictHostKeyChecking yes"))
            #expect(try! String(contentsOf: files.keyURL, encoding: .utf8) == invitation.key.privateFile())
            #expect(try! String(contentsOf: files.knownHostsURL, encoding: .utf8) == "\(MacID.mini.text) \(key.line)\n")
            #expect(try! FileManager.default.attributesOfItem(atPath: files.keyURL.path)[.posixPermissions] as? Int == 0o600)
            #expect(try! FileManager.default.attributesOfItem(atPath: files.url.path)[.posixPermissions] as? Int == 0o700)
        }
        let login = try await adder().redeem(invitation).get()
        #expect(ssh.logins.count == 3)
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
        #expect(ssh.given.isEmpty)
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
            (.mac(.made(versions: 2...3)), .failed),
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
        let clock = ManualClock()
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
        ssh.onAsk = { request in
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
                                addresses: ["mac-mini.local", "10.0.0.2"].map { SSHAddress($0)! }, hostKeys: [key]))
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
        ssh.doors = ["mac-mini.local": .mac(hello())]
        #expect(try await error(adder().add(adder().look(mini).get())) == .alreadyHere)
        #expect(ssh.logins.allSatisfy { $0.process.hasEnded })
        #expect(macs.macs.count == 1)
        macs.stop()
    }

    @Test func aMacThatRemovedThisOneIsAddedAnew() async throws {
        ssh.answers = ["mac-mini.local": .refusedKey]
        try macs.add(.made())
        #expect(await waitFor { macs.macs.first?.status == .offline(.removedThere, since: nil) })
        ssh.doors = ["mac-mini.local": .mac(hello())]
        ssh.onAsk = { [ssh] _ in
            ssh.answers = ["mac-mini.local": .mac(.made())]
            return .done
        }
        _ = try await adder().add(adder().look(mini).get()).get()
        #expect(await waitFor { if case .connected = macs.macs.first?.status { true } else { false } })
        #expect(macs.macs.count == 1)
        macs.stop()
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
        let clock = ManualClock()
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
            ssh.onLogin = { _ in made += files.isEmpty ? 0 : 1 }
            let results = [await adder.look(mini), await adder.signIn(mini, user: "sam", password: "s3cret"),
                           await adder.redeem(invitation("mac-mini.local"))]
            #expect(made == 3)
            // Also while a login is open.
            #expect(files.isEmpty, "\(files)")
            results.forEach { try? $0.get().close() }
        }
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: ".ssh").path))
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
            (MacAddError.wrongPassword, "Mac mini did not accept this name and password."),
            (.noAnswer, "Mac mini doesn't answer. Is it awake, and on this network or VPN?"),
            (.notInstalled, "Workdeck isn't on Mac mini. Install it there, then add the Mac again."),
            (.tooOld, "Workdeck on Mac mini is too old for this. Update it there first."),
            (.invitationEnded, "This invitation has ended. Make a new one on Mac mini."),
            (.otherKey, "This is not the Mac you added: its key is different. Nothing was sent."),
            (.nobodyLoggedIn, "Workdeck's chats need someone logged in at this Mac's screen (or automatic login)."),
            (.localNetwork, "macOS keeps Workdeck from this network. Allow it in System Settings → Privacy & Security → Local Network."),
            (.thisMac, "This is this Mac."),
            (.alreadyHere, "Mac mini is already here."),
            (.keysRefused, "Mac mini does not take keys for this user."),
            (.failed, "Mac mini could not be added. Try again."),
        ] {
            #expect(error.message("Mac mini") == text)
        }
    }
}
