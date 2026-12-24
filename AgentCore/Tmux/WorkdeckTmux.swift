import Foundation

/// Workdeck's own tmux server (`socketName`): its settings, the binary lookup and every argument list.
/// Only the app starts the server; the command's calls pass `-N` so they never do.
nonisolated enum WorkdeckTmux {
    /// `workdeck`; another only for a build under test that has a home folder of its own.
    static let socketName = CLIEnvironment.tmuxSocketName(
        variables: ProcessInfo.processInfo.environment, bundle: CLIEnvironment.appBundle(ofExecutable: Bundle.main.executableURL))

    /// Written to `tmux.conf` by the app each time it starts the server.
    static let configuration: String = [
        "set -g prefix None",
        "unbind C-b",
        "bind -n 'C-\\' detach-client",
        "set -g status off",
        "set -g mouse on",
        "set -g history-limit 50000",
        "set -g default-terminal tmux-256color",
        // tmux passes 24-bit color to the attached terminal; `claude` uses it once told (`paneCommand`,
        // `ShellCommand.claude(…, trueColorInTmux:)`).
        "set -as terminal-features ',*:RGB'",
        "set -s extended-keys on",
        "set -as terminal-features ',*:extkeys'",
        "set -g window-size latest",
        "set -s exit-empty off",
        "set -s escape-time 10",
        "set -g set-titles off",
        // launchd gives the server's job its label as `XPC_SERVICE_NAME`: the chats get none, as before the job.
        "set-environment -gu XPC_SERVICE_NAME",
    ].joined(separator: "\n") + "\n"

    /// The Homebrew locations first, then each absolute folder of `path`.
    static func binary(path: String?, isExecutable: (String) -> Bool) -> URL? {
        var candidates = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]
        for folder in (path ?? "").split(separator: ":") where folder.hasPrefix("/") {
            candidates.append(folder + "/tmux")
        }
        return candidates.first(where: isExecutable).map { URL(filePath: $0) }
    }

    /// `base` without the variables that would point tmux at another server.
    static func environment(_ base: [String: String]) -> [String: String] {
        base.filter { $0.key != "TMUX" && $0.key != "TMUX_TMPDIR" }
    }

    /// Starts the server (no `-N`) as a daemon of its own: the app only, when it cannot run the server as a launchd job.
    static func startServerArguments(_ tmux: URL, configuration: URL,
                                     socketName: String = WorkdeckTmux.socketName) -> [String] {
        [tmux.path, "-u", "-L", socketName, "-f", configuration.path, "start-server"]
    }

    /// The server as the app's launchd job runs it: in the foreground (`-D`, tmux 3.2 and later), so launchd holds its
    /// process, and with no command (`-D` takes none), so it starts with no session.
    static func foregroundServerArguments(_ tmux: URL, configuration: URL,
                                          socketName: String = WorkdeckTmux.socketName) -> [String] {
        [tmux.path, "-D", "-u", "-L", socketName, "-f", configuration.path]
    }

    /// A tmux call from the command or the app (its listings, a Control Room pane's client): refuses to start a server
    /// and drops the variables that name another one. `socketName` is Workdeck's server's; only tests name their own.
    static func clientArguments(_ tmux: URL, _ command: [String], socketName: String = WorkdeckTmux.socketName) -> [String] {
        ["/usr/bin/env", "-u", "TMUX", "-u", "TMUX_TMPDIR", tmux.path, "-N", "-u", "-L", socketName] + command
    }

    /// A chat's session ID is its tmux session name; anything else (`.` and `:` included, and a leading `-`, which would read as an option) is refused.
    static func sessionName(forChat id: String) -> String? {
        HookPayloadFilter.isSafeIdentifier(id) && !id.hasPrefix("-") && !id.contains(".") && !id.contains(":") ? id : nil
    }

    /// The name of a new session for the chat `id`: the ID while no session in `taken` has it, else the first free
    /// `<id>-2`, `<id>-3`… (after `/clear` the session of that name runs another conversation). `nil` for an ID that
    /// is no safe name.
    static func newSessionName(forChat id: String, taken: Set<String>) -> String? {
        guard let base = sessionName(forChat: id) else { return nil }
        guard taken.contains(base) else { return base }
        var number = 2
        while taken.contains("\(base)-\(number)") { number += 1 }
        return sessionName(forChat: "\(base)-\(number)")
    }

    /// Whether `name` is one `newSessionName(forChat:taken:)` gives the chat `id`: the ID, or `<id>-N`.
    static func isSessionName(_ name: String, forChat id: String) -> Bool {
        guard name != id else { return true }
        guard name.hasPrefix(id + "-") else { return false }
        let number = name.dropFirst(id.count + 1)
        return !number.isEmpty && number.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// The command a chat's pane runs: `command` with `COLORTERM=truecolor`, which tmux 3.6 and later set in every pane
    /// anyway and older ones do not. True color also needs `CLAUDE_CODE_TMUX_TRUECOLOR=1` in `claude`'s own environment,
    /// which `command` sets (the login shell drops `CLAUDE*` variables set before it). `env` replaces itself, so the
    /// pane's process is still the shell that runs `claude` (`sessionName(runningProcess:parent:in:)`).
    static func paneCommand(_ command: [String]) -> [String] {
        ["/usr/bin/env", "COLORTERM=truecolor"] + command
    }

    /// tmux expands formats in the `-c` folder, so each `#` is doubled (`##` is a literal `#`). `-E`: the session keeps the
    /// server's environment, whoever starts it, as with `attach`.
    static func newSession(name: String, directory: URL, columns: Int, rows: Int, command: [String]) -> [String] {
        let folder = directory.path.replacingOccurrences(of: "#", with: "##")
        return ["new-session", "-d", "-E", "-s", name, "-c", folder, "-x", "\(columns)", "-y", "\(rows)", "--"] + command
    }

    /// `-E`: a session keeps its environment. Without it one that attaches over SSH leaves its `SSH_CONNECTION` there and takes the
    /// key agent away from the panes that come later.
    static func attach(name: String) -> [String] {
        ["attach-session", "-E", "-t", "=" + name]
    }

    static func killSession(name: String) -> [String] {
        ["kill-session", "-t", "=" + name]
    }

    /// One line per pane of every window of every session: the session's name and the pane's process, a tab between
    /// them. Not `list-sessions`, which gives only the active pane of each session's current window: tmux's mouse menu
    /// can split a chat's pane, and the chat must still be found in whichever pane it runs.
    static let listPanes = ["list-panes", "-a", "-F", "#{session_name}\t#{pane_pid}"]

    /// Every pane with its session's name, process, ID (`%3`, a target no other pane shares) and whether it is in a tmux
    /// mode (copy mode: `1`), tabs between. Control Room's writing finds a chat's pane here.
    static let listPaneTargets = ["list-panes", "-a", "-F", "#{session_name}\t#{pane_pid}\t#{pane_id}\t#{pane_in_mode}"]

    /// `listPaneTargets`' lines; one that does not have its four fields, or whose pane ID is no `%` and digits, is dropped.
    static func paneTargets(fromList output: String) -> [TmuxPaneTarget] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            // From the end, so a tab inside a session's name stays in the name (as `sessions(fromList:)` does).
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 4 else { return nil }
            let tail = fields.suffix(3)
            let name = fields.dropLast(3).joined(separator: "\t")
            let id = String(tail[tail.startIndex + 1])
            guard !name.isEmpty, isPaneID(id) else { return nil }
            return TmuxPaneTarget(sessionName: name, panePID: Int32(tail[tail.startIndex]), paneID: id,
                                  inMode: tail[tail.startIndex + 2] != "0")
        }
    }

    /// `%` and digits: tmux's pane ID. Anything else (a name, an option) is no target.
    static func isPaneID(_ pane: String) -> Bool {
        pane.hasPrefix("%") && pane.count > 1 && pane.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// The sessions' names, one a line. Only to tell an idle server from a failed listing: tmux answers `listPanes` with
    /// an error ("no current target") while it runs no session, which `exit-empty off` lets it do; `list-sessions`
    /// then succeeds with nothing.
    static let listSessions = ["list-sessions", "-F", "#{session_name}"]

    /// `listing` and, in the same call, so of the same server, that server's process on a line after it. tmux stops at an
    /// error: a listing that failed has no such line.
    static func withServerProcess(_ listing: [String]) -> [String] {
        listing + [";", "display-message", "-p", "#{pid}"]
    }

    /// `withServerProcess`' output taken apart.
    static func serverProcess(after output: String) -> (listing: String, process: Int32?) {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let process = lines.last.flatMap({ Int32($0) }) else { return (output, nil) }
        return (lines.dropLast().joined(separator: "\n"), process)
    }

    /// `listPanes`' lines, one `TmuxSession` per pane, so a session with several panes comes several times; a line
    /// whose PID does not read keeps its name, so the name still counts as taken.
    static func sessions(fromList output: String) -> [TmuxSession] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            guard let tab = line.lastIndex(of: "\t") else { return line.isEmpty ? nil : TmuxSession(name: String(line)) }
            let name = String(line[..<tab])
            guard !name.isEmpty else { return nil }
            return TmuxSession(name: name, panePID: Int32(line[line.index(after: tab)...]))
        }
    }

    /// One line per client attached to the server: its terminal device and its session's name, a tab between them.
    static let listClients = ["list-clients", "-F", "#{client_tty}\t#{session_name}"]

    /// `listClients`' lines, one `TmuxClient` each; a line without a tab or with an empty part is dropped.
    static func clients(fromList output: String) -> [TmuxClient] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            guard let tab = line.firstIndex(of: "\t") else { return nil }
            let tty = String(line[..<tab])
            let name = String(line[line.index(after: tab)..<line.endIndex])
            guard !tty.isEmpty, !name.isEmpty else { return nil }
            return TmuxClient(tty: tty, sessionName: name)
        }
    }

    /// How many of a process's ancestors `sessionName(runningProcess:parent:in:)` looks at. `claude` is the pane's
    /// process or its child (the pane's login zsh without `exec`); a Codex installed through npm is a native binary
    /// under `node` under that zsh, and a version manager's shim can add a level.
    static let ancestorLimit = 4

    /// The session one of whose panes runs the process `pid`: the pane's process is `pid` itself or one of its first
    /// `ancestorLimit` ancestors (parent, grandparent…). By process, not by name: `/clear` gives a chat a new session
    /// ID while its tmux session keeps the old name. Only a process inside a pane has the pane's process as an
    /// ancestor. `parent` is asked one level at a time, only while no pane has matched; the walk stops at PID 1 or
    /// below, an unknown parent or a PID seen already.
    static func sessionName(runningProcess pid: Int32?, parent: (Int32) -> Int32?, in sessions: [TmuxSession]) -> String? {
        guard let pid, pid > 1, sessions.contains(where: { $0.panePID != nil }) else { return nil }
        var current = pid
        var seen: Set<Int32> = [pid]
        for depth in 0...ancestorLimit {
            if let session = sessions.first(where: { $0.panePID == current }) { return session.name }
            guard depth < ancestorLimit, let next = parent(current), next > 1, seen.insert(next).inserted else { break }
            current = next
        }
        return nil
    }

    /// `pid`'s first `ancestorLimit` ancestors, nearest first, as `sessionName(runningProcess:parent:in:)` walks them:
    /// what a caller reads ahead of time (the command's interactive view) to match later without asking again.
    static func ancestors(of pid: Int32, parent: (Int32) -> Int32?) -> [Int32] {
        guard pid > 1 else { return [] }
        var chain: [Int32] = []
        var current = pid
        var seen: Set<Int32> = [pid]
        while chain.count < ancestorLimit, let next = parent(current), next > 1, seen.insert(next).inserted {
            chain.append(next)
            current = next
        }
        return chain
    }

    /// The session running a live session with the chat ID `id` (`sessionName(runningProcess:parent:in:)`), trying each
    /// of them: the chat may be live in Terminal and in Workdeck's tmux at once. `nil` when none runs in tmux.
    static func sessionName(runningChat id: String, live: [ClaudeSession], parent: (Int32) -> Int32?,
                            in sessions: [TmuxSession]) -> String? {
        for session in live where session.id == id {
            if let name = sessionName(runningProcess: session.pid, parent: parent, in: sessions) { return name }
        }
        return nil
    }
}

/// A pane of Workdeck's tmux: its session's name and the process the pane runs, the login shell that runs `claude` or
/// `claude` itself when the shell hands over to it. A chat's session has one pane unless it was split (tmux's mouse
/// menu), and then is listed once per pane.
nonisolated struct TmuxSession: Equatable, Sendable {
    var name: String
    /// `nil` when tmux gave none that reads as a PID.
    var panePID: Int32?
}

/// A client attached to Workdeck's tmux: the terminal device it draws on and the session it shows.
nonisolated struct TmuxClient: Equatable, Sendable {
    var tty: String
    var sessionName: String
}

/// A pane of Workdeck's tmux as `listPaneTargets` gives it.
nonisolated struct TmuxPaneTarget: Equatable, Sendable {
    var sessionName: String
    var panePID: Int32?
    /// `%3`: unique on the server, so a write cannot land in another pane of the session.
    var paneID: String
    /// In copy mode or another tmux mode: the pane is not at its prompt, and is never written to.
    var inMode: Bool
}
