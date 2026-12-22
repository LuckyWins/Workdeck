import Foundation
import Observation
import OSLog

/// Workdeck's tmux as the notch, Chats and quick notes use it (CLI spec §6), behind a protocol so they test with a fake.
@MainActor
protocol WorkdeckTmuxing: AnyObject {
    /// tmux is installed.
    var isAvailable: Bool { get }
    /// Lists the panes again, off the main actor. `true` when the panes are known now: tmux listed them, the server
    /// runs no session, no server runs (no socket, or one that refuses a connection once its server's process ended) or
    /// tmux is not installed. After a listing tmux did not answer in time or answered with another error the last list
    /// stays, and it is `false`. A listing a newer one or an `endSession` superseded is not stored: it is `true` when a
    /// listing begun after it was stored since (the fresher one), and `false` when none was (an end since it began left
    /// panes no listing vouches for).
    @discardableResult
    func refresh() async -> Bool
    /// Starts Workdeck's tmux server unless one answers, as `run` does first. `false` when none answers after that either.
    func startServer() async -> Bool
    /// The panes `refresh()` listed last.
    var panes: [TmuxSession] { get }
    /// The tmux session running `session`, by its process in the panes `refresh()` listed; `nil` when none does.
    func sessionName(for session: ClaudeSession) -> String?
    /// Whether the panes `refresh()` listed last have one in the session `name`.
    func isListed(_ name: String) -> Bool
    /// How many of the panes `refresh()` listed last are in the session `name` (every window's); 0 when none is.
    func paneCount(inSession name: String) -> Int
    /// Brings forward a Terminal or iTerm2 tab attached to the session, else opens a Terminal window attaching to it.
    /// `false` when the session has ended or Terminal could not be opened.
    func attach(name: String) async -> Bool
    /// `attach` for a session Control Room was asked about already and has no pane for: it is not asked again.
    func openInTerminal(name: String) async -> Bool
    /// Runs `command` in a new session named `baseName` or the first free `<baseName>-N`, then attaches to it.
    /// The session's name, or `nil` when it could not be started or attached.
    func run(_ command: String, baseName: String, in directory: URL) async -> String?
    /// The panes `refresh()` listed last in which `run` started a chat a moment ago and no agent has told of itself yet
    /// (`noteReport`): its hooks are slow, or it waits at a question first.
    var unreportedPanes: [TmuxSession] { get }
    /// An agent told of itself from `process`.
    func noteReport(from process: Int32)
    /// Session hooks were connected. An agent that started without them never tells of itself, and may run any chat by now.
    func forgetUnreportedPanes()
    /// Ends the session `name` (Control Room's ×, pane close spec), off the main actor. `true` when tmux ended it; it is
    /// no longer listed from then on.
    func endSession(name: String) async -> Bool
}

/// The app's handle on Workdeck's tmux server: which live sessions run there (by pane process, never by name),
/// attaching to one at the Mac, and running a command there. A command reaches tmux only as the path of a private
/// script that deletes itself, so nothing of a chat or a note is in tmux's arguments.
@MainActor
@Observable
final class WorkdeckTmuxController: WorkdeckTmuxing {
    /// Every pane listed by the newest `refresh()` that listed them; empty without tmux or a server. A listing that
    /// failed leaves it as it was.
    private(set) var panes: [TmuxSession] = []

