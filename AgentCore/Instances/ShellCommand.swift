import Foundation

/// Command lines for Terminal: every path is single-quoted and session IDs are checked (spec §4).
nonisolated enum ShellCommand {
    static func quoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Starts `claude` for the instance in `directory`, resuming `sessionID` or starting a chat with the ID `newID`
    /// when given; `nil` for an unsafe ID or both.
    /// It sets `CLAUDE_CONFIG_DIR` itself, so it does not depend on the alias. `trueColorInTmux` is for a chat in
    /// Workdeck's tmux: `CLAUDE_CODE_TMUX_TRUECOLOR=1`, since Claude Code otherwise clamps to 256 colors under tmux.
    static func claude(_ instance: ClaudeInstance, in directory: URL, resuming sessionID: String? = nil,
                       sessionID newID: String? = nil, trueColorInTmux: Bool = false) -> String? {
        if sessionID != nil, newID != nil { return nil }
        var parts = ["cd", quoted(directory.path), "&&"]
        if !instance.isMain {
            parts.append("CLAUDE_CONFIG_DIR=" + quoted(instance.directory.path))
        }
        if trueColorInTmux {
            parts.append("CLAUDE_CODE_TMUX_TRUECOLOR=1")
        }
        parts.append("claude")
        if let sessionID {
            guard HookPayloadFilter.isSafeIdentifier(sessionID) else { return nil }
            parts += ["--resume", sessionID]
        }
        if let newID {
            guard HookPayloadFilter.isSafeIdentifier(newID) else { return nil }
            parts += ["--session-id", newID]
        }
        return parts.joined(separator: " ")
    }

    /// Starts `claude` for the instance in `directory` with `prompt` as its first message (quick notes spec §5).
    /// The prompt goes through `quoted(_:)` only, after `--` so a prompt that starts with `-` is not read as a flag.
    /// `trueColorInTmux` is as above, for a hand-off that runs in Workdeck's tmux.
    static func claude(_ instance: ClaudeInstance, in directory: URL, prompt: String,
                       trueColorInTmux: Bool = false) -> String {
        var parts = ["cd", quoted(directory.path), "&&"]
        if !instance.isMain {
            parts.append("CLAUDE_CONFIG_DIR=" + quoted(instance.directory.path))
        }
        if trueColorInTmux {
            parts.append("CLAUDE_CODE_TMUX_TRUECOLOR=1")
        }
        parts += ["claude", "--", quoted(prompt)]
        return parts.joined(separator: " ")
    }

    /// Starts `codex` (the binary at `binary`) in `directory` with `prompt` as its first message; quoted like Claude's.
    static func codex(_ binary: URL, in directory: URL, prompt: String) -> String {
        ["cd", quoted(directory.path), "&&", quoted(binary.path), "--", quoted(prompt)].joined(separator: " ")
    }

    /// A Terminal `.command` script: it deletes itself, then runs `command` as `loginShellArguments(running:)` does.
    static func script(running command: String) -> String {
        "#!/bin/zsh\nrm -f -- \"$0\"\n" + loginShell(running: command) + "\n"
    }

    /// The arguments that run `command` in this terminal as Terminal runs `script(running:)`: in an interactive login
    /// zsh, so `PATH` matches the user's terminal, after dropping Claude Code's session variables (see `loginShell`).
    static func loginShellArguments(running command: String) -> [String] {
        ["/bin/zsh", "-c", loginShell(running: command)]
    }

    /// Drops Claude Code's session variables the caller may have inherited (the main instance would otherwise run with
    /// another instance's `CLAUDE_CONFIG_DIR`), then replaces itself with an interactive login zsh running `command`;
    /// the login shell sets any the user exports in their own startup files.
    private static func loginShell(running command: String) -> String {
        "unset -m 'CLAUDE*'\nexec /bin/zsh -il -c \(quoted(command))"
    }
}
