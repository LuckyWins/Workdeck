import Foundation
import Synchronization
import Testing
@testable import Workdeck

/// `ssh` without one: a test says what answers at an address, and a Mac there speaks through real pipes. Where the way goes is
/// read from the file `ssh` was given.
@MainActor
final class FakeSSH: SSHRunning {
    nonisolated enum Answer: Sendable {
        /// The Mac with this hello; its side of the link is `there`.
        case mac(MacHello)
        /// The `workdeck` command there, instead of a link.
        case refusal(LinkRefusal)
        /// `ssh` ends by itself.
        case ends(Int32, errors: String = "", output: String = "")
        /// Nothing comes, and it runs on.
        case nothing

        static let refusedKey = ends(255, errors: "sam@10.0.0.2: Permission denied (publickey).\r\n")
        static let otherKey = ends(255, errors: "Host key verification failed.\r\n")
    }

    /// By address, as `SSHAddress` writes it. No other one lets anyone connect.
    var answers: [String: Answer] = [:]
    /// What `ssh -G` says of a host.
    var routes: [String: String] = [:]
    /// A terminal is open on it, so it does not end with the link.
    var staysOpen = false
    /// SIGTERM does not end it.
    var ignoresTerminate = false
    /// What the Mac there answers.
    var onAsk: (LinkRequest) async -> LinkAnswer = { _ in .done }

    /// In order: "route <host>", "exit", "<address> <wish>", "terminate".
    private(set) var runs: [String] = []
    private(set) var environments: [[String: String]] = []
    /// What the last one read of the Macs' keys.
    private(set) var knownHosts = ""
    /// The last link's other end.
    private(set) var there: LinkSession?
    /// By the ID of the Mac.
    private var processes: [String: Process] = [:]

    /// One `ssh` that a Mac is added with.
    struct Login {
        var arguments: [String]
        var environment: [String: String]
        var process: Process
    }

    /// What such a login meets, by the host it goes to, as `SSHAddress` writes it: the Mac there says hello and answers one ask.
    var doors: [String: Answer] = [:]
    /// What it is asked before, each through the program `ssh` was given for that. Only `password` as the first answer goes on.
    var questions: [String] = []
    var password = ""
    /// In place of an answer to the ask.
    var refusesToPair: LinkRefusal?
    /// As one starts.
    var onLogin: (Login) -> Void = { _ in }
    private(set) var logins: [Login] = []
    /// What the last login's questions got, `nil` for none.
    private(set) var given: [String?] = []

    /// The addresses tried, without how it was cleaned up.
    var tried: [String] { runs.filter { $0.hasSuffix(" link") || $0.hasSuffix(" link start") } }
    var isRunning: Bool { (processes.values + logins.map(\.process)).contains { !$0.hasEnded } }

    /// The Mac there says something, once its side is ready.
    func speak() async {
        while await there?.ask(.unknown) == nil { try? await Task.sleep(for: .milliseconds(2)) }
    }

    /// What runs ends by itself.
    func end(_ status: Int32) {
        processes.values.forEach { $0.end(status) }
    }

    nonisolated func start(_ arguments: [String], environment: [String: String]) throws -> any SSHProcess {
        try MainActor.assumeIsolated { try begin(arguments, environment) }
    }

    nonisolated func run(_ arguments: [String], limit: Duration) async -> SSHOutcome? {
        await finish(arguments, limit)
    }

    private func finish(_ arguments: [String], _ limit: Duration) -> SSHOutcome? {
        if arguments.first == "-G" {
            runs.append("route \(arguments[2])")
            return SSHOutcome(status: routes[arguments[2]] == nil ? 255 : 0, output: routes[arguments[2]] ?? "", errors: "")
        }
        #expect(arguments.count == 5 && arguments[0] == "-F" && arguments[2...3] == ["-O", "exit"])
        #expect(limit == .seconds(2))
        runs.append("exit")
        let process = processes[arguments[4]]
        if process?.isShared == true { process?.end(255) }
        return SSHOutcome(status: 0, output: "", errors: "")
    }

