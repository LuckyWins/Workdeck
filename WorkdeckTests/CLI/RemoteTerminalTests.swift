import Foundation
import Testing
@testable import Workdeck

/// `workdeck remote` asked for a chat's terminal: a terminal as `sshd` makes one, the app's socket and, where a chat is shown, a
/// tmux server of the test's own.
@MainActor @Suite(.serialized, .hangGuard)
struct RemoteTerminalTests {
    private static let id = MacID("5f0c2a9e-7b1d-4e36-8a4f-c1d2e3f40516")!
    private static let key = SSHKeyPair(seed: Data(32..<64))!.publicKey
    private static let notHere = "Workdeck does not let this Mac in.\r\n"

    /// The other Mac's end of the terminal, while the command runs on a thread of its own.
    private nonisolated final class Pane: @unchecked Sendable {
        let code: Task<Int32, Never>
        /// Everything the terminal was told.
        let screen = LockedValue(Data())
        let hasEnded = LockedValue(false)
        /// The command's side: its mode is looked at.
        let inside: Int32
        private let outside: Int32
        private let isHungUp = LockedValue(false)

        init(_ command: @escaping @Sendable (_ terminal: Int32) -> Int32) throws {
            var ends: (outside: Int32, inside: Int32) = (0, 0)
            var size = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
            try #require(openpty(&ends.outside, &ends.inside, nil, nil, &size) == 0)
            let (outside, inside) = ends
            // A process another test starts meanwhile would hold the terminal open.
            for descriptor in [outside, inside] { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
            (self.outside, self.inside) = (outside, inside)
            let terminal = inside, hasEnded = hasEnded
            code = Task {
                await withCheckedContinuation { ended in
                    Thread {
                        let code = command(terminal)
                        hasEnded.value = true
                        ended.resume(returning: code)
                    }.start()
                }
            }
            Thread { [screen, isHungUp] in
                var bytes = [UInt8](repeating: 0, count: 65_536)
                while !isHungUp.value {
                    var ready = pollfd(fd: outside, events: Int16(POLLIN), revents: 0)
                    guard poll(&ready, 1, 20) > 0 else { continue }
                    let count = read(outside, &bytes, bytes.count)
                    guard count > 0 else { break }
                    screen.value += Data(bytes[..<count])
                }
                close(outside)
            }.start()
        }

        deinit {
            hangUp()
            close(inside)
        }

        func type(_ text: String) { _ = text.withCString { write(outside, $0, strlen($0)) } }

        func resize(columns: UInt16, rows: UInt16) {
            var size = winsize(ws_row: rows, ws_col: columns, ws_xpixel: 0, ws_ypixel: 0)
            _ = ioctl(outside, TIOCSWINSZ, &size)
        }

        /// The connection breaks.
        func hangUp() { isHungUp.value = true }

        var text: String { String(decoding: screen.value, as: UTF8.self) }

        /// As a shell reads it: whether typed letters show and lines are waited for.
        var isPlain: Bool {
            var mode = termios()
            let plain = tcflag_t(ECHO | ICANON | ISIG)
            return tcgetattr(inside, &mode) == 0 && mode.c_lflag & plain == plain
        }
    }

    private static func waitFor(_ condition: () -> Bool) async -> Bool {
        var time = OwnTime(.seconds(10))
        while !condition() {
            guard time.isLeft() else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    private static func environment(_ folder: URL, tmux: URL?, session: String) -> CLIEnvironment {
        var environment = CLIEnvironment.test()
        environment.paths = WorkdeckPaths(supportDirectory: folder)
        environment.variables["SSH_ORIGINAL_COMMAND"] = "attach \(session)"
        environment.tmux = tmux
        environment.appBundle = URL(filePath: "/Applications/Workdeck.app")
        environment.openAppInBackground = { _ in
            Issue.record("a terminal started the app")
            return false
        }
        return environment
    }

    private nonisolated static func run(_ environment: CLIEnvironment, socketName: String, input: Int32, output: Int32) -> Int32 {
        // Made on the main actor, as the command does, and run off it: the app here needs it.
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                RemoteRunner(["--mac", id.text, "--key", key.fingerprint], environment: environment, verifier: FakePeerVerifier(trusted: true),
                             input: input, output: output, socketName: socketName)
            }
        }.run()
    }

    // MARK: Refusals

    @Test func aRefusalIsOneLine() async throws {
        let folder = URL(filePath: "/tmp/wd-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let visitors = FakeVisitors(), peers = FakePeerVerifier(trusted: true)
        let server = AppLinkServer(
            socketURL: AppLink.socketURL(supportDirectory: folder), verifier: peers,
            handler: AppLinkHandler(lid: FakeLidControl(), tmux: { nil }, settings: FakeSettingsControl(), visitors: visitors))
        func pane(tmux: URL? = URL(filePath: "/usr/bin/false")) throws -> Pane {
            let environment = Self.environment(folder, tmux: tmux, session: "chat")
            return try Pane { Self.run(environment, socketName: "workdeck-test-none", input: $0, output: $0) }
        }
        func expect(_ line: String, of pane: Pane) async {
            #expect(await pane.code.value == 1)
            #expect(await Self.waitFor { pane.text == line })
        }

        // Workdeck does not run there, and is not started.
        await expect(Self.notHere, of: try pane())
        try server.start()
        defer { server.stop() }
        for refusal in [LinkRefusal.notPaired, .tooMany, .failed] {
            visitors.refusal = refusal
            await expect(Self.notHere, of: try pane())
        }
        visitors.refusal = .noSession
        await expect("Not in Workdeck's tmux any more.\r\n", of: try pane())
        #expect(visitors.sessions == ["chat", "chat", "chat", "chat"])

        // Without tmux, or a terminal for it, the app is not even asked.
        visitors.refusal = nil
        let asked = peers.count
        await expect(Self.notHere, of: try pane(tmux: nil))
        var ends: [Int32] = [0, 0]
        try #require(pipe(&ends) == 0)
        defer { ends.forEach { _ = close($0) } }
        let (input, output) = (ends[0], ends[1])
        let environment = Self.environment(folder, tmux: URL(filePath: "/usr/bin/false"), session: "chat")
        let code = await withCheckedContinuation { ended in
            Thread { ended.resume(returning: Self.run(environment, socketName: "workdeck-test-none", input: input, output: output)) }.start()
        }
        #expect(code == 1)
        var bytes = [UInt8](repeating: 0, count: 200)
        let count = read(input, &bytes, 200)
        #expect(String(decoding: bytes[..<max(0, count)], as: UTF8.self) == "Workdeck does not let this Mac in.\n")
        #expect(peers.count == asked && visitors.terminals.isEmpty)
    }

    // MARK: The client's end

    /// A program in the client's place, and the app's end of the connection.
    private func client(_ script: String, _ change: (inout RemoteTerminal) -> Void = { _ in }) throws -> (Pane, app: Int32) {
        var ends: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        let socket = ends[1]
        var made = RemoteTerminal(input: -1, output: -1, socket: socket)
        change(&made)
        let (limit, hangUps) = (made.endLimit, made.hangUps)
        let pane = try Pane { terminal in
            defer { close(socket) }
            return RemoteTerminal(endLimit: limit, hangUps: hangUps, input: terminal, output: terminal, socket: socket)
                .run(["/bin/sh", "-c", script]) ?? -1
        }
        return (pane, ends[0])
    }

    @Test func aClientThatDoesNotEndIsKilled() async throws {
        let (pane, app) = try client("trap '' HUP; stty raw -echo; echo up; exec sleep 60") { $0.endLimit = .milliseconds(300) }
        #expect(await Self.waitFor { pane.text.contains("up") })
        #expect(!pane.isPlain)
        close(app)
        #expect(await pane.code.value == 128 + SIGKILL)
        #expect(pane.isPlain)
    }

    /// `sshd` tells this command that the connection broke. Here by a signal that ends no process: all tests share this one.
    @Test func aHangUpEndsTheClient() async throws {
        #expect(RemoteTerminal(input: 0, output: 1, socket: 2).hangUps == [SIGHUP, SIGTERM])
        #expect(RemoteTerminal(input: 0, output: 1, socket: 2).endLimit == .seconds(2))
        let (pane, app) = try client("echo up; exec sleep 60") { $0.hangUps = [SIGINFO] }
        defer { close(app) }
        #expect(await Self.waitFor { pane.text.contains("up") })
        kill(getpid(), SIGINFO)
        #expect(await pane.code.value == 128 + SIGHUP)
    }

    @Test func itsOwnEndIsTheCommands() async throws {
        for script in ["exit 3", "sleep 0.3; exit 3"] {
            let (pane, app) = try client(script)
            defer { close(app) }
            // What the app would say is nobody's, and ends nothing.
            _ = write(app, "{}\n", 3)
            #expect(await pane.code.value == 3)
        }
        // The app let go before the client was there.
        let (pane, app) = try client("exec sleep 60")
        close(app)
        #expect(await pane.code.value == 128 + SIGHUP)
    }

    // MARK: With tmux

    private struct Facts: MacFacts {
        var computerName = "Mac mini"
        var userName = "sam"
        var model = "Mac16,10"
        var chip = "M5 Pro"
        var hardwareID = "HARDWARE-ONE"
        var appVersion = "1.5.0"
        var addresses = ["mac-mini.local"]
    }

    private struct NoHostKeys: HostKeyReading { func read() async -> [SSHPublicKey]? { nil } }

    /// Workdeck there, with one chat in a tmux of its own, and the link of the Mac that looks at it.
    @MainActor
    private final class There {
        let tmux = ChatTerminalRealTmuxTests.RealTmux()
        let folder = URL(filePath: "/tmp/wd-\(UUID().uuidString.prefix(8))")
        let visitors: VisitorsController
        let server: AppLinkServer
        private let store: MacsStore
        private var links: [LinkSession] = []

        init() async throws {
            let home = makeTemporaryDirectory(), tmux = tmux
            store = MacsStore(folder: MacsFolder(supportDirectory: home), facts: Facts())
            visitors = VisitorsController(
                store: store, facts: Facts(), keys: AuthorizedKeys(home: home, command: URL(filePath: "/Applications/Workdeck.app/Contents/Helpers/workdeck")),
                hostKeys: NoHostKeys(), clock: ManualClock(), beginActivity: { {} })
            visitors.hasSession = { name in
                tmux.call(WorkdeckTmux.listPanes).map { WorkdeckTmux.sessions(fromList: $0.output).contains { $0.name == name } }
            }
            server = AppLinkServer(
                socketURL: AppLink.socketURL(supportDirectory: folder), verifier: FakePeerVerifier(trusted: true),
                handler: AppLinkHandler(lid: FakeLidControl(), tmux: { nil }, settings: FakeSettingsControl(), visitors: visitors))
            _ = try tmux.start("printf 'hello there'; exec cat")
            visitors.start()
            try server.start()
            _ = await visitors.pair(MacPairRequest(id: id, name: "MacBook Pro", key: key), invitation: nil)
            try await link()
        }

        func link() async throws {
            let (there, here) = MemoryChannel.pair()
            let hello = MacHello(id: id, name: "MacBook Pro", user: "sam", model: "Mac16,7", chip: "M5 Pro", version: "1.5.0",
                                 oldest: MacHello.versions.lowerBound, newest: MacHello.versions.upperBound, addresses: [], hostKeys: [])
            let session = LinkSession(channel: there, hello: hello, speaksFirst: false, expects: store.id, clock: ManualClock())
            var isReady = false
            session.onReady = { _ in isReady = true }
            links.append(session)
            visitors.open(id, key: key.fingerprint, over: here)
            session.start()
            try #require(await waitFor { isReady })
        }

        func endLink() { links.last?.end() }

        /// A pane on the other Mac that shows the chat, once it does. The script gives the client the kind of terminal `sshd` would.
        func pane() async throws -> Pane {
            let wrapper = tmux.folder.appending(path: "tmux")
            try "#!/bin/sh\nTERM=xterm-256color exec '\(tmux.tmux.path)' \"$@\"\n".write(to: wrapper, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
            let environment = environment(folder, tmux: wrapper, session: "t")
            let pane = try Pane { [socket = tmux.socket] in run(environment, socketName: socket, input: $0, output: $0) }
            try #require(await waitFor { pane.text.contains("hello there") || pane.hasEnded.value })
            try #require(!pane.hasEnded.value, "\(pane.text.debugDescription)")
            return pane
        }

        func clients(_ format: String) -> [String] {
            tmux.call(["list-clients", "-F", format])?.output.split(separator: "\n").map(String.init) ?? []
        }

        var chatRuns: Bool { tmux.call(["has-session", "-t", "=t"])?.status == 0 }

        func finish() {
            server.stop()
            visitors.stop()
            tmux.finish()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private nonisolated static let hasTmux = RealTmuxAvailability.installed

    @Test(.enabled(if: hasTmux)) func theClientShowsTheSession() async throws {
        let there = try await There()
        defer { there.finish() }
        let pane = try await there.pane()
        // Not a word before the client's own.
        #expect(pane.screen.value.first == 0x1B)
        #expect(there.clients("#{session_name} #{client_width}x#{client_height}") == ["t 80x24"])
        pane.type("typed here\r")
        #expect(await Self.waitFor { pane.text.contains("typed here") })

        // `sshd` sets the size and the system tells the terminal's processes, which this one's are not.
        pane.resize(columns: 101, rows: 31)
        let client = try #require(there.clients("#{client_pid}").first.flatMap { Int32($0) })
        kill(client, SIGWINCH)
        #expect(await Self.waitFor { there.clients("#{client_width}x#{client_height}") == ["101x31"] })
        there.visitors.stop()
        _ = await pane.code.value
    }

    private enum LinkEnding: CaseIterable { case link, newLink, quit }

    @Test(.enabled(if: hasTmux), arguments: LinkEnding.allCases) private func theLinksEndEndsItsTerminals(ending: LinkEnding) async throws {
        let there = try await There()
        defer { there.finish() }
        let pane = try await there.pane()
        switch ending {
        case .link: there.endLink()
        case .newLink: try await there.link()
        case .quit: there.server.stop()
        }
        _ = await pane.code.value
        #expect(await Self.waitFor { there.clients("#{client_pid}").isEmpty })
        #expect(there.chatRuns)
        #expect(pane.isPlain)
        if ending == .newLink {
            // Back again, it shows the chat as before.
            let again = try await there.pane()
            #expect(there.clients("#{session_name}") == ["t"])
            there.endLink()
            _ = await again.code.value
        }
    }

    @Test(.enabled(if: hasTmux)) func aRemovedMacsTerminalEndsItsChatDoesNot() async throws {
        let there = try await There()
        defer { there.finish() }
        let pane = try await there.pane()
        let began = ContinuousClock.now
        #expect(there.visitors.remove(Self.id))
        _ = await pane.code.value
        // Well before a client that has to be killed. It takes a tenth of that alone.
        #expect(ContinuousClock.now - began < .seconds(2))
        #expect(await Self.waitFor { there.clients("#{client_pid}").isEmpty })
        #expect(there.chatRuns)
    }

    @Test(.enabled(if: hasTmux)) func aDetachEndsTheCommand() async throws {
        let there = try await There()
        defer { there.finish() }
        let pane = try await there.pane()
        #expect(!pane.isPlain)
        pane.type("\u{1C}")
        #expect(await pane.code.value == 0)
        #expect(pane.isPlain)
        #expect(there.chatRuns)

        // The chat's own end is the client's too.
        let last = try await there.pane()
        #expect(there.tmux.call(WorkdeckTmux.killSession(name: "t"))?.status == 0)
        #expect(await last.code.value == 0)
    }

    @Test(.enabled(if: hasTmux)) func aConnectionThatBreaksLeavesNoClient() async throws {
        let there = try await There()
        defer { there.finish() }
        let pane = try await there.pane()
        pane.hangUp()
        _ = await pane.code.value
        #expect(there.clients("#{client_pid}").isEmpty)
        #expect(there.chatRuns)
    }
}
