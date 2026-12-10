import Darwin
import Foundation

nonisolated enum AppLinkError: Error, Equatable {
    case notRunning
    case nobodyLoggedIn
    case appNotFound
    case appDidNotStart
    case failed(String)

    var message: String {
        switch self {
        case .notRunning: "Workdeck isn't running on this Mac. Start it, then try again (open -a Workdeck)."
        case .nobodyLoggedIn: "Workdeck's chats need someone logged in at this Mac's screen (or automatic login)."
        case .appNotFound: "This workdeck isn't inside Workdeck.app."
        case .appDidNotStart: "Workdeck didn't start on this Mac. Start it there, then try again."
        case .failed(let text): text
        }
    }
}

/// The command's end of the app's socket (CLI spec §7.3): one request line, one JSON line back. It checks that the app
/// answers before it writes, and treats every string in the answer as untrusted text.
struct AppLinkClient {
    /// A lid request can wait up to 10 s for the controller, then take the switch's own path.
    nonisolated static let lidTimeout: Duration = .seconds(30)
    /// The app's tmux start waits up to 11 s.
    nonisolated static let tmuxTimeout: Duration = .seconds(15)
    nonisolated static let statusTimeout: Duration = .seconds(5)
    nonisolated static let maxAnswerBytes = 16 * 1024

    let socketURL: URL
    let environment: CLIEnvironment
    let wait: Duration
    let verifier: PeerVerifying

    init(
        socketURL: URL,
        environment: CLIEnvironment,
        wait: Duration = .seconds(10),
        verifier: PeerVerifying = SignedPeerVerifier(requirement: .app)
    ) {
        self.socketURL = socketURL
        self.environment = environment
        self.wait = wait
        self.verifier = verifier
    }

    func send(_ request: AppLinkRequest, timeout: Duration) -> Result<AppLinkResponse, AppLinkError> {
        let descriptor: Int32
        switch connect() {
        case .success(let value): descriptor = value
        case .failure(let error): return .failure(error)
        }
        defer { close(descriptor) }

        guard verifier.isTrusted(descriptor) else {
            return .failure(.failed("Something other than Workdeck answers on its socket."))
        }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        guard write(Array((request.rawValue + "\n").utf8), to: descriptor, deadline: deadline) else {
            return .failure(Self.timedOut)
        }
        let line: [UInt8]
        switch readLine(from: descriptor, deadline: deadline) {
        case .success(let value): line = value
        case .failure(let error): return .failure(error)
        }
        guard var response = try? JSONDecoder().decode(AppLinkResponse.self, from: Data(line)) else {
            return .failure(.failed("Workdeck's answer was unreadable."))
        }
        if let error = response.error { return .failure(.failed(CLIText.sanitized(error))) }
        if var lid = response.lid {
            lid.notice = lid.notice.map(CLIText.sanitized)
            lid.unavailable = lid.unavailable.map(CLIText.sanitized)
            response.lid = lid
        }
        return .success(response)
    }

    /// Whether the app answers: its socket accepts a connection. Starts it when it does not (`open -g`) and waits for
    /// the socket; starts nothing when nobody is logged in at the Mac's screen.
    func ensureApp() -> Result<Void, AppLinkError> {
        if answersConnect() { return .success(()) }
        guard environment.consoleUserIsMe() else { return .failure(.nobodyLoggedIn) }
        guard let bundle = environment.appBundle else { return .failure(.appNotFound) }
        _ = environment.openApp(bundle)
        let deadline = ContinuousClock.now.advanced(by: wait)
        while ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            if answersConnect() { return .success(()) }
        }
        return .failure(.appDidNotStart)
    }

    // MARK: - Socket

    private static let timedOut = AppLinkError.failed("Workdeck didn't answer in time.")

    private func answersConnect() -> Bool {
        guard case .success(let descriptor) = connect() else { return false }
        close(descriptor)
        return true
    }

    /// A connected, non-blocking socket; `.notRunning` when nothing listens.
    private func connect() -> Result<Int32, AppLinkError> {
        let path = socketURL.path(percentEncoded: false)
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            return .failure(.failed("The socket's path is too long."))
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return .failure(.failed("Workdeck's socket could not be opened.")) }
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
            close(descriptor)
            return .failure(.notRunning)
        }
        return .success(descriptor)
    }

    private func millisecondsLeft(until deadline: ContinuousClock.Instant) -> Int32 {
        let left = ContinuousClock.now.duration(to: deadline)
        let components = left.components
        let milliseconds = components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000
        return Int32(clamping: max(0, milliseconds))
    }

    private func write(_ bytes: [UInt8], to descriptor: Int32, deadline: ContinuousClock.Instant) -> Bool {
        var offset = 0
        while offset < bytes.count {
            let count = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress! + offset, bytes.count - offset) }
            if count > 0 {
                offset += count
            } else if count < 0, errno == EAGAIN || errno == EINTR {
                var item = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                let left = millisecondsLeft(until: deadline)
                if left == 0 || poll(&item, 1, left) <= 0 { return false }
            } else {
                return false
            }
        }
        return true
    }

    /// Reads until a newline or the end of the answer, at most `maxAnswerBytes`.
    private func readLine(from descriptor: Int32, deadline: ContinuousClock.Instant) -> Result<[UInt8], AppLinkError> {
        var answer: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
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
                return .failure(.failed("Workdeck's answer was unreadable."))
            }
            if count == 0 { break }
            answer.append(contentsOf: buffer[0..<count])
            if let newline = answer.firstIndex(of: 0x0A) {
                answer.removeSubrange(newline...)
                break
            }
            if answer.count > Self.maxAnswerBytes { break }
        }
        if answer.count > Self.maxAnswerBytes { return .failure(.failed("Workdeck's answer was too long.")) }
        return .success(answer)
    }
}
