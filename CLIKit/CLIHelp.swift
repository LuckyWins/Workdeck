import Foundation

nonisolated enum CLIHelp {
    /// Printed for `workdeck --help`, ending in a newline.
    static let text = """
        Workdeck in the terminal: chats, sessions and limits of your agents.

        Usage:
          workdeck                       Open the interactive view
          workdeck chats [--all] [--account NAME]
          workdeck sessions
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

        """
}
