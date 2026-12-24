import Darwin
import Foundation

/// Looks for a `claude` the store does not know (past chats spec §3): one that runs since before its session hooks were
/// connected never tells of itself. `SystemClaudeProcesses`; tests use a fake.
nonisolated protocol ClaudeProcessLooking: Sendable {
    /// Whether a `claude` of this user, none of `known`, may run the chat: its arguments name the chat, or it works in the
    /// chat's folder and in none of `panes`, where Workdeck started other chats.
    func mayRun(chat id: String, in folder: String, besides known: Set<Int32>, startedIn panes: [TmuxSession]) async -> Bool

    /// The chats a person has in a terminal that are none of `known`, nor started by one (other Macs clarity spec §3). Here a
    /// doubt says nothing: a process that cannot be read, or may be no such chat, is left out.
    func chats(besides known: Set<Int32>) async -> Set<ClaudeProcess>
}

/// A process that is Claude Code: all that is kept of one. Its start tells it from a later one with its ID.
nonisolated struct ClaudeProcess: Hashable, Sendable {
    let pid: Int32
    let start: Date
}

/// Reads the processes that run now. Arguments can hold a person's prompt: they are compared here, and nothing of them is
/// kept, told or logged.
nonisolated struct SystemClaudeProcesses: ClaudeProcessLooking {
    /// Tests give those they started, and a file or folder that cannot be read.
    var processes: @Sendable () -> [Int32] = { UserProcesses.all() }
    var file: @Sendable (Int32) -> String? = { UserProcesses.file(of: $0) }
    var folder: @Sendable (Int32) -> String? = { Self.folder(of: $0) }
    var parent: @Sendable (Int32) -> Int32? = { CodexProcess.parentPID($0) }

    @concurrent func mayRun(chat id: String, in folder: String, besides known: Set<Int32>, startedIn panes: [TmuxSession]) async -> Bool {
        let folder = Self.realPath(folder)
        let running = processes()
        // Workdeck is one of them: a list without any was not read.
        return running.isEmpty || running.contains { !known.contains($0) && mayRun($0, chat: id, in: folder, startedIn: panes) }
    }

    /// What cannot be read of a `claude` is a doubt, unless it has gone.
    private func mayRun(_ pid: Int32, chat id: String, in chatFolder: String, startedIn panes: [TmuxSession]) -> Bool {
        let file = file(pid)
        if let file, !Self.isClaude(file), !Self.runsScripts(file) { return false }
        guard let start = Self.start(of: pid) else { return file.map(Self.isClaude) == true && Self.isRunning(pid) }
        guard Self.isClaudeCode(file ?? start.file, start.arguments) else { return false }
        if Self.names(id, in: start.arguments) { return true }
        // The service of background chats and the host of such a chat's terminal work in its folder too, and run none
        // themselves: the chat is a process of its own.
        if Self.hostsChats(start.arguments) { return false }
        // Another chat, which Workdeck started and which has not told of itself yet.
        if WorkdeckTmux.sessionName(runningProcess: pid, parent: CodexProcess.parentPID, in: panes) != nil { return false }
        guard let folder = folder(pid) else { return Self.isRunning(pid) }
        return Self.realPath(folder) == chatFolder
    }

    /// Whether the arguments have the chat's ID. Not as the chat a fork resumes: it reads that one and writes a new one.
    private static func names(_ id: String, in arguments: [String]) -> Bool {
        let isFork = arguments.contains("--fork-session")
        return zip([""] + arguments, arguments).contains { option, argument in
            argument.contains(id) && !(isFork && (["--resume", "-r"].contains(option) || argument.hasPrefix("--resume=")))
        }
    }

    // MARK: Chats nobody knows

    @concurrent func chats(besides known: Set<Int32>) async -> Set<ClaudeProcess> {
        let found = processes().compactMap { known.contains($0) ? nil : chat($0) }
        guard !found.isEmpty else { return [] }
        // What a known chat was started through, as npm's launcher, is that chat.
        let launchers = known.reduce(into: Set<Int32>()) { $0.formUnion(ancestors(of: $1) ?? []) }
        let chats = known.union(found.map(\.pid))
        return Set(found.filter { process in
            guard !launchers.contains(process.pid), let ancestors = ancestors(of: process.pid) else { return false }
            return chats.isDisjoint(with: ancestors.subtracting([process.pid])) && !ancestors.contains(where: isHost)
        })
    }

    /// The process as a chat in a terminal; `nil` for any other, and for a doubt.
    private func chat(_ pid: Int32) -> ClaudeProcess? {
        let file = file(pid)
        if let file, !Self.isClaude(file), !Self.runsScripts(file) { return nil }
        guard let info = Self.info(of: pid), info.pbi_flags & UInt32(PROC_FLAG_CONTROLT) != 0,
              let start = Self.start(of: pid), Self.isClaudeCode(file ?? start.file, start.arguments),
              // Under Node its name may lie over the arguments that would say what it is.
              !(Self.runsScripts(file ?? start.file) && start.arguments.first == "claude"),
              !Self.hostsChats(start.arguments), !Self.isNoChat(start.arguments.dropFirst()) else { return nil }
        let seconds = TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
        return ClaudeProcess(pid: pid, start: Date(timeIntervalSince1970: seconds))
    }

    /// Whether it serves background chats: what runs under it has a terminal that no person has.
    private func isHost(_ pid: Int32) -> Bool {
        let file = file(pid)
        if let file, !Self.isClaude(file), !Self.runsScripts(file) { return false }
        guard let start = Self.start(of: pid) else { return false }
        return Self.isClaudeCode(file ?? start.file, start.arguments) && Self.hostsChats(start.arguments)
    }

    /// All of them, up to the first process; `nil` when the process has gone.
    private func ancestors(of pid: Int32) -> Set<Int32>? {
        guard var next = parent(pid) else { return nil }
        var ancestors: Set<Int32> = []
        while next > 1, ancestors.insert(next).inserted, let parent = parent(next) { next = parent }
        return ancestors
    }

    /// Options with which it answers and ends, hands the chat to another process, or leaves the user's hooks out.
    private static let otherOptions: Set<String> = [
        "--print", "--input-format", "--output-format", "--help", "--version", "--bg", "--background", "--cloud", "--desktop", "--tmux",
        "--bare", "--safe-mode", "--setting-sources", "--bg-spare",
        // A teammate, which the chat that leads its team started.
        "--agent-id", "--team-name", "--parent-session-id",
    ]
    /// Its commands that open no chat, though some wait in a terminal for long.
    private static let commands: Set<String> = [
        "accept-program", "agents", "attach", "auth", "auto-mode", "config", "doctor", "gateway", "import", "install", "kill", "login", "logout",
        "logs", "mcp", "migrate-installer", "plugin", "plugins", "purge", "remote-control", "respawn", "rm", "setup-token", "stop",
        "ultrareview", "update", "upgrade",
    ]

    /// Whether the arguments may be of something else than a chat. One word of a prompt or a name can read so too: that is a
    /// doubt.
    private static func isNoChat(_ arguments: ArraySlice<String>) -> Bool {
        arguments.contains { argument in
            if commands.contains(argument) || otherOptions.contains(String(argument.prefix { $0 != "=" })) { return true }
            // `-p`, also with others: `-cp`.
            let letters = argument.dropFirst()
            return argument.hasPrefix("-") && letters.allSatisfy(\.isLetter) && letters.contains { "phv".contains($0) }
        }
    }

    // MARK: What is Claude Code

    /// The service of background chats, or the host of such a chat's terminal.
    private static func hostsChats(_ arguments: [String]) -> Bool {
        ["daemon", "--bg-pty-host"].contains(arguments.dropFirst().first)
    }

    /// Whether the process is Claude Code, by its file or by the script it runs.
    private static func isClaudeCode(_ file: String, _ arguments: [String]) -> Bool {
        let name = arguments.first.map(Self.name) ?? ""
        // A chat searches with its own program under these names.
        if ["rg", "ugrep", "bfs"].contains(name) { return false }
        guard runsScripts(file) else { return isClaude(file) }
        // Under Node, Claude Code writes its name over its arguments.
        guard name != "claude" else { return true }
        let script = arguments.dropFirst().first { !$0.hasPrefix("-") } ?? ""
        return Self.name(script) == "claude" || script.contains("/@anthropic-ai/claude-code/")
    }

    /// `claude`, npm's `claude.exe`, or a version of the native install: `…/claude/versions/2.1.355`. Not Claude.app, whose
    /// program is `Claude`.
    private static func isClaude(_ file: String) -> Bool {
        ["claude", "claude.exe"].contains(name(file)) || file.split(separator: "/").dropLast().suffix(2) == ["claude", "versions"]
    }

    private static func runsScripts(_ file: String) -> Bool { ["node", "bun"].contains(name(file)) }

    private static func name(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? "" }

    // MARK: Reading a process

    /// The file the process was started from and its arguments. Its environment comes after them and is not looked at.
    private static func start(of pid: Int32) -> (file: String, arguments: [String])? {
        var name = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        let countSize = MemoryLayout<Int32>.size
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > countSize else { return nil }
        let count = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var rest = bytes[countSize..<size]
        func next() -> String {
            let text = rest.prefix { $0 != 0 }
            rest = rest.dropFirst(text.count + 1)
            return String(decoding: text, as: UTF8.self)
        }
        let file = next()
        rest = rest.drop { $0 == 0 }
        return (file, (0..<max(0, count)).map { _ in next() })
    }

    private static func folder(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    private static func isRunning(_ pid: Int32) -> Bool { info(of: pid) != nil }

    private static func info(of pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private static func realPath(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }
}
