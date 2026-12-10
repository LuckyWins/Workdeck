import Darwin
import Foundation
import Testing
@testable import Workdeck

private struct FakeVerifier: PeerVerifying {
    let trusted: Bool
    func isTrusted(_ socket: Int32) -> Bool { trusted }
}

/// A listening socket in a short folder under /tmp (the 104-byte `sun_path` limit) answering each connection with one
/// fixed reply, and recording what it was sent.
private final class TestServer: @unchecked Sendable {
    let folder: URL
    var socketURL: URL { folder.appending(path: "s") }
    private var descriptor: Int32 = -1
    private let lock = NSLock()
    private var received: [String] = []

    var requests: [String] { lock.withLock { received } }

    init() {
        let name = String(UUID().uuidString.prefix(8))
        folder = URL(fileURLWithPath: "/tmp/wd-\(name)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func start(reply: [UInt8]) {
        let path = socketURL.path(percentEncoded: false)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in path.utf8.enumerated() { buffer[index] = byte }
        }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        listen(listener, 8)
        descriptor = listener
        Thread.detachNewThread { [self] in
            while true {
                let connection = accept(listener, nil, nil)
                if connection < 0 { return }
                var on: Int32 = 1
                setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                // Wait briefly for a request line; a connect-only probe sends none.
                var item = pollfd(fd: connection, events: Int16(POLLIN), revents: 0)
                if poll(&item, 1, 300) > 0 {
                    var buffer = [UInt8](repeating: 0, count: 256)
                    let count = read(connection, &buffer, buffer.count)
                    if count > 0 {
                        lock.withLock { received.append(String(decoding: buffer[0..<count], as: UTF8.self)) }
                        _ = reply.withUnsafeBytes { write(connection, $0.baseAddress, reply.count) }
                    }
                }
                if reply.isEmpty { Thread.sleep(forTimeInterval: 1.5) }
                close(connection)
            }
        }
    }

    func start(json: String) { start(reply: Array((json + "\n").utf8)) }

    func stop() {
        if descriptor >= 0 { close(descriptor) }
        try? FileManager.default.removeItem(at: folder)
    }
}

private func failure(_ result: Result<Void, AppLinkError>) -> AppLinkError? {
    if case .failure(let error) = result { return error }
    return nil
}

@MainActor
private func client(
    _ socketURL: URL,
    trusted: Bool = true,
    wait: Duration = .milliseconds(300),
    configure: (inout CLIEnvironment) -> Void = { _ in }
) -> AppLinkClient {
    var environment = CLIEnvironment.test()
    configure(&environment)
    return AppLinkClient(socketURL: socketURL, environment: environment, wait: wait, verifier: FakeVerifier(trusted: trusted))
}