    private func begin(_ arguments: [String], _ environment: [String: String]) throws -> any SSHProcess {
        if [MacAdder.command, "pair"].contains(arguments.last) { return try beginLogin(arguments, environment) }
        #expect(arguments.count == 6 && arguments[0] == "-F" && arguments[2...3] == ["-oControlMaster=yes", "-T"])
        let id = arguments[4]
        #expect(processes[id]?.hasEnded != false, "The one before still runs")
        let values = try Self.values(arguments[1])
        #expect(values["Host"] == id)
        let control = try #require(values["ControlPath"])
        #expect(!FileManager.default.fileExists(atPath: control), "One was left behind")
        let address = try #require(SSHAddress("[\(values["HostName"]!)]:\(values["Port"]!)")).text
        runs.append("\(address) \(arguments[5])")
        environments.append(environment)
        knownHosts = try String(contentsOfFile: #require(values["UserKnownHostsFile"]), encoding: .utf8)

        var (output, input): ([Int32], [Int32]) = ([0, 0], [0, 0])
        try #require(pipe(&output) == 0 && pipe(&input) == 0)
        // A terminal pane's client would keep them open, and the link with them.
        (output + input).forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        let process = Process(read: output[0], write: input[1]) { [weak self] in self?.runs.append("terminate") }
        process.ignoresTerminate = ignoresTerminate
        processes[id] = process
        func say(_ text: String) { _ = write(output[1], text, text.utf8.count) }
        func close() { [output[1], input[0]].forEach { _ = Darwin.close($0) } }
        switch answers[address] ?? .ends(255, errors: "ssh: connect to host \(address) port 22: Connection refused\r\n") {
        case .mac(let hello):
            FileManager.default.createFile(atPath: control, contents: nil)
            // What the shell there printed comes first.
            say("Welcome\n\(LinkLine.marker)")
            let channel = DescriptorChannel(read: input[0], write: output[1], waitsForMarker: false)
            // Its own clock stands still: it says nothing by itself.
            let there = LinkSession(channel: channel, hello: hello, speaksFirst: true, expects: nil, clock: ManualClock())
            there.onAsk = onAsk
            process.isShared = true
            process.onEnd = { there.end() }
            there.onEnd = { [staysOpen] _ in if !staysOpen { process.end(0) } }
            self.there = there
            there.start()
        case .refusal(let refusal):
            say("\n\(LinkLine.marker)\(String(decoding: LinkMessage.refused(refusal).line, as: UTF8.self))\n")
            close()
            process.end(1)
        case .ends(let status, let errors, let output):
            say(output)
            close()
            process.end(status, errors: errors)
        case .nothing:
            process.onEnd = close
        }
        return process
    }

    private static func values(_ file: String) throws -> [Substring: String] {
        var values: [Substring: String] = [:]
        for line in try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            values[parts[0]] = parts[1].trimmingCharacters(in: ["\""])
        }
        return values
    }

