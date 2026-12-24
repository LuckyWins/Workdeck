import Darwin
import Foundation
import Synchronization
import Testing
@testable import Workdeck

/// Finding a `claude` that Workdeck does not know (past chats spec §3), on processes these tests start: the system's `bash`
/// through links in a temporary folder, stopped before they run anything. Nobody else's process is read.
///
/// Links, never copies: macOS checks each new program as it starts, and dozens of copies that were gone again before that
/// was done ended its `syspolicyd` on every run. Until that is back no program starts on the Mac, once for 13 minutes
/// (2026-12-23).
final class ClaudeProcessesTests {
    private let home = makeTemporaryDirectory()
    private let folder: String
    private let id = "0f0e0d0c-1111-4222-8333-444455556666"
    private var started: [Int32] = []
    /// The file each process stands for: the system tells `bash`'s own for all of them.
    private var files: [Int32: String] = [:]
    /// The other ends of the terminals some of them have, and of the pipes those write to.
    private var otherEnds: [Int32] = []

    init() throws {
        folder = home.appending(path: "project").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    deinit {
        for pid in started { Self.end(pid) }
        for end in otherEnds { close(end) }
        try? FileManager.default.removeItem(at: home)
    }

    private static func end(_ pid: Int32) {
        kill(pid, SIGKILL)
        waitpid(pid, nil, 0)
    }

    /// A process as of a program at `file` in the temporary folder, called `name`, that works in the folder, or in `directory`.
    private func start(_ file: String, as name: String? = nil, _ arguments: [String] = [], in directory: String? = nil) throws -> Int32 {
        let program = home.appending(path: file)
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.createSymbolicLink(at: program, withDestinationURL: URL(filePath: "/bin/bash"))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addchdir(&actions, directory ?? folder)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_START_SUSPENDED | POSIX_SPAWN_SETSID))
        var words = ([name ?? program.path] + arguments).map { strdup($0) } + [nil]
        defer { words.forEach { free($0) } }
        var pid: Int32 = 0
        try #require(posix_spawn(&pid, program.path, &actions, &attributes, &words, environ) == 0)
        started.append(pid)
        files[pid] = program.path
        return pid
    }

    /// The same with a terminal of its own, as in a window of Terminal. Only a process itself can take one, so the system's `perl`
    /// does and becomes the system's `yes`, which takes any arguments and waits once its pipe is full.
    private func startInTerminal(_ file: String, as name: String? = nil, _ arguments: [String] = []) async throws -> Int32 {
        let program = home.appending(path: file)
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.createSymbolicLink(at: program, withDestinationURL: URL(filePath: "/usr/bin/yes"))
        let terminal = posix_openpt(O_RDWR | O_NOCTTY)
        try #require(terminal >= 0 && grantpt(terminal) == 0 && unlockpt(terminal) == 0)
        otherEnds.append(terminal)
        let path = String(cString: try #require(ptsname(terminal)))
        var ends: [Int32] = [0, 0]
        try #require(pipe(&ends) == 0)
        defer { close(ends[1]) }
        otherEnds.append(ends[0])
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, ends[1], 1)
        // 0x20007461 is TIOCSCTTY.
        let script = "use POSIX (); POSIX::setsid(); open(STDIN, '+<', shift) or die; ioctl(STDIN, 0x20007461, 0); my $file = shift; exec {$file} @ARGV"
        var words = (["perl", "-e", script, path, program.path, name ?? program.path] + arguments).map { strdup($0) } + [nil]
        defer { words.forEach { free($0) } }
        var pid: Int32 = 0
        try #require(posix_spawn(&pid, "/usr/bin/perl", &actions, nil, &words, environ) == 0)
        started.append(pid)
        files[pid] = program.path
        var time = OwnTime(.seconds(10))
        while UserProcesses.file(of: pid) != "/usr/bin/yes", time.isLeft() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(UserProcesses.file(of: pid) == "/usr/bin/yes")
        return pid
    }

    /// The system as it is, but for the files of the processes the tests started.
    private func system(_ pids: [Int32]) -> SystemClaudeProcesses {
        SystemClaudeProcesses(processes: { pids }, file: { [files] in files[$0] })
    }

    private func mayRun(_ pid: Int32, known: Set<Int32> = [], startedIn panes: [TmuxSession] = []) async -> Bool {
        await system([pid]).mayRun(chat: id, in: folder, besides: known, startedIn: panes)
    }

    @Test func oneInTheChatsFolderMayRunIt() async throws {
        let pid = try start("bin/claude")
        #expect(await mayRun(pid))
        #expect(await !mayRun(pid, known: [pid]), "Workdeck knows what it runs")
        // The same folder by another way there.
        let link = home.appending(path: "link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: folder)
        #expect(await system([pid]).mayRun(chat: id, in: link, besides: [], startedIn: []))
        #expect(await !system([pid]).mayRun(chat: id, in: home.path, besides: [], startedIn: []))
    }

    @Test(arguments: [["--resume", "ID"], ["--model", "opus", "--session-id=ID"], ["-r", "0f0e"], []])
    func oneStartedWithTheChatsIDMayRunItAnywhere(arguments: [String]) async throws {
        let pid = try start("bin/claude", arguments.map { $0.replacing("ID", with: id) }, in: home.path)
        #expect(await mayRun(pid) == arguments.contains { $0.contains("ID") })
    }

    @Test(arguments: [
        ("bin/claude", []), (".local/share/claude/versions/2.1.355", ["--resume"]),
        ("lib/node_modules/@anthropic-ai/claude-code/bin/claude.exe", []),
        ("bin/node", ["--max-old-space-size=8192", "/usr/local/bin/claude", "-c"]),
        ("bin/bun", ["/lib/node_modules/@anthropic-ai/claude-code/cli.js"]),
    ] as [(String, [String])])
    func theWaysClaudeCodeRuns(file: String, arguments: [String]) async throws {
        #expect(await mayRun(try start(file, arguments)))
    }

    /// Node gives a program's arguments up to the title it sets.
    @Test func claudeCodeUnderNodeIsKnownByItsTitle() async throws {
        #expect(await mayRun(try start("bin/node", as: "claude", ["", ""])))
    }

    @Test(arguments: [
        ("Claude.app/Contents/MacOS/Claude", []), ("Claude.app/Contents/Frameworks/Claude Helper", []), ("bin/claude-monitor", []),
        ("other/versions/2.1.355", []), ("bin/node", ["server.js", "--client", "claude"]), ("bin/node", []), ("bin/vim", ["ID"]),
    ] as [(String, [String])])
    func otherProgramsRunNoChat(file: String, arguments: [String]) async throws {
        #expect(await !mayRun(try start(file, arguments.map { $0.replacing("ID", with: id) })))
    }

    /// A chat greps with Claude Code's own program, for a chat's ID too.
    @Test(arguments: ["rg", "ugrep", "bfs"]) func itsSearchesRunNoChat(name: String) async throws {
        #expect(await !mayRun(try start("claude/versions/2.1.355", as: name, [id, "."])))
    }

    /// The chat in the terminal is a process of its own; a host that was started for this chat is as good as it.
    @Test(arguments: ["daemon", "--bg-pty-host"]) func whatHostsBackgroundChatsRunsNone(first: String) async throws {
        #expect(await !mayRun(try start("one/claude", [first, "run"])))
        #expect(await mayRun(try start("two/claude", [first, "run", "--session-id", id])))
    }

    /// A fork reads the chat it resumes and writes one of its own. A chat sent to the background goes on as such a copy, and the
    /// host of its terminal has the copy's arguments after its own.
    @Test(arguments: [
        (["--bg-pty-host", "--", "--session-id", "NEW", "--fork-session", "--resume", "/p/ID.jsonl"], false),
        (["--bg-pty-host", "--", "--session-id", "NEW", "--resume", "ID"], true),
        (["--bg-pty-host", "--", "--session-id", "ID", "--fork-session", "--resume", "NEW"], true),
        (["--session-id", "NEW", "--fork-session", "--resume", "ID"], false), (["-r", "ID", "--fork-session"], false),
        (["--resume=ID", "--fork-session"], false), (["--fork-session", "--resume", "NEW", "Go on with ID"], true),
    ] as [([String], Bool)])
    func aForkDoesNotRunTheChatItResumes(arguments: [String], runsIt: Bool) async throws {
        let arguments = arguments.map { $0.replacing("ID", with: id).replacing("NEW", with: "0a0b0c0d-1111-4222-8333-444455556666") }
        #expect(await mayRun(try start("bin/claude", arguments, in: home.path)) == runsIt)
    }

    /// The copy itself is a `claude` nobody knows until it reports.
    @Test func aBackgroundCopyIsADoubtInTheChatsFolder() async throws {
        let copy = ["--session-id", "0a0b0c0d-1111-4222-8333-444455556666", "--fork-session", "--resume", id]
        #expect(await mayRun(try start("one/claude", copy)))
        #expect(await !mayRun(try start("two/claude", ["--bg-pty-host", "--"] + copy)))
    }

    /// A chat Workdeck started a moment ago works in the folder too, and is known by its pane: the pane's process or one under
    /// it, as these are under the tests'.
    @Test func whatWorkdeckStartedForAnotherChatRunsNone() async throws {
        let (chat, named) = (try start("one/claude"), try start("two/claude", ["--resume", id]))
        for pane in [chat, getpid()] {
            #expect(await !mayRun(chat, startedIn: [TmuxSession(name: "n1", panePID: pane)]))
        }
        #expect(await mayRun(chat, startedIn: [TmuxSession(name: "n1", panePID: named), TmuxSession(name: "n2")]))
        #expect(await mayRun(named, startedIn: [TmuxSession(name: "n1", panePID: named)]), "its arguments name this chat")
    }

    /// An update removes the version that still runs: its file has no path any more. Not done here for real, as macOS ends a
    /// program just started whose file goes.
    @Test func oneWhoseFileIsGoneIsStillFound() async throws {
        let (chat, other) = (try start("claude/versions/2.1.355"), try start("bin/vim"))
        #expect(await SystemClaudeProcesses(processes: { [chat] }, file: { _ in nil }).mayRun(chat: id, in: folder, besides: [], startedIn: []))
        #expect(await !SystemClaudeProcesses(processes: { [other] }, file: { _ in nil }).mayRun(chat: id, in: folder, besides: [], startedIn: []))
    }

    /// A doubt while it runs, and none once it has gone.
    @Test func aFolderThatCannotBeRead() async throws {
        let pid = try start("bin/claude", in: home.path)
        var system = system([pid])
        system.folder = { _ in nil }
        #expect(await system.mayRun(chat: id, in: folder, besides: [], startedIn: []))
        let leaves: @Sendable (Int32) -> String? = {
            Self.end($0)
            return nil
        }
        system.folder = leaves
        #expect(await !system.mayRun(chat: id, in: folder, besides: [], startedIn: []))
        started = []
        #expect(await !mayRun(pid))
    }

    /// Without the tests' own word for it: the program's real file is read, so a link's name counts for nothing.
    @Test func aProgramIsKnownByItsFileNotByALink() async throws {
        let pid = try start("bin/claude")
        #expect(await mayRun(pid))
        #expect(await !SystemClaudeProcesses(processes: { [pid] }).mayRun(chat: id, in: folder, besides: [], startedIn: []))
    }

    @Test func theUsersProcessesAreListed() async throws {
        let pid = try start("bin/claude")
        let listed = UserProcesses.all()
        #expect(listed.contains(pid) && listed.contains(getpid()) && !listed.contains(1))
        #expect(await SystemClaudeProcesses(processes: { [] }).mayRun(chat: id, in: folder, besides: [], startedIn: []), "a list that was not read")
    }

    // MARK: Chats nobody knows (other Macs clarity spec §3)

    private func chats(_ pids: [Int32], known: Set<Int32> = []) async -> [Int32] {
        await system(pids).chats(besides: known).map(\.pid).sorted()
    }

    @Test func oneWithATerminalIsAChat() async throws {
        let (chat, other) = (try await startInTerminal("one/claude"), try start("two/claude"))
        #expect(await chats([chat, other]) == [chat], "one without a terminal is no chat of a person's")
        #expect(await chats([chat], known: [chat]) == [])
        #expect(await chats([]) == [])
        // The same each time, as it is told by its start.
        let seen = await system([chat]).chats(besides: [])
        #expect(await system([chat]).chats(besides: []) == seen)
        #expect(seen.first.map { abs($0.start.timeIntervalSinceNow) < 600 } == true)
    }

    @Test(arguments: [
        ("claude/versions/2.1.355", ["--resume"]), ("bin/claude", ["--dangerously-skip-permissions", "Fix the print-out -p"]),
        ("bin/claude", ["-c", "--model", "opus"]), ("bin/node", ["/usr/local/bin/claude"]),
    ] as [(String, [String])])
    func theWaysAChatRuns(file: String, arguments: [String]) async throws {
        let pid = try await startInTerminal(file, arguments)
        #expect(await chats([pid]) == [pid])
    }

    /// Those that answer and end, serve chats, do something else than chat, or run no session hooks of the user's.
    @Test(arguments: [
        ["-p"], ["--print", "Hello"], ["--model", "opus", "-p", "Hello"], ["-cp", "Go on"], ["--output-format", "stream-json"],
        ["--input-format=stream-json"], ["daemon", "run"], ["--bg-pty-host", "--", "--session-id", "x"], ["--bg", "Fix it"], ["mcp", "serve"],
        ["auth", "login"], ["setup-token"], ["agents"], ["attach", "0f0e"], ["--debug", "update"], ["--bare"], ["--setting-sources", "project"],
        ["--bg-spare"], ["--agent-id", "a1"], ["--team-name=docs"], ["--parent-session-id", "x"],
    ])
    func whatIsNoChatWithATerminal(arguments: [String]) async throws {
        #expect(await chats([try await startInTerminal("bin/claude", arguments)]) == [])
    }

    @Test(arguments: [
        ("Claude.app/Contents/MacOS/Claude", []), ("bin/vim", ["claude"]), ("bin/node", ["server.js", "claude"]),
    ] as [(String, [String])])
    func otherProgramsAreNoChats(file: String, arguments: [String]) async throws {
        #expect(await chats([try await startInTerminal(file, arguments)]) == [])
    }

    /// Under Node its name lies over its arguments: `claude -p` reads the same.
    @Test func oneWhoseArgumentsAreGoneIsADoubt() async throws {
        #expect(await chats([try await startInTerminal("bin/node", as: "claude", ["", ""])]) == [])
    }

    /// What a chat started is that chat's, however far down; so is what a known one was started through.
    @Test func whatBelongsToAKnownChatIsNone() async throws {
        let (chat, other) = (try await startInTerminal("one/claude"), try await startInTerminal("two/claude"))
        #expect(await chats([chat], known: [getpid()]) == [], "these are under the tests'")
        var system = system([chat])
        system.parent = { $0 == chat ? 900_001 : $0 < 900_009 ? $0 + 1 : 1 }
        #expect(await system.chats(besides: [900_009]) == [])
        #expect(await system.chats(besides: [900_020]).map(\.pid) == [chat])
        // One that no store knows either.
        system = self.system([chat, other])
        system.parent = { $0 == other ? chat : 1 }
        #expect(await system.chats(besides: []).map(\.pid) == [chat])
        #expect(await system.chats(besides: [other]) == [], "a launcher of the known one")
        // Parents that go round, as when a PID is taken anew.
        system.parent = { $0 == chat ? 900_001 : chat }
        #expect(await system.chats(besides: []).map(\.pid) == [chat])
    }

    /// The service of background chats and the host of such a chat's terminal: what runs under them has no person's terminal.
    @Test(arguments: ["daemon", "--bg-pty-host"]) func aBackgroundChatIsNone(host first: String) async throws {
        let (host, chat) = (try start("one/claude", [first, "run"]), try await startInTerminal("two/claude", ["--session-id", id]))
        var system = system([host, chat])
        system.parent = { $0 == chat ? 900_001 : $0 == 900_001 ? host : 1 }
        #expect(await system.chats(besides: []) == [])
        system.parent = { $0 == chat ? 900_001 : 1 }
        #expect(await system.chats(besides: []).map(\.pid) == [chat])
    }

    /// Unlike before a chat goes on, a doubt says nothing.
    @Test func whatCannotBeReadIsNoChat() async throws {
        let pid = try await startInTerminal("bin/claude")
        var system = system([pid])
        system.parent = { _ in nil }
        #expect(await system.chats(besides: []) == [])
        Self.end(pid)
        started = []
        #expect(await chats([pid]) == [])
        #expect(await SystemClaudeProcesses(processes: { [1] }, file: { _ in "/bin/claude" }).chats(besides: []) == [], "another user's")
    }

    /// An update removes the version that still runs, and a chat from before the hooks is an old one.
    @Test func aChatWhoseFileIsGoneCounts() async throws {
        let pid = try await startInTerminal("claude/versions/2.1.355")
        #expect(await SystemClaudeProcesses(processes: { [pid] }, file: { _ in nil }).chats(besides: []).map(\.pid) == [pid])
    }

    @Test func theLookIsOffTheMainActor() async throws {
        let wasOnMain = Mutex(true)
        _ = await SystemClaudeProcesses(processes: {
            wasOnMain.withLock { $0 = Thread.isMainThread }
            return []
        }).chats(besides: [])
        #expect(!wasOnMain.withLock { $0 })
    }
}
