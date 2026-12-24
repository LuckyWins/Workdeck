import Foundation

/// The tmux client a pane runs (control room terminals spec §10): `workdeck attach`'s, on Workdeck's server, never
/// starting one (`-N`); for a chat of another Mac, `ssh` over the link's connection (other Macs spec §7). Its arguments carry
/// the session's name and nothing else of the chat (spec §9).
nonisolated enum ControlRoomPaneClient {
    /// `/usr/bin/env` and its arguments: `WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.attach(name: session), socketName:)`.
    static func command(tmux: URL, session: String,
                        socketName: String = WorkdeckTmux.socketName) -> (executable: String, arguments: [String]) {
        let line = WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.attach(name: session), socketName: socketName)
        return (line[0], Array(line.dropFirst()))
    }

    /// `ssh` with the file of that Mac's connection: it shares the link's, and with that gone the proxy fails, and no new one is
    /// made. At this log level it writes no line of its own over the chat's last screen as the connection ends.
    static func remote(config: URL, mac: MacID, session: String) -> (executable: String, arguments: [String]) {
        ("/usr/bin/ssh", ["-F", config.path, "-oControlMaster=no", "-oProxyCommand=/usr/bin/false", "-oLogLevel=ERROR", "-tt",
                          mac.text, "attach \(session)"])
    }

    /// `KEY=VALUE` lines: `base` without `TMUX` and `TMUX_TMPDIR`, with `TERM=xterm-256color` and `COLORTERM=truecolor`.
    static func environment(_ base: [String: String]) -> [String] {
        var values = WorkdeckTmux.environment(base)
        values["TERM"] = "xterm-256color"
        values["COLORTERM"] = "truecolor"
        return values.map { $0.key + "=" + $0.value }.sorted()
    }
}
