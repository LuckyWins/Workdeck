import Foundation
import Security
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
    struct Outcome: Sendable {
        var connected: Bool
        var connectedAt: ContinuousClock.Instant = .now
        var data: Data
        /// The server closed the connection (end of file or reset), rather than the client giving up.
        var closed: Bool
        var closedAt: ContinuousClock.Instant
    }

    /// `endWriting` shuts the client's sending side after the request, as a client that sends no more would.
    static func exchange(_ socketURL: URL, _ request: String?, endWriting: Bool = false) async -> Outcome {
        await Task.detached {
            run(socketURL.path(percentEncoded: false), request.map { Data($0.utf8) }, endWriting: endWriting)
        }.value
    }

    private static func run(_ path: String, _ request: Data?, endWriting: Bool) -> Outcome {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var on: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var wait = timeval(tv_sec: 10, tv_usec: 0)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            return Outcome(connected: false, data: Data(), closed: false, closedAt: .now)
        }
        let connectedAt = ContinuousClock.now
        if let request {
            request.withUnsafeBytes { _ = write(descriptor, $0.baseAddress!, $0.count) }
        }
        if endWriting {
            shutdown(descriptor, SHUT_WR)
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                data.append(contentsOf: buffer[..<count])
            } else if count == 0 || errno == ECONNRESET {
                return Outcome(connected: true, connectedAt: connectedAt, data: data, closed: true, closedAt: .now)
            } else if errno != EINTR {
                // Includes the client's own 10 s receive timeout: the server never closed the connection.
                return Outcome(connected: true, connectedAt: connectedAt, data: data, closed: false, closedAt: .now)
            }
        }
    }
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
        verifier: PeerVerifying,
        timeout: Duration = .seconds(2)
    ) -> AppLinkServer {
        AppLinkServer(
            socketURL: socketURL, verifier: verifier, handler: AppLinkHandler(lid: lid, tmux: tmux.closure),
            timeout: timeout)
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

        let outcome = await TestClient.exchange(socketURL, "lid-status\n")
        #expect(outcome.connected)
        #expect(outcome.closed)
        // One JSON line.
        #expect(outcome.data.last == UInt8(ascii: "\n"))
        #expect(outcome.data.filter { $0 == UInt8(ascii: "\n") }.count == 1)
        #expect(try answer(outcome) == AppLinkResponse(lid: FakeLidControl.sample))
        #expect(verifier.count == 1)

        // A second line on the same connection is never read.
        let twice = await TestClient.exchange(socketURL, "lid-status\nlid-on\n")
        #expect(try answer(twice) == AppLinkResponse(lid: FakeLidControl.sample))
        #expect(lid.setCalls.isEmpty)
        #expect(verifier.count == 2)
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

        for request in ["lid-on\n", "start-tmux\n"] {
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
        let served = await TestClient.exchange(socketURL, "lid-status\n")
        let silent = await silentClient.value

        #expect(try answer(served) == AppLinkResponse(lid: FakeLidControl.sample))
        #expect(silent.connected)
        // Closed by the server, with nothing said, once its time was up.
        #expect(silent.closed)
        #expect(silent.data.isEmpty)
        #expect(silent.closedAt - silent.connectedAt >= .milliseconds(900))
        #expect(silent.closedAt - silent.connectedAt < .seconds(6))

        // And the next client after it.
        let next = await TestClient.exchange(socketURL, "lid-status\n")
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

        let long = "lid-on" + String(repeating: " ", count: AppLink.maxRequestBytes)
        for request in [long, long + "\n", String(repeating: "a", count: 4096)] {
            let outcome = await TestClient.exchange(socketURL, request)
            #expect(outcome.closed)
            #expect(try answer(outcome) == AppLinkResponse(error: "Unknown request."))
        }
        // A request whose line never ends runs nothing either.
        let unfinished = await TestClient.exchange(socketURL, "lid-on", endWriting: true)
        #expect(unfinished.closed)
        #expect(try answer(unfinished) == AppLinkResponse(error: "Unknown request."))
        let empty = await TestClient.exchange(socketURL, nil, endWriting: true)
        #expect(empty.closed)
        #expect(empty.data.isEmpty)
        #expect(!lid.wasTouched)
        #expect(tmux.count == 0)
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
        let outcome = await TestClient.exchange(socketURL, "lid-status\n")
        #expect(try answer(outcome) == AppLinkResponse(lid: FakeLidControl.sample))

        server.stop()
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))
        let after = await TestClient.exchange(socketURL, "lid-status\n")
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
        let outcome = await TestClient.exchange(socketURL, "lid-status\n")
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
            answer: { _ in AppLinkResponse() })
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

        let outcome = await TestClient.exchange(socketURL, "lid-status\n")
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

        let outcome = await TestClient.exchange(socketURL, "lid-on\n")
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

        let outcome = await TestClient.exchange(socketURL, "lid-status\n")
        #expect(try answer(outcome) == AppLinkResponse(lid: FakeLidControl.sample))
    }
}
