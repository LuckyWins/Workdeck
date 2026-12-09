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

    @Test @MainActor func interactiveOnTerminalPrintsHelpForNow() async {
        let result = await CLIRunner.run([], environment: .test())
        #expect(result.code == 0)
        #expect(result.out == CLIHelp.text)
    }
}