    @ObservationIgnored private let tmux: () -> URL?
    @ObservationIgnored private let starter: TmuxServerStarter
    @ObservationIgnored private let workdeck: URL
    @ObservationIgnored private let launcher: any TerminalLaunching
    @ObservationIgnored private let scripts: any ScriptRunning
    @ObservationIgnored private let scriptFolder: URL
    @ObservationIgnored private let call: TmuxCall
    @ObservationIgnored private let parentPID: @Sendable (Int32) -> Int32?
    @ObservationIgnored private let isRunning: (Int32) -> Bool
    @ObservationIgnored private let workspace: any WorkspaceOpening
    @ObservationIgnored private let socket: URL
    /// Control Room's grid (terminals spec §7a): asked with a session's name, and whether the chat was just started, before
    /// a Terminal window is opened. `true` means the grid showed it, or has it wait in its pane for the window's next
    /// opening, so no Terminal tab or script follows. Read at each call, so a window opened or closed between calls is
    /// honoured. Only a session's name reaches it.
    @ObservationIgnored var showsInControlRoom: ((_ name: String, _ isNew: Bool) -> Bool)?
    /// How long a pane counts as unreported. One that takes longer may never report, and a person may run any chat in it.
    static let unreportedLimit: Duration = .seconds(120)
    /// The panes `run` started and when, until an agent reports from them.
    @ObservationIgnored private var startedPanes: [(pane: TmuxSession, at: ContinuousClock.Instant)] = []
    /// It goes on while the Mac sleeps.
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    /// Counts refreshes, so an older one that ends late never replaces a newer list.
    @ObservationIgnored private var refreshes = 0
    /// The refresh whose list `panes` holds, or the refreshes begun when an end last changed it: no listing begun
    /// before that end is stored.
    @ObservationIgnored private var storedRefresh = 0
    /// The newest refresh whose list was stored, an end since or not.
    @ObservationIgnored private var newestStoredListing = 0
    /// The server whose list `panes` holds; `nil` before the first one, without a server and when its process is not known.
    @ObservationIgnored private var server: Server?

    /// `tmux` finds the binary when called (`installedTmux()`); `workdeck` is the bundled command a Terminal window
    /// attaches with; `scriptFolder` holds the scripts `run` writes. `socket` is the server's socket: without it no
    /// tmux call is made.
    init(
        tmux: @escaping () -> URL?,
        starter: TmuxServerStarter,
        workdeck: URL,
        launcher: any TerminalLaunching,
        scripts: any ScriptRunning,
        scriptFolder: URL,
        call: @escaping TmuxCall = TmuxSessions.runProcess,
        parentPID: @escaping @Sendable (Int32) -> Int32? = CodexProcess.parentPID,
        isRunning: @escaping (Int32) -> Bool = WorkdeckTmuxController.processRuns,
        workspace: any WorkspaceOpening = SystemWorkspace(),
        socket: URL = WorkdeckTmuxController.standardSocket(),
        now: @escaping () -> ContinuousClock.Instant = { .now }
    ) {
        self.tmux = tmux
        self.starter = starter
        self.workdeck = workdeck
        self.launcher = launcher
        self.scripts = scripts
        self.scriptFolder = scriptFolder
        self.call = call
        self.parentPID = parentPID
        self.isRunning = isRunning
        self.workspace = workspace
        self.socket = socket
        self.now = now
    }

