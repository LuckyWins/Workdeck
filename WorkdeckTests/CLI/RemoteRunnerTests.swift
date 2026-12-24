import Foundation
import Testing
@testable import Workdeck

/// `workdeck remote` on the Mac that is looked at: what `sshd` runs there, between its connection and the app's socket.
@MainActor @Suite(.hangGuard)
struct RemoteRunnerTests {
    private static let id = MacID("5f0c2a9e-7b1d-4e36-8a4f-c1d2e3f40516")!
    private static let invitation = "0123456789abcdef"
    /// The arguments of its line.
    private static let mac = ["--mac", id.text, "--key", request.key.fingerprint]
    private static let bundle = URL(filePath: "/Applications/Workdeck.app")
    private static let request = MacPairRequest(id: id, name: "MacBook Pro", key: SSHKeyPair(seed: Data(32..<64))!.publicKey)

    /// Workdeck there, in a folder of its own, and what the command would open.
    @MainActor
    private final class App {
        let folder = URL(filePath: "/tmp/wd-\(UUID().uuidString.prefix(8))")
        let visitors = FakeVisitors()
        /// Counts the connections.
        let peers = FakePeerVerifier(trusted: true)
        let opened = LockedValue<[URL]>([])
        private(set) lazy var server = AppLinkServer(
            socketURL: AppLink.socketURL(supportDirectory: folder), verifier: peers,
            handler: AppLinkHandler(lid: FakeLidControl(), tmux: { nil }, settings: FakeSettingsControl(), visitors: visitors))

        deinit { try? FileManager.default.removeItem(at: folder) }

        /// The link's end in the app, once it is there.
        func channel() async throws -> any LineChannel {
            var time = OwnTime(.seconds(10))
            while visitors.channels.isEmpty, time.isLeft() { try? await Task.sleep(for: .milliseconds(5)) }
            return try #require(visitors.channels.last)
        }
    }

