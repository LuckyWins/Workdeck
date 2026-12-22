import Foundation
import Testing
@testable import Workdeck

/// The server starter finds a server that answers; no process is started.
private struct AnsweringServer: ProgramRunning {
    func run(_ arguments: [String], environment: [String: String]) -> Int32? { 0 }
}

/// The panes a start keeps and lets go, in order: `keep free <name>`, `release <name>`.
@MainActor
private final class FakePanes: PaneReserving {
    var events: [String] = []

    func reserve(_ target: PaneTarget, for baseName: String) {
        switch target {
        case .free: events.append("keep free \(baseName)")
        case let .slot(slot): events.append("keep \(slot) \(baseName)")
        }
    }

    func release(_ baseName: String) { events.append("release \(baseName)") }
}

/// Starting a chat from Control Room (dialogs spec §4, "Start" and "Worktree"): fakes for tmux and git, folders of its
/// own, never `claude` or `codex`.
@MainActor
final class ChatStarterTests {
    private let folder = makeTemporaryDirectory()
    private let home = URL(filePath: "/Users/test")
    private let tmux = FakeWorkdeckTmux()
    private let git = FakeGitCheckouts()
    private let panes = FakePanes()
    private var accounts: [ClaudeInstance] = []
    private var codex: URL? = URL(filePath: "/opt/homebrew/bin/codex")
    private var log: [String] = []

    private var project: URL { folder.appending(path: "Workdeck") }

    init() throws {
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        accounts = [.main(home: home), .extra(named: "work", home: home)]
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func makeStarter(tmux: (any WorkdeckTmuxing)? = nil) -> ChatStarter {
        ChatStarter(
            tmux: tmux ?? self.tmux, git: git, panes: panes,
            accounts: { [unowned self] in accounts }, codexBinary: { [unowned self] in codex },
            log: { [unowned self] in log.append($0) }
        )
    }

    private func request(
        _ agent: AgentKind = .claudeCode, account: String? = "work", message: String = "", branch: String? = nil,
        target: PaneTarget = .free
    ) -> NewChatRequest {
        NewChatRequest(folder: project, agent: agent, account: account, message: message, worktreeBranch: branch, target: target)
    }

    // MARK: The command

    @Test func aStartedChatIsNamedByItsID() async throws {
        let name = try await makeStarter().start(request(message: "Build it, it's due")).get()
        let run = try #require(tmux.runs.first)
        #expect(tmux.runs.count == 1)
        #expect(UUID(uuidString: name) != nil && name == name.lowercased())
        #expect(run.baseName == name)
        #expect(run.directory == project)
        #expect(run.command == "cd '\(project.path)' && CLAUDE_CONFIG_DIR='/Users/test/.claude-work' CLAUDE_CODE_TMUX_TRUECOLOR=1 "
            + "claude --session-id \(name) -- 'Build it, it'\\''s due'")
        // Another chat, another ID.
        #expect(try await makeStarter().start(request()).get() != name)
    }

    @Test(arguments: ["", "  \n "]) func withoutAMessageThereIsNoPrompt(message: String) async throws {
        let name = try await makeStarter().start(request(account: "main", message: message)).get()
        #expect(tmux.runs.first?.command == "cd '\(project.path)' && CLAUDE_CODE_TMUX_TRUECOLOR=1 claude --session-id \(name)")
    }

    /// Codex gives its chats their IDs itself: the session's name is only a name.
    @Test func codexStartsWithItsOwnCommand() async throws {
        let name = try await makeStarter().start(request(.codex, account: nil, message: "-x hi")).get()
        #expect(UUID(uuidString: name) != nil)
        #expect(tmux.runs.first?.command == "cd '\(project.path)' && '/opt/homebrew/bin/codex' -- '-x hi'")
        _ = try await makeStarter().start(request(.codex, account: nil)).get()
        #expect(tmux.runs.last?.command == "cd '\(project.path)' && '/opt/homebrew/bin/codex'")
    }

