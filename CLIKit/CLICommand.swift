import Foundation

/// What `workdeck` was asked to do, from its arguments.
nonisolated enum CLICommand: Equatable, Sendable {
    case interactive
    case help
    case sessions
    case limits
    case chats(all: Bool, account: String?)
    /// `--here` is accepted and changes nothing until tmux arrives.
    case resume(id: String, account: String?, force: Bool)
    case new(folder: String, account: String?)

    /// `arguments` without the program name. The first one names the command; the rest are its options.
    static func parse(_ arguments: [String]) -> Result<CLICommand, CLIUsageError> {
        guard let name = arguments.first else { return .success(.interactive) }
        let options = Array(arguments.dropFirst())
        switch name {
        case "--help", "-h", "help":
            return .success(.help)
        case "sessions":
            return parseNoOptions(options, command: name, result: .sessions)
        case "limits":
            return parseNoOptions(options, command: name, result: .limits)
        case "chats":
            return parseChats(options)
        case "resume":
            return parseLaunch(options, command: name, operand: "a chat ID", allowsForce: true)
        case "new":
            return parseLaunch(options, command: name, operand: "a folder", allowsForce: false)
        default:
            if name.hasPrefix("-") {
                return .failure(CLIUsageError(message: "Unknown option \"\(name)\". See workdeck --help."))
            }
            return .failure(CLIUsageError(message: "Unknown command \"\(name)\". See workdeck --help."))
        }
    }

    private static func parseNoOptions(_ options: [String], command: String, result: CLICommand) -> Result<CLICommand, CLIUsageError> {
        guard let option = options.first else { return .success(result) }
        if isHelp(option) { return .success(.help) }
        return .failure(unknownArgument(option, command: command))
    }

    private static func parseChats(_ options: [String]) -> Result<CLICommand, CLIUsageError> {
        var all = false
        var account: String?
        var index = options.startIndex
        while index < options.endIndex {
            let option = options[index]
            switch option {
            case "--all":
                all = true
            case "--account":
                let next = options.index(after: index)
                // An account name never starts with "-" (`ClaudeInstance.check`), so "--account --all" lacks one.
                guard next < options.endIndex, !options[next].hasPrefix("-") else {
                    return .failure(CLIUsageError(message: "--account needs an account name."))
                }
                account = accountName(options[next])
                index = next
            default:
                if isHelp(option) { return .success(.help) }
                return .failure(unknownArgument(option, command: "chats"))
            }
            index = options.index(after: index)
        }
        return .success(.chats(all: all, account: account))
    }

    /// Account names are lowercase (`ClaudeInstance.check`), so `--as Work` means `work`.
    private static func accountName(_ option: String) -> String {
        option.lowercased()
    }

    /// `resume ID` and `new FOLDER` with `--as NAME`, `--here` and, for `resume`, `--force`, in any order.
    private static func parseLaunch(_ options: [String], command: String, operand: String, allowsForce: Bool) -> Result<CLICommand, CLIUsageError> {
        var value: String?
        var account: String?
        var force = false
        var index = options.startIndex
        while index < options.endIndex {
            let option = options[index]
            switch option {
            case "--as":
                let next = options.index(after: index)
                guard next < options.endIndex, !options[next].hasPrefix("-") else {
                    return .failure(CLIUsageError(message: "--as needs an account name."))
                }
                account = accountName(options[next])
                index = next
            case "--here":
                break
            case "--force" where allowsForce:
                force = true
            default:
                if isHelp(option) { return .success(.help) }
                if option.hasPrefix("-") { return .failure(unknownOption(option, command: command)) }
                guard value == nil else { return .failure(unknownArgument(option, command: command)) }
                value = option
            }
            index = options.index(after: index)
        }
        guard let value else { return .failure(CLIUsageError(message: "\(command) needs \(operand).")) }
        return .success(allowsForce ? .resume(id: value, account: account, force: force) : .new(folder: value, account: account))
    }

    private static func isHelp(_ option: String) -> Bool {
        option == "--help" || option == "-h"
    }

    private static func unknownArgument(_ argument: String, command: String) -> CLIUsageError {
        if !argument.hasPrefix("-") {
            return CLIUsageError(message: "Unexpected argument \"\(argument)\" for \(command). See workdeck --help.")
        }
        return unknownOption(argument, command: command)
    }

    private static func unknownOption(_ option: String, command: String) -> CLIUsageError {
        CLIUsageError(message: "Unknown option \"\(option)\" for \(command). See workdeck --help.")
    }
}

/// Wrong usage: printed to stderr, and `workdeck` exits with 2.
nonisolated struct CLIUsageError: Error, Equatable {
    let message: String
}