    /// The other Mac at its end of the connection, while the command runs on a thread of its own.
    private nonisolated final class OtherMac: @unchecked Sendable {
        /// The command's exit code.
        let code: Task<Int32, Never>
        private var toThere: Int32
        private var fromThere: Int32
        private var unread = Data()

        init(_ command: @escaping @Sendable (_ input: Int32, _ output: Int32) -> Int32) throws {
            var sent: [Int32] = [0, 0], received: [Int32] = [0, 0]
            try #require(pipe(&sent) == 0 && pipe(&received) == 0)
            (toThere, fromThere) = (sent[1], received[0])
            // A process another test starts meanwhile would hold the connection open.
            for descriptor in sent + received { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
            _ = fcntl(toThere, F_SETNOSIGPIPE, 1)
            let (input, output) = (sent[0], received[1])
            code = Task {
                await withCheckedContinuation { ended in
                    Thread {
                        let code = command(input, output)
                        close(input)
                        close(output)
                        ended.resume(returning: code)
                    }.start()
                }
            }
        }

        deinit {
            stopSending()
            stopReading()
        }

        func send(_ text: String) {
            Data(text.utf8).withUnsafeBytes { _ = write(toThere, $0.baseAddress!, $0.count) }
        }

        func send(_ message: LinkMessage) { send(String(decoding: message.line, as: UTF8.self) + "\n") }

        func stopSending() {
            if toThere >= 0 { close(toThere) }
            toThere = -1
        }

        func stopReading() {
            if fromThere >= 0 { close(fromThere) }
            fromThere = -1
        }

        /// As the app here has it: takes the connection over.
        func channel() -> DescriptorChannel {
            defer { (toThere, fromThere) = (-1, -1) }
            return DescriptorChannel(read: fromThere, write: toThere, waitsForMarker: true)
        }

        /// The next line; `nil` once the command is over.
        func line() async -> String? {
            let newline = UInt8(ascii: "\n")
            if !unread.contains(newline) {
                // The rest of the line in one go: a long one comes in many pieces, and each wait is a turn of the main actor.
                let descriptor = fromThere
                unread += await withCheckedContinuation { came in
                    Thread {
                        var bytes = Data()
                        var chunk = [UInt8](repeating: 0, count: 4096)
                        while !bytes.contains(newline) {
                            let count = read(descriptor, &chunk, chunk.count)
                            guard count > 0 else { break }
                            bytes += chunk[..<count]
                        }
                        came.resume(returning: bytes)
                    }.start()
                }
            }
            guard let end = unread.firstIndex(of: newline) else {
                defer { unread = Data() }
                return unread.isEmpty ? nil : "cut off: " + String(decoding: unread, as: UTF8.self)
            }
            defer { unread = Data(unread[(end + 1)...]) }
            return String(decoding: unread[..<end], as: UTF8.self)
        }

        func message() async -> LinkMessage? {
            await line().flatMap { LinkMessage(line: Data($0.utf8)) }
        }

        /// The first message, on a line of its own behind the marker.
        func first() async -> LinkMessage? {
            guard await line() == "", let line = await line(), line.hasPrefix("WORKDECK-LINK ") else { return nil }
            return LinkMessage(line: Data(line.dropFirst(14).utf8))
        }
    }

    private func run(_ arguments: [String], wish: String?, on app: App, atTheScreen: Bool = true, starts: Bool = true, runs: Bool = false,
                     pairingLimit: Duration = .seconds(600)) throws -> OtherMac {
        var environment = CLIEnvironment.test()
        environment.paths = WorkdeckPaths(supportDirectory: app.folder)
        environment.variables["SSH_ORIGINAL_COMMAND"] = wish
        environment.appBundle = Self.bundle
        environment.consoleUserIsMe = { atTheScreen }
        environment.appIsRunning = { _ in runs }
        environment.openApp = { _ in
            Issue.record("opened with its window")
            return false
        }
        environment.openAppInBackground = { [opened = app.opened] in
            opened.value.append($0)
            if starts { Task { @MainActor in try? app.server.start() } }
            return starts
        }
        let quiet = environment
        return try OtherMac { input, output in
            // Made on the main actor, as the command does, and run off it: the app here needs it.
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    RemoteRunner(arguments, environment: quiet, verifier: FakePeerVerifier(trusted: true), input: input, output: output,
                                 pairingLimit: pairingLimit)
                }
            }.run()
        }
    }

    private func link(_ wish: String = "link", on app: App) throws -> OtherMac {
        try run(Self.mac, wish: wish, on: app)
    }

    /// The next `count` lines, or all until the channel ends.
    private func lines(_ channel: any LineChannel, _ count: Int = .max) async -> [Data] {
        var lines: [Data] = []
        for await line in channel.lines {
            lines.append(line)
            if lines.count == count { break }
        }
        return lines
    }

    // MARK: What may be asked

    @Test func onlyTheListedWishesRun() async throws {
        let mac = Self.mac, key = Self.request.key.fingerprint, invitation = ["--invitation", Self.invitation]
        #expect(RemoteCommand.read(arguments: mac, wish: "link") == .link(Self.id, key: key, startsApp: false))
        #expect(RemoteCommand.read(arguments: mac, wish: "link start") == .link(Self.id, key: key, startsApp: true))
        #expect(RemoteCommand.read(arguments: invitation, wish: "pair") == .pair(invitation: Self.invitation))
        // An ordinary login's, which may do anything anyway.
        #expect(RemoteCommand.read(arguments: ["pair"], wish: nil) == .pair(invitation: nil))

        let others = ["link; id", "link  start", "link start ", " link", "link\n", "LINK", "link start pair", "bash", "", "attach", "attach x y", "remote pair", nil]
        for wish in others + ["pair"] { #expect(RemoteCommand.read(arguments: mac, wish: wish) == nil) }
        for wish in others + ["link", "link start", "attach x"] { #expect(RemoteCommand.read(arguments: invitation, wish: wish) == nil) }
        let wrong = [
            [], ["link"], ["--mac"], Array(mac[..<2]), Array(mac[..<3]), Array(mac[2...]), Array(mac[2...] + mac[..<2]), mac + ["x"], mac + invitation,
            ["--mac", Self.id.text.uppercased(), "--key", key], ["--mac", "../../x", "--key", key],
            ["--mac", Self.id.text, "--key", ""], ["--mac", Self.id.text, "--key", String(key.dropLast())], ["--mac", Self.id.text, "--key", key + "x"],
            ["--mac", Self.id.text, "--key", key.dropLast() + ";"], ["--mac", Self.id.text, "--key", Self.request.key.line],
            ["--invitation", "0123456789ABCDEF"], ["--invitation", "0123456789abcde"], ["--invitation", ""], ["pair", "x"], ["--help"],
        ]
        for arguments in wrong {
            for wish in ["link", "link start", "attach x", "pair", nil] { #expect(RemoteCommand.read(arguments: arguments, wish: wish) == nil) }
        }

        // The refusal comes before anything else: the app hears nothing of it, running or not.
        let app = App()
        for isRunning in [false, true] {
            if isRunning { try app.server.start() }
            for (arguments, wish) in [(mac, "link; id"), (mac, "attach x;id"), (invitation, "attach x"), (invitation, "link start"), ([], "pair")] {
                let there = try run(arguments, wish: wish, on: app)
                #expect(await there.first() == .refused(.failed))
                #expect(await there.line() == nil)
                #expect(await there.code.value == 1)
            }
        }
        #expect(app.peers.count == 0)
        #expect(app.opened.value.isEmpty)
        app.server.stop()
    }

    @Test func onlyAWholeSafeNameIsRead() {
        let name = "5f0c2a9e-7b1d-4e36-8a4f-c1d2e3f40516"
        for session in [name, name + "-2", "x"] {
            #expect(RemoteCommand.read(arguments: Self.mac, wish: "attach \(session)")
                == .attach(Self.id, key: Self.request.key.fingerprint, session: session))
        }
        let wrong = [
            "attach", "attach ", "attach  \(name)", "attach \(name) ", " attach \(name)", "attach\t\(name)", "Attach \(name)", "attach\u{A0}\(name)",
            "attach \(name)\n", "attach \(name)\r\n", "attach \n\(name)", "attach \(name)\nid", "attach \(name)\0", "attach \(name);id", "attach \(name) id",
            "attach ..", "attach ../\(name)", "attach a/b", "attach /", "attach a.0", "attach a:0", "attach =\(name)", "attach $0", "attach %1", "attach @1",
            "attach -t", "attach --help", "attach *", "attach é", "attach $(id)", "attach `id`", "attach '\(name)'",
            "attach " + String(repeating: "a", count: 65), "link start \(name)", "attach start \(name)",
        ]
        for wish in wrong { #expect(RemoteCommand.read(arguments: Self.mac, wish: wish) == nil, "\(wish.debugDescription)") }
    }

    @Test func aLinkNeverStartsTheApp() async throws {
        let app = App()
        let there = try link(on: app)
        #expect(await there.first() == .refused(.notRunning))
        #expect(await there.line() == nil)
        #expect(await there.code.value == 1)
        #expect(app.opened.value.isEmpty)
    }

    @Test func linkStartAndPairDo() async throws {
        let app = App()
        let there = try link("link start", on: app)
        try await app.channel().send(LinkMessage.hello(FakeVisitors.hello).line)
        #expect(await there.first() == .hello(FakeVisitors.hello))
        #expect(app.opened.value == [Self.bundle])
        #expect(app.visitors.links == [Self.id])
        #expect(app.visitors.linkKeys == [Self.request.key.fingerprint])
        app.server.stop()

        for (arguments, wish) in [(["pair"], nil), (["--invitation", Self.invitation], "pair")] {
            let app = App()
            let there = try run(arguments, wish: wish, on: app)
            #expect(await there.first() == .hello(FakeVisitors.hello))
            #expect(app.opened.value == [Self.bundle])
            // It runs now, and is not opened again.
            let again = try run(arguments, wish: wish, on: app)
            #expect(await again.first() == .hello(FakeVisitors.hello))
            #expect(app.opened.value == [Self.bundle])
            app.server.stop()
        }
    }

    /// A second `open` would reach the app that runs, and could bring it forward.
    @Test func anAppThatRunsIsNotOpenedAgain() async throws {
        for (arguments, wish) in [(Self.mac, "link start"), (["pair"], nil), (["--invitation", Self.invitation], "pair")] {
            let app = App()
            let there = try run(arguments, wish: wish, on: app, starts: false, runs: true)
            // It is still starting.
            try await Task.sleep(for: .milliseconds(300))
            try app.server.start()
            if wish == "link start" { try await app.channel().send(LinkMessage.hello(FakeVisitors.hello).line) }
            #expect(await there.first() == .hello(FakeVisitors.hello))
            #expect(app.opened.value.isEmpty)
            app.server.stop()
        }
    }

    @Test func nobodyAtTheScreenIsSaid() async throws {
        let app = App()
        for (arguments, wish) in [(Self.mac, "link start"), (["pair"], nil), (["--invitation", Self.invitation], "pair")] {
            let there = try run(arguments, wish: wish, on: app, atTheScreen: false)
            #expect(await there.first() == .refused(.nobodyLoggedIn))
            #expect(await there.code.value == 1)
            // With someone there, and an app that does not come up.
            let failed = try run(arguments, wish: wish, on: app, starts: false)
            #expect(await failed.first() == .refused(.notRunning))
        }
        #expect(app.opened.value.count == 3)

        // One that runs is enough: nobody has to be at the screen then.
        try app.server.start()
        let there = try run(["pair"], wish: nil, on: app, atTheScreen: false)
        #expect(await there.first() == .hello(FakeVisitors.hello))
        app.server.stop()
    }

    @Test func aMacWithoutALineIsRefused() async throws {
        let app = App()
        try app.server.start()
        app.visitors.refusal = .notPaired
        let there = try link(on: app)
        #expect(await there.first() == .refused(.notPaired))
        #expect(await there.line() == nil)
        #expect(await there.code.value == 1)
        app.server.stop()
    }

    // MARK: The link

    /// After what a login shell printed without ending its line.
    @Test func theMarkerComesOnALineOfItsOwn() async throws {
        let app = App()
        try app.server.start()
        let there = try link(on: app)
        let channel = try await app.channel()
        for line in ["first", "second"] { channel.send(Data(line.utf8)) }
        #expect(await there.line() == "")
        #expect(await there.line() == "WORKDECK-LINK first")
        // Once only.
        #expect(await there.line() == "second")

        let pairing = try run(["pair"], wish: nil, on: app)
        #expect(await pairing.first() == .hello(FakeVisitors.hello))
        pairing.send(.ask(id: "1", .pair(Self.request)))
        #expect(await pairing.message() == .answer(id: "1", .done))
        app.server.stop()
    }

    @Test func linesPassBothWays() async throws {
        let app = App()
        try app.server.start()
        let there = try link(on: app)
        let inTheApp = try await app.channel(), here = there.channel()
        // Longer than every buffer on the way, both ways at once.
        func line(_ letter: Character) -> Data { Data((String(repeating: letter, count: LinkLine.maxBytes - 7) + "ю\u{1F}\r\0x").utf8) }
        let toApp = [Data("a short one".utf8), line("a"), line("b"), Data()], toThere = [line("c"), Data("{}".utf8), line("d")]
        toApp.forEach(here.send)
        toThere.forEach(inTheApp.send)
        async let atTheApp = lines(inTheApp, toApp.count)
        #expect(await lines(here, toThere.count) == toThere)
        #expect(await atTheApp == toApp)
        here.close()
        #expect(await there.code.value == 0)
        app.server.stop()
    }

    /// One way a test, as the time limit counts for each: in a full run every turn of the main actor can take a second.
    @Test(arguments: [(sending: true, reading: true), (true, false), (false, true)])
    func theOtherMacEndsIt(stops: (sending: Bool, reading: Bool)) async throws {
        let app = App()
        try app.server.start()
        let there = try link(on: app)
        let channel = try await app.channel()
        channel.send(Data("hello".utf8))
        #expect(await there.line() == "")
        #expect(await there.line() == "WORKDECK-LINK hello")
        // What it said last still arrives.
        there.send("bye\n")
        if stops.sending { there.stopSending() }
        if stops.reading { there.stopReading() }
        #expect(await lines(channel) == [Data("bye".utf8)])
        #expect(await there.code.value == 0)
        app.server.stop()
    }

    /// Workdeck quits, or ends the link: its last word arrives too.
    @Test(arguments: [false, true]) func theAppEndsIt(quits: Bool) async throws {
        let app = App()
        try app.server.start()
        let there = try link(on: app)
        let channel = try await app.channel()
        channel.send(Data("hello\nbye".utf8))
        #expect(await there.line() == "")
        #expect(await there.line() == "WORKDECK-LINK hello")
        if quits { app.server.stop() } else { channel.close() }
        #expect(await there.line() == "bye")
        #expect(await there.line() == nil)
        #expect(await there.code.value == 0)
        app.server.stop()
    }

    /// The other Mac went to sleep: nothing is lost, no processor is spent on waiting, and once the app gives the link up the
    /// command does not stay behind.
    @Test func aSideThatDoesNotReadIsWaitedFor() async throws {
        let text = Data((0..<40_000).flatMap { "\($0),".utf8 })
        let spent = LockedValue<Duration>(.zero)
        func relay() throws -> (OtherMac, app: Int32) {
            var ends: [Int32] = [0, 0]
            try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
            let (app, socket) = (ends[0], ends[1])
            for end in ends {
                _ = fcntl(end, F_SETNOSIGPIPE, 1)
                _ = fcntl(end, F_SETFD, FD_CLOEXEC)
            }
            let there = try OtherMac { input, output in
                let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                LinkRelay(lastWordsLimit: .milliseconds(300), input: input, output: output, socket: socket).run(opening: Data())
                spent.value = .nanoseconds(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began)
                close(socket)
                return 0
            }
            Thread {
                _ = text.withUnsafeBytes { write(app, $0.baseAddress!, $0.count) }
                _ = write(app, "\n", 1)
            }.start()
            return (there, app)
        }

        let (late, app) = try relay()
        try await Task.sleep(for: .milliseconds(700))
        // The other way is not held up meanwhile.
        late.send("ping")
        let ping = await withCheckedContinuation { came in
            Thread {
                var bytes = [UInt8](repeating: 0, count: 4)
                let count = read(app, &bytes, 4)
                came.resume(returning: String(decoding: bytes[..<max(0, count)], as: UTF8.self))
            }.start()
        }
        #expect(ping == "ping")
        #expect(await late.line().map { Data($0.utf8) } == text)
        late.stopSending()
        #expect(await late.code.value == 0)
        #expect(spent.value < .milliseconds(200))
        close(app)

        let (asleep, itsApp) = try relay()
        try await Task.sleep(for: .milliseconds(300))
        shutdown(itsApp, SHUT_RDWR)
        #expect(await asleep.code.value == 0)
        #expect(spent.value < .milliseconds(200))
        close(itsApp)
    }

    // MARK: Pairing

    @Test func aKeyIsHandedToTheApp() async throws {
        let app = App()
        try app.server.start()
        for (arguments, wish, invitation) in [(["pair"], nil, nil), (["--invitation", Self.invitation], "pair", Self.invitation)] {
            let there = try run(arguments, wish: wish, on: app)
            #expect(await there.first() == .hello(FakeVisitors.hello))
            there.send(.ask(id: "7", .pair(Self.request)))
            #expect(await there.message() == .answer(id: "7", .done))
            #expect(await there.line() == nil)
            #expect(await there.code.value == 0)
            #expect(app.visitors.pairs.last == Self.request)
            #expect(app.visitors.invitations.last == invitation)
        }
        #expect(app.visitors.pairs.count == 2)

        app.visitors.refusal = .invitationEnded
        let late = try run(["--invitation", Self.invitation], wish: "pair", on: app)
        #expect(await late.first() == .hello(FakeVisitors.hello))
        late.send(.ask(id: "7", .pair(Self.request)))
        #expect(await late.message() == .refused(.invitationEnded))
        #expect(await late.code.value == 1)
        app.server.stop()
    }

    /// The card there was closed, or the network went.
    @Test func pairWithoutAKeyAsksNothing() async throws {
        let app = App()
        try app.server.start()
        let ask = String(decoding: LinkMessage.ask(id: "7", .pair(Self.request)).line, as: UTF8.self)
        for words in ["", String(ask.dropLast()), ask] {
            let there = try run(["pair"], wish: nil, on: app)
            #expect(await there.first() == .hello(FakeVisitors.hello))
            there.send(words)
            there.stopSending()
            #expect(await there.line() == nil)
            #expect(await there.code.value == 0)
        }
        // Gone before it heard who this Mac is.
        let gone = try run(["pair"], wish: nil, on: app)
        gone.stopReading()
        gone.stopSending()
        #expect(await gone.code.value == 0)
        #expect(app.visitors.pairs.isEmpty)
        app.server.stop()
    }

    /// One who signs in and says nothing, or never ends the line, does not leave a command running here.
    @Test func aPairingThatNeverComesEnds() async throws {
        let app = App()
        try app.server.start()
        for (arguments, wish, refusal) in [(["pair"], nil, LinkRefusal.failed), (["--invitation", Self.invitation], "pair", .invitationEnded)] {
            let there = try run(arguments, wish: wish, on: app, pairingLimit: .milliseconds(300))
            #expect(await there.first() == .hello(FakeVisitors.hello))
            there.send(#"{"type":"ask","#)
            #expect(await there.message() == .refused(refusal))
            #expect(await there.line() == nil)
            #expect(await there.code.value == 1)
        }
        #expect(app.visitors.pairs.isEmpty)
        app.server.stop()
    }

    @Test func pairTakesOneAskAndNothingElse() async throws {
        let app = App()
        try app.server.start()
        /// Spaces at the end of a message change nothing but its length.
        func ask(bytes: Int) -> String {
            let line = LinkMessage.ask(id: "7", .pair(Self.request)).line
            return String(decoding: line + Data(repeating: UInt8(ascii: " "), count: bytes - line.count), as: UTF8.self)
        }
        let answers: [(String, LinkMessage)] = [
            // 1 KB at most.
            (ask(bytes: 1025), .refused(.failed)),
            (ask(bytes: 5000), .refused(.failed)),
            ("open the door", .refused(.failed)),
            (#"{"type":"alive"}"#, .refused(.failed)),
            (#"{"type":"ask","id":"7","request":{"type":"forget"}}"#, .answer(id: "7", .unknownRequest)),
            (#"{"type":"ask","id":"7","request":{"type":"run","command":"id"}}"#, .answer(id: "7", .unknownRequest)),
        ]
        for (words, answer) in answers {
            let there = try run(["pair"], wish: nil, on: app)
            #expect(await there.first() == .hello(FakeVisitors.hello))
            there.send(words + "\n")
            #expect(await there.message() == answer)
            #expect(await there.line() == nil)
            #expect(await there.code.value == 1)
        }
        #expect(app.visitors.pairs.isEmpty)

        let there = try run(["pair"], wish: nil, on: app)
        #expect(await there.first() == .hello(FakeVisitors.hello))
        there.send(ask(bytes: 1024) + "\n")
        #expect(await there.message() == .answer(id: "7", .done))
        app.server.stop()
    }
}
