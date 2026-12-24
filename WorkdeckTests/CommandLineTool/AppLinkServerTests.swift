import Foundation
import Security
import Synchronization
import Testing
@testable import Workdeck

private nonisolated enum TestHost {
    /// This test process (hosted in Workdeck.app) satisfies the app's requirement: signed by Workdeck's team.
    static let isSignedAsTheApp: Bool = {
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(SignedPeerVerifier.Requirement.app.text as CFString, [], &requirement)
                == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }()
}

/// A blocking client for the tests, run off the main actor (the handler needs it).
private nonisolated enum TestClient {
    /// How long a client or a test waits for the server before it counts as hung. Never what is measured: an answer waits
    /// for the main actor, which a full run on a busy Mac keeps for ten seconds and more.
    static let patience: Duration = .seconds(60)

    struct Outcome: Sendable {
        var connected: Bool
        var connectedAt: ContinuousClock.Instant = .now
        var data: Data
        /// The server closed the connection (end of file or reset), rather than the client giving up.
        var closed: Bool
        var closedAt: ContinuousClock.Instant
    }

    /// Set once the server's answer has begun to arrive.
    final class Arriving: Sendable {
        private let value = Mutex<ContinuousClock.Instant?>(nil)

        var hasBegun: Bool { begunAt != nil }

        /// When its first byte was seen, on the client's own thread.
        var begunAt: ContinuousClock.Instant? {
            value.withLock { $0 }
        }

        func begin() {
            value.withLock { $0 = .now }
        }

        /// Whether the answer began to arrive within `limit`.
        func wait(upTo limit: Duration = TestClient.patience) async -> Bool {
            let deadline = ContinuousClock.now + limit
            while !hasBegun, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return hasBegun
        }
    }

    /// `endWriting` shuts the client's sending side after the request, as a client that sends no more would.
    static func exchange(_ socketURL: URL, _ request: String?, endWriting: Bool = false) async -> Outcome {
        await onOwnThread {
            run(socketURL.path(percentEncoded: false), request.map { Data($0.utf8) }, endWriting: endWriting)
        }
    }

    /// Sends `request`, then reads nothing: every 50 ms it writes one more space, which fails once the server has
    /// closed the connection. `connectedAt` is when the request was sent, `closedAt` when the server's close was
    /// seen; `data` is what had arrived by then; `arriving` begins when the first byte of the answer is there. Gives up
    /// once its patience is over.
    static func sendWithoutReading(_ socketURL: URL, _ request: String, arriving: Arriving = Arriving()) async -> Outcome {
        await onOwnThread { stall(socketURL.path(percentEncoded: false), Data(request.utf8), arriving: arriving) }
    }

    /// Blocking socket work on a thread of its own: the cooperative pool has a thread per core, and in a full run
    /// blocked ones held a client back past the test's waits, so a server was stopped before its client connected.
    private static func onOwnThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            Thread { continuation.resume(returning: work()) }.start()
        }
    }

    /// A connection that stays open, as a link's does. Its waits are on threads of their own.
    final class Held: Sendable {
        private let descriptor: Int32

        /// `nil` when nothing takes the connection. Without a `request` it only connects.
        static func open(_ socketURL: URL, _ request: String?) async -> Held? {
            await onOwnThread {
                let descriptor = connected(to: socketURL.path(percentEncoded: false))
                guard descriptor >= 0 else { return nil }
                let held = Held(descriptor)
                if let request { held.send(request) }
                return held
            }
        }

        private init(_ descriptor: Int32) { self.descriptor = descriptor }

        deinit { close(descriptor) }

        func send(_ text: String) {
            Data(text.utf8).withUnsafeBytes { _ = write(descriptor, $0.baseAddress!, $0.count) }
        }

        /// The next line, or `nil` once the server has closed the connection; "nothing came" once its patience is over.
        func line() async -> String? {
            await onOwnThread { [self] in
                var line = Data()
                var byte: UInt8 = 0
                while true {
                    let count = read(descriptor, &byte, 1)
                    if count == 1, byte == UInt8(ascii: "\n") { return String(decoding: line, as: UTF8.self) }
                    if count == 1 {
                        line.append(byte)
                    } else if count == 0 || errno == ECONNRESET {
                        return nil
                    } else if errno != EINTR {
                        return "nothing came"
                    }
                }
            }
        }
    }

    private static func run(_ path: String, _ request: Data?, endWriting: Bool) -> Outcome {
        let descriptor = connected(to: path)
        defer { if descriptor >= 0 { close(descriptor) } }
        guard descriptor >= 0 else {
            return Outcome(connected: false, data: Data(), closed: false, closedAt: .now)
        }
        let connectedAt = ContinuousClock.now
        if let request {
            request.withUnsafeBytes { _ = write(descriptor, $0.baseAddress!, $0.count) }
        }
        if endWriting {
            shutdown(descriptor, SHUT_WR)
        }
        let (data, closed) = readAll(descriptor)
        return Outcome(connected: true, connectedAt: connectedAt, data: data, closed: closed, closedAt: .now)
    }

    private static func stall(_ path: String, _ request: Data, arriving: Arriving) -> Outcome {
        let descriptor = connected(to: path)
        defer { if descriptor >= 0 { close(descriptor) } }
        guard descriptor >= 0 else {
            return Outcome(connected: false, data: Data(), closed: false, closedAt: .now)
        }
        request.withUnsafeBytes { _ = write(descriptor, $0.baseAddress!, $0.count) }
        let sentAt = ContinuousClock.now
        var closed = false
        while !closed, ContinuousClock.now - sentAt < patience {
            var first: UInt8 = 0
            if !arriving.hasBegun, recv(descriptor, &first, 1, MSG_PEEK | MSG_DONTWAIT) > 0 {
                arriving.begin()
            }
            var space = UInt8(ascii: " ")
            if write(descriptor, &space, 1) < 0, errno == EPIPE || errno == ECONNRESET {
                closed = true
            } else {
                usleep(50_000)
            }
        }
        let closedAt = ContinuousClock.now
        let (data, _) = readAll(descriptor)
        return Outcome(connected: true, connectedAt: sentAt, data: data, closed: closed, closedAt: closedAt)
    }

    /// A blocking socket connected to `path`, or -1.
    private static func connected(to path: String) -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        var on: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var wait = timeval(tv_sec: Int(patience.components.seconds), tv_usec: 0)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            close(descriptor)
            return -1
        }
        return descriptor
    }

    /// Reads 1 KB at a time until the server closes (`true`), or until the client's patience is over or
    /// another error (`false`: the server never closed the connection).
    private static func readAll(_ descriptor: Int32) -> (Data, Bool) {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                data.append(contentsOf: buffer[..<count])
            } else if count == 0 || errno == ECONNRESET {
                return (data, true)
            } else if errno != EINTR {
                return (data, false)
            }
        }
    }
}