    /// tmux as the app finds it: the Homebrew locations, then the app's `PATH`.
    nonisolated static func installedTmux() -> URL? {
        WorkdeckTmux.binary(path: ProcessInfo.processInfo.environment["PATH"],
                            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    /// Where tmux puts the socket of the server `-L workdeck`: every call drops `TMUX_TMPDIR`, so it is under `/tmp`.
    nonisolated static func standardSocket() -> URL {
        URL(filePath: "/tmp/tmux-\(getuid())/\(WorkdeckTmux.socketName)")
    }

    /// Looks for the binary on every read, so it is not observed: a view reads it again when it appears.
    var isAvailable: Bool { tmux() != nil }

    @discardableResult
    func refresh() async -> Bool {
        refreshes += 1
        let generation = refreshes
        let listed: [TmuxSession]
        let server: Server?
        switch await listPanes() {
        case let .panes(panes, of: answering): (listed, server) = (panes, answering)
        case let .refused(socketFile) where serverHasEnded(leaving: socketFile): (listed, server) = ([], self.server)
        case .refused, .failed: return false
        }
        guard generation > storedRefresh else {
            // A list stored meanwhile by a newer refresh, or an end since this listing began, is newer than it, and
            // nothing of it is stored. A listing begun after it and stored since vouches for the panes; without one
            // they are the older panes an end changed, which a first read must not prune by.
            return newestStoredListing > generation
        }
        storedRefresh = generation
        newestStoredListing = generation
        panes = listed
        self.server = server
        return true
    }

    /// What a connection `socketFile` refuses means. A server that ended leaves its socket. macOS refuses one as well while
    /// a server hangs, once clients that gave up fill its queue, and its chats run on: said to have ended, they would be
    /// started a second time beside themselves. Only the end of the server's own process tells. One not known, as before the
    /// first listing or when another server has made the socket since, counts as hung, which only leaves everything as it is
    /// until tmux answers.
    private func serverHasEnded(leaving socketFile: UInt64) -> Bool {
        guard let server, server.socketFile == socketFile else { return false }
        return !isRunning(server.process)
    }

    func sessionName(for session: ClaudeSession) -> String? {
        // Without panes nothing can match: no process lookup (a Chats row asks several times per draw).
        guard !panes.isEmpty else { return nil }
        return WorkdeckTmux.sessionName(runningProcess: session.pid, parent: parentPID, in: panes)
    }

    func isListed(_ name: String) -> Bool {
        panes.contains { $0.name == name }
    }

    func paneCount(inSession name: String) -> Int {
        panes.count { $0.name == name }
    }

    func attach(name: String) async -> Bool {
        await attach(name: name, asksControlRoom: true)
    }

    func openInTerminal(name: String) async -> Bool {
        await attach(name: name, asksControlRoom: false)
    }

    /// The grid is asked only once the session is known to run, and not again for a chat that just started, which it was
    /// asked about as new.
    private func attach(name: String, asksControlRoom: Bool) async -> Bool {
        guard WorkdeckTmux.sessionName(forChat: name) == name else {
            WorkdeckLog.cli.notice("tmux attach: refused a session name")
            return false
        }
        guard let ttys = await clientTTYs(of: name) else {
            WorkdeckLog.cli.notice("tmux attach: the session has ended")
            return false
        }
        if asksControlRoom, showsInControlRoom?(name, false) == true {
            WorkdeckLog.cli.notice("tmux attach: shown in Control Room")
            return true
        }
        for tty in ttys {
            for bundleID in [TerminalTabScript.terminal, TerminalTabScript.iTerm] {
                // A closed terminal is never scripted: AppleScript would launch it.
                guard workspace.isRunning(bundleID: bundleID),
                      let source = TerminalTabScript.source(forBundleID: bundleID, tty: tty) else { continue }
                if await scripts.run(source) {
                    WorkdeckLog.cli.notice("tmux attach: brought an attached tab forward")
                    return true
                }
            }
        }
        // The bundled command, never one from `PATH`. `--session` attaches to this exact session: `attach ID` would
        // refuse a chat still live outside tmux, as one continued anyway is until its new `claude` reports.
        let command = ShellCommand.quoted(workdeck.path) + " attach --session " + ShellCommand.quoted(name)
        guard await launcher.open(command) else {
            WorkdeckLog.cli.error("tmux attach: Terminal did not open")
            return false
        }
        WorkdeckLog.cli.notice("tmux attach: opened a Terminal window")
        return true
    }

    func startServer() async -> Bool {
        await starter.startInBackground() == nil
    }

    func run(_ command: String, baseName: String, in directory: URL) async -> String? {
        guard WorkdeckTmux.sessionName(forChat: baseName) != nil, let tmux = tmux() else {
            WorkdeckLog.cli.notice("tmux run: no tmux or no safe name")
            return nil
        }
        guard await startServer() else {
            WorkdeckLog.cli.error("tmux run: the server did not start")
            return nil
        }
        guard let script = writeScript(running: command) else {
            WorkdeckLog.cli.error("tmux run: the script was not written")
            return nil
        }
        let call = self.call
        let path = script.path
        // The session's name and the process of the pane it was created with.
        let opened: (name: String, panePID: Int32?)? = await Self.offThePool {
            guard let name = TmuxSessions.open(baseName: baseName, directory: directory, columns: 120, rows: 36,
                                               command: ["/bin/zsh", path], tmux: tmux, call: call) else { return nil }
            return (name, TmuxSessions.panes(tmux: tmux, call: call)?.first { $0.name == name }?.panePID)
        }
        // A `new-session` that outlasts `TmuxSessions.callTimeout` yet creates the session reads as not started. Control
        // Room looks for it (`ChatTerminalStart`); the Chats window and the quick notes open a plain Terminal window
        // beside it: accepted, as a tmux that hangs that long is rare.
        guard let opened else {
            try? FileManager.default.removeItem(at: script)
            WorkdeckLog.cli.error("tmux run: the session did not start")
            return nil
        }
        let name = opened.name
        startedPanes.append((TmuxSession(name: name, panePID: opened.panePID), now()))
        if showsInControlRoom?(name, true) == true {
            // The script deletes itself when the pane's shell runs it; the session keeps running.
            WorkdeckLog.cli.notice("tmux run: started a session shown in Control Room")
            return name
        }
        guard await openInTerminal(name: name) else {
            // Nothing may keep running that the caller was told did not start: a chat resumed there and again
            // elsewhere would have two writers.
            await end(name, panePID: opened.panePID, tmux: tmux)
            try? FileManager.default.removeItem(at: script)
            WorkdeckLog.cli.error("tmux run: the session was not attached")
            return nil
        }
        WorkdeckLog.cli.notice("tmux run: started a session")
        return name
    }

    var unreportedPanes: [TmuxSession] {
        startedPanes.filter { now() - $0.at < Self.unreportedLimit }.map(\.pane).filter(panes.contains)
    }

    func noteReport(from process: Int32) {
        guard let name = WorkdeckTmux.sessionName(runningProcess: process, parent: parentPID, in: startedPanes.map(\.pane)) else { return }
        startedPanes.removeAll { $0.pane.name == name }
    }

    func forgetUnreportedPanes() {
        startedPanes = []
    }

    /// `kill-session -t =<name>`, the name its only argument and matched exactly; a name tmux would read as another
    /// target (a `:` or `.` in it) or as an option is refused. Without a server nothing is asked. Once tmux ended it,
    /// its panes leave `panes`, and a listing that was under way, which may still list it, is not stored.
    func endSession(name: String) async -> Bool {
        guard WorkdeckTmux.sessionName(forChat: name) == name else {
            WorkdeckLog.cli.notice("tmux end: refused a session name")
            return false
        }
        guard let tmux = tmux() else { return false }
        let call = self.call
        let socket = self.socket
        let ended = await Self.offThePool {
            guard FileManager.default.fileExists(atPath: socket.path) else { return false }
            return call(WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.killSession(name: name)))?.status == 0
        }
        guard ended else { return false }
        storedRefresh = refreshes
        panes.removeAll { $0.name == name }
        return true
    }

    /// Ends the session `name` that `run` created. With the process of its pane known (`panePID`), only while that pane
    /// still runs there: the process may have ended meanwhile and another session taken the name. Without it, by its
    /// exact name: the session was created moments ago under a free name, and left running it would be a second writer
    /// beside the chat the caller opens instead.
    private func end(_ name: String, panePID: Int32?, tmux: URL) async {
        let call = self.call
        await Self.offThePool {
            if let panePID {
                guard TmuxSessions.panes(tmux: tmux, call: call)?
                    .contains(where: { $0.name == name && $0.panePID == panePID }) == true else { return }
            }
            _ = call(WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.killSession(name: name)))
        }
    }

