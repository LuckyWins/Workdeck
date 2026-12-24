import Darwin
import Foundation

/// `workdeck remote`: what `sshd` runs here for another Mac (other Macs spec §4, §5). Its output is the link and nothing else:
/// a message that says why not, or this Mac's hello and what follows it. Asked for a chat's terminal, it is the tmux client's.
nonisolated struct RemoteRunner: Sendable {
    /// `nil`: something that may not be asked for.
    let command: RemoteCommand?
    let client: AppLinkClient
    let input: Int32
    let output: Int32
    /// How long the key to let in is waited for: an invitation's own life. One who only holds the connection open leaves nothing
    /// running here.
    let pairingLimit: Duration
    let tmux: URL?
    /// Workdeck's server's; only tests name their own.
    let socketName: String

    /// Before the first message: what the login shell printed may have left a line open.
    private static let opening = Data(("\n" + LinkLine.marker).utf8)

    @MainActor
    init(
        _ arguments: [String], environment: CLIEnvironment, verifier: PeerVerifying = SignedPeerVerifier(requirement: .app),
        input: Int32 = STDIN_FILENO, output: Int32 = STDOUT_FILENO,
        pairingLimit: Duration = .seconds(600), socketName: String = WorkdeckTmux.socketName
    ) {
        command = .read(arguments: arguments, wish: environment.variables["SSH_ORIGINAL_COMMAND"])
        client = AppLinkClient(
            socketURL: AppLink.socketURL(supportDirectory: environment.paths.supportDirectory), verifier: verifier,
            appBundle: environment.appBundle, consoleUserIsMe: environment.consoleUserIsMe, openApp: environment.openAppInBackground,
            appIsRunning: environment.appIsRunning)
        self.input = input
        self.output = output
        self.pairingLimit = pairingLimit
        tmux = environment.tmux
        self.socketName = socketName
    }

    /// Blocks until it is over. The exit code: 1 after a refusal.
    func run() -> Int32 {
        // Writing to a Mac that left is an error then, not a signal that ends the command.
        _ = fcntl(output, F_SETNOSIGPIPE, 1)
        switch command {
        case .link(let id, let key, let startsApp): return link(id, key: key, startsApp: startsApp)
        case .attach(let id, let key, let session): return attach(id, key: key, session: session)
        case .pair(let invitation): return pair(invitation)
        case nil: return refuse(.failed)
        }
    }

    private func link(_ id: MacID, key: String, startsApp: Bool) -> Int32 {
        if startsApp, case .failure(let error) = client.ensureApp() { return refuse(error.refusal) }
        switch client.openStream(AppLinkCall(request: .macLink, mac: MacCall(id: id.text, key: key))) {
        case .success(let socket):
            // The app's first line is its hello, so the marker goes before what it sends.
            LinkRelay(input: input, output: output, socket: socket).run(opening: Self.opening)
            close(socket)
            return 0
        case .failure(let error):
            return refuse(error.refusal)
        }
    }

    /// The app says whether, and ends the terminal by closing the connection. Like a link it never starts the app.
    private func attach(_ id: MacID, key: String, session: String) -> Int32 {
        guard isatty(input) == 1, isatty(output) == 1, let tmux else { return turnAway(.failed) }
        switch client.openStream(AppLinkCall(request: .macAttach, mac: MacCall(id: id.text, key: key, session: session))) {
        case .success(let socket):
            defer { close(socket) }
            let command = WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.attach(name: session), socketName: socketName)
            return RemoteTerminal(input: input, output: output, socket: socket).run(command) ?? turnAway(.failed)
        case .failure(let error):
            return turnAway(error.refusal)
        }
    }

    /// A pane shows this as it is, so it is a line to read and no message.
    private func turnAway(_ refusal: LinkRefusal) -> Int32 {
        put(Data((refusal == .noSession ? "Not in Workdeck's tmux any more.\n" : "Workdeck does not let this Mac in.\n").utf8))
        return 1
    }

    private func pair(_ invitation: String?) -> Int32 {
        if case .failure(let error) = client.ensureApp() { return refuse(error.refusal) }
        switch client.send(AppLinkCall(.macHello), timeout: AppLinkClient.macTimeout) {
        case .success(let answer):
            guard let hello = answer.hello else { return refuse(.failed) }
            say(.hello(hello))
        case .failure(let error):
            return refuse(error.refusal)
        }
        // Whoever is asked there may take their time, or decide against it.
        let limit = ContinuousClock.now + pairingLimit
        guard let line = readLine(until: limit) else {
            return .now < limit ? 0 : refuse(invitation == nil ? .failed : .invitationEnded, isFirst: false)
        }
        guard line.count <= AppLink.maxRequestBytes, case .ask(let id, let request)? = LinkMessage(line: line) else {
            return refuse(.failed, isFirst: false)
        }
        guard case .pair(let mac) = request else {
            say(.answer(id: id, .unknownRequest), isFirst: false)
            return 1
        }
        let call = AppLinkCall(request: .macPair, mac: MacCall(
            id: mac.id.text, name: mac.name, key: mac.key.line, invitation: invitation))
        switch client.send(call, timeout: AppLinkClient.macTimeout) {
        case .success(let answer):
            if let refusal = answer.refusal { return refuse(refusal, isFirst: false) }
            say(.answer(id: id, .done), isFirst: false)
            return 0
        case .failure(let error):
            return refuse(error.refusal, isFirst: false)
        }
    }

    private func refuse(_ refusal: LinkRefusal, isFirst: Bool = true) -> Int32 {
        say(.refused(refusal), isFirst: isFirst)
        return 1
    }

    /// A Mac that left hears nothing: that shows as its input ends.
    private func say(_ message: LinkMessage, isFirst: Bool = true) {
        put((isFirst ? Self.opening : Data()) + message.line + Data("\n".utf8))
    }

    private func put(_ bytes: Data) {
        var bytes = bytes
        while output.take(&bytes), !bytes.isEmpty {
            var room = pollfd(fd: output, events: Int16(POLLOUT), revents: 0)
            poll(&room, 1, -1)
        }
    }

    /// The other Mac's one line; `nil` when it left without one, or none was whole by `limit`. Longer
    /// than a request may be, it is cut a byte past that.
    private func readLine(until limit: ContinuousClock.Instant) -> Data? {
        var line = Data()
        while line.count <= AppLink.maxRequestBytes {
            guard .now < limit else { return nil }
            var ready = pollfd(fd: input, events: Int16(POLLIN), revents: 0)
            // Read only when something is there: the descriptor may block. Rounded up, or the last moment would be spent asking.
            guard poll(&ready, 1, Int32((limit - .now) / .milliseconds(1)) + 1) > 0 else { continue }
            guard let bytes = input.bytes(upTo: AppLink.maxRequestBytes + 1 - line.count) else { return nil }
            line += bytes
            if let end = line.firstIndex(of: UInt8(ascii: "\n")) { return line[..<end] }
        }
        return line
    }
}