/// A request as the command sends it: `{"request":"<name>"}` and a newline.
private func line(_ name: String) -> String {
    #"{"request":""# + name + "\"}\n"
}

/// About 300 KB of text in which every position differs from its neighbours': `000000000,000000001,…`.
private func largeText() -> String {
    (0..<30_000).map { String(format: "%09d,", $0) }.joined()
}

@MainActor
struct AppLinkServerTests {
    /// A short folder under /tmp: a socket's path must fit in 104 bytes.
    private func makeFolder() -> URL {
        URL(filePath: "/tmp").appending(path: "wd-\(UUID().uuidString.prefix(8))")
    }

    private func makeServer(
        _ socketURL: URL,
        lid: FakeLidControl,
        tmux: FakeTmuxStart = FakeTmuxStart(),
        visitors: FakeVisitors = FakeVisitors(),
        verifier: PeerVerifying,
        timeout: Duration = .seconds(2),
        maxStreams: Int = AppLinkListener.maxStreams
    ) -> AppLinkServer {
        AppLinkServer(
            socketURL: socketURL, verifier: verifier,
            handler: AppLinkHandler(lid: lid, tmux: tmux.closure, settings: FakeSettingsControl(), visitors: visitors), timeout: timeout,
            maxStreams: maxStreams)
    }