    /// A tmux server: its process, and the file number of its socket, which each server makes anew.
    private struct Server: Sendable {
        var process: Int32
        var socketFile: UInt64
    }

    private enum Listing: Sendable {
        case panes([TmuxSession], of: Server?)
        /// The socket, by its file number, refuses a connection: its server ended, or hangs (`serverHasEnded`).
        case refused(UInt64)
        /// tmux did not end in time, or answered with an error that is not an idle server's.
        case failed
    }

    /// Lists the panes now, off the main actor: none without tmux or a socket, or on an idle server.
    private func listPanes() async -> Listing {
        guard let tmux = tmux() else { return .panes([], of: nil) }
        let call = self.call
        let socket = self.socket
        return await Self.offThePool {
            // Read before tmux is asked: a server that takes the place of this one meanwhile is then not taken for it.
            var file = stat()
            guard stat(socket.path, &file) == 0 else { return .panes([], of: nil) }
            let socketFile = file.st_ino
            func ask(_ listing: [String]) -> (status: Int32, output: String, server: Server?)? {
                guard let answer = call(WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.withServerProcess(listing))) else { return nil }
                let (output, process) = WorkdeckTmux.serverProcess(after: answer.output)
                return (answer.status, output, process.map { Server(process: $0, socketFile: socketFile) })
            }
            guard let listed = ask(WorkdeckTmux.listPanes) else { return .failed }
            if listed.status == 0 {
                return .panes(WorkdeckTmux.sessions(fromList: listed.output), of: listed.server)
            }
            // A server with no session (`exit-empty off` keeps it after the last chat) answers `list-panes -a` with an
            // error; `list-sessions` then succeeds with nothing.
            guard let sessions = ask(WorkdeckTmux.listSessions) else { return .failed }
            if sessions.status != 0 { return Self.refusesConnections(socket) ? .refused(socketFile) : .failed }
            return sessions.output.allSatisfy(\.isWhitespace) ? .panes([], of: sessions.server) : .failed
        }
    }

    /// A server that is slow or busy has the connection wait for it instead, while its queue has room.
    private nonisolated static func refusesConnections(_ socket: URL) -> Bool {
        var address = sockaddr_un()
        let path = Array(socket.path.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        // Never waits, and no child process of the app's keeps the connection.
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        return result != 0 && errno == ECONNREFUSED
    }

    /// Whether the process runs, another user's too.
    nonisolated static func processRuns(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    /// The terminals of the clients attached to the session `name`, listed off the main actor; `nil` when the session
    /// is not listed (ended, or no server or tmux).
    private func clientTTYs(of name: String) async -> [String]? {
        guard let tmux = tmux() else { return nil }
        let call = self.call
        let socket = self.socket
        return await Self.offThePool {
            guard FileManager.default.fileExists(atPath: socket.path),
                  let panes = TmuxSessions.panes(tmux: tmux, call: call),
                  panes.contains(where: { $0.name == name }) else { return nil }
            let clients = TmuxSessions.clients(tmux: tmux, call: call) ?? []
            return clients.filter { $0.sessionName == name }.map(\.tty)
        }
    }

    /// Runs `work` on a global queue: a short tmux call waits on a semaphore for up to `TmuxSessions.callTimeout`,
    /// which must hold neither the main actor nor a thread of the cooperative pool.
    private nonisolated static func offThePool<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: work())
            }
        }
    }

    /// Writes `ShellCommand.script(running:)` to a new `<UUID>.command` in `scriptFolder`, created with mode 0700 so no
    /// moment has a wider one; the script deletes itself when it runs. `nil` when it could not be written.
    private func writeScript(running command: String) -> URL? {
        do {
            try FileManager.default.createDirectory(at: scriptFolder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            return nil
        }
        let script = scriptFolder.appending(path: "\(UUID().uuidString).command")
        let descriptor = open(script.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o700)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: Data(ShellCommand.script(running: command).utf8))
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: script)
            return nil
        }
        return script
    }
}
