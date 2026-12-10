import Foundation

/// Runs a program to its end. `arguments[0]` is the executable's path.
nonisolated protocol ProgramRunning: Sendable {
    /// The exit status, or `nil` when the program cannot start or does not end in time.
    func run(_ arguments: [String], environment: [String: String]) -> Int32?
}

/// Runs a program with no input and no output, waiting at most `timeout` seconds.
nonisolated struct SystemProgramRunner: ProgramRunning {
    var timeout: Duration

    init(timeout: Duration = .seconds(10)) {
        self.timeout = timeout
    }

    func run(_ arguments: [String], environment: [String: String]) -> Int32? {
        guard let path = arguments.first else { return nil }
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = Array(arguments.dropFirst())
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        let parts = timeout.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        if ended.wait(timeout: .now() + seconds) == .timedOut {
            process.terminate()
            if ended.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
            }
            return nil
        }
        return process.terminationStatus
    }
}

/// Starts Workdeck's tmux server in the app's login session. `start-server` changes nothing when the
/// server already runs: the configuration is read only when a server starts.
nonisolated final class TmuxServerStarter: Sendable {
    private let supportDirectory: URL
    private let runner: ProgramRunning
    private let environment: [String: String]
    private let isExecutable: @Sendable (String) -> Bool
    /// `start` waits for a process: it runs here, never on the main actor or the cooperative pool, one at a time.
    private let queue = DispatchQueue(label: "com.appcreators.workdeck.tmux-start")

    init(
        supportDirectory: URL,
        runner: ProgramRunning = SystemProgramRunner(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) {
        self.supportDirectory = supportDirectory
        self.runner = runner
        self.environment = environment
        self.isExecutable = isExecutable
    }

    /// `nil` when the server runs, else the error line.
    func start() -> String? {
        guard let tmux = WorkdeckTmux.binary(path: environment["PATH"], isExecutable: isExecutable) else {
            return "tmux is not installed on this Mac."
        }
        let configuration = supportDirectory.appending(path: "tmux.conf")
        do {
            try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            try Self.writePrivately(Data(WorkdeckTmux.configuration.utf8), to: configuration)
        } catch {
            return "Couldn't start Workdeck's tmux."
        }
        var serverEnvironment = WorkdeckTmux.environment(environment)
        if serverEnvironment["LANG"] == nil { serverEnvironment["LANG"] = "en_US.UTF-8" }
        let arguments = WorkdeckTmux.startServerArguments(tmux, configuration: configuration)
        return runner.run(arguments, environment: serverEnvironment) == 0 ? nil : "Couldn't start Workdeck's tmux."
    }

    /// `start()` on the starter's own serial queue; starts asked for together run one after another.
    func startInBackground() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.start()) }
        }
    }

    /// Writes a temporary file created with mode 0600, then renames it over `url`: no moment with a wider mode.
    private static func writePrivately(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
            guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }
}