private nonisolated extension AppLinkError {
    /// As the other Mac is told.
    var refusal: LinkRefusal {
        switch self {
        case .refused(let refusal): refusal
        case .notRunning, .appDidNotStart: .notRunning
        case .nobodyLoggedIn: .nobodyLoggedIn
        case .appNotFound: .notInstalled
        case .failed, .passwordRefused: .failed
        }
    }
}

/// A link's bytes, passed both ways between the connection and the app's socket until either side ends. They are the two apps'
/// lines, and nothing here reads them.
nonisolated struct LinkRelay {
    /// Each way.
    static let bufferSize = 64 * 1024
    /// Once one side has left: what it said before that still goes through, for this long at most.
    var lastWordsLimit: Duration = .seconds(5)

    let input: Int32
    let output: Int32
    let socket: Int32

    /// `opening` goes out before anything the app sends.
    func run(opening: Data) {
        let flags = [input, output, socket].map { ($0, fcntl($0, F_GETFL)) }
        for (descriptor, flag) in flags { _ = fcntl(descriptor, F_SETFL, flag | O_NONBLOCK) }
        // By hand it is a terminal's, which the shell goes on using.
        defer { for (descriptor, flag) in flags { _ = fcntl(descriptor, F_SETFL, flag) } }

        // -1 once there is no use for it: `poll` passes over that.
        var (input, output) = (input, output)
        var toApp = Data(), toThere = opening
        /// Set as the first side leaves.
        var limit: ContinuousClock.Instant?
        while limit.map({ .now < $0 }) ?? true {
            // A side is read only once what it sent before is out, so a slow one holds up the other and not the processor. One
            // that is not read meanwhile is still watched for its end: macOS tells of that when asked for POLLHUP alone.
            let end = limit == nil ? POLLHUP : 0
            var sides = [
                pollfd(fd: input, events: Int16(toApp.isEmpty ? POLLIN : end), revents: 0),
                pollfd(fd: output, events: Int16(toThere.isEmpty ? end : POLLOUT), revents: 0),
                pollfd(fd: socket, events: Int16((toThere.isEmpty && output >= 0 ? POLLIN : end) | (toApp.isEmpty ? 0 : POLLOUT)), revents: 0),
            ]
            let ready = poll(&sides, nfds_t(sides.count), wait(until: limit, isIdle: toApp.isEmpty && toThere.isEmpty))
            if ready < 0 && errno == EINTR || ready == 0 && limit == nil { continue }
            guard ready > 0 else { return }

            var hasLeft = sides.contains { $0.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 }
            if toApp.isEmpty, sides[0].revents != 0 {
                guard let bytes = input.bytes(upTo: Self.bufferSize) else { return }
                toApp = bytes
            }
            if toThere.isEmpty, output >= 0, sides[2].revents != 0 {
                guard let bytes = socket.bytes(upTo: Self.bufferSize) else { return }
                toThere = bytes
            }
            // The app may be gone and its last words still wait to be read; the same the other way round.
            if !socket.take(&toApp) { (input, toApp, hasLeft) = (-1, Data(), true) }
            if !output.take(&toThere) { (output, toThere, hasLeft) = (-1, Data(), true) }
            if hasLeft, limit == nil { limit = .now + lastWordsLimit }
        }
    }

    /// In milliseconds. While something waits to go out, each second: an end that comes after unread bytes shows only to a new
    /// `poll`. After an end with nothing on its way, only what is there already counts.
    private func wait(until limit: ContinuousClock.Instant?, isIdle: Bool) -> Int32 {
        guard let limit else { return isIdle ? -1 : 1000 }
        return isIdle ? 0 : Int32(max(.zero, limit - .now) / .milliseconds(1))
    }
}

