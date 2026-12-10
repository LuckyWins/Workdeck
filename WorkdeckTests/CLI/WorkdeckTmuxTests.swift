import Foundation
import Testing
@testable import Workdeck

struct WorkdeckTmuxTests {
    let tmux = URL(filePath: "/opt/homebrew/bin/tmux")

    @Test func binaryPrefersHomebrewThenPath() {
        #expect(WorkdeckTmux.binary(path: nil, isExecutable: { $0 == "/usr/local/bin/tmux" })?.path == "/usr/local/bin/tmux")
        #expect(WorkdeckTmux.binary(path: "/x/bin:/y", isExecutable: { $0 == "/x/bin/tmux" })?.path == "/x/bin/tmux")
        #expect(WorkdeckTmux.binary(path: "/x/bin:/y", isExecutable: { _ in false }) == nil)
        #expect(WorkdeckTmux.binary(path: "/x/bin", isExecutable: { _ in true })?.path == "/opt/homebrew/bin/tmux")
        #expect(WorkdeckTmux.binary(path: ".:bin::/x", isExecutable: { $0 == "./tmux" || $0 == "bin/tmux" }) == nil)
    }

    @Test func clientArgumentsAlwaysRefuseToStartAServer() {
        for command in [WorkdeckTmux.listSessions, WorkdeckTmux.attach(name: "a"), []] {
            #expect(WorkdeckTmux.clientArguments(tmux, command) ==
                ["/usr/bin/env", "-u", "TMUX", "-u", "TMUX_TMPDIR", tmux.path, "-N", "-u", "-L", "workdeck"] + command)
        }
    }

    @Test func startServerArguments() {
        let conf = URL(filePath: "/tmp/tmux.conf")
        #expect(WorkdeckTmux.startServerArguments(tmux, configuration: conf) ==
            [tmux.path, "-u", "-L", "workdeck", "-f", "/tmp/tmux.conf", "start-server"])
    }

    @Test func tmuxEnvironmentDropsTMUXAndTMUXTMPDIR() {
        let result = WorkdeckTmux.environment(["TMUX": "a", "TMUX_TMPDIR": "b", "LANG": "C", "HOME": "/h"])
        #expect(result == ["LANG": "C", "HOME": "/h"])
        let arguments = WorkdeckTmux.clientArguments(tmux, [])
        #expect(Array(arguments[1...4]) == ["-u", "TMUX", "-u", "TMUX_TMPDIR"])
    }

    @Test func sessionNamesOnlyFromSafeIDs() {
        let id = UUID().uuidString.lowercased()
        #expect(WorkdeckTmux.sessionName(forChat: id) == id)
        for bad in ["a;b", "a.b", "x:y", "../x", ""] {
            #expect(WorkdeckTmux.sessionName(forChat: bad) == nil)
        }
    }

    @Test func newSessionKeepsTheCommandAsSeparateArguments() throws {
        let folder = URL(filePath: "/tmp/a b'c")
        let command = ["/bin/zsh", "-c", "x; y"]
        let arguments = WorkdeckTmux.newSession(name: "n", directory: folder, columns: 120, rows: 40, command: command)
        #expect(arguments == ["new-session", "-d", "-s", "n", "-c", "/tmp/a b'c", "-x", "120", "-y", "40", "--"] + command)
        let separator = try #require(arguments.firstIndex(of: "--"))
        #expect(Array(arguments[(separator + 1)...]) == command)
    }

    /// tmux would read `#{…}` in the folder as a format: `#` is doubled there, and only there.
    @Test func newSessionEscapesFormatsInTheFolder() {
        let folder = URL(filePath: "/Users/test/C#Sharp/#{session_name}")
        let arguments = WorkdeckTmux.newSession(name: "n", directory: folder, columns: 80, rows: 24, command: ["/bin/zsh", "-c", "echo #"])
        #expect(arguments[5] == "/Users/test/C##Sharp/##{session_name}")
        #expect(arguments.last == "echo #")
    }

    @Test func attachMatchesTheNameExactly() {
        #expect(WorkdeckTmux.attach(name: "abc") == ["attach-session", "-t", "=abc"])
    }

    @Test func configurationHasTheSpecsSettings() {
        let expected = [
            "set -g prefix None", "unbind C-b", "bind -n 'C-\\' detach-client", "set -g status off",
            "set -g mouse on", "set -g history-limit 50000", "set -g default-terminal tmux-256color",
            "set -as terminal-features ',*:RGB'", "set -s extended-keys on",
            "set -as terminal-features ',*:extkeys'", "set -g window-size latest", "set -s exit-empty off",
            "set -s escape-time 10", "set -g set-titles off",
        ]
        #expect(WorkdeckTmux.configuration == expected.joined(separator: "\n") + "\n")
    }

    @Test func sessionNamesFromListOutput() {
        #expect(WorkdeckTmux.sessionNames(fromList: "a\nb\n\n") == ["a", "b"])
    }
}
