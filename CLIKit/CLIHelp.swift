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
          workdeck attach ID
          workdeck lid [on|off|status] [--yes]

          --here   run in this terminal instead of tmux

        """
}
