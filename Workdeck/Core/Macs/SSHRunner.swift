import Foundation

/// Runs `/usr/bin/ssh`.
nonisolated protocol SSHRunning: Sendable {
    /// `environment` is all it gets (`SSHEnvironment`).
    func start(_ arguments: [String], environment: [String: String]) throws -> any SSHProcess
    /// A short one without input, to its end; `nil` when it could not start or was not done within `limit`.
    func run(_ arguments: [String], limit: Duration) async -> SSHOutcome?
}

/// An `ssh` that runs.
nonisolated protocol SSHProcess: AnyObject, Sendable {
    /// Its standard output, and its standard input to write to. Whoever takes the two closes them.
    var read: Int32 { get }
    var write: Int32 { get }
    func ended() async -> SSHOutcome
    func terminate()
    /// For one that does not go when asked.
    func kill()
}

nonisolated struct SSHOutcome: Sendable {
    /// 255 also when a signal ended it.
    var status: Int32
    /// Empty for a started one: that went to `read`.
    var output: String
    /// The last 64 KB. Names and addresses are in it: never logged.
    var errors: String
}

/// Why `ssh` ended, by its own words, which it never translates.
nonisolated enum SSHFailure: Equatable, Sendable {
    case refusedKey
    /// Of a Mac that takes no keys at all, or not yet: one whose disk is locked takes a password only
    /// (`man apple_ssh_and_filevault`).
    case refusedWithoutKeys
    /// Of so many keys that none was looked at any more, as with a full agent.
    case tooManyTries
    /// Another Mac's key.
    case otherKey
    /// No key of it is known, and `ssh` takes no new one.
    case unknownKey
    case noAnswer
    /// The shell there did not find what it was to run, or may not run it.
    case noCommand
    case other

    static func read(_ outcome: SSHOutcome) -> SSHFailure {
        if [126, 127].contains(outcome.status) { return .noCommand }
        // Any other status than 255 is the command's there, and so may be the words.
        guard outcome.status == 255 else { return .other }
        let lines = outcome.errors.split(whereSeparator: \.isNewline)
        // After these come words that the server chose, line breaks among them, and it need not have shown yet whose it is: none of
        // them may read as an answer of the Mac's.
        if let end = lines.firstIndex(where: { $0.hasPrefix("Received disconnect from ") || $0.hasPrefix("Disconnected from ") }) {
            // When `ssh` then loses its own connection too, it was a jump host that hung up.
            let isJumps = lines[end...].contains { $0.hasPrefix("Connection closed") }
            return !isJumps && lines.contains { $0.contains("Too many authentication failures") } ? .tooManyTries : .noAnswer
        }
        if lines.contains(where: { $0.contains("Their offer:") }) { return .other }
        // The last that says something: a jump and the shell there speak before `ssh` ends.
        let reason = lines.reversed().lazy.compactMap(reason).first ?? .other
        let isNew = lines.contains { $0.hasPrefix("No ") && $0.contains(" host key is known for ") }
        return reason == .otherKey && isNew ? .unknownKey : reason
    }

    private static func reason(_ line: Substring) -> SSHFailure? {
        // The whole line, with what `sshd` takes in brackets; without them it is a file's, in a message of the shell there.
        if let refusal = line.wholeMatch(of: /\S+@\S+: Permission denied \(([^()\s]*)\)\./) {
            return refusal.1.split(separator: ",").contains("publickey") ? .refusedKey : .refusedWithoutKeys
        }
        if line.contains("Host key verification failed") { return .otherKey }
        let noAnswer = ["connect to host", "Connection refused", "timed out", "No route to host", "Could not resolve", "Connection closed",
                        "Connection reset", "Broken pipe"]
        return noAnswer.contains { line.contains($0) } ? .noAnswer : nil
    }
}

nonisolated enum SSHEnvironment {
    /// What `ssh` gets of Workdeck's variables; with the user's own configuration, that of a jump too, also where their agent is,
    /// and Homebrew's folders, where the program of a `ProxyCommand` often is.
    static func variables(usersConfiguration: Bool, from app: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let passedOn = ["HOME", "USER", "LOGNAME"] + (usersConfiguration ? ["SSH_AUTH_SOCK"] : [])
        let path = "/usr/bin:/bin:/usr/sbin:/sbin" + (usersConfiguration ? ":/opt/homebrew/bin:/usr/local/bin" : "")
        return app.filter { passedOn.contains($0.key) }.merging(["PATH": path]) { $1 }
    }
}