    /// The app's own tmux controller over a fake tmux: every argument it gets, and the script that holds the command.
    @Test func theMessageIsNotInTmuxsArguments() async throws {
        let fake = try FakeTmux()
        FileManager.default.createFile(atPath: folder.appending(path: "socket").path, contents: Data())
        fake.sessions = []
        let scripts = folder.appending(path: "Scripts")
        let real = WorkdeckTmuxController(
            tmux: { fake.binary },
            starter: TmuxServerStarter(supportDirectory: folder.appending(path: "Support"), runner: AnsweringServer(),
                                       environment: ["PATH": "/usr/bin"], isExecutable: { _ in true }, call: { _ in nil }),
            workdeck: URL(filePath: "/Applications/Workdeck.app/Contents/Helpers/workdeck"),
            launcher: FakeTerminalLauncher(), scripts: FakeScriptRunner(), scriptFolder: scripts,
            call: fake.call, parentPID: { _ in nil }, workspace: FakeWorkspace(), socket: folder.appending(path: "socket")
        )
        real.showsInControlRoom = { _, _ in true }

        let name = try await makeStarter(tmux: real).start(request(message: "Secret plan")).get()

        let create = try #require(fake.calls.first { $0.contains("new-session") })
        #expect(create.contains(name))
        for argument in fake.calls.joined() { #expect(!argument.contains("Secret"), "\(argument)") }
        let script = try #require(try FileManager.default.contentsOfDirectory(at: scripts, includingPropertiesForKeys: nil).first)
        #expect(create.last == scripts.appending(path: script.lastPathComponent).path)
        #expect(try String(contentsOf: script, encoding: .utf8).contains("Secret plan"))
        #expect(try FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? Int == 0o700)
    }

    // MARK: The pane

    /// The pane is kept before anything slow and let go once the session was offered to the grid, however it ended.
    @Test func thePaneIsKeptWhileTheChatStarts() async throws {
        let kept = LockedValue<[String]>([])
        let panes = panes
        git.addGate = { kept.value = await panes.events }
        var shown: [String] = []
        tmux.showsInControlRoom = { name, isNew in
            shown.append("\(name) \(isNew) \(panes.events.count)")
            return true
        }
        let name = try await makeStarter().start(request(branch: "review", target: .slot(2))).get()
        #expect(kept.value == ["keep 2 \(name)"])
        #expect(shown == ["\(name) true 1"])
        #expect(panes.events == ["keep 2 \(name)", "release \(name)"])

        panes.events = []
        tmux.runSucceeds = false
        _ = await makeStarter().start(request())
        #expect(panes.events.map { $0.split(separator: " ").first } == ["keep", "release"])
        panes.events = []
        git.failure = GitError(message: "fatal: no")
        _ = await makeStarter().start(request(branch: "other"))
        #expect(panes.events.map { $0.split(separator: " ").first } == ["keep", "release"])
    }

    // MARK: The worktree

    @Test func aWorktreeComesFirstAndItsFailureStartsNothing() async throws {
        let name = try await makeStarter().start(request(message: "Go", branch: "feature/review")).get()
        let worktree = project.appending(path: ".claude/worktrees/feature-review")
        #expect(git.added == ["\(project.path) feature/review"])
        #expect(tmux.runs.map(\.directory) == [worktree])
        #expect(tmux.runs.first?.command.hasPrefix("cd '\(worktree.path)' && ") == true)
        #expect(tmux.runs.first?.baseName == name)

        git.failure = GitError(message: "fatal: 'x' is already used by worktree at '/p/x'")
        let failed = await makeStarter().start(request(branch: "x"))
        #expect(failed == .failure(.noWorktree(GitError(message: "fatal: 'x' is already used by worktree at '/p/x'"))))
        #expect(failed.failure?.message == "fatal: 'x' is already used by worktree at '/p/x'")
        #expect(tmux.runs.count == 1)
    }

    @Test func aFailedStartKeepsTheWorktreeAndSaysWhere() async throws {
        tmux.runSucceeds = false
        let worktree = project.appending(path: ".claude/worktrees/review")
        let failed = await makeStarter().start(request(branch: "review"))
        #expect(failed == .failure(.notStarted(worktree: worktree)))
        #expect(failed.failure?.message == "The chat could not be started. Its worktree is ready in \(worktree.path).")
        let plain = await makeStarter().start(request())
        #expect(plain == .failure(.notStarted(worktree: nil)))
        #expect(plain.failure?.message == "The chat could not be started.")
    }

    // MARK: What stops it before anything is made

    @Test func aGoneFolderIsSaidInTheCard() async throws {
        try FileManager.default.removeItem(at: project)
        let failed = await makeStarter().start(request(branch: "review"))
        #expect(failed == .failure(.folderMissing))
        #expect(failed.failure?.message == "This project's folder no longer exists.")
        #expect(git.added.isEmpty && tmux.runs.isEmpty && panes.events.isEmpty)
    }

    /// Turned off, removed or uninstalled since the card showed it: said before a worktree is made for nothing.
    @Test func whatIsGoneStopsItBeforeTheWorktree() async throws {
        accounts = [.main(home: home)]
        let noAccount = await makeStarter().start(request(branch: "review"))
        #expect(noAccount == .failure(.accountMissing("work")))
        #expect(noAccount.failure?.message == "The account work is turned off or removed.")

        codex = nil
        let noCodex = await makeStarter().start(request(.codex, account: nil, branch: "review"))
        #expect(noCodex == .failure(.codexMissing))
        #expect(noCodex.failure?.message == "Codex is not installed.")

        tmux.isAvailable = false
        let noTmux = await makeStarter().start(request(account: "main", branch: "review"))
        #expect(noTmux == .failure(.tmuxMissing))
        #expect(noTmux.failure?.message == "Needs tmux: brew install tmux")
        #expect(git.added.isEmpty && tmux.runs.isEmpty && panes.events.isEmpty)
    }

    // MARK: Privacy

    @Test func logsNameNoMessageOrBranch() async throws {
        let starter = makeStarter()
        _ = await starter.start(request(message: "Secret plan", branch: "secret-branch"))
        _ = await starter.start(request(.codex, account: nil, message: "Secret plan"))
        // From inside a worktree the project is its repository: the folder's name is a branch.
        let worktree = project.appending(path: ".claude/worktrees/secret-branch")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        var inside = request(message: "Secret plan")
        inside.folder = worktree
        _ = await starter.start(inside)
        tmux.runSucceeds = false
        _ = await starter.start(request(message: "Secret plan", branch: "secret-branch"))
        git.failure = GitError(message: "fatal: secret-branch")
        _ = await starter.start(request(message: "Secret plan", branch: "secret-branch"))
        #expect(log == [
            "new chat started in Workdeck on work", "new chat started in Workdeck with Codex", "new chat started in Workdeck on work",
            "new chat failed to start", "new chat failed to start",
        ])
    }

    @Test func descriptionsLeaveTextOut() {
        let secret = URL(filePath: "/secret/folder")
        let request = NewChatRequest(folder: secret, agent: .claudeCode, account: "work", message: "secret message",
                                     worktreeBranch: "secret-branch", target: .free)
        let errors: [ChatStartError] = [
            .folderMissing, .accountMissing("work"), .codexMissing, .tmuxMissing,
            .noWorktree(GitError(message: "secret reason")), .notStarted(worktree: secret), .notStarted(worktree: nil),
        ]
        for value in [request as Any] + errors.map({ $0 as Any }) {
            var dumped = ""
            dump(value, to: &dumped)
            for text in ["\(value)", String(reflecting: value), dumped] { #expect(!text.contains("secret"), "\(text)") }
        }
    }
}

private extension Result {
    var failure: Failure? {
        guard case .failure(let error) = self else { return nil }
        return error
    }
}
