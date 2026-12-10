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
        #expect(CLICommand.parse(["resume", "abc"]) == .success(.resume(id: "abc", account: nil, force: false)))
        #expect(CLICommand.parse(["resume", "abc", "--as", "work", "--here", "--force"]) == .success(.resume(id: "abc", account: "work", force: true)))
        #expect(CLICommand.parse(["resume", "--force", "abc"]) == .success(.resume(id: "abc", account: nil, force: true)))
    }

    @Test func newParses() {
        #expect(CLICommand.parse(["new", "~/p", "--as", "work"]) == .success(.new(folder: "~/p", account: "work")))
        #expect(CLICommand.parse(["new", "~/p", "--here"]) == .success(.new(folder: "~/p", account: nil)))
    }

    @Test func accountNamesIgnoreCase() {
        #expect(CLICommand.parse(["resume", "abc", "--as", "Work"]) == .success(.resume(id: "abc", account: "work", force: false)))
        #expect(CLICommand.parse(["new", "~/p", "--as", "MAIN"]) == .success(.new(folder: "~/p", account: "main")))
        #expect(CLICommand.parse(["chats", "--account", "Personal"]) == .success(.chats(all: false, account: "personal")))
    }

    @Test func resumeAndNewUsageErrors() {
        #expect(CLICommand.parse(["resume"]) == .failure(CLIUsageError(message: "resume needs a chat ID.")))
        #expect(CLICommand.parse(["new"]) == .failure(CLIUsageError(message: "new needs a folder.")))
        #expect(CLICommand.parse(["new", "a", "--force"]) == .failure(CLIUsageError(message: "Unknown option \"--force\" for new. See workdeck --help.")))
        #expect(CLICommand.parse(["resume", "a", "b"]) == .failure(CLIUsageError(message: "Unexpected argument \"b\" for resume. See workdeck --help.")))
        #expect(CLICommand.parse(["resume", "a", "--as"]) == .failure(CLIUsageError(message: "--as needs an account name.")))
        #expect(CLICommand.parse(["resume", "--help"]) == .success(.help))
    }

    @Test func helpListsResumeAndNew() {
        #expect(CLIHelp.text.contains("  workdeck limits\n  workdeck resume ID [--as NAME] [--here] [--force]\n  workdeck new FOLDER [--as NAME] [--here]\n\n  --here   run in this terminal instead of tmux\n"))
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
}
