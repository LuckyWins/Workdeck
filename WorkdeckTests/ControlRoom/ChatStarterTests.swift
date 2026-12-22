import Foundation
import Testing
@testable import Workdeck

/// The server starter finds a server that answers; no process is started.
private struct AnsweringServer: ProgramRunning {
    func run(_ arguments: [String], environment: [String: String]) -> Int32? { 0 }
}

/// The panes a start keeps, uses and lets go, in order: `keep free <name>`, `show new <name>`, `release <name>`.
@MainActor
private final class FakePanes: PaneReserving {
    var events: [String] = []
    /// A pane can take the chat.
    var takesChats = true

    func show(session: String, isNew: Bool) -> Bool {
        events.append("show \(isNew ? "new" : "open") \(session)")
        return takesChats
    }

    func reserve(_ target: PaneTarget, for baseName: String, takesKeyboard: Bool) {
        switch target {
        case .free: events.append("keep free \(baseName)")
        case .open: events.append("keep open \(baseName)")
        case let .slot(slot), let .picked(slot): events.append("keep \(slot) \(baseName)")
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
            accounts: { [unowned self] in accounts }, codexBinary: { [unowned self] in codex }, sleep: { _ in },
            log: { [unowned self] in log.append($0) }
        )
    }

    private func request(
        _ agent: AgentKind = .claudeCode, account: String? = "work", message: String = "", branch: String? = nil,
        target: PaneTarget = .free
    ) -> NewChatRequest {
        NewChatRequest(folder: project, agent: agent, account: account, message: message,
                       worktree: branch.map { .new(branch: $0, from: nil) }, target: target)
    }

