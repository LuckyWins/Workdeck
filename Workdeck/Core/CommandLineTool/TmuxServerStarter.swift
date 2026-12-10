import Foundation

/// Runs a program to its end. `arguments[0]` is the executable's path.
nonisolated protocol ProgramRunning: Sendable {
    /// The exit status, or `nil` when the program cannot start or does not end in time.
    func run(_ arguments: [String], environment: [String: String]) -> Int32?
}

/// Runs a program with no input and no output, waiting at most `timeout` seconds.
nonisolated struct SystemProgramRunner: ProgramRunning {
    var timeout: TimeInterval = 10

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
        if ended.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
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
            try Data(WorkdeckTmux.configuration.utf8).write(to: configuration, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configuration.path)
        } catch {
            return "Couldn't start Workdeck's tmux."
        }
        var serverEnvironment = WorkdeckTmux.environment(environment)
        if serverEnvironment["LANG"] == nil { serverEnvironment["LANG"] = "en_US.UTF-8" }
        let arguments = WorkdeckTmux.startServerArguments(tmux, configuration: configuration)
        return runner.run(arguments, environment: serverEnvironment) == 0 ? nil : "Couldn't start Workdeck's tmux."
    }
}
