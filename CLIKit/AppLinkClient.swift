import Darwin
import Foundation

nonisolated enum AppLinkError: Error, Equatable {
    case notRunning
    case nobodyLoggedIn
    case appNotFound
    case appDidNotStart
    /// Another Mac's link is not let in.
    case refused(LinkRefusal)
    case failed(String)
    /// A Mac to add did not take the name or the password.
    case passwordRefused(String)

    /// What the command says when the app answers `Unknown request.`: it is older than the command, which sends every
    /// request as JSON (settings spec §5.7).
    static let olderApp = "This Workdeck is older than the workdeck command. Restart Workdeck, then try again."

    /// The text the command shows, for every request: an older app's `Unknown request.` becomes `olderApp`.
    var message: String {
        switch self {
        case .notRunning: "Workdeck isn't running on this Mac. Start it, then try again (open -a Workdeck)."
        case .nobodyLoggedIn: "Workdeck's chats need someone logged in at this Mac's screen (or automatic login)."
        case .appNotFound: "This workdeck isn't inside Workdeck.app."
        case .appDidNotStart: "Workdeck didn't start on this Mac. Start it there, then try again."
        case .refused: "Workdeck does not let that Mac in."
        case .failed(AppLink.unknownRequest): Self.olderApp
        case .failed(let text), .passwordRefused(let text): text
        }
    }

    /// The app's own; `nil` for an answer without one.
    init?(_ response: AppLinkResponse) {
        guard let error = response.error else { return nil }
        let text = CLIText.sanitized(error)
        self = response.isPasswordRefused == true ? .passwordRefused(text) : .failed(text)
    }
}

/// Its texts may have the name that was tried on another Mac.
nonisolated extension AppLinkError: DescribedByType {
    var type: String {
        switch self {
        case .notRunning: "notRunning"
        case .nobodyLoggedIn: "nobodyLoggedIn"
        case .appNotFound: "appNotFound"
        case .appDidNotStart: "appDidNotStart"
        case .refused: "refused"
        case .failed: "failed"
        case .passwordRefused: "passwordRefused"
        }
    }
}