/// The tmux client on the terminal `sshd` made for this command, for as long as the app holds the connection. Only the client
/// ends with it: its session goes on.
nonisolated struct RemoteTerminal {
    /// What a client that is told to end has for it, before it is killed: a removed Mac's are over within a second (spec §5).
    var endLimit: Duration = .seconds(1)
    /// How this command is told that nobody is there any more: `sshd` hangs up as its connection breaks.
    var hangUps = [SIGHUP, SIGTERM]

    let input: Int32
    let output: Int32
    let socket: Int32

    /// The client's exit code; `nil` when it did not start.
    func run(_ arguments: [String]) -> Int32? {
        guard let path = arguments.first else { return nil }
        let events = kqueue()
        guard events >= 0 else { return nil }
        defer { close(events) }
        // Watched before they are ignored, so that none is missed. Until then a hang-up ends this command, and no client is there.
        // `EV_CLEAR` tells of each thing once: the connection stays at its end while the client is waited for.
        for (number, filter) in hangUps.map({ ($0, EVFILT_SIGNAL) }) + [(socket, EVFILT_READ)] {
            guard watch(number, filter, in: events) else { return nil }
        }
        // Ctrl-C and Ctrl-\ are the client's. `SIGTTOU` would stop this command as it gives the terminal's mode back.
        var ignore = sigaction()
        ignore.__sigaction_u = __sigaction_u(__sa_handler: SIG_IGN)
        let former = (hangUps + [SIGINT, SIGQUIT, SIGTTOU]).map { number in
            var action = sigaction()
            sigaction(number, &ignore, &action)
            return (number, action)
        }
        defer {
            for (number, action) in former {
                var action = action
                sigaction(number, &action, nil)
            }
        }
        // One that is killed leaves the terminal as it had it.
        var mode = termios()
        let hasMode = tcgetattr(input, &mode) == 0
        defer { if hasMode { tcsetattr(input, TCSANOW, &mode) } }

        guard let client = HereLauncher.spawn(path, arguments, on: (input, output)) else { return nil }
        // One that has ended already cannot be watched any more.
        if watch(client, EVFILT_PROC, NOTE_EXIT, in: events) { waitForEnd(of: client, events) }
        // Only here is it reaped, so no signal above could reach another process under its number.
        var status: Int32 = 0
        while waitpid(client, &status, 0) < 0 {
            guard errno == EINTR else { return nil }
        }
        return HereLauncher.exitStatus(status)
    }

    /// Until the client ends by itself or, once nobody is there or the app let go, by a signal.
    private func waitForEnd(of client: pid_t, _ events: Int32) {
        /// Set as the client is told to end.
        var limit: ContinuousClock.Instant?
        while true {
            var event = Darwin.kevent()
            let count: Int32
            if let limit {
                var left = timespec(max(.zero, limit - .now))
                count = kevent(events, nil, 0, &event, 1, &left)
            } else {
                count = kevent(events, nil, 0, &event, 1, nil)
            }
            if count < 0, errno == EINTR { continue }
            // Its time is over, or nothing would tell of an end any more.
            guard count > 0 else {
                kill(client, SIGKILL)
                return
            }
            if event.filter == Int16(EVFILT_PROC) { return }
            // The app says nothing on the connection: only its end counts.
            if event.filter == Int16(EVFILT_READ), event.flags & UInt16(EV_EOF) == 0 { continue }
            if limit == nil {
                kill(client, SIGHUP)
                limit = .now + endLimit
            }
        }
    }

    private func watch(_ number: Int32, _ filter: Int32, _ notes: UInt32 = 0, in events: Int32) -> Bool {
        var change = Darwin.kevent(ident: UInt(number), filter: Int16(filter), flags: UInt16(EV_ADD | EV_CLEAR), fflags: notes, data: 0, udata: nil)
        return kevent(events, &change, 1, nil, 0, nil) == 0
    }
}

/// A descriptor's two calls, whether it blocks or not.
private nonisolated extension Int32 {
    /// What is there now, which may be nothing; `nil` at its end.
    func bytes(upTo count: Int) -> Data? {
        var buffer = [UInt8](repeating: 0, count: count)
        while true {
            let count = read(self, &buffer, count)
            if count > 0 { return Data(buffer[..<count]) }
            if count == 0 || errno != EINTR && errno != EAGAIN { return nil }
            if errno == EAGAIN { return Data() }
        }
    }

    /// Writes what there is room for and takes that off `bytes`; `false` once nobody reads there.
    func take(_ bytes: inout Data) -> Bool {
        while !bytes.isEmpty {
            let count = bytes.withUnsafeBytes { write(self, $0.baseAddress, $0.count) }
            if count > 0 {
                bytes = bytes.dropFirst(count)
            } else if errno != EINTR {
                return errno == EAGAIN
            }
        }
        return true
    }
}
