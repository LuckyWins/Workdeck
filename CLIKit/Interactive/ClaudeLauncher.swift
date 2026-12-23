import Darwin
import Foundation

/// Runs `claude` in this terminal and waits for it; behind a protocol so the view is tested without starting anything.
protocol ClaudeLaunching {
    /// Runs `arguments[0]` with `arguments` (`ShellCommand.loginShellArguments`) and returns its exit status, or `nil`
    /// when it could not be started or waited for (`ChatLaunchError.shellNotStarted`).
    func run(_ arguments: [String]) -> Int32?
}

/// Starts the command as a child of `workdeck` with its standard input, output, error and environment, and blocks
/// until it ends, so nothing of the view runs meanwhile and every key goes to the child.
///
/// The child starts in `workdeck`'s process group with only descriptors 0, 1 and 2. The interactive login zsh it runs
/// then moves `claude` into a group of its own and gives it the terminal; it does not give the terminal back, so
/// `workdeck` takes it back when the child ends (otherwise its next `tcsetattr` would stop it). Ctrl-Z in `claude`
/// suspends `workdeck` too, as it would any job: `fg` brings both back, `bg` leaves the terminal with the shell.
struct HereLauncher: ClaudeLaunching {
    func run(_ arguments: [String]) -> Int32? {
        guard let path = arguments.first else { return nil }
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

        guard let child = Self.spawn(path, arguments) else { return nil }
        var status: Int32 = 0
        var waited = true
        // Who held the terminal when `workdeck` last continued after a stop: the shell after `bg`. A later `fg` while
        // the child runs leaves it at `.shell` until the child next stops; `workdeck` holds the terminal then anyway.
        var holder = TerminalHolder.workdeck
        while true {
            if waitpid(child, &status, WUNTRACED) == -1 {
                if errno == EINTR { continue }
                waited = false
                break
            }
            guard Self.isStopped(status) else { break }
            let holdsTerminal = tcgetpgrp(STDIN_FILENO) == getpgrp()
            if Self.stopAction(signal: Self.stopSignal(status), workdeckHoldsTerminal: holdsTerminal) == .continueInForeground,
               Self.continueInForeground(child) {
                holder = .workdeck
                continue
            }
            holder = Self.suspendWith(child)
        }
        let foreground = tcgetpgrp(STDIN_FILENO)
        let groupHasEnded = foreground > 0 && kill(-foreground, 0) == -1 && errno == ESRCH
        if Self.takesTerminalBack(wasForeground: wasForeground, holder: holder, foregroundGroup: foreground,
                                  ownGroup: ownGroup, child: child, groupHasEnded: groupHasEnded) {
            Self.giveTerminal(to: ownGroup)
        }
        return waited ? Self.exitStatus(status) : nil
    }

    /// What to do when the child stops.
    nonisolated enum StopAction: Equatable {
        /// Stop `workdeck` too, as a job: Ctrl-Z, or a stop while the shell holds the terminal.
        case suspendWith
        /// Give the child the terminal and continue it: it stopped only because it touched the terminal while
        /// `workdeck`'s group held it (`bg`, then `fg`, brought `workdeck` back but not the child's own group).
        case continueInForeground
    }

    /// Who holds the terminal when `workdeck` continues after stopping with the child.
    nonisolated enum TerminalHolder: Equatable {
        /// `fg`, or the stop never happened.
        case workdeck
        /// The stop was discarded (no shell doing job control) and the child's group kept the terminal.
        case child
        /// `bg`: the user's shell, or a command it runs, holds it. A group that has just ended counts too, since only
        /// the shell gives the terminal away while `workdeck` is stopped.
        case shell
    }

    /// The holder from the terminal's foreground group when `workdeck` continues.
    nonisolated static func holder(foregroundGroup: pid_t, ownGroup: pid_t, childGroup: pid_t) -> TerminalHolder {
        if foregroundGroup == ownGroup { return .workdeck }
        if childGroup > 0, foregroundGroup == childGroup { return .child }
        return .shell
    }

