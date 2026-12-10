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
        "set -as terminal-features ',*:RGB'",
        // tmux 3.6 and later set it in panes; under an older one Claude Code would fall back to 256 colors.
        "set-environment -g COLORTERM truecolor",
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

    /// tmux expands formats in the `-c` folder, so each `#` is doubled (`##` is a literal `#`).
    static func newSession(name: String, directory: URL, columns: Int, rows: Int, command: [String]) -> [String] {
        let folder = directory.path.replacingOccurrences(of: "#", with: "##")
        return ["new-session", "-d", "-s", name, "-c", folder, "-x", "\(columns)", "-y", "\(rows)", "--"] + command
    }

    static func attach(name: String) -> [String] {
        ["attach-session", "-t", "=" + name]
    }

    /// Each session's name and the process of its pane, a tab between them.
    static let listSessions = ["list-sessions", "-F", "#{session_name}\t#{pane_pid}"]

    /// `listSessions`' lines; a line whose PID does not read keeps its name, so the name still counts as taken.
    static func sessions(fromList output: String) -> [TmuxSession] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            guard let tab = line.lastIndex(of: "\t") else { return line.isEmpty ? nil : TmuxSession(name: String(line)) }
            let name = String(line[..<tab])
            guard !name.isEmpty else { return nil }
            return TmuxSession(name: name, panePID: Int32(line[line.index(after: tab)...]))
        }
    }

    /// The session whose pane runs the process `pid`: the pane's process is `pid` itself, or `pid`'s parent (`claude`
    /// started by the pane's login zsh without `exec`). By process, not by name: `/clear` gives a chat a new session ID
    /// while its tmux session keeps the old name. `parent` is asked only when no pane runs `pid` itself.
    static func sessionName(runningProcess pid: Int32?, parent: (Int32) -> Int32?, in sessions: [TmuxSession]) -> String? {
        guard let pid, pid > 1 else { return nil }
        if let session = sessions.first(where: { $0.panePID == pid }) { return session.name }
        guard let parentPID = parent(pid), parentPID > 1 else { return nil }
        return sessions.first { $0.panePID == parentPID }?.name
    }
}

/// A session of Workdeck's tmux: its name and the process its (only) pane runs, the login shell that runs `claude` or
/// `claude` itself when the shell hands over to it.
nonisolated struct TmuxSession: Equatable, Sendable {
    var name: String
    /// `nil` when tmux gave none that reads as a PID.
    var panePID: Int32?
}
