import Foundation
import Testing
@testable import Workdeck

/// `make verify-macs` (docs/testing.md): the link between two Macs with the system's own `ssh` and `sshd` and the built
/// `workdeck`, where every other test has fakes. It does nothing unless `WORKDECK_VERIFY_MACS=1`
/// (`TEST_RUNNER_WORKDECK_VERIFY_MACS=1` from `make`).
///
/// The test app plays both Macs, each in a folder of its own. The `sshd` is a private one: this user's, on 127.0.0.1 and a free
/// high port, with its keys and `authorized_keys` in the same temporary folder. Remote Login, `~/.ssh`, the support folder and the
/// app's socket are never touched. Each check ends its `ssh` and `sshd` and removes the folder, whatever came of it.
@MainActor
@Suite(.serialized, .enabled(if: LiveMacsSwitch.isOn), .timeLimit(.minutes(2)))
struct LiveMacsTests {
    @Test func addedByKeyAndLinked() async throws {
        try await onTwoMacs { macs in
            let id = macs.there.id
            try macs.letInOwnKey(running: "remote pair")
            let login = try await macs.adder.look(.configHost(TwoMacs.host)).get()
            #expect(login.hello.id == id)
            #expect(login.hello.hostKeys.contains(macs.hostKey))
            _ = try await macs.adder.add(login).get()

            try await macs.areLinked()
            #expect(macs.newVisitors == ["MacBook Pro"])
            // It came by the line that Workdeck there wrote, and `sshd` ran that line's command.
            #expect(try macs.keys.entries().map(\.id) == [macs.here.id])
            #expect(macs.log.contains { $0.contains("forced-command (key-option)") && $0.contains("remote --mac \(macs.here.id.text) --key \(macs.here.publicKey.fingerprint)") })
            #expect(macs.commandsThere() == 1)

            // Removed here, the Mac there forgets the key.
            #expect(await macs.macs.remove(id))
            #expect(try macs.keys.entries().isEmpty)
            try await eventually("nothing runs there") { macs.sessions().isEmpty }
        }
    }

    @Test func anInvitationTwiceAndTooLate() async throws {
        try await onTwoMacs { macs in
            let invitation = try await macs.invitation()
            let login = try await macs.adder.redeem(invitation).get()
            _ = try await macs.adder.add(login).get()
            try await macs.areLinked()

            #expect(try macs.keys.invitations().isEmpty)
            #expect(await macs.adder.redeem(invitation).failure == .invitationEnded)

            // Made an hour ago. Its line is still there, and only `sshd` can tell.
            macs.clockThere = -3600
            let old = try await macs.invitation()
            #expect(try macs.keys.invitations().count == 1)
            #expect(await macs.adder.redeem(old).failure == .invitationEnded)
        }
    }

    @Test func aWrongHostKeySendsNothing() async throws {
        try await onTwoMacs { macs in
            let other = SSHKeyPair().publicKey
            try macs.letInOwnKey(running: "remote pair")
            try macs.keys.add(macs.here.id, name: "MacBook Pro", key: macs.here.publicKey)

            // An added Mac, an invitation, and a Mac that the user's `known_hosts` knows.
            try macs.macs.add(macs.mac(hostKeys: [other]))
            try await eventually("another Mac answers") { macs.offline == .otherMac }
            var invitation = try await macs.invitation()
            invitation.hostKey = other
            #expect(await macs.adder.redeem(invitation).failure == .otherKey)
            try macs.know(other)
            #expect(await macs.adder.look(.configHost(TwoMacs.host)).failure == .otherKey)

            // Not even the user's name, which `sshd` notes with a login that was begun.
            #expect(macs.log.contains { $0.contains("[preauth]") })
            #expect(!macs.log.contains { $0.contains("Accepted ") || $0.contains("Failed ") || $0.contains("user \(NSUserName())") })

            // The key was all that was wrong.
            try macs.macs.add(macs.mac(hostKeys: [macs.hostKey]))
            macs.macs.tryNow(macs.there.id)
            try await macs.areLinked()
        }
    }

