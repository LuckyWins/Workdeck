import Foundation
import Testing
@testable import Workdeck

struct CLICommandTests {
    @Test func noArgumentsIsInteractive() { #expect(CLICommand.parse([]) == .success(.interactive)) }

    @Test func helpFlags() { for flag in ["--help", "-h", "help"] { #expect(CLICommand.parse([flag]) == .success(.help)) } }

    @Test func chatsWithOptions() {
        #expect(CLICommand.parse(["chats"]) == .success(.chats(all: false, account: nil)))
        #expect(CLICommand.parse(["chats", "--all", "--account", "work"]) == .success(.chats(all: true, account: "work")))
    }

    @Test func accountNeedsAName() {
        #expect(CLICommand.parse(["chats", "--account"]) == .failure(CLIUsageError(message: "--account needs an account name.")))
    }

    @Test func unknownCommand() {
        #expect(CLICommand.parse(["frobnicate"]) == .failure(CLIUsageError(message: "Unknown command \"frobnicate\". See workdeck --help.")))
    }

    @Test func unknownOption() {
        #expect(CLICommand.parse(["limits", "--json"]) == .failure(CLIUsageError(message: "Unknown option \"--json\" for limits. See workdeck --help.")))
    }

    @Test func unknownFirstOptionIsNotACommand() {
        #expect(CLICommand.parse(["--version"]) == .failure(CLIUsageError(message: "Unknown option \"--version\". See workdeck --help.")))
    }

    @Test func strayPositionalIsAnUnexpectedArgument() {
        #expect(CLICommand.parse(["chats", "foo"]) == .failure(CLIUsageError(message: "Unexpected argument \"foo\" for chats. See workdeck --help.")))
        #expect(CLICommand.parse(["limits", "foo"]) == .failure(CLIUsageError(message: "Unexpected argument \"foo\" for limits. See workdeck --help.")))
    }

    @Test func accountFollowedByAFlagLacksAName() {
        #expect(CLICommand.parse(["chats", "--account", "--all"]) == .failure(CLIUsageError(message: "--account needs an account name.")))
    }

    @Test func helpAfterACommandAndAnythingAfterHelp() {
        #expect(CLICommand.parse(["limits", "--help"]) == .success(.help))
        #expect(CLICommand.parse(["chats", "-h"]) == .success(.help))
        #expect(CLICommand.parse(["help", "frobnicate"]) == .success(.help))
    }

    @Test func resumeParses() {
        #expect(CLICommand.parse(["resume", "abc"]) == .success(.resume(id: "abc", account: nil, force: false, here: false)))
        #expect(CLICommand.parse(["resume", "abc", "--as", "work", "--here", "--force"])
            == .success(.resume(id: "abc", account: "work", force: true, here: true)))
        #expect(CLICommand.parse(["resume", "--force", "abc"]) == .success(.resume(id: "abc", account: nil, force: true, here: false)))
    }

    @Test func newParses() {
        #expect(CLICommand.parse(["new", "~/p", "--as", "work"]) == .success(.new(folder: "~/p", account: "work", here: false)))
        #expect(CLICommand.parse(["new", "~/p", "--here"]) == .success(.new(folder: "~/p", account: nil, here: true)))
    }

    @Test func attachParses() {
        #expect(CLICommand.parse(["attach", "abc"]) == .success(.attach(id: "abc")))
        #expect(CLICommand.parse(["attach", "abc", "--help"]) == .success(.help))
        #expect(CLICommand.parse(["attach"]) == .failure(CLIUsageError(message: "attach needs a chat ID.")))
        #expect(CLICommand.parse(["attach", "a", "b"]) == .failure(CLIUsageError(message: "Unexpected argument \"b\" for attach. See workdeck --help.")))
        #expect(CLICommand.parse(["attach", "a", "--here"]) == .failure(CLIUsageError(message: "Unknown option \"--here\" for attach. See workdeck --help.")))
    }

    /// `--session` makes the operand an exact tmux session name, in either order (the app's Terminal window).
    @Test func attachSessionParses() {
        #expect(CLICommand.parse(["attach", "--session", "c1-2"]) == .success(.attachSession(name: "c1-2")))
        #expect(CLICommand.parse(["attach", "c1", "--session"]) == .success(.attachSession(name: "c1")))
        #expect(CLICommand.parse(["attach", "--session"]) == .failure(CLIUsageError(message: "--session needs a session name.")))
        #expect(CLICommand.parse(["attach", "--session", "a", "b"]) == .failure(CLIUsageError(message: "Unexpected argument \"b\" for attach. See workdeck --help.")))
        #expect(CLICommand.parse(["attach", "--session", "--help"]) == .success(.help))
    }

    /// The name is kept as typed, so a refusal can name it that way; the lookup ignores case.
    @Test func accountNamesAreKeptAsTyped() {
        #expect(CLICommand.parse(["resume", "abc", "--as", "Work"]) == .success(.resume(id: "abc", account: "Work", force: false, here: false)))
        #expect(CLICommand.parse(["chats", "--account", "Personal"]) == .success(.chats(all: false, account: "Personal")))
    }

    @Test func resumeAndNewUsageErrors() {
        #expect(CLICommand.parse(["resume"]) == .failure(CLIUsageError(message: "resume needs a chat ID.")))
        #expect(CLICommand.parse(["new"]) == .failure(CLIUsageError(message: "new needs a folder.")))
        #expect(CLICommand.parse(["new", "a", "--force"]) == .failure(CLIUsageError(message: "Unknown option \"--force\" for new. See workdeck --help.")))
        #expect(CLICommand.parse(["resume", "a", "b"]) == .failure(CLIUsageError(message: "Unexpected argument \"b\" for resume. See workdeck --help.")))
        #expect(CLICommand.parse(["resume", "a", "--as"]) == .failure(CLIUsageError(message: "--as needs an account name.")))
        #expect(CLICommand.parse(["resume", "--help"]) == .success(.help))
    }

    @Test func helpListsResumeNewAndAttach() {
        #expect(CLIHelp.text.contains("""
              workdeck limits
              workdeck resume ID [--as NAME] [--here] [--force]
              workdeck new FOLDER [--as NAME] [--here]
              workdeck attach [--session] ID
              workdeck end ID [--yes]        End a chat that runs in Workdeck's tmux
              workdeck lid [on|off|status] [--yes]
              workdeck macs [invite|add|remove NAME]
              workdeck update                Install the newest Workdeck

              --here     run in this terminal instead of tmux
              --session  ID is the name of a session in Workdeck's tmux, not a chat's ID

            """))
    }

    @Test func endIsRead() {
        #expect(CLICommand.parse(["end", "a"]) == .success(.end(id: "a", yes: false)))
        #expect(CLICommand.parse(["end", "a", "--yes"]) == .success(.end(id: "a", yes: true)))
        #expect(CLICommand.parse(["end", "--yes", "a"]) == .success(.end(id: "a", yes: true)))
        #expect(CLICommand.parse(["end", "--help"]) == .success(.help))
        for arguments in [["end"], ["end", "--yes"]] {
            #expect(CLICommand.parse(arguments) == .failure(CLIUsageError(message: "end needs a chat ID.")))
        }
        #expect(CLICommand.parse(["end", "a", "b"]) == .failure(CLIUsageError(message: "Unexpected argument \"b\" for end. See workdeck --help.")))
        #expect(CLICommand.parse(["end", "a", "--force"]) == .failure(CLIUsageError(message: "Unknown option \"--force\" for end. See workdeck --help.")))
    }

    @Test func lidParses() {
        #expect(CLICommand.parse(["lid"]) == .success(.lid(nil, yes: false)))
        #expect(CLICommand.parse(["lid", "status"]) == .success(.lid(.status, yes: false)))
        #expect(CLICommand.parse(["lid", "on"]) == .success(.lid(.on, yes: false)))
        #expect(CLICommand.parse(["lid", "off", "--yes"]) == .success(.lid(.off, yes: true)))
        #expect(CLICommand.parse(["lid", "--yes", "off"]) == .success(.lid(.off, yes: true)))
        #expect(CLICommand.parse(["lid", "--help"]) == .success(.help))
    }

    @Test func lidRejectsWhatItDoesNotKnow() {
        #expect(CLICommand.parse(["lid", "sideways"])
            == .failure(CLIUsageError(message: "Unexpected argument \"sideways\" for lid. See workdeck --help.")))
        #expect(CLICommand.parse(["lid", "on", "off"])
            == .failure(CLIUsageError(message: "Unexpected argument \"off\" for lid. See workdeck --help.")))
        #expect(CLICommand.parse(["lid", "--force"])
            == .failure(CLIUsageError(message: "Unknown option \"--force\" for lid. See workdeck --help.")))
    }

    @Test @MainActor func lidSidewaysExitsTwo() async {
        let result = await CLIRunner.run(["lid", "sideways"], environment: .test())
        #expect(result.code == 2)
    }

    @Test @MainActor func helpExitsZero() async {
        let result = await CLIRunner.run(["help"], environment: .test())
        #expect(result.code == 0)
        #expect(result.out == CLIHelp.text)
    }

    @Test @MainActor func wrongUsageExitsTwoWithTheMessage() async {
        let result = await CLIRunner.run(["frobnicate"], environment: .test())
        #expect(result.code == 2)
        #expect(result.err == "Unknown command \"frobnicate\". See workdeck --help.\n")
    }

    @Test @MainActor func interactiveWithoutTerminalPrintsHelpAndExitsTwo() async {
        var environment = CLIEnvironment.test()
        environment.isTerminal = false
        let result = await CLIRunner.run([], environment: environment)
        #expect(result.code == 2)
        #expect(result.out == CLIHelp.text)
    }

    @Test func homeOverrideNeedsAnAbsolutePath() {
        let real = FileManager.default.homeDirectoryForCurrentUser
        #expect(CLIEnvironment.homeFolder(variables: ["WORKDECK_CLI_HOME": "/tmp/fixture-home"]).path == "/tmp/fixture-home")
        #expect(CLIEnvironment.homeFolder(variables: ["WORKDECK_CLI_HOME": "relative"]) == real)
        #expect(CLIEnvironment.homeFolder(variables: [:]) == real)
    }

    /// The app's socket is in that folder. `sshd` runs the installed command for other Macs, and must not let them move it.
    @Test func theOverrideMovesTheSocketOfABuildThatIsNotInstalled() {
        func folder(_ variables: [String: String], _ bundle: String?) -> String {
            CLIEnvironment.paths(variables: variables, bundle: bundle.map { URL(filePath: $0) }).supportDirectory.path
        }
        let fixture = ["WORKDECK_CLI_HOME": "/tmp/fixture-home"], real = WorkdeckPaths.standard().supportDirectory.path
        #expect(folder(fixture, "/tmp/build/Release/Workdeck.app") == "/tmp/fixture-home/Library/Application Support/Workdeck")
        #expect(folder(fixture, nil) == "/tmp/fixture-home/Library/Application Support/Workdeck")
        #expect(folder(fixture, "/Applications/Workdeck.app") == real)
        #expect(folder(["WORKDECK_CLI_HOME": "relative"], nil) == real)
        #expect(folder([:], nil) == real)
    }

    /// A test's command must not attach on the user's own server, and nobody else may name one for the installed command.
    @Test func theOverrideMovesTmuxToo() {
        func name(_ home: String?, _ bundle: String? = "/tmp/build/Release/Workdeck.app") -> String {
            CLIEnvironment.tmuxSocketName(variables: home.map { ["WORKDECK_CLI_HOME": $0] } ?? [:], bundle: bundle.map { URL(filePath: $0) })
        }
        let one = name("/tmp/one/there")
        #expect(one.wholeMatch(of: /workdeck-test-[0-9a-f]{12}/) != nil)
        // The app and the command each work it out.
        #expect(one == name("/tmp/one/there") && one == name("/tmp/one/there/", nil))
        #expect(one != name("/tmp/two/there"))
        #expect(name("/tmp/one/there", "/Applications/Workdeck.app") == "workdeck")
        #expect(name("relative") == "workdeck" && name("") == "workdeck" && name(nil) == "workdeck")
        #expect(WorkdeckTmux.socketName == "workdeck")
    }

    /// Only `sshd` runs it.
    @Test func theHelpDoesNotNameIt() {
        #expect(!CLIHelp.text.contains("remote"))
        #expect(CLICommand.parse(["remote", "--mac", "x"]) == .success(.remote(["--mac", "x"])))
        // Not the help either: whatever it prints is a link's.
        #expect(CLICommand.parse(["remote", "--help"]) == .success(.remote(["--help"])))
    }
}
