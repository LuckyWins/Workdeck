import Foundation
@testable import Workdeck

/// Workdeck's tmux for tests, never a real one. In memory (the default), `call` answers without starting a process,
/// so a test on the main actor never waits on one. With `script: true`, `binary` is a `/bin/sh` script in a temporary
/// folder doing the same through real child processes (`call` is `TmuxSessions.runProcess`), for the few tests of that
/// path. Either way it records each call's arguments and answers `list-panes` with a line per pane of `sessions`: the
/// first pane's process from `panePIDs` (none when absent), then a line for each of `morePanes` (exit 1, as with no
/// server, while `sessions` is `nil`, and as tmux 3.8a's "no current target" from an idle server while it is empty),
/// `list-sessions` with a line per session (exit 1 while `sessions` is `nil`, nothing on an idle server),
/// `list-clients` with a line per client of `clients` (exit 1 while `sessions` is `nil`), `new-session` with success
/// unless `failsNewSession`, and, in memory, `kill-session` with exit 1 while `sessions` is `nil`.
final class FakeTmux: @unchecked Sendable {
    let binary: URL
    /// The script's folder, removed with the fake.
    private let folder: URL?
    private let lock = NSLock()
    private var storedSessions: [String]?
    private var storedPanePIDs: [String: Int32] = [:]
    private var storedMorePanes: [String: [Int32]] = [:]
    private var storedClients: [TmuxClient] = []
    private var storedFails = false
    private var storedListingTimesOut = false
    private var recorded: [[String]] = []
    private var storedOnCall: (@Sendable ([String]) -> Void)?
    private var storedServerPID: Int32 = 900

    init(script: Bool = false) throws {
        guard script else {
            folder = nil
            binary = URL(filePath: "/fake/bin/tmux")
            return
        }
        let folder = makeTemporaryDirectory()
        self.folder = folder
        binary = folder.appending(path: "tmux")
        try Self.script.write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
    }