    /// Whether the terminal is still the ended child's, so `workdeck` takes it back: its foreground group is the child's
    /// own (zsh names the group after itself, and it execs `claude` in the same process; the user's shell never gives
    /// the terminal to that group), or a group with no process left, unless the shell held the terminal when `workdeck`
    /// last continued: a command of the user's that has just ended leaves such a group too. Never when `workdeck` was
    /// started in the background or holds the terminal already.
    nonisolated static func takesTerminalBack(wasForeground: Bool, holder: TerminalHolder, foregroundGroup: pid_t,
                                              ownGroup: pid_t, child: pid_t, groupHasEnded: Bool) -> Bool {
        guard wasForeground, foregroundGroup > 0, foregroundGroup != ownGroup else { return false }
        if foregroundGroup == child { return true }
        return groupHasEnded && holder != .shell
    }

    /// `SIGTTIN` or `SIGTTOU` while `workdeck` holds the terminal continues the child in the foreground, so a single
    /// `fg` is enough after `bg`; any other stop suspends `workdeck` with it.
    nonisolated static func stopAction(signal: Int32, workdeckHoldsTerminal: Bool) -> StopAction {
        (signal == SIGTTIN || signal == SIGTTOU) && workdeckHoldsTerminal ? .continueInForeground : .suspendWith
    }

    /// Standard input, output and error that are open: inheriting a closed one makes `posix_spawn` fail with `EBADF`.
    nonisolated static func openDescriptors(_ descriptors: [Int32] = [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO]) -> [Int32] {
        descriptors.filter { fcntl($0, F_GETFD) != -1 }
    }

    /// `posix_spawn` with the default actions for the signals `workdeck` ignores, or may have been started ignoring
    /// (`nohup workdeck` ignores SIGHUP), and an empty signal mask, since a child inherits both, and with every
    /// descriptor but standard input, output and error closed: `workdeck`'s own, or `terminal`'s.
    nonisolated static func spawn(_ path: String, _ arguments: [String], on terminal: (input: Int32, output: Int32)? = nil) -> pid_t? {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for number in [SIGINT, SIGQUIT, SIGPIPE, SIGTERM, SIGHUP, SIGTTOU] {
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
        if let terminal {
            for (from, to) in [(terminal.input, STDIN_FILENO), (terminal.output, STDOUT_FILENO), (terminal.output, STDERR_FILENO)] {
                posix_spawn_file_actions_adddup2(&actions, from, to)
            }
        } else {
            for descriptor in openDescriptors() {
                posix_spawn_file_actions_addinherit_np(&actions, descriptor)
            }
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
    /// discards the stop and the child just continues. Returns who held the terminal when `workdeck` continued.
    private static func suspendWith(_ child: pid_t) -> TerminalHolder {
        let childGroup = getpgid(child)
        kill(0, SIGTSTP)
        let holder = Self.holder(foregroundGroup: tcgetpgrp(STDIN_FILENO), ownGroup: getpgrp(), childGroup: childGroup)
        if childGroup > 0, holder == .workdeck {
            giveTerminal(to: childGroup)
        }
        kill(childGroup > 0 ? -childGroup : child, SIGCONT)
        return holder
    }

    /// Hands the terminal to the child's own group and continues it; `false` when the child has no group of its own
    /// or the terminal could not be handed over, so it would only stop again.
    private static func continueInForeground(_ child: pid_t) -> Bool {
        let childGroup = getpgid(child)
        guard childGroup > 0, childGroup != getpgrp() else { return false }
        giveTerminal(to: childGroup)
        guard tcgetpgrp(STDIN_FILENO) == childGroup else { return false }
        kill(-childGroup, SIGCONT)
        return true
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

    // `WIFSTOPPED`, `WSTOPSIG` and friends are macros Swift cannot import.
    private static func isStopped(_ status: Int32) -> Bool {
        status & 0x7F == 0x7F
    }

    /// The signal that stopped the child.
    private static func stopSignal(_ status: Int32) -> Int32 {
        (status >> 8) & 0xFF
    }

    /// The exit code, or 128 plus the signal that ended it, as shells report it.
    nonisolated static func exitStatus(_ status: Int32) -> Int32 {
        let signal = status & 0x7F
        return signal == 0 ? (status >> 8) & 0xFF : 128 + signal
    }
}
