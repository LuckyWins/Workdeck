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
    private var stopped = false

    var requests: [String] { lock.withLock { received } }

    init() {
        let name = String(UUID().uuidString.prefix(8))
        folder = URL(fileURLWithPath: "/tmp/wd-\(name)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// `chunks` are written one by one, `pause` apart; `listenDelay` binds the socket file first and listens later (a
    /// refused connect with the file present); `readsRequest: false` accepts and then neither reads nor answers.
    func start(chunks: [[UInt8]], pause: TimeInterval = 0, listenDelay: TimeInterval = 0, readsRequest: Bool = true) {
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
        descriptor = listener
        let reply = chunks
        Thread.detachNewThread { [self] in
            if listenDelay > 0 { Thread.sleep(forTimeInterval: listenDelay) }
            listen(listener, 8)
            defer { close(listener) }
            while !lock.withLock({ stopped }) {
                var waiting = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                if poll(&waiting, 1, 100) <= 0 { continue }
                let connection = accept(listener, nil, nil)
                if connection < 0 { continue }
                var on: Int32 = 1
                setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                // Wait briefly for a request line; a connect-only probe sends none.
                var item = pollfd(fd: connection, events: Int16(POLLIN), revents: 0)
                if !readsRequest {
                    Thread.sleep(forTimeInterval: 1.5)
                } else if poll(&item, 1, 300) > 0 {
                    var buffer = [UInt8](repeating: 0, count: 256)
                    let count = read(connection, &buffer, buffer.count)
                    if count > 0 {
                        lock.withLock { received.append(String(decoding: buffer[0..<count], as: UTF8.self)) }
                        for (index, chunk) in reply.enumerated() {
                            if index > 0, pause > 0 { Thread.sleep(forTimeInterval: pause) }
                            _ = chunk.withUnsafeBytes { write(connection, $0.baseAddress, chunk.count) }
                        }
                    }
                }
                if reply.isEmpty { Thread.sleep(forTimeInterval: 1.5) }
                close(connection)
            }
        }
    }

    func start(reply: [UInt8]) { start(chunks: reply.isEmpty ? [] : [reply]) }

    func start(json: String) { start(reply: Array((json + "\n").utf8)) }

    /// Ends the accept thread (it closes the listener) and removes the folder.
    func stop() {
        lock.withLock { stopped = true }
        try? FileManager.default.removeItem(at: folder)
    }
}

private func failure(_ result: Result<Void, AppLinkError>) -> AppLinkError? {
    if case .failure(let error) = result { return error }
    return nil
}

private func client(
    _ socketURL: URL,
    trusted: Bool = true,
    wait: Duration = .milliseconds(300),
    appBundle: URL? = nil,
    consoleUserIsMe: @escaping @Sendable () -> Bool = { true },
    openApp: @escaping @Sendable (URL) -> Bool = { _ in false },
    appIsRunning: @escaping @Sendable (URL) -> Bool = { _ in false }
) -> AppLinkClient {
    AppLinkClient(
        socketURL: socketURL, wait: wait, verifier: FakeVerifier(trusted: trusted),
        appBundle: appBundle, consoleUserIsMe: consoleUserIsMe, openApp: openApp, appIsRunning: appIsRunning)
}

private func send(_ client: AppLinkClient, _ request: AppLinkRequest, timeout: Duration) async -> Result<AppLinkResponse, AppLinkError> {
    await send(client, AppLinkCall(request), timeout: timeout)
}

private func send(_ client: AppLinkClient, _ call: AppLinkCall, timeout: Duration) async -> Result<AppLinkResponse, AppLinkError> {
    await blocking { client.send(call, timeout: timeout) }
}

private func ensure(_ client: AppLinkClient) async -> Result<Void, AppLinkError> {
    await blocking { client.ensureApp() }
}

/// Runs a blocking call off the main actor and off the cooperative pool, so its waits delay no other test.
private func blocking<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(returning: work()) }
    }
}

