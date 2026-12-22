import Foundation
import Testing
@testable import Workdeck

struct ShellCommandTests {
    let home = URL(filePath: "/Users/test")

    @Test func quotesSingleQuotes() {
        #expect(ShellCommand.quoted("it's") == "'it'\\''s'")
    }

    @Test func mainInstanceResumes() {
        let command = ShellCommand.claude(.main(home: home), in: URL(filePath: "/Users/test/My Project"), resuming: "bd7757df-098f")
        #expect(command == "cd '/Users/test/My Project' && claude --resume bd7757df-098f")
    }

    @Test func extraInstanceSetsItsDirectory() {
        let command = ShellCommand.claude(.extra(named: "work", home: home), in: home)
        #expect(command == "cd '/Users/test' && CLAUDE_CONFIG_DIR='/Users/test/.claude-work' claude")
    }

    @Test func rejectsUnsafeSessionIDs() {
        #expect(ShellCommand.claude(.main(home: home), in: home, resuming: "x; rm -rf ~") == nil)
    }

    @Test func newChatGetsItsSessionID() {
        let command = ShellCommand.claude(.main(home: home), in: home, sessionID: "bd7757df-098f")
        #expect(command == "cd '/Users/test' && claude --session-id bd7757df-098f")
        #expect(ShellCommand.claude(.main(home: home), in: home, sessionID: "x; rm -rf ~") == nil)
        #expect(ShellCommand.claude(.main(home: home), in: home, resuming: nil, sessionID: nil) == "cd '/Users/test' && claude")
    }

    /// In Workdeck's tmux `claude` gets `CLAUDE_CODE_TMUX_TRUECOLOR=1` as part of its own command, after the
    /// instance's folder; never otherwise.
    @Test func trueColorInTmuxIsSetOnClaudeItself() {
        #expect(ShellCommand.claude(.main(home: home), in: home, resuming: "abc", trueColorInTmux: true)
            == "cd '/Users/test' && CLAUDE_CODE_TMUX_TRUECOLOR=1 claude --resume abc")
        #expect(ShellCommand.claude(.extra(named: "work", home: home), in: home, sessionID: "def", trueColorInTmux: true)
            == "cd '/Users/test' && CLAUDE_CONFIG_DIR='/Users/test/.claude-work' CLAUDE_CODE_TMUX_TRUECOLOR=1 claude --session-id def")
        #expect(ShellCommand.claude(.main(home: home), in: home, resuming: "abc")?.contains("TRUECOLOR") == false)
    }

    @Test func aPromptWithTrueColorKeepsThePromptQuotedAfterDashes() {
        let prompt = "-x it's $HOME\nnext"
        let command = ShellCommand.claude(.extra(named: "work", home: home), in: home, prompt: prompt, trueColorInTmux: true)
        #expect(command == "cd '/Users/test' && CLAUDE_CONFIG_DIR='/Users/test/.claude-work' CLAUDE_CODE_TMUX_TRUECOLOR=1 claude -- "
            + ShellCommand.quoted(prompt))
        #expect(ShellCommand.claude(.main(home: home), in: home, prompt: "hi") == "cd '/Users/test' && claude -- 'hi'")
    }

    /// A new chat of a known ID, or a resumed one, with its first message: after `--` and quoted, whatever it holds.
    @Test func aNewIDAndAResumeTakeAPrompt() {
        let prompt = "-x it's $HOME\nnext"
        #expect(ShellCommand.claude(.extra(named: "work", home: home), in: home, sessionID: "def", prompt: prompt, trueColorInTmux: true)
            == "cd '/Users/test' && CLAUDE_CONFIG_DIR='/Users/test/.claude-work' CLAUDE_CODE_TMUX_TRUECOLOR=1 claude --session-id def -- "
            + ShellCommand.quoted(prompt))
        #expect(ShellCommand.claude(.main(home: home), in: home, resuming: "abc", prompt: "Continue.")
            == "cd '/Users/test' && claude --resume abc -- 'Continue.'")
        #expect(ShellCommand.claude(.main(home: home), in: home, sessionID: "def", prompt: nil) == "cd '/Users/test' && claude --session-id def")
        #expect(ShellCommand.claude(.main(home: home), in: home, sessionID: "x; rm -rf ~", prompt: "hi") == nil)
        #expect(ShellCommand.claude(.main(home: home), in: home, resuming: "x; rm -rf ~", prompt: "hi") == nil)
    }

    @Test func resumingAndANewIDTogetherIsRefused() {
        #expect(ShellCommand.claude(.main(home: home), in: home, resuming: "abc", sessionID: "def") == nil)
    }

    @Test func scriptRunsALoginShellAndDeletesItself() {
        #expect(ShellCommand.script(running: "cd '/a b' && claude") == "#!/bin/zsh\nrm -f -- \"$0\"\nunset -m 'CLAUDE*'\nexec /bin/zsh -il -c 'cd '\\''/a b'\\'' && claude'\n")
    }

    @Test func loginShellArgumentsQuoteTheCommand() {
        #expect(ShellCommand.loginShellArguments(running: "cd '/a b' && claude --resume it's") == [
            "/bin/zsh", "-c", "unset -m 'CLAUDE*'\nexec /bin/zsh -il -c 'cd '\\''/a b'\\'' && claude --resume it'\\''s'",
        ])
    }

    /// Terminal and the command line start `claude` alike: the script ends with the login shell's lines.
    @Test func scriptEndsWithTheLoginShellLines() throws {
        let command = "cd '/a b' && CLAUDE_CONFIG_DIR='/a/.claude-work' claude"
        let lines = try #require(ShellCommand.loginShellArguments(running: command).last)
        #expect(ShellCommand.script(running: command) == "#!/bin/zsh\nrm -f -- \"$0\"\n" + lines + "\n")
        #expect(lines.hasSuffix("\nexec /bin/zsh -il -c " + ShellCommand.quoted(command)))
    }

    /// Terminal may carry a Claude Code session's variables; the main instance must not pick up its `CLAUDE_CONFIG_DIR`.
    @Test func scriptDropsInheritedClaudeCodeVariables() throws {
        let script = ShellCommand.script(running: "print -r -- ${CLAUDE_CONFIG_DIR-none} ${CLAUDECODE-none}")
            .replacingOccurrences(of: "rm -f -- \"$0\"\n", with: "")
            .replacingOccurrences(of: "/bin/zsh -il -c", with: "/bin/zsh -f -c")
        let process = Process()
        process.executableURL = URL(filePath: "/bin/zsh")
        process.arguments = ["-f", "-c", script]
        process.environment = ["PATH": "/usr/bin:/bin", "CLAUDE_CONFIG_DIR": "/Users/test/.claude-work", "CLAUDECODE": "1"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()
        #expect(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "none none\n")
    }
}