@MainActor
struct AppLinkClientTests {
    @Test func sendWritesTheRequestAndReadsTheAnswer() throws {
        let server = TestServer()
        defer { server.stop() }
        server.start(json: #"{"lid":{"isActive":true,"isWanted":true,"needsApproval":false,"onBattery":false,"threshold":20,"thermal":"nominal"}}"#)
        let result = client(server.socketURL).send(.lidStatus, timeout: .seconds(2))
        #expect(try result.get().lid?.isActive == true)
        #expect(server.requests == ["lid-status\n"])
    }

    @Test func noSocketIsNotRunning() {
        let result = client(URL(fileURLWithPath: "/tmp/wd-none-\(UUID().uuidString.prefix(6))")).send(.lidStatus, timeout: .seconds(1))
        #expect(result == .failure(.notRunning))
    }

    @Test func anErrorAnswerBecomesFailed() {
        let server = TestServer()
        defer { server.stop() }
        server.start(json: #"{"error":"No tmux.\u001b[2J"}"#)
        let result = client(server.socketURL).send(.startTmux, timeout: .seconds(2))
        #expect(result == .failure(.failed("No tmux.[2J")))
    }

    @Test func controlCharactersInTheLidTextsAreRemoved() throws {
        let server = TestServer()
        defer { server.stop() }
        server.start(json: #"{"lid":{"isActive":false,"isWanted":false,"needsApproval":false,"unavailable":"a\u001b[31mb","onBattery":false,"threshold":20,"thermal":"nominal","notice":"x\u0007y"}}"#)
        let lid = try client(server.socketURL).send(.lidStatus, timeout: .seconds(2)).get().lid
        #expect(lid?.unavailable == "a[31mb")
        #expect(lid?.notice == "xy")
    }

    @Test func anOversizedAnswerFails() {
        let server = TestServer()
        defer { server.stop() }
        server.start(reply: Array(repeating: UInt8(ascii: "a"), count: 40_000))
        let result = client(server.socketURL).send(.lidStatus, timeout: .seconds(2))
        #expect(result == .failure(.failed("Workdeck's answer was too long.")))
    }

    @Test func aSilentServerTimesOut() {
        let server = TestServer()
        defer { server.stop() }
        server.start(reply: [])
        let result = client(server.socketURL).send(.lidStatus, timeout: .milliseconds(500))
        #expect(result == .failure(.failed("Workdeck didn't answer in time.")))
    }

    @Test func anUntrustedServerIsRefusedBeforeTheRequestIsWritten() async throws {
        let server = TestServer()
        defer { server.stop() }
        server.start(json: "{}")
        let result = client(server.socketURL, trusted: false).send(.lidOn, timeout: .seconds(2))
        #expect(result == .failure(.failed("Something other than Workdeck answers on its socket.")))
        try await Task.sleep(for: .milliseconds(500))
        #expect(server.requests.isEmpty)
    }

    @Test func ensureAppStartsTheAppAndWaitsForItsSocket() {
        let server = TestServer()
        defer { server.stop() }
        let bundle = URL(fileURLWithPath: "/Applications/Workdeck.app")
        let opened = OpenedBundles()
        let result = client(server.socketURL, wait: .seconds(5)) { environment in
            environment.appBundle = bundle
            environment.openApp = { url in
                opened.add(url)
                Thread.detachNewThread {
                    Thread.sleep(forTimeInterval: 0.5)
                    server.start(json: "{}")
                }
                return true
            }
        }.ensureApp()
        #expect(failure(result) == nil)
        #expect(opened.urls == [bundle])
    }

    @Test func ensureAppWithTheAppRunningOpensNothing() {
        let server = TestServer()
        defer { server.stop() }
        server.start(json: "{}")
        let opened = OpenedBundles()
        let result = client(server.socketURL) { environment in
            environment.appBundle = URL(fileURLWithPath: "/Applications/Workdeck.app")
            environment.openApp = { opened.add($0); return true }
        }.ensureApp()
        #expect(failure(result) == nil)
        #expect(opened.urls.isEmpty)
    }

    @Test func ensureAppWithNobodyAtTheScreenOpensNothing() {
        let server = TestServer()
        defer { server.stop() }
        let opened = OpenedBundles()
        let result = client(server.socketURL) { environment in
            environment.consoleUserIsMe = { false }
            environment.appBundle = URL(fileURLWithPath: "/Applications/Workdeck.app")
            environment.openApp = { opened.add($0); return true }
        }.ensureApp()
        #expect(failure(result) == .nobodyLoggedIn)
        #expect(opened.urls.isEmpty)
    }

    @Test func ensureAppOutsideAnAppBundle() {
        let server = TestServer()
        defer { server.stop() }
        #expect(failure(client(server.socketURL).ensureApp()) == .appNotFound)
    }

    @Test func ensureAppGivesUp() {
        let server = TestServer()
        defer { server.stop() }
        let opened = OpenedBundles()
        let result = client(server.socketURL, wait: .milliseconds(500)) { environment in
            environment.appBundle = URL(fileURLWithPath: "/Applications/Workdeck.app")
            environment.openApp = { opened.add($0); return true }
        }.ensureApp()
        #expect(failure(result) == .appDidNotStart)
        #expect(opened.urls.count == 1)
    }

    @Test func theAppBundleIsTheFirstAppFolderOfTheExecutable() {
        let executable = URL(fileURLWithPath: "/Applications/Workdeck.app/Contents/Helpers/workdeck")
        #expect(CLIEnvironment.appBundle(ofExecutable: executable)?.lastPathComponent == "Workdeck.app")
        #expect(CLIEnvironment.appBundle(ofExecutable: URL(fileURLWithPath: "/usr/local/bin/workdeck")) == nil)
    }
}

private final class OpenedBundles: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [URL] = []
    var urls: [URL] { lock.withLock { list } }
    func add(_ url: URL) { lock.withLock { list.append(url) } }
}
