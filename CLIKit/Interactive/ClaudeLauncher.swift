import Darwin
import Foundation

/// Runs `claude` in this terminal and waits for it; behind a protocol so the view is tested without starting anything.
protocol ClaudeLaunching {
    /// Runs `arguments[0]` with `arguments` (`ShellCommand.loginShellArguments`) and returns its exit status.
    func run(_ arguments: [String]) -> Int32
}

/// Starts the command as a child of `workdeck` with its standard input, output, error and environment, and blocks
/// until it ends, so nothing of the view runs meanwhile and every key goes to the child.
///
/// The child starts in `workdeck`'s process group with only descriptors 0, 1 and 2. The interactive login zsh it runs
/// then moves `claude` into a group of its own and gives it the terminal; it does not give the terminal back, so
/// `workdeck` takes it back when the child ends (otherwise its next `tcsetattr` would stop it). Ctrl-Z in `claude`
/// suspends `workdeck` too, as it would any job: `fg` brings both back, `bg` leaves the terminal with the shell.
struct HereLauncher: ClaudeLaunching {
    func run(_ arguments: [String]) -> Int32 {
        guard let path = arguments.first else { return 127 }
        let ownGroup = getpgrp()
        let wasForeground = tcgetpgrp(STDIN_FILENO) == ownGroup

        // Ctrl-C and Ctrl-\ belong to `claude` while it runs (and to its shell while it starts): they must not end
        // the view. The child gets the default actions back below.
        var ignore = sigaction()
        ignore.__sigaction_u = __sigaction_u(__sa_handler: SIG_IGN)
        sigemptyset(&ignore.sa_mask)
        var previousInterrupt = sigaction()
        var previousQuit = sigaction()
        sigaction(SIGINT, &ignore, &previousInterrupt)
        sigaction(SIGQUIT, &ignore, &previousQuit)
        defer {
            sigaction(SIGINT, &previousInterrupt, nil)
            sigaction(SIGQUIT, &previousQuit, nil)
        }

        guard let child = Self.spawn(path, arguments) else { return 127 }
        var status: Int32 = 0
        while true {
            if waitpid(child, &status, WUNTRACED) == -1 {
                if errno == EINTR { continue }
                status = 127 << 8
                break
            }
            guard Self.isStopped(status) else { break }
            Self.suspendWith(child)
        }
        if wasForeground, Self.childHoldsTerminal(child) {
            Self.giveTerminal(to: ownGroup)
        }
        return Self.exitStatus(status)
    }

    /// `posix_spawn` with the default actions for the signals `workdeck` ignores and an empty signal mask, since a
    /// child inherits both, and with every descriptor but standard input, output and error closed.
    private static func spawn(_ path: String, _ arguments: [String]) -> pid_t? {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for number in [SIGINT, SIGQUIT, SIGPIPE] {
            sigaddset(&defaults, number)
        }
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &mask)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for descriptor in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
            posix_spawn_file_actions_addinherit_np(&actions, descriptor)
        }

        let argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var child: pid_t = 0
        guard posix_spawn(&child, path, &actions, &attributes, argv, environ) == 0 else { return nil }
        return child
    }

    /// The stopped child's job is `workdeck`'s too: stop `workdeck`'s process group, as Ctrl-Z would have, so the
    /// user's shell takes the terminal, then continue the child once `workdeck` continues. Only `fg` (the terminal is
    /// `workdeck`'s again) hands the terminal to the child; after `bg` it stays with the shell, and the child stops
    /// again when it touches the terminal, which brings this back. Without a shell that does job control, the system
    /// discards the stop and the child just continues.
    private static func suspendWith(_ child: pid_t) {
        let childGroup = getpgid(child)
        kill(0, SIGTSTP)
        if childGroup > 0, tcgetpgrp(STDIN_FILENO) == getpgrp() {
            giveTerminal(to: childGroup)
        }
        kill(childGroup > 0 ? -childGroup : child, SIGCONT)
    }

    /// Whether the terminal is still the ended child's: its foreground group is the child's own (zsh names the group
    /// after itself, and it execs `claude` in the same process) or a group with no process left. When the user's shell
    /// holds it (`workdeck` went on in the background after `bg`), `workdeck` must not take it.
    private static func childHoldsTerminal(_ child: pid_t) -> Bool {
        let group = tcgetpgrp(STDIN_FILENO)
        guard group > 0, group != getpgrp() else { return false }
        return group == child || (kill(-group, 0) == -1 && errno == ESRCH)
    }

    /// Makes `group` the terminal's foreground group. Blocking `SIGTTOU` lets a background process do it, as shells do.
    private static func giveTerminal(to group: pid_t) {
        guard tcgetpgrp(STDIN_FILENO) != group else { return }
        var block = sigset_t()
        var previous = sigset_t()
        sigemptyset(&block)
        sigaddset(&block, SIGTTOU)
        pthread_sigmask(SIG_BLOCK, &block, &previous)
        tcsetpgrp(STDIN_FILENO, group)
        pthread_sigmask(SIG_SETMASK, &previous, nil)
    }

    // `WIFSTOPPED`, `WIFEXITED` and friends are macros Swift cannot import.
    private static func isStopped(_ status: Int32) -> Bool {
        status & 0x7F == 0x7F
    }

    /// The exit code, or 128 plus the signal that ended it, as shells report it.
    private static func exitStatus(_ status: Int32) -> Int32 {
        let signal = status & 0x7F
        return signal == 0 ? (status >> 8) & 0xFF : 128 + signal
    }
}