    private func beginLogin(_ arguments: [String], _ environment: [String: String]) throws -> any SSHProcess {
        func after(_ option: String) -> String? { arguments.firstIndex(of: option).map { arguments[$0 + 1] } }
        let values = try after("--") == nil ? Self.values(#require(after("-F"))) : [:]
        let host = try #require(after("--") ?? values["HostName"])
        let address = try #require(SSHAddress("[\(host)]:\(after("-p") ?? values["Port"] ?? "22")")).text
        var (output, input): ([Int32], [Int32]) = ([0, 0], [0, 0])
        try #require(pipe(&output) == 0 && pipe(&input) == 0)
        // A terminal pane's client would keep them open, and the link with them.
        (output + input).forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        let process = Process(read: output[0], write: input[1]) { [weak self] in self?.runs.append("terminate") }
        let login = Login(arguments: arguments, environment: environment, process: process)
        logins.append(login)
        onLogin(login)
        let channel = DescriptorChannel(read: input[0], write: output[1], waitsForMarker: false)
        process.onEnd = { channel.close() }
        Task {
            var given: [String?] = []
            for question in questions { given.append(try? await Self.answer(question, environment, until: process)) }
            self.given = given
            if let first = given.first, first != password {
                return process.end(255, errors: "sam@\(host): Permission denied (publickey,password,keyboard-interactive).\r\n")
            }
            switch doors[address] ?? .ends(255, errors: "ssh: connect to host \(host) port 22: Operation timed out\r\n") {
            case .mac(let hello):
                channel.send(Data("Welcome\n\n\(LinkLine.marker)".utf8) + LinkMessage.hello(hello).line)
                for await line in channel.lines {
                    guard case .ask(let id, let request)? = LinkMessage(line: line) else { break }
                    let answer = await onAsk(request)
                    channel.send((refusesToPair.map { .refused($0) } ?? LinkMessage.answer(id: id, answer)).line)
                    break
                }
                process.end(0)
            case .refusal(let refusal):
                channel.send(Data("\n\(LinkLine.marker)".utf8) + LinkMessage.refused(refusal).line)
                process.end(1)
            case .ends(let status, let errors, let output):
                channel.send(Data(output.utf8))
                process.end(status, errors: errors)
            case .nothing: break
            }
        }
        return process
    }

    /// Asks as `ssh` does: starts the program and reads what it prints. `nil` when that is nothing.
    static func answer(_ question: String, _ environment: [String: String], until process: Process? = nil) async throws -> String? {
        let script = try #require(environment["SSH_ASKPASS"])
        let asking = try SystemSSH(program: URL(filePath: "/bin/sh")).start([script, question], environment: environment)
        let channel = DescriptorChannel(read: asking.read, write: asking.write, waitsForMarker: false)
        // It is in `ssh`'s process group, so it ends with it.
        let onEnd = process?.onEnd
        process?.onEnd = {
            asking.terminate()
            onEnd?()
        }
        var lines: [String] = []
        for await line in channel.lines { lines.append(String(decoding: line, as: UTF8.self)) }
        _ = await asking.ended()
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    @MainActor
    final class Process: SSHProcess {
        nonisolated let read: Int32
        nonisolated let write: Int32
        /// Others may use its connection, so it can be told to exit.
        var isShared = false
        var ignoresTerminate = false
        var onEnd: () -> Void = {}
        private let onTerminate: () -> Void
        private var outcome: SSHOutcome?
        private var waiting: [CheckedContinuation<SSHOutcome, Never>] = []

        init(read: Int32, write: Int32, onTerminate: @escaping () -> Void) {
            (self.read, self.write, self.onTerminate) = (read, write, onTerminate)
        }

        var hasEnded: Bool { outcome != nil }

        func end(_ status: Int32, errors: String = "") {
            guard outcome == nil else { return }
            let outcome = SSHOutcome(status: status, output: "", errors: errors)
            self.outcome = outcome
            waiting.forEach { $0.resume(returning: outcome) }
            waiting = []
            onEnd()
        }

        nonisolated func ended() async -> SSHOutcome { await end() }

        private func end() async -> SSHOutcome {
            if let outcome { return outcome }
            return await withCheckedContinuation { waiting.append($0) }
        }

        nonisolated func terminate() {
            MainActor.assumeIsolated {
                guard !hasEnded else { return }
                onTerminate()
                if !ignoresTerminate { end(255) }
            }
        }

        nonisolated func kill() {
            MainActor.assumeIsolated { end(255) }
        }
    }
}

// MARK: Two Macs to connect to

extension MacsFolder {
    /// With a short name: from a longer path the socket of a shared connection would go to a folder all tests have. Gone
    /// when the test run ends.
    static func made() -> MacsFolder {
        let url = FileManager.default.temporaryDirectory.appending(path: "wd-\(UUID().uuidString.prefix(8))")
        removeAtExit(url)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let folder = MacsFolder(url: url)
        #expect(folder.controlURL(.mini).path.hasPrefix(url.path))
        return folder
    }
}

extension MacID {
    static let mini = MacID("0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50")!
    static let studio = MacID("3d2c1b0a-52d4-4c1a-9f6e-2a8d7b1c4e50")!
}

extension MacHello {
    static func made(_ name: String = "Mac mini", id: MacID = .mini, chip: String = "M5 Pro", versions: ClosedRange<Int> = MacHello.versions,
                     addresses: [String] = ["mac-mini.local", "10.0.0.2"], hostKeys: [SSHPublicKey] = []) -> MacHello {
        MacHello(id: id, name: name, user: "sam", model: "Mac16,10", chip: chip, version: "1.5.0", oldest: versions.lowerBound,
                 newest: versions.upperBound, addresses: addresses, hostKeys: hostKeys)
    }
}

extension AddedMac {
    static let madeKey = SSHKeyPair(seed: Data(0..<32))!.publicKey

    static func made(_ name: String = "Mac mini", id: MacID = .mini, addresses: [String] = ["mac-mini.local", "10.0.0.2"],
                     configHost: String? = nil, addedAddress: String? = nil, lastContact: Date? = nil) -> AddedMac {
        AddedMac(id: id, name: name, chip: "M5 Pro", user: "sam", version: "1.5.0", addresses: addresses.map { SSHAddress($0)! },
                 configHost: configHost, addedAddress: addedAddress.flatMap { SSHAddress($0) }, hostKeys: [madeKey], lastContact: lastContact)
    }
}