    private func answer(_ outcome: TestClient.Outcome) throws -> AppLinkResponse {
        try JSONDecoder().decode(AppLinkResponse.self, from: outcome.data)
    }

    @Test func answersOneRequestPerConnection() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let lid = FakeLidControl()
        let verifier = FakePeerVerifier(trusted: true)
        let server = makeServer(socketURL, lid: lid, verifier: verifier)
        try server.start()
        defer { server.stop() }

        let outcome = await TestClient.exchange(socketURL, line("lid-status"))
        #expect(outcome.connected)
        #expect(outcome.closed)
        // One JSON line.
        #expect(outcome.data.last == UInt8(ascii: "\n"))
        #expect(outcome.data.filter { $0 == UInt8(ascii: "\n") }.count == 1)
        #expect(try answer(outcome) == AppLinkResponse(lid: FakeLidControl.sample))
        #expect(verifier.count == 1)

        // A second line on the same connection is never read.
        let twice = await TestClient.exchange(socketURL, line("lid-status") + line("lid-on"))
        #expect(try answer(twice) == AppLinkResponse(lid: FakeLidControl.sample))
        #expect(lid.setCalls.isEmpty)
        #expect(verifier.count == 2)
    }

    /// Ctrl-C in `workdeck macs add`: the sign-in in the app ends with the command.
    @Test func addingAMacEndsWithItsCommand() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let macs = FakeMacsControl()
        macs.addsForever = true
        let server = AppLinkServer(
            socketURL: socketURL, verifier: FakePeerVerifier(trusted: true),
            handler: AppLinkHandler(lid: FakeLidControl(), tmux: FakeTmuxStart().closure, settings: FakeSettingsControl(),
                                    visitors: FakeVisitors(), macs: macs))
        try server.start()
        defer { server.stop() }
        func waitFor(_ condition: () -> Bool) async -> Bool {
            var time = OwnTime(.seconds(10))
            while !condition() {
                guard time.isLeft() else { return false }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return true
        }

        var command = await TestClient.Held.open(socketURL, #"{"request":"mac-add","mac":{"target":"sam@studio.local"}}"# + "\n")
        #expect(await waitFor { !macs.calls.isEmpty })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!macs.wasCancelled && command != nil)
        command = nil
        #expect(await waitFor { macs.wasCancelled })
        // One that stays gets its answer, and no other request ends early.
        macs.addsForever = false
        let answered = await TestClient.exchange(socketURL, #"{"request":"mac-add","mac":{"target":"sam@studio.local"}}"# + "\n")
        #expect(try answer(answered) == AppLinkResponse(note: "Added Studio.", macs: FakeMacsControl.sample))
        #expect(AppLinkRequest.allCases.filter { AppLinkHandler.endsWithCommand(line($0.rawValue)) } == [.macAdd])
    }

    /// Bytes after the request end nothing; the end of the client's sending does, as the command never closes only that.
    @Test func whatFollowsTheRequestToAdd() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let macs = FakeMacsControl()
        let server = AppLinkServer(
            socketURL: socketURL, verifier: FakePeerVerifier(trusted: true),
            handler: AppLinkHandler(lid: FakeLidControl(), tmux: FakeTmuxStart().closure, settings: FakeSettingsControl(),
                                    visitors: FakeVisitors(), macs: macs))
        try server.start()
        defer { server.stop() }
        let request = #"{"request":"mac-add","mac":{"target":"sam@studio.local"}}"# + "\n"

        macs.addingTakes = .milliseconds(200)
        let command = try #require(await TestClient.Held.open(socketURL, request))
        var asked = OwnTime(.seconds(10))
        while macs.calls.isEmpty, asked.isLeft() { try await Task.sleep(for: .milliseconds(2)) }
        command.send("more\nand more")
        let answered = try #require(await command.line())
        #expect(try JSONDecoder().decode(AppLinkResponse.self, from: Data(answered.utf8)) == AppLinkResponse(note: "Added Studio.", macs: FakeMacsControl.sample))
        #expect(!macs.wasCancelled)

        macs.addsForever = true
        let left = await TestClient.exchange(socketURL, request, endWriting: true)
        #expect(left.closed && left.data.isEmpty)
        var time = OwnTime(.seconds(10))
        while !macs.wasCancelled, time.isLeft() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(macs.wasCancelled)
    }

    @Test func untrustedPeerIsClosedUnanswered() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let lid = FakeLidControl()
        let tmux = FakeTmuxStart()
        let verifier = FakePeerVerifier(trusted: false)
        let server = makeServer(socketURL, lid: lid, tmux: tmux, verifier: verifier)
        try server.start()
        defer { server.stop() }

        for request in [line("lid-on"), line("start-tmux")] {
            let outcome = await TestClient.exchange(socketURL, request)
            #expect(outcome.connected)
            #expect(outcome.closed)
            #expect(outcome.data.isEmpty)
        }
        #expect(verifier.count == 2)
        #expect(!lid.wasTouched)
        #expect(tmux.count == 0)
    }

    /// Timing is measured on the client's own thread and the server's queue only, never through the main actor, which
    /// other suites keep busy.
    @Test func slowClientTimesOut() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let lid = FakeLidControl()
        let server = makeServer(socketURL, lid: lid, verifier: FakePeerVerifier(trusted: true), timeout: .seconds(1))
        try server.start()
        defer { server.stop() }

        let silentClient = Task { await TestClient.exchange(socketURL, nil) }
        // Another client while the silent one holds its connection.
        let served = await TestClient.exchange(socketURL, line("lid-status"))
        let silent = await silentClient.value

        #expect(try answer(served) == AppLinkResponse(lid: FakeLidControl.sample))
        #expect(silent.connected)
        // Closed by the server, with nothing said, once its time was up.
        #expect(silent.closed)
        #expect(silent.data.isEmpty)
        #expect(silent.closedAt - silent.connectedAt >= .milliseconds(900))
        #expect(silent.closedAt - silent.connectedAt < .seconds(6))

        // And the next client after it.
        let next = await TestClient.exchange(socketURL, line("lid-status"))
        #expect(try answer(next) == AppLinkResponse(lid: FakeLidControl.sample))
    }

    @Test func oversizedRequestIsRefused() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let lid = FakeLidControl()
        let tmux = FakeTmuxStart()
        let server = makeServer(socketURL, lid: lid, tmux: tmux, verifier: FakePeerVerifier(trusted: true))
        try server.start()
        defer { server.stop() }

        // Valid JSON but for its length.
        let long = #"{"request":"lid-on"}"# + String(repeating: " ", count: AppLink.maxRequestBytes)
        for request in [long, long + "\n", String(repeating: "a", count: 4096)] {
            let outcome = await TestClient.exchange(socketURL, request)
            #expect(outcome.closed)
            #expect(try answer(outcome) == AppLinkResponse(error: "Unknown request."))
        }
        // A request whose line never ends runs nothing either.
        let unfinished = await TestClient.exchange(socketURL, #"{"request":"lid-on"}"#, endWriting: true)
        #expect(unfinished.closed)
        #expect(try answer(unfinished) == AppLinkResponse(error: "Unknown request."))
        let empty = await TestClient.exchange(socketURL, nil, endWriting: true)
        #expect(empty.closed)
        #expect(empty.data.isEmpty)
        #expect(!lid.wasTouched)
        #expect(tmux.count == 0)
    }

    @Test func aRequestOfExactlyTheCapIsRead() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let lid = FakeLidControl()
        let server = makeServer(socketURL, lid: lid, verifier: FakePeerVerifier(trusted: true))
        try server.start()
        defer { server.stop() }

        let request = #"{"request":"lid-status"}"#
        let atTheCap = request + String(repeating: " ", count: AppLink.maxRequestBytes - request.utf8.count)
        let outcome = await TestClient.exchange(socketURL, atTheCap + "\n")
        #expect(try answer(outcome) == AppLinkResponse(lid: FakeLidControl.sample))
    }

    /// Local sockets buffer about 8 KB each way: an answer far larger goes out as the client reads, byte for byte.
    @Test func aLargeAnswerArrivesWhole() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let large = largeText()
        let server = makeServer(
            socketURL, lid: FakeLidControl(), tmux: FakeTmuxStart(result: large),
            verifier: FakePeerVerifier(trusted: true))
        try server.start()
        defer { server.stop() }

        // The client reads 1 KB at a time.
        let outcome = await TestClient.exchange(socketURL, line("start-tmux"))
        var expected = try JSONEncoder().encode(AppLinkResponse(error: large))
        expected.append(UInt8(ascii: "\n"))
        #expect(expected.count > 300_000)
        #expect(outcome.closed)
        #expect(outcome.data.count == expected.count)
        #expect(outcome.data == expected)
    }

    /// A client that never reads cannot hold its connection: the answer is dropped once its 5 s are up, and other
    /// clients are served meanwhile. Timing is measured on the clients' own threads.
    @Test func anAnswerNobodyReadsIsDroppedAfterItsDeadline() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let large = largeText()
        let server = makeServer(
            socketURL, lid: FakeLidControl(), tmux: FakeTmuxStart(result: large),
            verifier: FakePeerVerifier(trusted: true))
        try server.start()
        defer { server.stop() }

        let arriving = TestClient.Arriving()
        let stuckClient = Task { await TestClient.sendWithoutReading(socketURL, line("start-tmux"), arriving: arriving) }
        #expect(await arriving.wait(), "the answer did not begin to arrive")
        // A request too long is refused on the server's queue: whether that is free does not depend on the main actor's turn.
        let refused = await TestClient.exchange(socketURL, String(repeating: "x", count: AppLink.maxRequestBytes + 1))
        let served = await TestClient.exchange(socketURL, line("lid-status"))
        let stuck = await stuckClient.value

        #expect(try answer(refused) == AppLinkResponse(error: AppLinkHandler.unknownRequest))
        #expect(refused.closedAt < stuck.closedAt)
        #expect(try answer(served) == AppLinkResponse(lid: FakeLidControl.sample))
        #expect(stuck.closed)
        // Waited for the client, up to the deadline and no longer: from the answer's first byte, as working the answer out
        // waits for the main actor, which a full run keeps busy for seconds. The client looks for that byte every 50 ms.
        let begunAt = try #require(arriving.begunAt)
        #expect(stuck.closedAt - begunAt >= .milliseconds(4700))
        #expect(stuck.closedAt - begunAt < .seconds(8))
        // What fit in the socket's buffers arrived, and nothing after it.
        #expect(!stuck.data.isEmpty)
        #expect(stuck.data.count < large.utf8.count)
    }

    @Test func stoppingDropsAnAnswerStillBeingWritten() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let server = makeServer(
            socketURL, lid: FakeLidControl(), tmux: FakeTmuxStart(result: largeText()),
            verifier: FakePeerVerifier(trusted: true))
        try server.start()

        let arriving = TestClient.Arriving()
        let stuckClient = Task { await TestClient.sendWithoutReading(socketURL, line("start-tmux"), arriving: arriving) }
        // Stopped while the answer is being written, not before the client connected.
        #expect(await arriving.wait(), "the answer did not begin to arrive")
        server.stop()
        let stoppedAt = ContinuousClock.now
        let stuck = await stuckClient.value

        #expect(stuck.closed)
        // Well before the answer's own 5 s are up. Counted from the stop, which waits for this test's turn on the main actor.
        #expect(stuck.closedAt - stoppedAt < .seconds(2))
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))
    }

    /// Working out an answer is not cut off by the server: the 2 s timeout is for reading the request only.
    @Test func aSlowHandlerIsNotCutOff() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let tmux = FakeTmuxStart(result: "tmux is not installed on this Mac.", delay: .seconds(3))
        let server = makeServer(
            socketURL, lid: FakeLidControl(), tmux: tmux, verifier: FakePeerVerifier(trusted: true),
            timeout: .seconds(2))
        try server.start()
        defer { server.stop() }

        let outcome = await TestClient.exchange(socketURL, line("start-tmux"))
        #expect(outcome.closed)
        #expect(try answer(outcome) == AppLinkResponse(error: "tmux is not installed on this Mac."))
        #expect(outcome.closedAt - outcome.connectedAt >= .milliseconds(2900))
        #expect(tmux.count == 1)
    }

    @Test func socketAndFolderPermissions() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o755])
        // A socket file an earlier run left behind.
        let stale = try AppLinkSocket.listen(at: socketURL)
        close(stale.descriptor)
        #expect(FileManager.default.fileExists(atPath: socketURL.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)

        let lid = FakeLidControl()
        let server = makeServer(socketURL, lid: lid, verifier: FakePeerVerifier(trusted: true))
        try server.start()

        let folderMode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        let socketMode = try FileManager.default.attributesOfItem(atPath: socketURL.path)[.posixPermissions] as? Int
        #expect(folderMode == 0o700)
        #expect(socketMode == 0o600)
        #expect(AppLinkSocket.identity(of: socketURL) != stale.file)
        let outcome = await TestClient.exchange(socketURL, line("lid-status"))
        #expect(try answer(outcome) == AppLinkResponse(lid: FakeLidControl.sample))

        server.stop()
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))
        let after = await TestClient.exchange(socketURL, line("lid-status"))
        #expect(!after.connected)
    }

    @Test func stopLeavesANewerServersSocket() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let lid = FakeLidControl()
        let earlier = makeServer(socketURL, lid: lid, verifier: FakePeerVerifier(trusted: true))
        try earlier.start()
        let later = makeServer(socketURL, lid: lid, verifier: FakePeerVerifier(trusted: true))
        try later.start()
        defer { later.stop() }

        earlier.stop()
        #expect(FileManager.default.fileExists(atPath: socketURL.path))
        let outcome = await TestClient.exchange(socketURL, line("lid-status"))
        #expect(try answer(outcome) == AppLinkResponse(lid: FakeLidControl.sample))
    }

    /// A listener released without `stop`, even while it backs off, closes its socket instead of crashing.
    @Test func aListenerReleasedWhilePausedClosesItsSocket() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let bound = try AppLinkSocket.listen(at: socketURL)
        var listener: AppLinkListener? = AppLinkListener(
            descriptor: bound.descriptor, verifier: FakePeerVerifier(trusted: true), timeout: .seconds(1),
            answer: { _ in .answer(AppLinkResponse()) })
        listener?.resume()
        listener?.pauseAcceptingForTests()
        listener = nil

        var refused = false
        for _ in 0..<40 where !refused {
            refused = !(await TestClient.exchange(socketURL, nil, endWriting: true).connected)
            if !refused { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(refused)
    }

    @Test func aFileInTheSocketsPlaceIsLeftAlone() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("keep".utf8).write(to: socketURL)
        let server = makeServer(socketURL, lid: FakeLidControl(), verifier: FakePeerVerifier(trusted: true))

        #expect(throws: AppLinkSocket.Failure.occupied) { try server.start() }
        #expect(try String(contentsOf: socketURL, encoding: .utf8) == "keep")
    }

    @Test func tooLongASocketPathIsAnError() {
        let folder = URL(filePath: "/tmp").appending(path: String(repeating: "x", count: 120))
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = makeServer(
            AppLink.socketURL(supportDirectory: folder), lid: FakeLidControl(), verifier: FakePeerVerifier(trusted: true))
        #expect(throws: AppLinkSocket.Failure.pathTooLong) { try server.start() }
    }

    // MARK: Other Macs' links

    private let linkLine = #"{"request":"mac-link","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","key":""#
        + SSHKeyPair(seed: Data(0..<32))!.publicKey.fingerprint + "\"}}\n"

    private func waitFor(_ condition: () -> Bool) async -> Bool {
        var time = OwnTime(.seconds(10))
        while !condition() {
            guard time.isLeft() else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    /// Links that are open: each was answered `{}`.
    private func openStreams(_ count: Int, at socketURL: URL) async throws -> [TestClient.Held] {
        var held: [TestClient.Held] = []
        for _ in 0..<count {
            let client = try #require(await TestClient.Held.open(socketURL, linkLine))
            #expect(await client.line() == "{}")
            held.append(client)
        }
        return held
    }

    @Test func aStreamStaysOpenAndCarriesLines() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let visitors = FakeVisitors()
        let server = makeServer(
            socketURL, lid: FakeLidControl(), visitors: visitors, verifier: FakePeerVerifier(trusted: true), timeout: .milliseconds(200))
        try server.start()
        defer { server.stop() }

        let client = try await openStreams(1, at: socketURL)[0]
        try #require(await waitFor { !visitors.channels.isEmpty })
        let channel = visitors.channels[0]
        var lines = channel.lines.makeAsyncIterator()
        // Well past the time a request has.
        try await Task.sleep(for: .milliseconds(600))
        let long = String(repeating: "a", count: 200_000)
        client.send("one\n")
        #expect(await lines.next(isolation: #isolation) == Data("one".utf8))
        channel.send(Data(long.utf8))
        #expect(await client.line() == long)
        // What was said before the end arrives, then the end.
        channel.send(Data("last".utf8))
        channel.close()
        #expect(await client.line() == "last")
        #expect(await client.line() == nil)
        #expect(await lines.next(isolation: #isolation) == nil)
    }

    /// The room is for each Mac's ten terminals and its link twice: one that comes back has its old stream still.
    @Test func aStreamTooManyIsRefused() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let visitors = FakeVisitors()
        #expect(AppLinkListener.maxStreams == 8 * 12)
        // Fewer here, as each takes two of the descriptors all tests share.
        let server = makeServer(socketURL, lid: FakeLidControl(), visitors: visitors, verifier: FakePeerVerifier(trusted: true), maxStreams: 16)
        try server.start()
        defer { server.stop() }

        var held = try await openStreams(16, at: socketURL)
        let next = await TestClient.exchange(socketURL, linkLine)
        #expect(next.closed)
        #expect(try answer(next) == AppLinkResponse(refusal: .tooMany))
        // One that ended makes room, whichever side ended it.
        try #require(await waitFor { visitors.channels.count == 16 })
        held.removeFirst()
        visitors.channels[15].close()
        var opened = 0
        for _ in 0..<200 where opened < 2 {
            let client = try #require(await TestClient.Held.open(socketURL, linkLine))
            if await client.line() == "{}" {
                opened += 1
                held.append(client)
            } else {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        #expect(opened == 2)
        #expect(try answer(await TestClient.exchange(socketURL, linkLine)).refusal == .tooMany)
        withExtendedLifetime(held) {}
    }

    /// A terminal's place is counted from the answer on: one that finds no room, or whose command left meanwhile, gives it back.
    @Test func aTerminalThatNeverOpensLetsItsPlaceGo() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let visitors = FakeVisitors()
        let server = makeServer(socketURL, lid: FakeLidControl(), visitors: visitors, verifier: FakePeerVerifier(trusted: true), maxStreams: 0)
        try server.start()
        defer { server.stop() }
        let key = SSHKeyPair(seed: Data(0..<32))!.publicKey.fingerprint
        let call = AppLinkCall(request: .macAttach, mac: MacCall(id: "0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50", key: key, session: "chat-1"))
        let request = String(decoding: try JSONEncoder().encode(call), as: UTF8.self) + "\n"
        #expect(try answer(await TestClient.exchange(socketURL, request)) == AppLinkResponse(refusal: .tooMany))
        #expect(visitors.sessions == ["chat-1"] && visitors.terminals.isEmpty)
        #expect(await waitFor { visitors.place == nil })
    }

    @Test func streamsDoNotUseUpTheConnections() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let server = makeServer(socketURL, lid: FakeLidControl(), verifier: FakePeerVerifier(trusted: true), timeout: .seconds(30))
        try server.start()
        defer { server.stop() }

        let streams = try await openStreams(16, at: socketURL)
        // All but one of the places for requests are taken, by clients that say nothing.
        var silent: [TestClient.Held] = []
        for _ in 0..<15 { silent.append(try #require(await TestClient.Held.open(socketURL, nil))) }
        let outcome = await TestClient.exchange(socketURL, line("lid-status"))
        #expect(try answer(outcome) == AppLinkResponse(lid: FakeLidControl.sample))
        withExtendedLifetime((streams, silent)) {}
    }

    @Test func stoppingEndsTheStreams() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let visitors = FakeVisitors()
        let server = makeServer(socketURL, lid: FakeLidControl(), visitors: visitors, verifier: FakePeerVerifier(trusted: true))
        try server.start()

        let streams = try await openStreams(2, at: socketURL)
        try #require(await waitFor { visitors.channels.count == 2 })
        server.stop()
        for (client, channel) in zip(streams, visitors.channels) {
            #expect(await client.line() == nil)
            var lines = channel.lines.makeAsyncIterator()
            #expect(await lines.next(isolation: #isolation) == nil)
        }
    }

    @Test func anUntrustedPeerGetsNoStream() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let visitors = FakeVisitors()
        let server = makeServer(socketURL, lid: FakeLidControl(), visitors: visitors, verifier: FakePeerVerifier(trusted: false))
        try server.start()
        defer { server.stop() }

        let key = SSHKeyPair(seed: Data(0..<32))!.publicKey.line
        let pair = #"{"request":"mac-pair","mac":{"id":"0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50","name":"Mac mini","key":"\#(key)"}}"#
        for request in [linkLine, line("mac-hello"), pair + "\n"] {
            let outcome = await TestClient.exchange(socketURL, request)
            #expect(outcome.closed)
            #expect(outcome.data.isEmpty)
        }
        #expect(!visitors.wasTouched)
    }

    // MARK: The real signature check

    @Test func requirementsNameTheCommandAndTheApp() {
        #expect(SignedPeerVerifier.Requirement.command.text
            == "anchor apple generic and identifier \"com.appcreators.workdeck.cli\" and certificate leaf[subject.OU] = \"J55BY69CVU\"")
        #expect(SignedPeerVerifier.Requirement.app.text == HelperConstants.clientRequirement)
        for requirement in [SignedPeerVerifier.Requirement.command, .app] {
            var compiled: SecRequirement?
            #expect(SecRequirementCreateWithString(requirement.text as CFString, [], &compiled) == errSecSuccess)
        }
    }

    @Test func aRequirementThatDoesNotCompileTrustsNoOne() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let lid = FakeLidControl()
        let verifier = SignedPeerVerifier(requirement: .init(text: "not a requirement ("))
        let server = makeServer(socketURL, lid: lid, verifier: verifier)
        try server.start()
        defer { server.stop() }

        let outcome = await TestClient.exchange(socketURL, line("lid-status"))
        #expect(outcome.closed)
        #expect(outcome.data.isEmpty)
        #expect(!lid.wasTouched)
    }

    /// The test process is the app (`com.appcreators.workdeck`), not the command: refused before anything is read.
    @Test func realVerifierRefusesThisTestProcess() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let lid = FakeLidControl()
        let tmux = FakeTmuxStart()
        let server = makeServer(socketURL, lid: lid, tmux: tmux, verifier: SignedPeerVerifier(requirement: .command))
        try server.start()
        defer { server.stop() }

        let outcome = await TestClient.exchange(socketURL, line("lid-on"))
        #expect(outcome.connected)
        #expect(outcome.closed)
        #expect(outcome.data.isEmpty)
        #expect(!lid.wasTouched)
        #expect(tmux.count == 0)
    }

    /// The same check with the app's requirement passes, so the refusal above comes from the command's identifier and
    /// not from a check that fails for everyone. Runs only when the test host is signed by Workdeck's team.
    @Test(.enabled(if: TestHost.isSignedAsTheApp))
    func realVerifierAcceptsWhatItsRequirementNames() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let socketURL = AppLink.socketURL(supportDirectory: folder)
        let lid = FakeLidControl()
        let server = makeServer(
            socketURL, lid: lid, verifier: SignedPeerVerifier(requirement: .app))
        try server.start()
        defer { server.stop() }

        let outcome = await TestClient.exchange(socketURL, line("lid-status"))
        #expect(try answer(outcome) == AppLinkResponse(lid: FakeLidControl.sample))
    }
}