struct AppLinkClientTests {
    @Test func sendWritesTheRequestAndReadsTheAnswer() async throws {
        let server = TestServer()
        defer { server.stop() }
        server.start(json: #"{"lid":{"isActive":true,"isWanted":true,"needsApproval":false,"onBattery":false,"threshold":20,"thermal":"nominal"}}"#)
        let result = await send(client(server.socketURL), .lidStatus, timeout: .seconds(2))
        #expect(try result.get().lid?.isActive == true)
        #expect(server.requests == [#"{"request":"lid-status"}"# + "\n"])
    }

    @Test func aCallIsSentAsOneJSONLine() async throws {
        let server = TestServer()
        defer { server.stop() }
        server.start(json: "{}")
        let call = AppLinkCall(request: .set, setting: .batteryFloor, value: .int(25))
        _ = await send(client(server.socketURL), call, timeout: .seconds(2))
        let sent = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(sent.hasSuffix("\n"))
        #expect(sent.filter { $0 == "\n" }.count == 1)
        #expect(try JSONDecoder().decode(AppLinkCall.self, from: Data(sent.utf8)) == call)
    }

    /// Diffs make long answers: one of 900 KB is read whole.
    @Test func aLongAnswerIsRead() async throws {
        let server = TestServer()
        defer { server.stop() }
        let notice = String(repeating: "0123456789", count: 90_000)
        server.start(json: #"{"lid":{"isActive":true,"isWanted":true,"needsApproval":false,"onBattery":false,"threshold":20,"thermal":"nominal","notice":""# + notice + #""}}"#)
        let result = await send(client(server.socketURL), .lidStatus, timeout: .seconds(5))
        #expect(try result.get().lid?.notice == notice)
    }

    @Test func noSocketIsNotRunning() async {
        let result = await send(client(URL(fileURLWithPath: "/tmp/wd-none-\(UUID().uuidString.prefix(6))")), .lidStatus,
                                timeout: .seconds(1))
        #expect(result == .failure(.notRunning))
    }

    /// A request the app would refuse for its length fails before the socket is even tried: with no socket there, the
    /// answer is the length and not `notRunning`; with the app there, nothing is written to it.
    @Test func anOversizedRequestFailsWithoutConnecting() async throws {
        let tooLong = AppLinkCall(request: .accountAdd, name: String(repeating: "a", count: 1100))
        let missing = URL(fileURLWithPath: "/tmp/wd-none-\(UUID().uuidString.prefix(6))")
        #expect(await send(client(missing), tooLong, timeout: .seconds(1))
            == .failure(.failed("This request is too long for Workdeck.")))

        let server = TestServer()
        defer { server.stop() }
        server.start(json: "{}")
        #expect(await send(client(server.socketURL), tooLong, timeout: .seconds(1))
            == .failure(.failed("This request is too long for Workdeck.")))
        try await Task.sleep(for: .milliseconds(500))
        #expect(server.requests.isEmpty)

        // The cap is the app's: a line of exactly `maxRequestBytes`, without its newline, still goes out.
        let base = try JSONEncoder().encode(AppLinkCall(request: .accountAdd, name: "")).count
        let atTheCap = AppLinkCall(request: .accountAdd, name: String(repeating: "a", count: AppLink.maxRequestBytes - base))
        #expect(try JSONEncoder().encode(atTheCap).count == AppLink.maxRequestBytes)
        #expect(await send(client(missing), atTheCap, timeout: .seconds(1)) == .failure(.notRunning))
        var overTheCap = atTheCap
        overTheCap.name! += "a"
        #expect(await send(client(missing), overTheCap, timeout: .seconds(1))
            == .failure(.failed("This request is too long for Workdeck.")))
    }

    @Test func anErrorAnswerBecomesFailed() async {
        let server = TestServer()
        defer { server.stop() }
        server.start(json: #"{"error":"No tmux.\u001b[2J"}"#)
        let result = await send(client(server.socketURL), .startTmux, timeout: .seconds(2))
        #expect(result == .failure(.failed("No tmux.[2J")))
    }

    @Test func controlCharactersInTheLidTextsAreRemoved() async throws {
        let server = TestServer()
        defer { server.stop() }
        server.start(json: #"{"lid":{"isActive":false,"isWanted":false,"needsApproval":false,"unavailable":"a\u001b[31mb","onBattery":false,"threshold":20,"thermal":"nominal","notice":"x\u0007y"}}"#)
        let lid = try await send(client(server.socketURL), .lidStatus, timeout: .seconds(2)).get().lid
        #expect(lid?.unavailable == "a[31mb")
        #expect(lid?.notice == "xy")
    }

    @Test func anOversizedAnswerFails() async {
        #expect(AppLinkClient.maxAnswerBytes == 1024 * 1024)
        // Well-formed but for its length, with and without its newline.
        let error = String(repeating: "a", count: AppLinkClient.maxAnswerBytes)
        for reply in [#"{"error":""# + error + #""}"# + "\n", String(repeating: "a", count: AppLinkClient.maxAnswerBytes + 1)] {
            let server = TestServer()
            defer { server.stop() }
            server.start(reply: Array(reply.utf8))
            let result = await send(client(server.socketURL), .lidStatus, timeout: .seconds(5))
            #expect(result == .failure(.failed("Workdeck's answer was too long.")))
        }
    }

    @Test func aSilentServerTimesOut() async {
        let server = TestServer()
        defer { server.stop() }
        server.start(reply: [])
        let result = await send(client(server.socketURL), .lidStatus, timeout: .milliseconds(500))
        #expect(result == .failure(.failed("Workdeck didn't answer in time.")))
    }

    @Test func aBusyServerIsWaitedForNotTakenForNotRunning() async throws {
        let server = TestServer()
        defer { server.stop() }
        server.start(chunks: [Array(#"{"lid":null}"#.utf8) + [0x0A]], listenDelay: 0.6)
        let result = await send(client(server.socketURL), .lidStatus, timeout: .seconds(2))
        #expect(throws: Never.self) { try result.get() }
    }

    @Test func ensureAppWaitsForABusyAppWithoutOpeningIt() async {
        let server = TestServer()
        defer { server.stop() }
        server.start(chunks: [], listenDelay: 0.6)
        let opened = OpenedBundles()
        let result = await ensure(client(server.socketURL,
            appBundle: URL(fileURLWithPath: "/Applications/Workdeck.app"),
            openApp: { opened.add($0); return true }))
        #expect(failure(result) == nil)
        #expect(opened.urls.isEmpty)
    }

    @Test func aFailedOpenIsAppDidNotStartAtOnce() async {
        let folder = "/tmp/wd-none-\(UUID().uuidString.prefix(6))"
        let started = ContinuousClock.now
        let result = await ensure(client(URL(fileURLWithPath: folder), wait: .seconds(60),
            appBundle: URL(fileURLWithPath: "/Applications/Workdeck.app"),
            openApp: { _ in false }))
        #expect(failure(result) == .appDidNotStart)
        #expect(ContinuousClock.now - started < .seconds(30))
    }

    @Test func anAnswerSplitAcrossTwoWritesIsJoined() async throws {
        let server = TestServer()
        defer { server.stop() }
        server.start(chunks: [Array(#"{"lid":{"isActive":true,"isWanted":true,"#.utf8), Array(("\"needsApproval\":false,\"onBattery\":false,\"threshold\":20,\"thermal\":\"nominal\"}}\n").utf8)], pause: 0.2)
        #expect(try await send(client(server.socketURL), .lidStatus, timeout: .seconds(2)).get().lid?.threshold == 20)
    }

    @Test func aCompleteAnswerWithoutANewlineIsDecoded() async throws {
        let server = TestServer()
        defer { server.stop() }
        server.start(reply: Array(#"{"error":"nope"}"#.utf8))
        let result = await send(client(server.socketURL), .lidStatus, timeout: .seconds(2))
        #expect(result == .failure(.failed("nope")))
    }

    @Test func anIncompleteAnswerWithoutANewlineFails() async {
        let server = TestServer()
        defer { server.stop() }
        server.start(reply: Array(#"{"error":"no"#.utf8))
        let result = await send(client(server.socketURL), .lidStatus, timeout: .seconds(2))
        #expect(result == .failure(.failed("Workdeck's answer was unreadable.")))
    }

    @Test func aServerThatClosesWithoutAnAnswerIsClosed() async {
        let server = TestServer()
        defer { server.stop() }
        // Reads the request, writes nothing, hangs up.
        server.start(chunks: [[]])
        let result = await send(client(server.socketURL), .lidStatus, timeout: .seconds(2))
        #expect(result == .failure(.failed("Workdeck closed the connection.")))
    }

    @Test func aServerThatNeverReadsIsBoundedByTheTimeout() async {
        let server = TestServer()
        defer { server.stop() }
        server.start(chunks: [[0x7B]], readsRequest: false)
        let started = ContinuousClock.now
        let result = await send(client(server.socketURL), .lidStatus, timeout: .milliseconds(400))
        #expect(result == .failure(.failed("Workdeck didn't answer in time.")))
        // Well under what a hang would take; a loaded machine can be slow to return.
        #expect(ContinuousClock.now - started < .seconds(20))
    }

    @Test func anUntrustedServerIsRefusedBeforeTheRequestIsWritten() async throws {
        let server = TestServer()
        defer { server.stop() }
        server.start(json: "{}")
        let result = await send(client(server.socketURL, trusted: false), .lidOn, timeout: .seconds(2))
        #expect(result == .failure(.failed("Something other than Workdeck answers on its socket.")))
        try await Task.sleep(for: .milliseconds(500))
        #expect(server.requests.isEmpty)
    }

    @Test func ensureAppStartsTheAppAndWaitsForItsSocket() async {
        let server = TestServer()
        defer { server.stop() }
        let bundle = URL(fileURLWithPath: "/Applications/Workdeck.app")
        let opened = OpenedBundles()
        let result = await ensure(client(server.socketURL, wait: .seconds(5),
            appBundle: bundle,
            openApp: { url in
                opened.add(url)
                Thread.detachNewThread {
                    Thread.sleep(forTimeInterval: 0.5)
                    server.start(json: "{}")
                }
                return true
            }))
        #expect(failure(result) == nil)
        #expect(opened.urls == [bundle])
    }

    /// `starting` runs once, just before the app is opened, and never while it answers.
    @Test func ensureAppSaysWhenItStartsTheApp() async {
        let server = TestServer()
        defer { server.stop() }
        let bundle = URL(fileURLWithPath: "/Applications/Workdeck.app")
        let started = LockedValue(0)
        let missing = client(server.socketURL, wait: .milliseconds(300), appBundle: bundle, openApp: { _ in true })
        _ = await blocking { missing.ensureApp(starting: { started.value += 1 }) }
        #expect(started.value == 1)
        server.start(json: "{}")
        _ = await blocking { missing.ensureApp(starting: { started.value += 1 }) }
        #expect(started.value == 1)
    }

    @Test func ensureAppWithTheAppRunningOpensNothing() async {
        let server = TestServer()
        defer { server.stop() }
        server.start(json: "{}")
        let opened = OpenedBundles()
        let result = await ensure(client(server.socketURL,
            appBundle: URL(fileURLWithPath: "/Applications/Workdeck.app"),
            openApp: { opened.add($0); return true }))
        #expect(failure(result) == nil)
        #expect(opened.urls.isEmpty)
    }

    /// One that is starting, or whose socket went for a moment: opening it again would bring it forward.
    @Test func ensureAppOnlyWaitsForAnAppThatRuns() async {
        let server = TestServer()
        defer { server.stop() }
        let bundle = URL(fileURLWithPath: "/Applications/Workdeck.app")
        let opened = OpenedBundles()
        let asked = OpenedBundles()
        let late = client(server.socketURL, wait: .milliseconds(500), appBundle: bundle, consoleUserIsMe: { false },
                          openApp: { opened.add($0); return true }, appIsRunning: { asked.add($0); return true })
        #expect(failure(await blocking { late.ensureApp(starting: { Issue.record("said to start") }) }) == .appDidNotStart)
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.3)
            server.start(json: "{}")
        }
        #expect(failure(await ensure(late)) == nil)
        #expect(opened.urls.isEmpty)
        #expect(asked.urls == [bundle, bundle])
    }

    /// The tests run in Workdeck itself.
    @Test func aRunningAppIsFoundByItsProgram() {
        #expect(CLIEnvironment.isRunning(Bundle.main.bundleURL))
        #expect(!CLIEnvironment.isRunning(makeTemporaryDirectory().appending(path: "Workdeck.app")))
    }

    @Test func ensureAppWithNobodyAtTheScreenOpensNothing() async {
        let server = TestServer()
        defer { server.stop() }
        let opened = OpenedBundles()
        let result = await ensure(client(server.socketURL,
            appBundle: URL(fileURLWithPath: "/Applications/Workdeck.app"),
            consoleUserIsMe: { false },
            openApp: { opened.add($0); return true }))
        #expect(failure(result) == .nobodyLoggedIn)
        #expect(opened.urls.isEmpty)
    }

    @Test func ensureAppOutsideAnAppBundle() async {
        let server = TestServer()
        defer { server.stop() }
        #expect(failure(await ensure(client(server.socketURL))) == .appNotFound)
    }

    @Test func ensureAppGivesUp() async {
        let server = TestServer()
        defer { server.stop() }
        let opened = OpenedBundles()
        let result = await ensure(client(server.socketURL, wait: .milliseconds(500),
            appBundle: URL(fileURLWithPath: "/Applications/Workdeck.app"),
            openApp: { opened.add($0); return true }))
        #expect(failure(result) == .appDidNotStart)
        #expect(opened.urls.count == 1)
    }

    /// `open -g` runs with a clean environment, as the installer's `clean_env`: an app opened from a shell gets that
    /// shell's variables (an SSH session's, an agent's), and Workdeck hands its environment on to the chats in its tmux.
    @Test func theAppIsOpenedWithACleanEnvironment() {
        let bundle = URL(fileURLWithPath: "/Applications/Workdeck.app")
        let process = CLIEnvironment.openProcess(bundle, home: "/Users/me", user: "me")
        #expect(process.executableURL?.path == "/usr/bin/open")
        #expect(process.arguments == ["-g", bundle.path(percentEncoded: false)])
        #expect(process.environment == ["HOME": "/Users/me", "USER": "me", "LOGNAME": "me", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"])

        // For another Mac it says so: no window, and nothing comes forward.
        let quiet = CLIEnvironment.openProcess(bundle, arguments: [AppLink.backgroundArgument], home: "/Users/me", user: "me")
        #expect(quiet.arguments == ["-g", bundle.path(percentEncoded: false), "--args", "--background"])
        #expect(quiet.environment == process.environment)
    }

    /// The app's first line comes right behind its answer, in one piece with it.
    @Test func aStreamLosesNothingAfterTheAnswer() async throws {
        let server = TestServer()
        defer { server.stop() }
        server.start(json: "{}\nhello")
        let stream = client(server.socketURL)
        let descriptor = try await blocking { stream.openStream(AppLinkCall(.macLink)) }.get()
        defer { close(descriptor) }
        let text = await blocking {
            var text = "", byte: UInt8 = 0
            while byte != UInt8(ascii: "\n") {
                var item = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                guard poll(&item, 1, 5000) > 0, read(descriptor, &byte, 1) == 1 else { break }
                text.unicodeScalars.append(UnicodeScalar(byte))
            }
            return text
        }
        #expect(text == "hello\n")
        #expect(server.requests == [#"{"request":"mac-link"}"# + "\n"])
    }

    @Test func aRefusedStreamSaysWhy() async {
        let server = TestServer()
        defer { server.stop() }
        server.start(json: #"{"refusal":"too-many"}"#)
        let stream = client(server.socketURL)
        #expect(await blocking { stream.openStream(AppLinkCall(.macLink)) } == .failure(.refused(.tooMany)))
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