/// The command's end of the app's socket (CLI spec §7.3): one JSON request line, one JSON line back (settings spec
/// §6.1). It checks that the app answers before it writes, and treats every string in the answer as untrusted text.
nonisolated struct AppLinkClient: Sendable {
    /// A lid request can wait up to 10 s for the controller, then take the switch's own path.
    nonisolated static let lidTimeout: Duration = .seconds(30)
    /// The app's tmux start waits up to 11 s.
    nonisolated static let tmuxTimeout: Duration = .seconds(15)
    nonisolated static let statusTimeout: Duration = .seconds(5)
    /// Other Macs' requests: the app asks its Mac's `sshd` for the host keys, 10 s at most.
    nonisolated static let macTimeout: Duration = .seconds(15)
    /// Diffs make long answers.
    nonisolated static let maxAnswerBytes = 1024 * 1024

    let socketURL: URL
    let wait: Duration
    let verifier: PeerVerifying
    let appBundle: URL?
    let consoleUserIsMe: @Sendable () -> Bool
    let openApp: @Sendable (URL) -> Bool
    let appIsRunning: @Sendable (URL) -> Bool

    init(
        socketURL: URL,
        wait: Duration = .seconds(10),
        verifier: PeerVerifying = SignedPeerVerifier(requirement: .app),
        appBundle: URL?,
        consoleUserIsMe: @escaping @Sendable () -> Bool,
        openApp: @escaping @Sendable (URL) -> Bool,
        appIsRunning: @escaping @Sendable (URL) -> Bool = { _ in false }
    ) {
        self.socketURL = socketURL
        self.wait = wait
        self.verifier = verifier
        self.appBundle = appBundle
        self.consoleUserIsMe = consoleUserIsMe
        self.openApp = openApp
        self.appIsRunning = appIsRunning
    }

    /// The same client from the command's environment, whose closures are `@Sendable`: the client calls them on
    /// whatever thread it runs on.
    @MainActor
    init(
        socketURL: URL,
        environment: CLIEnvironment,
        wait: Duration = .seconds(10),
        verifier: PeerVerifying = SignedPeerVerifier(requirement: .app)
    ) {
        self.init(
            socketURL: socketURL, wait: wait, verifier: verifier, appBundle: environment.appBundle,
            consoleUserIsMe: environment.consoleUserIsMe, openApp: environment.openApp)
    }

    func send(_ call: AppLinkCall, timeout: Duration) -> Result<AppLinkResponse, AppLinkError> {
        exchange(call, timeout: timeout).map { descriptor, response in
            close(descriptor)
            return response
        }
    }

    /// A connection that stays open after the app's empty answer (other Macs spec §4): all that comes and goes from then on is
    /// the caller's, who closes it.
    func openStream(_ call: AppLinkCall) -> Result<Int32, AppLinkError> {
        // Read byte by byte: the app's own first line may come right behind the answer.
        exchange(call, timeout: Self.macTimeout, chunk: 1).flatMap { descriptor, response in
            guard let refusal = response.refusal else { return .success(descriptor) }
            close(descriptor)
            return .failure(.refused(refusal))
        }
    }

    /// The app's answer and its connection, still open.
    private func exchange(
        _ call: AppLinkCall, timeout: Duration, chunk: Int = 64 * 1024
    ) -> Result<(descriptor: Int32, response: AppLinkResponse), AppLinkError> {
        guard var request = try? JSONEncoder().encode(call) else {
            return .failure(.failed("The request could not be written."))
        }
        // The app refuses a longer line; better said here than as its `Unknown request.`.
        guard request.count <= AppLink.maxRequestBytes else {
            return .failure(.failed("This request is too long for Workdeck."))
        }
        request.append(0x0A)
        let descriptor: Int32
        switch connect() {
        case .success(let value): descriptor = value
        case .failure(let error): return .failure(error)
        }
        let answer = answer(to: request, on: descriptor, timeout: timeout, chunk: chunk)
        if case .failure = answer { close(descriptor) }
        return answer.map { (descriptor, $0) }
    }

    private func answer(
        to request: Data, on descriptor: Int32, timeout: Duration, chunk: Int
    ) -> Result<AppLinkResponse, AppLinkError> {
        guard verifier.isTrusted(descriptor) else {
            return .failure(.failed("Something other than Workdeck answers on its socket."))
        }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        switch write(Array(request), to: descriptor, deadline: deadline) {
        case .done: break
        case .timedOut: return .failure(Self.timedOut)
        case .closed: return .failure(Self.closedByApp)
        }
        let line: [UInt8]
        switch readLine(from: descriptor, chunk: chunk, deadline: deadline) {
        case .success(let value): line = value
        case .failure(let error): return .failure(error)
        }
        guard var response = try? JSONDecoder().decode(AppLinkResponse.self, from: Data(line)) else {
            return .failure(.failed("Workdeck's answer was unreadable."))
        }
        if let error = AppLinkError(response) { return .failure(error) }
        if var lid = response.lid {
            lid.notice = lid.notice.map(CLIText.sanitized)
            lid.unavailable = lid.unavailable.map(CLIText.sanitized)
            response.lid = lid
        }
        return .success(response)
    }

    /// Whether the app answers: its socket accepts a connection. Starts it when it does not (`open -g`) and waits for
    /// the socket; starts nothing when nobody is logged in at the Mac's screen, nor when `appIsRunning`: `open` could bring
    /// that app forward. `starting` runs just before `open`, so the command can say why it waits.
    func ensureApp(starting: () -> Void = {}) -> Result<Void, AppLinkError> {
        if answersConnect() { return .success(()) }
        if appBundle.map(appIsRunning) != true {
            guard consoleUserIsMe() else { return .failure(.nobodyLoggedIn) }
            guard let bundle = appBundle else { return .failure(.appNotFound) }
            starting()
            guard openApp(bundle) else { return .failure(.appDidNotStart) }
        }
        let deadline = ContinuousClock.now.advanced(by: wait)
        while ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            if answersConnect() { return .success(()) }
        }
        return .failure(.appDidNotStart)
    }

    // MARK: - Socket

    static let timedOut = AppLinkError.failed("Workdeck didn't answer in time.")
    private static let closedByApp = AppLinkError.failed("Workdeck closed the connection.")
    /// How long a refused connect is retried: a busy app's backlog is full, and a stale socket file answers the same.
    private static let busyPatience: Duration = .seconds(2)

    private func answersConnect() -> Bool {
        guard case .success(let descriptor) = connect() else { return false }
        close(descriptor)
        return true
    }

    /// A connected, non-blocking socket. No socket file is `.notRunning` at once; a refused connect with the file present
    /// (a busy app, or a stale file after a crash) is retried for `busyPatience`, then also `.notRunning`.
    private func connect() -> Result<Int32, AppLinkError> {
        let deadline = ContinuousClock.now.advanced(by: Self.busyPatience)
        while true {
            let (result, code) = connectOnce()
            if case .success = result { return result }
            guard code == ECONNREFUSED || code == EAGAIN, ContinuousClock.now < deadline else { return result }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    private func connectOnce() -> (Result<Int32, AppLinkError>, Int32) {
        let path = socketURL.path(percentEncoded: false)
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            return (.failure(.failed("The socket's path is too long.")), ENAMETOOLONG)
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return (.failure(.failed("Workdeck's socket could not be opened.")), errno) }
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() { buffer[index] = byte }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 {
            let code = errno
            close(descriptor)
            return (.failure(.notRunning), code)
        }
        return (.success(descriptor), 0)
    }

    private func millisecondsLeft(until deadline: ContinuousClock.Instant) -> Int32 {
        let left = ContinuousClock.now.duration(to: deadline)
        let components = left.components
        let milliseconds = components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000
        return Int32(clamping: max(0, milliseconds))
    }

    private enum WriteOutcome { case done, timedOut, closed }

    private func write(_ bytes: [UInt8], to descriptor: Int32, deadline: ContinuousClock.Instant) -> WriteOutcome {
        var offset = 0
        while offset < bytes.count {
            let count = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress! + offset, bytes.count - offset) }
            if count > 0 {
                offset += count
            } else if count == 0 {
                // A write of a non-empty buffer never returns 0 on a socket; treat it as closed.
                return .closed
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN {
                var item = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                let left = millisecondsLeft(until: deadline)
                if left == 0 { return .timedOut }
                let ready = poll(&item, 1, left)
                if ready < 0, errno == EINTR { continue }
                if ready <= 0 { return .timedOut }
            } else {
                // EPIPE, ECONNRESET and the like: the app hung up.
                return .closed
            }
        }
        return .done
    }

    /// Reads until a newline or the end of the answer, at most `maxAnswerBytes`. Only each new chunk is searched for
    /// the newline, so a long answer is read in linear time; what follows the newline in its chunk is dropped.
    private func readLine(
        from descriptor: Int32, chunk: Int, deadline: ContinuousClock.Instant
    ) -> Result<[UInt8], AppLinkError> {
        var answer: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: chunk)
        while true {
            var item = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let left = millisecondsLeft(until: deadline)
            if left == 0 { return .failure(Self.timedOut) }
            let ready = poll(&item, 1, left)
            if ready < 0, errno == EINTR { continue }
            if ready <= 0 { return .failure(Self.timedOut) }
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0 {
                if errno == EAGAIN || errno == EINTR { continue }
                return .failure(Self.closedByApp)
            }
            if count == 0 { break }
            let chunk = buffer[0..<count]
            if let newline = chunk.firstIndex(of: 0x0A) {
                answer.append(contentsOf: chunk[..<newline])
                break
            }
            answer.append(contentsOf: chunk)
            if answer.count > Self.maxAnswerBytes { break }
        }
        if answer.count > Self.maxAnswerBytes { return .failure(.failed("Workdeck's answer was too long.")) }
        // An answer without a newline is decoded as it is when it is a complete JSON object, else it fails.
        if answer.isEmpty { return .failure(Self.closedByApp) }
        return .success(answer)
    }
}
