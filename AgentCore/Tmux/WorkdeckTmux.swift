import Foundation

/// Workdeck's own tmux server (socket name `workdeck`): its settings, the binary lookup and every argument list.
/// Only the app starts the server; the command's calls pass `-N` so they never do.
nonisolated enum WorkdeckTmux {
    static let socketName = "workdeck"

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

    /// Starts the server (no `-N`): the app only.
    static func startServerArguments(_ tmux: URL, configuration: URL) -> [String] {
        [tmux.path, "-u", "-L", socketName, "-f", configuration.path, "start-server"]
    }

    /// A call from the command: refuses to start a server and drops the variables that name another one.
    static func clientArguments(_ tmux: URL, _ command: [String]) -> [String] {
        ["/usr/bin/env", "-u", "TMUX", "-u", "TMUX_TMPDIR", tmux.path, "-N", "-u", "-L", socketName] + command
    }

    /// A chat's session ID is its tmux session name; anything else (`.` and `:` included) is refused.
    static func sessionName(forChat id: String) -> String? {
        HookPayloadFilter.isSafeIdentifier(id) && !id.contains(".") && !id.contains(":") ? id : nil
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

    /// The command a chat's pane runs: `command` with `COLORTERM=truecolor`, which tmux 3.6 and later set in every pane
    /// anyway and older ones do not. True color also needs `CLAUDE_CODE_TMUX_TRUECOLOR=1` in `claude`'s own environment,
    /// which `command` sets (the login shell drops `CLAUDE*` variables set before it). `env` replaces itself, so the
    /// pane's process is still the shell that runs `claude` (`sessionName(runningProcess:parent:in:)`).
    static func paneCommand(_ command: [String]) -> [String] {
        ["/usr/bin/env", "COLORTERM=truecolor"] + command
    }

    /// tmux expands formats in the `-c` folder, so each `#` is doubled (`##` is a literal `#`).
    static func newSession(name: String, directory: URL, columns: Int, rows: Int, command: [String]) -> [String] {
        let folder = directory.path.replacingOccurrences(of: "#", with: "##")
        return ["new-session", "-d", "-s", name, "-c", folder, "-x", "\(columns)", "-y", "\(rows)", "--"] + command
    }

    static func attach(name: String) -> [String] {
        ["attach-session", "-t", "=" + name]
    }

    static func killSession(name: String) -> [String] {
        ["kill-session", "-t", "=" + name]
    }

    /// One line per pane of every window of every session: the session's name and the pane's process, a tab between
    /// them. Not `list-sessions`, which gives only the active pane of each session's current window: tmux's mouse menu
    /// can split a chat's pane, and the chat must still be found in whichever pane it runs.
    static let listPanes = ["list-panes", "-a", "-F", "#{session_name}\t#{pane_pid}"]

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

    /// The session one of whose panes runs the process `pid`: the pane's process is `pid` itself, or `pid`'s parent
    /// (`claude` started by the pane's login zsh without `exec`). By process, not by name: `/clear` gives a chat a new session ID
    /// while its tmux session keeps the old name. `parent` is asked only when no pane runs `pid` itself.
    static func sessionName(runningProcess pid: Int32?, parent: (Int32) -> Int32?, in sessions: [TmuxSession]) -> String? {
        guard let pid, pid > 1 else { return nil }
        if let session = sessions.first(where: { $0.panePID == pid }) { return session.name }
        guard let parentPID = parent(pid), parentPID > 1 else { return nil }
        return sessions.first { $0.panePID == parentPID }?.name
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