nonisolated struct SystemSSH: SSHRunning {
    /// Another short one may be run the same way (`SystemSetupFacts`); tests give theirs.
    var program = URL(filePath: "/usr/bin/ssh")

    func start(_ arguments: [String], environment: [String: String]) throws -> any SSHProcess {
        try SystemSSHProcess(program, arguments, environment: environment)
    }

    func run(_ arguments: [String], limit: Duration) async -> SSHOutcome? {
        guard let process = try? SystemSSHProcess(program, arguments, environment: SSHEnvironment.variables(usersConfiguration: true)) else {
            return nil
        }
        process.keepOutput()
        return await withTaskGroup(of: SSHOutcome?.self) { group in
            group.addTask { await process.ended() }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let outcome = await group.next() ?? nil
            // Nothing it could still clean up is worth waiting for.
            if outcome == nil { process.kill() }
            group.cancelAll()
            return outcome
        }
    }
}

private nonisolated final class SystemSSHProcess: SSHProcess, @unchecked Sendable {
    let read: Int32
    let write: Int32
    private let process = Process()
    private let end = DispatchGroup()
    /// One of its own: a block for the global queue may wait for a thread while others block theirs.
    private let queue = DispatchQueue(label: "com.appcreators.workdeck.ssh")
    private let errors: PipeTail
    /// Set before anyone else has the process.
    private var output: PipeTail?

    init(_ program: URL, _ arguments: [String], environment: [String: String]) throws {
        let (input, output, errors) = (Pipe(), Pipe(), Pipe())
        process.executableURL = program
        process.arguments = arguments
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        end.enter()
        process.terminationHandler = { [end] _ in end.leave() }
        do {
            try process.run()
        } catch {
            end.leave()
            throw error
        }
        read = Self.taken(output.fileHandleForReading)
        write = Self.taken(input.fileHandleForWriting)
        // Writing to one that has ended then fails instead of ending the app.
        _ = fcntl(write, F_SETNOSIGPIPE, 1)
        self.errors = PipeTail(errors.fileHandleForReading)
    }

    /// A descriptor for the caller to close, which no program started later gets: one that held it would keep the pipe open.
    private static func taken(_ end: FileHandle) -> Int32 {
        let descriptor = fcntl(end.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        try? end.close()
        return descriptor
    }

    /// Ends its input and reads its output here.
    func keepOutput() {
        close(write)
        output = PipeTail(FileHandle(fileDescriptor: read, closeOnDealloc: true))
    }

    func ended() async -> SSHOutcome {
        await withCheckedContinuation { continuation in
            end.notify(queue: queue) { [self] in
                // The end of its words comes with its own, unless something it started keeps the pipes open.
                let deadline = DispatchTime.now() + 1
                let status = process.terminationReason == .uncaughtSignal ? 255 : process.terminationStatus
                continuation.resume(returning: SSHOutcome(
                    status: status, output: output?.text(by: deadline) ?? "", errors: errors.text(by: deadline)))
            }
        }
    }

    func terminate() { signal(SIGTERM) }
    func kill() { signal(SIGKILL) }

    /// To what it started too, as the `ssh` to a jump: `Process` gives each program a process group of its own.
    private func signal(_ signal: Int32) {
        if process.isRunning { Darwin.kill(-process.processIdentifier, signal) }
    }
}

/// The last 64 KB of a pipe, which is read until its last writer closes it, so that none ever waits for a reader.
private nonisolated final class PipeTail: @unchecked Sendable {
    private let lock = NSLock()
    private let end = DispatchGroup()
    private var kept = Data()
    private let pipe: FileHandle

    /// The handler holds this object, and so the pipe's end, until then.
    init(_ pipe: FileHandle) {
        self.pipe = pipe
        end.enter()
        pipe.readabilityHandler = { [self] pipe in
            var buffer = [UInt8](repeating: 0, count: 65_536)
            let count = read(pipe.fileDescriptor, &buffer, buffer.count)
            if count > 0 {
                lock.withLock { kept = Data((kept + buffer[..<count]).suffix(buffer.count)) }
            } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                pipe.readabilityHandler = nil
                end.leave()
            }
        }
    }

    func text(by deadline: DispatchTime) -> String {
        _ = end.wait(timeout: deadline)
        return lock.withLock { String(decoding: kept, as: UTF8.self) }
    }
}
