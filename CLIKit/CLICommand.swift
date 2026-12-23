import Foundation

/// What `workdeck` was asked to do, from its arguments.
nonisolated enum CLICommand: Equatable, Sendable {
    case interactive
    case help
    case sessions
    case limits
    case chats(all: Bool, account: String?)
    /// `here`: run `claude` in this terminal instead of Workdeck's tmux.
    case resume(id: String, account: String?, force: Bool, here: Bool)
    case new(folder: String, account: String?, here: Bool)
    /// Attach to the chat with this ID in Workdeck's tmux.
    case attach(id: String)
    /// Attach to the session of Workdeck's tmux with exactly this name, looking for no chat (`attach --session NAME`):
    /// the app's Terminal window attaches to the session it just started, while the chat may still be live elsewhere.
    case attachSession(name: String)
    /// End the chat with this ID that runs in Workdeck's tmux; without `yes` only what would end is told.
    case end(id: String, yes: Bool)
    /// Closed-Lid Mode through the running app; `yes` confirms turning it off.
    case lid(LidAction?, yes: Bool)
    /// Other Macs, through the running app (other Macs spec §5).
    case macs(MacsAction)
    /// Installs the newest Workdeck with the app's `install.sh` (settings spec §5.6).
    case update
    /// What `sshd` runs for another Mac, with its arguments (`RemoteCommand`); nobody types it, so `--help` leaves it out.
    case remote([String])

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
        case "attach":
            return parseAttach(options)
        case "end":
            return parseEnd(options)
        case "lid":
            return parseLid(options)
        case "macs":
            return .success(parseMacs(options))
        case "update":
            return parseNoOptions(options, command: name, result: .update)
        case "remote":
            return .success(.remote(options))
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
                account = options[next]
                index = next
            default:
                if isHelp(option) { return .success(.help) }
                return .failure(unknownArgument(option, command: "chats"))
            }
            index = options.index(after: index)
        }
        return .success(.chats(all: all, account: account))
    }

    /// `resume ID` and `new FOLDER` with `--as NAME`, `--here` and, for `resume`, `--force`, in any order.
    private static func parseLaunch(_ options: [String], command: String, operand: String, allowsForce: Bool) -> Result<CLICommand, CLIUsageError> {
        var value: String?
        var account: String?
        var force = false
        var here = false
        var index = options.startIndex
        while index < options.endIndex {
            let option = options[index]
            switch option {
            case "--as":
                let next = options.index(after: index)
                guard next < options.endIndex, !options[next].hasPrefix("-") else {
                    return .failure(CLIUsageError(message: "--as needs an account name."))
                }
                account = options[next]
                index = next
            case "--here":
                here = true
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
        return .success(allowsForce
            ? .resume(id: value, account: account, force: force, here: here)
            : .new(folder: value, account: account, here: here))
    }

    /// `attach ID`, or `attach --session NAME` (in either order) for a session's exact name.
    private static func parseAttach(_ options: [String]) -> Result<CLICommand, CLIUsageError> {
        var operand: String?
        var exactSession = false
        for option in options {
            if isHelp(option) { return .success(.help) }
            if option == "--session" {
                exactSession = true
                continue
            }
            if option.hasPrefix("-") { return .failure(unknownOption(option, command: "attach")) }
            guard operand == nil else { return .failure(unknownArgument(option, command: "attach")) }
            operand = option
        }
        guard let operand else {
            return .failure(CLIUsageError(message: exactSession ? "--session needs a session name." : "attach needs a chat ID."))
        }
        return .success(exactSession ? .attachSession(name: operand) : .attach(id: operand))
    }

    /// `end ID [--yes]`, in either order.
    private static func parseEnd(_ options: [String]) -> Result<CLICommand, CLIUsageError> {
        var id: String?
        var yes = false
        for option in options {
            if isHelp(option) { return .success(.help) }
            if option == "--yes" {
                yes = true
                continue
            }
            if option.hasPrefix("-") { return .failure(unknownOption(option, command: "end")) }
            guard id == nil else { return .failure(unknownArgument(option, command: "end")) }
            id = option
        }
        guard let id else { return .failure(CLIUsageError(message: "end needs a chat ID.")) }
        return .success(.end(id: id, yes: yes))
    }

    /// `lid [on|off|status] [--yes]`.
    private static func parseLid(_ options: [String]) -> Result<CLICommand, CLIUsageError> {
        var action: LidAction?
        var yes = false
        for option in options {
            switch option {
            case "--yes": yes = true
            case "on", "off", "status":
                guard action == nil else { return .failure(unknownArgument(option, command: "lid")) }
                action = option == "on" ? .on : (option == "off" ? .off : .status)
            default:
                if isHelp(option) { return .success(.help) }
                return .failure(unknownArgument(option, command: "lid"))
            }
        }
        return .success(.lid(action, yes: yes))
    }

    /// `macs [invite|add|remove NAME]`.
    private static func parseMacs(_ options: [String]) -> CLICommand {
        if options.contains(where: isHelp) { return .help }
        return switch (options.first, options.count) {
        case (nil, _): .macs(.list)
        case ("invite", 1): .macs(.invite)
        case ("add", 1): .macs(.add)
        case ("remove", 2) where !options[1].hasPrefix("-"): .macs(.remove(name: options[1]))
        default: .macs(.usage)
        }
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
