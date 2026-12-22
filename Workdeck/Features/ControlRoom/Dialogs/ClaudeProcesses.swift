import Darwin
import Foundation

/// Looks for a `claude` the store does not know (past chats spec §3): one that runs since before its session hooks were
/// connected never tells of itself. `SystemClaudeProcesses`; tests use a fake.
nonisolated protocol ClaudeProcessLooking: Sendable {
    /// Whether a `claude` of this user, none of `known`, may run the chat: its arguments name the chat, or it works in the
    /// chat's folder and in none of `panes`, where Workdeck started other chats.
    func mayRun(chat id: String, in folder: String, besides known: Set<Int32>, startedIn panes: [TmuxSession]) async -> Bool
}

/// Reads the processes that run now. Arguments can hold a person's prompt: they are compared here, and nothing of them is
/// kept, told or logged.
nonisolated struct SystemClaudeProcesses: ClaudeProcessLooking {
    /// Tests give those they started, and a file or folder that cannot be read.
    var processes: @Sendable () -> [Int32] = { Self.processesOfThisUser() }
    var file: @Sendable (Int32) -> String? = { Self.file(of: $0) }
    var folder: @Sendable (Int32) -> String? = { Self.folder(of: $0) }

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
        if ["daemon", "--bg-pty-host"].contains(start.arguments.dropFirst().first) { return false }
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

    // MARK: What is Claude Code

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

    static func processesOfThisUser() -> [Int32] {
        // Told without a buffer: the bytes for every process, other users' too, and some to spare.
        let size = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)
        guard size > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(size) / MemoryLayout<Int32>.stride)
        let filled = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, size)
        return pids.prefix(max(0, Int(filled)) / MemoryLayout<Int32>.stride).filter { $0 > 0 }
    }

    /// The program's file, links followed. `nil` also when an update has removed it since: `start(of:)` still names it.
    private static func file(of pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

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

    private static func isRunning(_ pid: Int32) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size
    }

    private static func realPath(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }
}
