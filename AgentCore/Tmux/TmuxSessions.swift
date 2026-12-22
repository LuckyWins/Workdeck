import Darwin
import Foundation

/// A short tmux call's exit status and standard output.
nonisolated struct TmuxCallResult: Equatable, Sendable {
    var status: Int32
    var output: String
}

/// Runs a short tmux call (`list-panes`, `new-session`) to its end: `arguments[0]` is the executable. `nil` when it
/// cannot start or does not end in time. `TmuxSessions.runProcess` runs a child process; tests answer in memory.
typealias TmuxCall = @Sendable (_ arguments: [String]) -> TmuxCallResult?

/// The calls to Workdeck's tmux the app and the command share. Every call goes through
/// `WorkdeckTmux.clientArguments` (`-N`), so none starts a server. With the default `call` each waits for a short
/// process, so callers that must not wait call them off the main actor.
nonisolated enum TmuxSessions {
    /// How long a short tmux call may take.
    static let callTimeout: Duration = .seconds(10)

    /// Every pane in Workdeck's tmux with its session's name; `nil` when no server runs or tmux fails.
    static func panes(tmux: URL, call: TmuxCall = runProcess) -> [TmuxSession]? {
        guard let result = call(WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listPanes)), result.status == 0 else {
            return nil
        }
        return WorkdeckTmux.sessions(fromList: result.output)
    }

    /// The clients attached to Workdeck's tmux; `nil` when no server runs or tmux fails.
    static func clients(tmux: URL, call: TmuxCall = runProcess) -> [TmuxClient]? {
        guard let result = call(WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listClients)), result.status == 0 else {
            return nil
        }
        return WorkdeckTmux.clients(fromList: result.output)
    }

    /// Creates a session running `command` (in true color, `WorkdeckTmux.paneCommand`) in `directory`, named by
    /// `baseName` or the first free `<baseName>-N` among the panes listed now, so it never joins one that runs. The
    /// server must run. Returns the name it took; `nil` when `baseName` is no safe name or `new-session` fails.
    static func open(baseName: String, directory: URL, columns: Int, rows: Int, command: [String], tmux: URL,
                     call: TmuxCall = runProcess) -> String? {
        guard WorkdeckTmux.sessionName(forChat: baseName) != nil else { return nil }
        let taken = Set((panes(tmux: tmux, call: call) ?? []).map(\.name))
        guard let name = WorkdeckTmux.newSessionName(forChat: baseName, taken: taken) else { return nil }
        let create = WorkdeckTmux.newSession(name: name, directory: directory, columns: columns, rows: rows,
                                             command: WorkdeckTmux.paneCommand(command))
        return call(WorkdeckTmux.clientArguments(tmux, create))?.status == 0 ? name : nil
    }

    /// Runs `arguments` as a child process to its end with no input and standard error dropped (tmux's own errors
    /// never land on the view or the commands' output); `nil` when it cannot start or does not end within
    /// `callTimeout`. Waits on a semaphore, so no run loop turns meanwhile. Its pipes have threads of their own: a block
    /// for the global queue starts only once the pool has a thread for it, which can take seconds while others block
    /// theirs, and a call that had long ended then read as one without an answer.
    /// With `input`, those bytes go to its standard input, which is then closed (a message reaches tmux this way, never
    /// as an argument); without, standard input is the null device.
    static func runProcess(_ arguments: [String]) -> TmuxCallResult? { runProcess(arguments, input: nil) }

    static func runProcess(_ arguments: [String], input: Data?) -> TmuxCallResult? {
        guard let path = arguments.first else { return nil }
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = Array(arguments.dropFirst())
        let pipe = Pipe()
        let inputPipe = input.map { _ in Pipe() }
        process.standardInput = inputPipe ?? FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        if let input, let inputPipe {
            let writer = inputPipe.fileHandleForWriting
            // tmux can end without reading it all (`-N` with no server, a call ended at `callTimeout`): the write then
            // fails instead of raising SIGPIPE, which would end the app.
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            Thread.detachNewThread {
                try? writer.write(contentsOf: input)
                try? writer.close()
            }
        }
        // Read while it runs, so a long answer cannot fill the pipe and stall it.
        let captured = CapturedOutput()
        let reader = pipe.fileHandleForReading
        Thread.detachNewThread {
            captured.finish(with: reader.readDataToEndOfFile())
        }
        if ended.wait(timeout: .now() + seconds(callTimeout)) == .timedOut {
            process.terminate()
            if ended.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
            }
            return nil
        }
        // The end of the output comes with the exit, unless something it started keeps the pipe open.
        guard let output = captured.wait(seconds: 1) else { return nil }
        return TmuxCallResult(status: process.terminationStatus, output: String(decoding: output, as: UTF8.self))
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

/// A short call's standard output, handed from the thread that reads it.
private nonisolated final class CapturedOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var data = Data()

    func finish(with data: Data) {
        lock.withLock { self.data = data }
        done.signal()
    }

    func wait(seconds: Double) -> Data? {
        guard done.wait(timeout: .now() + seconds) == .success else { return nil }
        return lock.withLock { data }
    }
}
