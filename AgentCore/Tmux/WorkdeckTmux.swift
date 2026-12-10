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
        // No `terminal-features ',*:RGB'`: tmux's own detection gives true color to terminals that have it (iTerm2)
        // and turns it into 256 colors for those that do not (Terminal.app). COLORTERM is not set here: each chat gets
        // its starting terminal's (`paneCommand`).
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

    /// The command a chat's pane runs: `command` with the COLORTERM of the terminal that started the chat, or none.
    /// tmux 3.6 and later put `COLORTERM=truecolor` in every pane whatever the configuration says, and their conversion
    /// of 24-bit colors shifts them in a terminal without true color, such as Terminal.app, where `claude` outside tmux
    /// picks its own 256 colors. `env` replaces itself, so the pane's process is still the shell that runs `claude`
    /// (`sessionName(runningProcess:parent:in:)`).
    static func paneCommand(_ command: [String], colorTerm: String?) -> [String] {
        guard let colorTerm, !colorTerm.isEmpty else { return ["/usr/bin/env", "-u", "COLORTERM"] + command }
        return ["/usr/bin/env", "COLORTERM=" + colorTerm] + command
    }

    /// tmux expands formats in the `-c` folder, so each `#` is doubled (`##` is a literal `#`).
    static func newSession(name: String, directory: URL, columns: Int, rows: Int, command: [String]) -> [String] {
        let folder = directory.path.replacingOccurrences(of: "#", with: "##")
        return ["new-session", "-d", "-s", name, "-c", folder, "-x", "\(columns)", "-y", "\(rows)", "--"] + command
    }

    static func attach(name: String) -> [String] {
        ["attach-session", "-t", "=" + name]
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