    deinit {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// The running sessions' names; `nil` when no server runs.
    var sessions: [String]? {
        get { lock.withLock { storedSessions } }
        set {
            lock.withLock { storedSessions = newValue }
            writeSessionsFile()
        }
    }

    /// In memory only: the server's own process, which a listing that asks for it (`#{pid}`) ends with.
    var serverPID: Int32 {
        get { lock.withLock { storedServerPID } }
        set { lock.withLock { storedServerPID = newValue } }
    }

    /// The process of each session's first pane, by name.
    var panePIDs: [String: Int32] {
        get { lock.withLock { storedPanePIDs } }
        set {
            lock.withLock { storedPanePIDs = newValue }
            writeSessionsFile()
        }
    }

    /// The processes of a session's further panes (split from tmux's mouse menu), by name.
    var morePanes: [String: [Int32]] {
        get { lock.withLock { storedMorePanes } }
        set {
            lock.withLock { storedMorePanes = newValue }
            writeSessionsFile()
        }
    }

    /// The clients attached to the server, each with its terminal and its session.
    var clients: [TmuxClient] {
        get { lock.withLock { storedClients } }
        set {
            lock.withLock { storedClients = newValue }
            writeSessionsFile()
        }
    }

    /// `list-clients`' answer: `tty<TAB>session` per client; `nil` while no server runs.
    private var clientsOutput: String? {
        let (sessions, clients) = lock.withLock { (storedSessions, storedClients) }
        guard sessions != nil else { return nil }
        return clients.map { "\($0.tty)\t\($0.sessionName)\n" }.joined()
    }

    /// `list-panes -a`'s answer: `name<TAB>pane PID` per pane, the first pane's PID empty when it has none.
    private var listOutput: String? {
        let (sessions, pids, more) = lock.withLock { (storedSessions, storedPanePIDs, storedMorePanes) }
        return sessions.map { names in
            names.map { name in
                "\(name)\t\(pids[name].map(String.init) ?? "")\n" + (more[name] ?? []).map { "\(name)\t\($0)\n" }.joined()
            }.joined()
        }
    }

    private func writeSessionsFile() {
        guard let folder else { return }
        for (name, output) in [("sessions", listOutput), ("clients", clientsOutput)] {
            let file = folder.appending(path: name)
            if let output {
                try? Data(output.utf8).write(to: file)
            } else {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    var failsNewSession: Bool {
        get { lock.withLock { storedFails } }
        set {
            lock.withLock { storedFails = newValue }
            guard let folder else { return }
            let file = folder.appending(path: "fails")
            if newValue {
                FileManager.default.createFile(atPath: file.path, contents: Data())
            } else {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// In memory only: `list-panes` gets no answer, as when tmux does not end in time (`call` gives `nil`).
    var listingTimesOut: Bool {
        get { lock.withLock { storedListingTimesOut } }
        set { lock.withLock { storedListingTimesOut = newValue } }
    }

    /// Called with each in-memory call's arguments before it is answered, to look at the disk as tmux would.
    var onCall: (@Sendable ([String]) -> Void)? {
        get { lock.withLock { storedOnCall } }
        set { lock.withLock { storedOnCall = newValue } }
    }

    /// What `TmuxRunner` runs its short calls with.
    var call: TmuxCall {
        guard folder == nil else { return TmuxSessions.runProcess }
        return { [self] arguments in answer(arguments) }
    }

    /// Each call's arguments as tmux got them (after `/usr/bin/env -u TMUX -u TMUX_TMPDIR <binary>`), in order.
    var calls: [[String]] {
        guard let folder else { return lock.withLock { recorded } }
        guard let text = try? String(contentsOf: folder.appending(path: "calls"), encoding: .utf8) else { return [] }
        return text.split(separator: "\u{1E}", omittingEmptySubsequences: true).map { call in
            call.split(separator: "\u{1F}", omittingEmptySubsequences: false).dropLast().map(String.init)
        }
    }

    /// Each call's tmux command (`list-panes`, `new-session`), after `-N -u -L workdeck`.
    var commands: [String] {
        calls.map { $0.count > 4 ? $0[4] : "" }
    }

    private func answer(_ arguments: [String]) -> TmuxCallResult? {
        let prefix = ["/usr/bin/env", "-u", "TMUX", "-u", "TMUX_TMPDIR", binary.path]
        // Anything not run as the command runs tmux is recorded whole and fails, so a test sees it.
        let isClient = arguments.starts(with: prefix)
        let tmuxArguments = isClient ? Array(arguments.dropFirst(prefix.count)) : arguments
        lock.withLock { recorded.append(tmuxArguments) }
        onCall?(tmuxArguments)
        guard isClient, tmuxArguments.count > 4 else { return TmuxCallResult(status: 127, output: "") }
        let server = tmuxArguments.suffix(4) == [";", "display-message", "-p", "#{pid}"] ? "\(serverPID)\n" : ""
        switch tmuxArguments[4] {
        case "list-panes":
            if listingTimesOut { return nil }
            guard let output = listOutput, !output.isEmpty else { return TmuxCallResult(status: 1, output: "") }
            return TmuxCallResult(status: 0, output: output + server)
        case "list-sessions":
            guard let names = sessions else { return TmuxCallResult(status: 1, output: "") }
            return TmuxCallResult(status: 0, output: names.map { $0 + "\n" }.joined() + server)
        case "list-clients":
            guard let output = clientsOutput else { return TmuxCallResult(status: 1, output: "") }
            return TmuxCallResult(status: 0, output: output)
        case "new-session":
            return TmuxCallResult(status: failsNewSession ? 1 : 0, output: "")
        case "kill-session":
            return TmuxCallResult(status: sessions == nil ? 1 : 0, output: "")
        default:
            return TmuxCallResult(status: 0, output: "")
        }
    }

    /// Arguments end with \037 and calls with \036: the login shell's command has new lines of its own. Shell
    /// built-ins only, so a call is quick.
    private static let script = """
        #!/bin/sh
        folder=${0%/*}
        for argument in "$@"; do printf '%s\\037' "$argument"; done >> "$folder/calls"
        printf '\\036' >> "$folder/calls"
        case "$5" in
        list-panes)
            [ -s "$folder/sessions" ] || exit 1
            while IFS= read -r name; do printf '%s\\n' "$name"; done < "$folder/sessions" ;;
        list-sessions)
            [ -f "$folder/sessions" ] || exit 1
            last=
            while IFS= read -r line; do
                name=${line%%\t*}
                [ "$name" = "$last" ] || printf '%s\\n' "$name"
                last=$name
            done < "$folder/sessions" ;;
        list-clients)
            [ -f "$folder/clients" ] || exit 1
            while IFS= read -r client; do printf '%s\\n' "$client"; done < "$folder/clients" ;;
        new-session) [ -f "$folder/fails" ] && exit 1 ;;
        esac
        exit 0

        """
}

/// Holds the first `list-panes` call `tmux` gets after it is made until `release()`, as a tmux that is slow to answer;
/// later calls go through. It replaces `tmux.onCall`.
final class HeldTmuxListing: @unchecked Sendable {
    private let isFirst = LockedValue(true)
    private let listing = DispatchSemaphore(value: 0)
    private let released = DispatchSemaphore(value: 0)

    init(_ tmux: FakeTmux) {
        tmux.onCall = { [isFirst, listing, released] arguments in
            guard arguments.count > 4, arguments[4] == "list-panes", isFirst.value else { return }
            isFirst.value = false
            listing.signal()
            released.wait()
        }
    }

    /// Returns once the held call has begun.
    func waitUntilHeld() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { [listing] in
                listing.wait()
                continuation.resume()
            }
        }
    }

    func release() {
        released.signal()
    }
}

/// A value a fake's callback sets from wherever it runs.
final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// What the tmux tests watch, in the order it happened. The fake tmux's calls are read from it whenever something else
/// is recorded: each call has ended by then.
@MainActor
final class TmuxTimeline {
    let tmux: FakeTmux
    private var recorded: [String] = []
    private var pulled = 0

    init(tmux: FakeTmux) {
        self.tmux = tmux
    }

    func record(_ event: String) {
        pull()
        recorded.append(event)
    }

    var events: [String] {
        pull()
        return recorded
    }

    /// Writes into the timeline as `out …` and `err …`.
    var streams: CLIStreams {
        CLIStreams(out: { [self] in record("out " + $0) }, err: { [self] in record("err " + $0) })
    }

    private func pull() {
        let commands = tmux.commands
        recorded += commands.dropFirst(pulled).map { "tmux " + $0 }
        pulled = commands.count
    }
}

/// The app's link answering as told, recording `ensure-app` and each request in the timeline.
@MainActor
final class FakeAppLinking: AppLinking {
    let timeline: TmuxTimeline
    var ensured: Result<Void, AppLinkError> = .success(())
    var answer: Result<AppLinkResponse, AppLinkError> = .success(AppLinkResponse())
    /// What happens while the app is being reached, such as keys typed meanwhile.
    var whileWaiting: () -> Void = {}
    /// Answers a request itself when set, e.g. a status before a change and another after.
    var respond: ((AppLinkRequest) -> Result<AppLinkResponse, AppLinkError>)?
    /// Every call sent, with its fields, in order.
    private(set) var calls: [AppLinkCall] = []

    init(timeline: TmuxTimeline) {
        self.timeline = timeline
    }

    /// Whether `ensureApp` starts the app, telling its caller first as the real client does.
    var startsApp = false

    func ensureApp(starting: () -> Void) -> Result<Void, AppLinkError> {
        timeline.record("ensure-app")
        if startsApp { starting() }
        whileWaiting()
        return ensured
    }

    func send(_ call: AppLinkCall, timeout: Duration) -> Result<AppLinkResponse, AppLinkError> {
        calls.append(call)
        timeline.record(call.request.rawValue)
        return respond?(call.request) ?? answer
    }
}

/// Records the arguments and `launch` in the timeline instead of starting anything.
@MainActor
final class TimelineLauncher: ClaudeLaunching {
    let timeline: TmuxTimeline
    var launched: [[String]] = []
    var status: Int32? = 0
    var whileRunning: () -> Void = {}

    init(timeline: TmuxTimeline) {
        self.timeline = timeline
    }

    func run(_ arguments: [String]) -> Int32? {
        launched.append(arguments)
        timeline.record("launch")
        whileRunning()
        return status
    }
}