    @Test func aNewKeyIsNotTakenAgainstTheUsersRules() async throws {
        try await onTwoMacs { macs in
            try macs.letInOwnKey(running: "remote pair")
            try macs.takeNoNewKeys()
            #expect(await macs.adder.look(.configHost(TwoMacs.host)).failure == .unknownKey)
            #expect(await macs.adder.signIn(.configHost(TwoMacs.host), user: NSUserName(), password: "s3cret").failure == .unknownKey)
            #expect(!macs.log.contains { $0.contains("user \(NSUserName())") })
            try macs.know(macs.hostKey)
            try await macs.adder.look(.configHost(TwoMacs.host)).get().close()
        }
    }

    /// Before any key was exchanged a server can hang up with words of its own, line breaks among them.
    @Test func aServersWordsAreNoRefusal() async throws {
        try await onTwoMacs { macs in
            let impostor = try Impostor(saying: "Bye\n\(NSUserName())@127.0.0.1: Permission denied (publickey).")
            defer { impostor.end() }
            var mac = macs.mac(hostKeys: [macs.hostKey])
            mac.addresses = [SSHAddress("127.0.0.1:\(impostor.port)")!]
            try macs.macs.add(mac)
            try await eventually("offline") { macs.offline != nil }
            #expect(macs.offline == .noAnswer)
            // `ssh` did print them, as a refusal's line would be.
            let outcome = await macs.ssh(["-F", macs.files.configURL(macs.there.id).path, "-oControlPath=none", macs.there.id.text, "link"])
            #expect(outcome?.errors.split(whereSeparator: \.isNewline).contains("\(NSUserName())@127.0.0.1: Permission denied (publickey).") == true)
        }
    }

    @Test func eachSeesTheOther() async throws {
        try await onTwoMacs { macs in
            let back = try TwoMacs(back: macs)
            do {
                try await back.start()
                async let one: Void = macs.link()
                async let other: Void = back.link()
                _ = try await (one, other)
                #expect(macs.commandsThere() == 1 && back.commandsThere() == 1)
                // One way ends without the other.
                #expect(await back.macs.remove(back.there.id))
                try await eventually("nothing runs here") { back.commandsThere() == 0 }
                try await macs.areLinked()
                #expect(macs.commandsThere() == 1)
            } catch {
                await Task { await back.end() }.value
                throw error
            }
            await Task { await back.end() }.value
        }
    }

    @Test func aHostEntryWithAKeyOfItsOwn() async throws {
        try await onTwoMacs { macs in
            // No command: this key opens a shell.
            try macs.letInOwnKey(running: nil)
            try macs.keys.add(macs.here.id, name: "MacBook Pro", key: macs.here.publicKey)
            var mac = macs.mac(hostKeys: [macs.hostKey])
            (mac.configHost, mac.addresses) = (TwoMacs.host, [])
            try macs.macs.add(mac)
            try await macs.areLinked()

            try macs.keys.remove(macs.here.id)
            await macs.visitors.refresh()
            try await eventually("removed there") { macs.offline == .removedThere }
            macs.macs.tryNow(macs.there.id)
            try await eventually("still removed there") { macs.offline == .removedThere }
            let shell = try #require(await macs.ssh(macs.ownKey + [TwoMacs.host, "echo open"]))
            #expect(shell.output == "open\n")
        }
    }

    @Test func aCutLinkComesBack() async throws {
        try await onTwoMacs { macs in
            try await macs.link()
            // Both of the connection's: one alone may hold it open.
            let cut = macs.sessions().filter { UserProcesses.file(of: $0) == "/usr/libexec/sshd-session" }
            try #require(!cut.isEmpty)
            cut.forEach { kill($0, SIGKILL) }
            try await eventually("offline") { macs.offline == .noAnswer }
            try await macs.areLinked()
            // Of the cut one nothing is left there.
            try await eventually("one connection there") { macs.commandsThere() == 1 }
        }
    }

