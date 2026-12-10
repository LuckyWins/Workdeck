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

    /// tmux expands formats in the `-c` folder, so each `#` is doubled (`##` is a literal `#`).
    static func newSession(name: String, directory: URL, columns: Int, rows: Int, command: [String]) -> [String] {
        let folder = directory.path.replacingOccurrences(of: "#", with: "##")
        return ["new-session", "-d", "-s", name, "-c", folder, "-x", "\(columns)", "-y", "\(rows)", "--"] + command
    }

    static func attach(name: String) -> [String] {
        ["attach-session", "-t", "=" + name]
    }

    static let listSessions = ["list-sessions", "-F", "#{session_name}"]

    static func sessionNames(fromList output: String) -> Set<String> {
        Set(output.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty })
    }
}