struct TerminalAppLauncherTests {
    let directory = makeTemporaryDirectory().appending(path: "terminal")

    @Test func writesAPrivateScriptAndOpensItInTerminal() throws {
        let runner = FakeProcessRunner(ProcessResult(exitCode: 0, stdout: Data(), timedOut: false))
        try TerminalAppLauncher(directory: directory, runner: runner).run("claude")
        let call = try #require(runner.lastCall)
        #expect(call.0.path == "/usr/bin/open")
        #expect(Array(call.1.prefix(2)) == ["-a", "Terminal"])
        let script = URL(filePath: try #require(call.1.last))
        #expect(try String(contentsOf: script, encoding: .utf8) == ShellCommand.script(running: "claude"))
        #expect(try FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int == 0o700)
    }

    @Test func failureRemovesTheScript() throws {
        let runner = FakeProcessRunner(ProcessResult(exitCode: 1, stdout: Data(), timedOut: false))
        #expect(throws: TerminalAppLauncher.LaunchError.openFailed) {
            try TerminalAppLauncher(directory: directory, runner: runner).run("claude")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }
}

struct InstanceAccountReaderTests {
    let root = makeTemporaryDirectory()

    @Test func readsTheEmail() throws {
        let file = root.appending(path: ".claude.json")
        try Data(#"{"numStartups":3,"oauthAccount":{"emailAddress":"me@example.com","accountUuid":"x"}}"#.utf8).write(to: file)
        #expect(InstanceAccountReader.email(in: file) == "me@example.com")
    }

    @Test func readsThePlan() throws {
        let file = root.appending(path: "team.json")
        try Data(#"{"oauthAccount":{"emailAddress":"me@example.com","organizationType":"claude_team","userRateLimitTier":"default_claude_max_5x","organizationRateLimitTier":"default_raven"}}"#.utf8).write(to: file)
        #expect(InstanceAccountReader.account(in: file) == .init(email: "me@example.com", plan: "Team 5x"))
    }

    /// The app link reads the file itself (`LinkSafeRead`) and decodes its bytes the same way.
    @Test func readsFromBytes() {
        let data = Data(#"{"oauthAccount":{"emailAddress":"me@example.com","organizationType":"claude_pro"}}"#.utf8)
        #expect(InstanceAccountReader.account(from: data) == .init(email: "me@example.com", plan: "Pro"))
        #expect(InstanceAccountReader.account(from: Data("{".utf8)) == nil)
    }

    @Test func planLabels() {
        #expect(InstanceAccountReader.planLabel(organizationType: "claude_pro", rateLimitTier: "default_claude_ai") == "Pro")
        #expect(InstanceAccountReader.planLabel(organizationType: "claude_max", rateLimitTier: "default_claude_max_20x") == "Max 20x")
        #expect(InstanceAccountReader.planLabel(organizationType: "claude_max", rateLimitTier: "default_claude_max_5x") == "Max 5x")
        #expect(InstanceAccountReader.planLabel(organizationType: "claude_team", rateLimitTier: nil) == "Team")
        #expect(InstanceAccountReader.planLabel(organizationType: "claude_enterprise", rateLimitTier: nil) == "Enterprise")
        #expect(InstanceAccountReader.planLabel(organizationType: "something_new", rateLimitTier: "default_claude_max_5x") == nil)
        #expect(InstanceAccountReader.planLabel(organizationType: nil, rateLimitTier: nil) == nil)
    }

    @Test func missingOrMalformedMeansNone() throws {
        #expect(InstanceAccountReader.email(in: root.appending(path: "none.json")) == nil)
        let file = root.appending(path: "bad.json")
        try Data("{".utf8).write(to: file)
        #expect(InstanceAccountReader.email(in: file) == nil)
        try Data(#"{"oauthAccount":{}}"#.utf8).write(to: file)
        #expect(InstanceAccountReader.email(in: file) == nil)
    }
}