    @Test func removedThereEndsItWithinASecond() async throws {
        try await onTwoMacs { macs in
            try await macs.link()
            #expect(macs.visitors.remove(macs.here.id))
            try await eventually("the link is over on both sides", within: .seconds(1)) { macs.offline != nil && macs.commandsThere() == 0 }
            try await eventually("removed there") { macs.offline == .removedThere }
            #expect(macs.visitors.visitors.isEmpty)
        }
    }

    /// Its connection stays open, and `sshd` looks at no key for what is asked over it.
    @Test func aConnectionOfAnOlderKeyMayNotLink() async throws {
        try await onTwoMacs { macs in
            try await macs.link()
            let overIt = ["-F", macs.files.configURL(macs.there.id).path, "-T", macs.there.id.text, "link"]
            try macs.keys.add(macs.here.id, name: "MacBook Pro", key: SSHKeyPair().publicKey)
            let logins = macs.log.count { $0.contains("Accepted ") }
            let outcome = try #require(await macs.ssh(overIt))
            #expect(outcome.status == 1)
            #expect(outcome.output.split(separator: "\n").last.flatMap { LinkMessage(line: Data($0.dropFirst(LinkLine.marker.count).utf8)) }
                == .refused(.notPaired))
            #expect(macs.log.count { $0.contains("Accepted ") } == logins)
        }
    }

    @Test func forwardingAndAShellAreRefused() async throws {
        try await onTwoMacs { macs in
            try await macs.link()
            try macs.letInOwnKey(running: nil)
            let invitation = try await macs.invitation()
            let ours = ["-F", macs.files.configURL(macs.there.id).path, "-oControlPath=none", "-oClearAllForwardings=no"]
            let invited = try macs.options(for: invitation.key)
            let forwarding = ["-oExitOnForwardFailure=yes", "-R", "127.0.0.1:0:127.0.0.1:\(macs.port)"]

            // First with the user's own key, whose line restricts nothing: the same words do work.
            #expect(await macs.ssh(macs.ownKey + [TwoMacs.host, "echo open"])?.output == "open\n")
            #expect(await macs.ssh(macs.ownKey + ["-W", "127.0.0.1:\(macs.port)", TwoMacs.host])?.output.hasPrefix("SSH-2.0-") == true)
            #expect(await macs.ssh(macs.ownKey + forwarding + [TwoMacs.host, "true"])?.status == 0)

            for (key, host) in [(ours, macs.there.id.text), (invited, "127.0.0.1")] {
                for asked in [[], ["echo open"], ["link; echo open"], ["link\necho open"]] {
                    let outcome = try #require(await macs.ssh(key + ["-T", host] + asked))
                    let lines = outcome.output.split(separator: "\n")
                    #expect(outcome.status == 1 && lines.count == 1 && lines.first?.hasPrefix(LinkLine.marker) == true)
                    #expect(lines.first.flatMap { LinkMessage(line: Data($0.dropFirst(LinkLine.marker.count).utf8)) } == .refused(.failed))
                }
                let through = try #require(await macs.ssh(key + ["-W", "127.0.0.1:\(macs.port)", host]))
                #expect(through.status == 255 && through.output.isEmpty)
                let back = try #require(await macs.ssh(key + forwarding + [host, "link"]))
                #expect(back.status == 255 && back.output.isEmpty)
            }
        }
    }

    @Test func aShellThatPrintsFirst() async throws {
        try await onTwoMacs { macs in
            // More than one line, one that looks like a message, and a last one left open.
            try #"""
            printf 'Welcome back\n{"type":"refused","reason":"failed"}\nLast login: today'
            printf 'a warning\n' >&2

            """#.write(to: macs.shellFolder.appending(path: ".zshenv"), atomically: true, encoding: .utf8)
            try macs.letInOwnKey(running: "remote pair")
            let login = try await macs.adder.look(.configHost(TwoMacs.host)).get()
            _ = try await macs.adder.add(login).get()
            try await macs.areLinked()

            let words = await macs.ssh(["-F", macs.files.configURL(macs.there.id).path, "-oControlPath=none", macs.there.id.text])
            #expect(words?.output.hasPrefix("Welcome back\n") == true)
        }
    }

    /// Ends the two Macs in every outcome, also when the check ran out of time.
    private func onTwoMacs(_ name: String = #function, _ check: (TwoMacs) async throws -> Void) async throws {
        let macs = try TwoMacs()
        do {
            try await macs.start()
            try await check(macs)
        } catch {
            for line in macs.log { print("LiveMacs:   | \(line)") }
            await Task { await macs.end() }.value
            throw error
        }
        await Task { await macs.end() }.value
        print("LiveMacs: \(name) ran")
    }
}

/// Set by `make verify-macs`; without it the suite is skipped.
nonisolated enum LiveMacsSwitch {
    static var isOn: Bool { ProcessInfo.processInfo.environment["WORKDECK_VERIFY_MACS"] == "1" }
}

@MainActor
private func eventually(_ what: Comment, within limit: Duration = .seconds(20), sourceLocation: SourceLocation = #_sourceLocation,
                        _ condition: () -> Bool) async throws {
    let end = ContinuousClock.now + limit
    while !condition() {
        try #require(ContinuousClock.now < end, what, sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(10))
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let error) = self { error } else { nil } }
}

// MARK: - The two Macs

/// `here` sees `there`. Each has a folder in the place of its user's home folder.
@MainActor
private final class TwoMacs {
    /// Its name in the configuration of the user here.
    static let host = "mini"

    let port: Int
    /// The one the private `sshd` answers with.
    let hostKey: SSHPublicKey
    /// What `sshd` there starts the login shell with.
    let shellFolder: URL
    var clockThere: TimeInterval = 0
    private(set) var newVisitors: [String] = []

    // Here.
    let files: MacsFolder
    let here: MacsStore
    let macs: MacsController
    let adder: MacAdder

    // There.
    let there: MacsStore
    let keys: AuthorizedKeys
    private(set) lazy var visitors = VisitorsController(
        store: there, facts: factsThere, keys: keys, hostKeys: LoopbackHostKeys(runner: OtherPort(port: port), folder: folder),
        now: { [unowned self] in Date() + clockThere })
    private lazy var server = AppLinkServer(
        socketURL: AppLink.socketURL(supportDirectory: homeThere.appending(path: "Library/Application Support/Workdeck")),
        handler: AppLinkHandler(lid: FakeLidControl(), tmux: { nil }, settings: FakeSettingsControl(), visitors: visitors, macs: FakeMacsControl()))

    private let folder: URL
    private let homeHere: URL
    private let homeThere: URL
    private let factsHere: FakeMacFacts
    private let factsThere: FakeMacFacts
    private let ownKeyPair = SSHKeyPair()
    private let started = WatchedSSH()
    private let sshd = Process()
    private var logFile: URL { folder.appending(path: "sshd.log") }
    private var configuration: URL { homeHere.appending(path: ".ssh/config") }

    /// With `other`, the way back between its two Macs.
    init(back other: TwoMacs? = nil) throws {
        // Short, as a socket's path has room for 103 bytes.
        folder = URL(filePath: "/tmp/workdeck-macs-" + String(format: "%08x", UInt32.random(in: .min ... .max)))
        (homeHere, homeThere) = (other?.homeThere ?? folder.appending(path: "here"), other?.homeHere ?? folder.appending(path: "there"))
        shellFolder = homeThere.appending(path: "shell")
        files = MacsFolder(url: homeHere.appending(path: "Macs"))
        // The path `sshd` hands to a shell in its command, with all that is special to either. A link: no program is copied.
        let command = homeThere.appending(path: #"Sam's "own" \ $HOME %h copy/workdeck"#)

        let builtApp = Bundle.main.bundleURL
        try #require(builtApp.path != CLIUpdate.applicationsCopy.path, "the installed Workdeck does not take WORKDECK_CLI_HOME")
        let user = FileManager.default.homeDirectoryForCurrentUser
        for path in [folder, homeHere, homeThere, files.url, command, shellFolder].map({ $0.resolvingSymlinksInPath().path + "/" }) {
            for kept in [user.appending(path: ".ssh"), WorkdeckPaths.standard().supportDirectory] {
                try #require(!path.hasPrefix(kept.resolvingSymlinksInPath().path + "/"), "a check may not use the user's own files")
            }
        }

        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            for url in [homeHere.appending(path: ".ssh"), homeHere.appending(path: "tmp"), homeThere.appending(path: ".ssh"), shellFolder,
                        command.deletingLastPathComponent()] {
                try manager.createDirectory(at: url, withIntermediateDirectories: true)
            }
            try manager.createSymbolicLink(at: command, withDestinationURL: builtApp.appending(path: "Contents/Helpers/workdeck"))
            // Free again for `sshd`.
            let (socket, port) = try listeningSocket()
            close(socket)
            self.port = port

            let hostKeyPair = SSHKeyPair()
            hostKey = hostKeyPair.publicKey
            try PrivateFile.write(Data(hostKeyPair.privateFile().utf8), to: folder.appending(path: "host_key"))
            // Beside it, as in `/etc/ssh`: only a key that is there counts as this Mac's.
            try "\(hostKey.line)\n".write(to: folder.appending(path: "ssh_host_ed25519_key.pub"), atomically: true, encoding: .utf8)
            // Nothing of the user's is read, and no password is taken. The rest is `sshd`'s own defaults.
            try """
            Port \(port)
            ListenAddress 127.0.0.1
            HostKey \(folder.path)/host_key
            PidFile none
            AuthorizedKeysFile \(homeThere.path)/.ssh/authorized_keys
            StrictModes no
            UsePAM no
            PermitUserRC no
            PasswordAuthentication no
            KbdInteractiveAuthentication no
            LogLevel VERBOSE
            SetEnv WORKDECK_CLI_HOME=\(homeThere.path) ZDOTDIR=\(shellFolder.path)

            """.write(to: folder.appending(path: "sshd.conf"), atomically: true, encoding: .utf8)
            // The user's own: a key that is in no agent, and no file of theirs.
            try PrivateFile.write(Data(ownKeyPair.privateFile().utf8), to: homeHere.appending(path: ".ssh/id_ed25519"))
            try """
            Host \(Self.host)
              HostName 127.0.0.1
              Port \(port)
              User \(NSUserName())
              IdentityFile \(homeHere.path)/.ssh/id_ed25519
              IdentitiesOnly yes
              IdentityAgent none
              UserKnownHostsFile "\(homeHere.path)/.ssh/known hosts"

            """.write(to: homeHere.appending(path: ".ssh/config"), atomically: true, encoding: .utf8)
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }

        factsHere = other?.factsThere ?? FakeMacFacts(computerName: "MacBook Pro", model: "Mac16,1", chip: "M4 Max", hardwareID: "HERE")
        // The one user that this `sshd` can let in, and the one place it answers at.
        factsThere = FakeMacFacts(userName: NSUserName(), hardwareID: "THERE", addresses: ["127.0.0.1:\(port)"])
        here = other?.there ?? MacsStore(folder: files, facts: factsHere)
        there = other?.here ?? MacsStore(folder: MacsFolder(url: homeThere.appending(path: "Macs")), facts: factsThere)
        keys = AuthorizedKeys(home: homeThere, command: command)
        let resolver = SSHResolver(ssh: started, configuration: homeHere.appending(path: ".ssh/config"))
        macs = MacsController(store: here, folder: files, facts: factsHere, ssh: started, resolver: resolver, network: SameNetwork())
        adder = MacAdder(store: here, facts: factsHere, macs: macs, ssh: started, resolver: resolver, home: homeHere,
                         temporary: homeHere.appending(path: "tmp"), isNetworkRefused: { false })
    }

    func start() async throws {
        visitors.onNewVisitor = { [unowned self] in newVisitors.append($0) }
        visitors.start()
        try server.start()
        macs.start()
        sshd.executableURL = URL(filePath: "/usr/sbin/sshd")
        sshd.arguments = ["-D", "-f", folder.appending(path: "sshd.conf").path, "-E", logFile.path]
        sshd.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        sshd.standardInput = FileHandle.nullDevice
        try sshd.run()
        try await eventually("the private sshd listens") { log.contains { $0.contains("Server listening on 127.0.0.1 port \(port)") } }
    }

    /// Nothing of a check is left: the `ssh` it started, then `sshd` with its sessions, then the folder.
    func end() async {
        macs.stop()
        await started.end()
        visitors.stop()
        server.stop()
        if sshd.processIdentifier > 0 {
            let running = [sshd.processIdentifier] + sessions()
            for signal in [SIGTERM, SIGKILL] {
                for process in running where kill(process, 0) == 0 { kill(process, signal) }
                let limit = ContinuousClock.now + .seconds(3)
                while running.contains(where: { kill($0, 0) == 0 }), .now < limit { try? await Task.sleep(for: .milliseconds(10)) }
            }
            #expect(!running.contains { kill($0, 0) == 0 }, "sshd or a session of it still runs")
        }
        try? FileManager.default.removeItem(at: folder)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    // MARK: What a check does

    /// The line the user wrote there for a key of theirs, before Workdeck; `nil` lets it do anything.
    func letInOwnKey(running arguments: String?) throws {
        let command = Bundle.main.bundleURL.appending(path: "Contents/Helpers/workdeck").path
        let options = arguments.map { "command=\"'\(command)' \($0)\" " } ?? ""
        let file = homeThere.appending(path: ".ssh/authorized_keys")
        let lines = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try "\(options)\(ownKeyPair.publicKey.line) own\n\(lines)".write(to: file, atomically: true, encoding: .utf8)
    }

    /// In the user's `known_hosts` here.
    func know(_ key: SSHPublicKey) throws {
        try "[127.0.0.1]:\(port) \(key.line)\n".write(to: homeHere.appending(path: ".ssh/known hosts"), atomically: true, encoding: .utf8)
    }

    /// The user here wants no key accepted that is not known.
    func takeNoNewKeys() throws {
        try "StrictHostKeyChecking yes\n\(String(contentsOf: configuration, encoding: .utf8))".write(to: configuration, atomically: true, encoding: .utf8)
    }

    /// The Mac there, as it is added.
    func mac(hostKeys: [SSHPublicKey]) -> AddedMac {
        AddedMac(id: there.id, name: "Mac mini", chip: "M5 Pro", user: NSUserName(), version: "1.5.0",
                 addresses: [SSHAddress("127.0.0.1:\(port)")!], hostKeys: hostKeys)
    }

    /// Added and linked without a login: its key is let in there.
    func link() async throws {
        try keys.add(here.id, name: "MacBook Pro", key: here.publicKey)
        try macs.add(mac(hostKeys: [hostKey]))
        try await areLinked()
    }

    func invitation() async throws -> MacInvitation {
        try MacInvitation.read(try await visitors.invite().get().text).get()
    }

    /// Both Macs say so.
    func areLinked(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await eventually("linked", sourceLocation: sourceLocation) {
            guard case .connected? = macs.macs.first?.status else { return false }
            return visitors.visitors.first?.connectedSince != nil
        }
    }

    /// Why the Mac there has no link; `nil` when it has one, or is being tried.
    var offline: MacOffline? {
        if case .offline(let reason, _)? = macs.macs.first?.status { reason } else { nil }
    }

    /// An `ssh` of the check's own.
    func ssh(_ arguments: [String]) async -> SSHOutcome? { await SystemSSH().run(arguments, limit: .seconds(20)) }

    /// For the user's own key.
    var ownKey: [String] {
        ["-F", configuration.path, "-oBatchMode=yes", "-oStrictHostKeyChecking=no", "-oUserKnownHostsFile=/dev/null", "-oLogLevel=ERROR"]
    }

    /// For another key, with nothing that would hold it back here.
    func options(for key: SSHKeyPair) throws -> [String] {
        let file = homeHere.appending(path: "invited")
        try PrivateFile.write(Data(key.privateFile().utf8), to: file)
        return ["-F", "none", "-oBatchMode=yes", "-oStrictHostKeyChecking=no", "-oUserKnownHostsFile=/dev/null", "-oLogLevel=ERROR",
                "-oIdentitiesOnly=yes", "-oIdentityAgent=none", "-i", file.path, "-l", NSUserName(), "-p", String(port)]
    }

    // MARK: What runs there

    var log: [String] {
        ((try? String(contentsOf: logFile, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map(String.init)
    }

    /// Everything under the private `sshd`, its sessions first.
    func sessions() -> [Int32] {
        let parents = UserProcesses.all().map { ($0, CodexProcess.parentPID($0)) }
        var found: [Int32] = [], level = [sshd.processIdentifier]
        while !level.isEmpty {
            level = parents.filter { $0.1.map(level.contains) ?? false }.map(\.0)
            found += level
        }
        return found
    }

    /// How many `workdeck` run there.
    func commandsThere() -> Int {
        let command = Bundle.main.bundleURL.appending(path: "Contents/Helpers/workdeck").resolvingSymlinksInPath().path
        return sessions().count { UserProcesses.file(of: $0) == command }
    }
}

/// Something on another port that speaks just enough of SSH to hang up with a reason.
private final class Impostor {
    let port: Int
    private let source: any DispatchSourceRead

    init(saying words: String) throws {
        let (listening, port) = try listeningSocket()
        self.port = port
        // SSH_MSG_DISCONNECT, a protocol error, the words, no language; then the packet around it, not encrypted.
        let text = Data(words.utf8)
        var payload = Data([1, 0, 0, 0, 2]) + Data([0, 0, UInt8(text.count >> 8), UInt8(text.count & 255)]) + text + Data(count: 4)
        let padding = 4 + (8 - (payload.count + 9) % 8) % 8
        payload = Data([UInt8(padding)]) + payload + Data(count: padding)
        let said = Data("SSH-2.0-Impostor\r\n".utf8) + Data([0, 0, UInt8(payload.count >> 8), UInt8(payload.count & 255)]) + payload
        source = DispatchSource.makeReadSource(fileDescriptor: listening, queue: .global())
        source.setEventHandler { @Sendable in
            let connection = accept(listening, nil, nil)
            guard connection >= 0 else { return }
            _ = said.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
            // Until `ssh` hangs up: closing with its words unread would take these back.
            var buffer = [UInt8](repeating: 0, count: 4096)
            while read(connection, &buffer, buffer.count) > 0 {}
            close(connection)
        }
        source.setCancelHandler { @Sendable in close(listening) }
        source.resume()
    }

    func end() { source.cancel() }
}

/// On 127.0.0.1 and a port that nobody used. Whoever takes it closes it.
private func listeningSocket() throws -> (Int32, port: Int) {
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
    (address.sin_family, address.sin_addr.s_addr) = (sa_family_t(AF_INET), inet_addr("127.0.0.1"))
    let isListening = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(socket, $0, length) == 0 && getsockname(socket, $0, &length) == 0 && listen(socket, 5) == 0
        }
    }
    let port = Int(UInt16(bigEndian: address.sin_port))
    try #require(isListening && port > 1024)
    return (socket, port)
}

/// The system's `ssh`, with every one it started kept to be ended.
private nonisolated final class WatchedSSH: SSHRunning {
    private let started = LockedValue<[any SSHProcess]>([])

    func start(_ arguments: [String], environment: [String: String]) throws -> any SSHProcess {
        let process = try SystemSSH().start(arguments, environment: environment)
        started.value += [process]
        return process
    }

    func run(_ arguments: [String], limit: Duration) async -> SSHOutcome? { await SystemSSH().run(arguments, limit: limit) }

    func end() async {
        for process in started.value {
            process.kill()
            _ = await process.ended()
        }
    }
}

/// `ssh-keyscan` asks the private `sshd`, not this Mac's own.
private nonisolated struct OtherPort: ProcessRunning {
    let port: Int

    func run(_ executable: URL, arguments: [String], timeout: TimeInterval) -> ProcessResult {
        SystemProcessRunner().run(executable, arguments: ["-p", String(port)] + arguments, timeout: timeout)
    }
}

private final class SameNetwork: NetworkChanges {
    var onChange: (() -> Void)?
    func start() {}
}