    private func makeFolder(_ path: String) throws -> URL {
        let url = project.appending(path: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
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

    /// An ESC could write to the terminal's own channel, and nothing after a NUL would reach the agent, the closing quote
    /// included. A message of nothing else is none.
    @Test func controlCharactersAreLeftOut() async throws {
        let name = try await makeStarter().start(request(account: "main", message: "a\u{0}b\u{1B}[201~\u{9B}c\r\n\td\u{7F}")).get()
        #expect(tmux.runs.last?.command.hasSuffix("--session-id \(name) -- 'ab[201~c\n\td'") == true)
        let bare = try await makeStarter().start(request(account: "main", message: "\u{0}\u{1B}")).get()
        #expect(tmux.runs.last?.command.hasSuffix("--session-id \(bare)") == true)
    }

    /// Past the system's limit on arguments the login shell fails after tmux said yes, and the message would be lost. What
    /// counts is the quoted text: an apostrophe takes four bytes.
    @Test func aMessageTooLongIsRefused() async throws {
        #expect(await makeStarter().start(request(message: String(repeating: "a", count: 199_998))).failure == nil)
        for message in [String(repeating: "a", count: 199_999), String(repeating: "'", count: 50_000), String(repeating: "я", count: 100_000)] {
            let failed = await makeStarter().start(request(message: message, branch: "review"))
            #expect(failed == .failure(.messageTooLong))
            #expect(failed.failure?.message == "This message is too long to start a chat with. Start the chat, then paste it.")
        }
        #expect(tmux.runs.count == 1 && git.added.isEmpty)
    }

    /// The app's own tmux controller over a fake tmux: every argument it gets, and the script that holds the command. A
    /// worktree's folder has its branch's name, so tmux is given the repository's.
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

        let name = try await makeStarter(tmux: real).start(request(message: "Secret plan", branch: "secret/branch")).get()

        let create = try #require(fake.calls.first { $0.contains("new-session") })
        #expect(create.contains(name))
        for argument in fake.calls.joined() { #expect(!argument.lowercased().contains("secret"), "\(argument)") }
        let directory = try #require(create.firstIndex(of: "-c"))
        #expect(create[directory + 1] == project.path)
        let script = try #require(try FileManager.default.contentsOfDirectory(at: scripts, includingPropertiesForKeys: nil).first)
        #expect(create.last == scripts.appending(path: script.lastPathComponent).path)
        let command = try String(contentsOf: script, encoding: .utf8)
        #expect(command.contains("Secret plan") && command.contains("\(project.path)/.claude/worktrees/secret-branch"))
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

    /// What its card follows: the pane kept under the name of the chat's session, then git's checkout, begun and over
    /// whatever came of it. A chat in the project folder waits for no git.
    @Test func theStepsOfAStart() async throws {
        let steps = LockedValue<[ChatStartStep]>([])
        let meanwhile = LockedValue<ChatStartStep?>(nil)
        git.addGate = { meanwhile.value = steps.value.last }
        let name = try await makeStarter().start(request(branch: "review")) { steps.value.append($0) }.get()
        #expect(steps.value == [.paneKept(baseName: name), .checkout(isRunning: true), .checkout(isRunning: false)])
        #expect(meanwhile.value == .checkout(isRunning: true))
        steps.value = []
        git.failure = GitError(message: "fatal: no")
        _ = await makeStarter().start(request(branch: "other")) { steps.value.append($0) }
        #expect(steps.value.suffix(2) == [.checkout(isRunning: true), .checkout(isRunning: false)])
        steps.value = []
        _ = await makeStarter().start(request()) { steps.value.append($0) }
        #expect(steps.value.count == 1 && !steps.value.contains(.checkout(isRunning: true)))
    }

    // MARK: The worktree

    @Test func aWorktreeComesFirstAndItsFailureStartsNothing() async throws {
        let name = try await makeStarter().start(request(message: "Go", branch: "feature/review")).get()
        let worktree = project.appending(path: ".claude/worktrees/feature-review")
        #expect(git.added == ["\(project.path) new feature/review from HEAD"])
        #expect(tmux.runs.map(\.directory) == [project])
        #expect(tmux.runs.first?.command.hasPrefix("cd '\(worktree.path)' && ") == true)
        #expect(tmux.runs.first?.baseName == name)

        var hotfix = request()
        hotfix.worktree = .new(branch: "hotfix", from: "release")
        _ = try await makeStarter().start(hotfix).get()
        #expect(git.added.last == "\(project.path) new hotfix from release")

        git.failure = GitError(message: "fatal: 'x' is already used by worktree at '/p/x'")
        let failed = await makeStarter().start(request(branch: "x"))
        #expect(failed == .failure(.noWorktree(GitError(message: "fatal: 'x' is already used by worktree at '/p/x'"))))
        #expect(failed.failure?.message == "fatal: 'x' is already used by worktree at '/p/x'")
        #expect(tmux.runs.count == 2)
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

    /// tmux gave no answer in time, and the chat runs: it opens as any other, and none is started beside it.
    @Test(arguments: [true, false]) func aStartThatCameWithoutAnAnswerCounts(hasPane: Bool) async throws {
        (tmux.runSucceeds, tmux.startsUnanswered) = (false, true)
        panes.takesChats = hasPane
        let name = try await makeStarter().start(request()).get()
        #expect(name == tmux.runs.first?.baseName && tmux.runs.count == 1)
        #expect(panes.events == ["keep free \(name)", "show new \(name)", "release \(name)"])
        #expect(tmux.openedInTerminal == (hasPane ? [] : [name]) && tmux.attached.isEmpty)
        #expect(log == ["new chat started in Workdeck on work"])
    }

    /// tmux does not list its sessions either.
    @Test func aStartNobodyKnowsOfSaysSo() async throws {
        tmux.runSucceeds = false
        tmux.refreshSucceeds = false
        let worktree = project.appending(path: ".claude/worktrees/review")
        let failed = await makeStarter().start(request(branch: "review"))
        #expect(failed == .failure(.startUnknown(.claudeCode, worktree: worktree)))
        #expect(failed.failure?.message == "Workdeck does not know whether the chat started. Look in the Chats window before you start it again. "
            + "Its worktree is in \(worktree.path).")
        let plain = await makeStarter().start(request())
        #expect(plain.failure?.message == "Workdeck does not know whether the chat started. Look in the Chats window before you start it again.")
        // The Chats window has Claude Code's chats only.
        let codex = await makeStarter().start(request(.codex, account: nil))
        #expect(codex.failure?.message == "Workdeck does not know whether the chat started. Look for it in the list before you start it again.")
        #expect(panes.events.suffix(1) == ["release \(tmux.runs.last?.baseName ?? "")"])
        #expect(log == Array(repeating: "new chat failed to start", count: 3))
    }

    /// The project is a folder of its repository: the chat starts in the same one of the worktree, when the branch has it.
    @Test func aSubfoldersChatStartsInTheSameSubfolder() async throws {
        let sources = try makeFolder("Sources/App")
        git.states[sources.path] = GitState(root: project, branch: "main", subfolder: "Sources/App")
        // The fake makes the worktree in the folder it is given.
        let worktree = sources.appending(path: ".claude/worktrees/review")
        var inside = request(branch: "review")
        inside.folder = sources
        _ = await makeStarter().start(inside)
        #expect(tmux.runs.last?.command.hasPrefix("cd '\(worktree.path)' && ") == true)
        _ = try makeFolder("Sources/App/.claude/worktrees/review/Sources/App")
        inside.worktree = .existing(branch: "review")
        _ = await makeStarter().start(inside)
        #expect(tmux.runs.last?.command.hasPrefix("cd '\(worktree.path)/Sources/App' && ") == true)
    }

    /// An existing branch's worktree is where the chat starts, wherever it is, in the project's own subfolder of it; a
    /// start that fails names the worktree itself. Its folder can have the branch's name, so tmux is given the project's.
    @Test func anExistingWorktreeIsWhereTheChatStarts() async throws {
        let worktree = folder.appending(path: "elsewhere/review")
        try FileManager.default.createDirectory(at: worktree.appending(path: "Sources/App"), withIntermediateDirectories: true)
        git.branchList = [GitBranch(name: "main"), GitBranch(name: "review", worktree: worktree)]
        var existing = request()
        existing.worktree = .existing(branch: "review")
        _ = try await makeStarter().start(existing).get()
        #expect(git.added == ["\(project.path) existing review"])
        #expect(tmux.runs.last?.directory == project)
        #expect(tmux.runs.last?.command.hasPrefix("cd '\(worktree.path)' && ") == true)

        existing.folder = try makeFolder("Sources/App")
        git.states[existing.folder.path] = GitState(root: project, branch: "main", subfolder: "Sources/App")
        tmux.runSucceeds = false
        #expect(await makeStarter().start(existing) == .failure(.notStarted(worktree: worktree)))
        #expect(tmux.runs.last?.directory == existing.folder)
        #expect(tmux.runs.last?.command.hasPrefix("cd '\(worktree.path)/Sources/App' && ") == true)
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

        let unnamed = await makeStarter().start(request(account: nil, branch: "review"))
        #expect(unnamed == .failure(.noAccount))
        #expect(unnamed.failure?.message == "No account is picked.")

        codex = nil
        let noCodex = await makeStarter().start(request(.codex, account: nil, branch: "review"))
        #expect(noCodex == .failure(.codexMissing))
        #expect(noCodex.failure?.message == "Codex is off in Settings or not installed.")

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
        _ = await starter.start(request(message: "Secret plan", branch: "secret-other"))
        #expect(tmux.runs.count == 4, "it failed before tmux")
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
                                     worktree: .existing(branch: "secret-branch"), target: .free)
        let errors: [ChatStartError] = [
            .folderMissing, .noAccount, .accountMissing("work"), .codexMissing, .tmuxMissing, .messageTooLong,
            .noWorktree(GitError(message: "secret reason")), .notStarted(worktree: secret), .notStarted(worktree: nil),
            .startUnknown(.claudeCode, worktree: secret),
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
