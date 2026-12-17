import Foundation

/// The Settings window's texts about adding and removing instances, shared with `/settings` in the command line tool
/// (CLI settings spec §5.4), so the two never drift apart.
nonisolated enum InstanceText {
    /// The name field's label in Add Instance.
    static let nameLabel = "Name"
    /// The name field's prompt, also the example the folder and command preview use while it is empty.
    static let namePrompt = "work"

    /// The button on an extra instance's row that asks the Remove question.
    static let removeAction = "Remove…"

    /// The Remove question's title: `Remove work?`.
    static func removeTitle(_ name: String) -> String {
        "Remove \(name)?"
    }

    /// The Remove question's text: the instance's alias goes, its folder and login stay.
    static func removeMessage(_ instance: ClaudeInstance, home: URL) -> String {
        "Workdeck removes the \(instance.command) alias and forgets this instance. The folder "
            + "\(instance.displayPath(home: home)) and its login stay; to remove them, run \(instance.command) /logout "
            + "and delete the folder."
    }

    /// The Remove question's confirming button.
    static let removeButton = "Remove"

    /// Said when the alias could not be taken out of `~/.zshrc`, before the line to delete.
    static let aliasLeftBehind = "Workdeck could not edit ~/.zshrc. Delete this line from it:"

    /// The switch on an extra instance's row, as its accessibility label: `work on`.
    static func switchLabel(_ name: String) -> String {
        "\(name) on"
    }

    /// Shown for an account that is off.
    static let offCaption = "Off"

    /// Said when the last account on is asked to turn off.
    static let lastOnHelp = "At least one account stays on."

    /// The line after an account was turned off in the command line tool.
    static func turnedOff(_ name: String) -> String {
        "\(name) is turned off. Turn it on in Workdeck's Settings or workdeck /settings."
    }

    /// Said when a name is not an account.
    static let noSuchAccount = "No such account."

    /// The app link's answer for a name that is not an account.
    static func noAccountNamed(_ name: String) -> String {
        "No account named \(name)."
    }

    static let turnOffAction = "Turn off"
    static let turnOnAction = "Turn on"
}
