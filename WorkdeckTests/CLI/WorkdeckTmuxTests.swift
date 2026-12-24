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
        for command in [WorkdeckTmux.listPanes, WorkdeckTmux.attach(name: "a"), []] {
            #expect(WorkdeckTmux.clientArguments(tmux, command) ==
                ["/usr/bin/env", "-u", "TMUX", "-u", "TMUX_TMPDIR", tmux.path, "-N", "-u", "-L", "workdeck"] + command)
        }
    }

    @Test func startServerArguments() {
        let conf = URL(filePath: "/tmp/tmux.conf")
        #expect(WorkdeckTmux.startServerArguments(tmux, configuration: conf) ==
            [tmux.path, "-u", "-L", "workdeck", "-f", "/tmp/tmux.conf", "start-server"])
    }

    /// The server as a launchd job: in the foreground (`-D`), with no command, so launchd holds its process.
    @Test func foregroundServerArguments() {
        let conf = URL(filePath: "/tmp/tmux.conf")
        #expect(WorkdeckTmux.foregroundServerArguments(tmux, configuration: conf) ==
            [tmux.path, "-D", "-u", "-L", "workdeck", "-f", "/tmp/tmux.conf"])
        #expect(WorkdeckTmux.foregroundServerArguments(tmux, configuration: conf, socketName: "workdeck-test-1") ==
            [tmux.path, "-D", "-u", "-L", "workdeck-test-1", "-f", "/tmp/tmux.conf"])
        #expect(WorkdeckTmux.startServerArguments(tmux, configuration: conf, socketName: "workdeck-test-1") ==
            [tmux.path, "-u", "-L", "workdeck-test-1", "-f", "/tmp/tmux.conf", "start-server"])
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
        for bad in ["a;b", "a.b", "x:y", "../x", "", "-x", "--session"] {
            #expect(WorkdeckTmux.sessionName(forChat: bad) == nil)
        }
    }

    @Test func newSessionKeepsTheCommandAsSeparateArguments() throws {
        let folder = URL(filePath: "/tmp/a b'c")
        let command = ["/bin/zsh", "-c", "x; y"]
        let arguments = WorkdeckTmux.newSession(name: "n", directory: folder, columns: 120, rows: 40, command: command)
        #expect(arguments == ["new-session", "-d", "-E", "-s", "n", "-c", "/tmp/a b'c", "-x", "120", "-y", "40", "--"] + command)
        let separator = try #require(arguments.firstIndex(of: "--"))
        #expect(Array(arguments[(separator + 1)...]) == command)
    }

    /// tmux would read `#{…}` in the folder as a format: `#` is doubled there, and only there.
    @Test func newSessionEscapesFormatsInTheFolder() {
        let folder = URL(filePath: "/Users/test/C#Sharp/#{session_name}")
        let arguments = WorkdeckTmux.newSession(name: "n", directory: folder, columns: 80, rows: 24, command: ["/bin/zsh", "-c", "echo #"])
        #expect(arguments[6] == "/Users/test/C##Sharp/##{session_name}")
        #expect(arguments.last == "echo #")
    }

    @Test func attachMatchesTheNameExactly() {
        #expect(WorkdeckTmux.attach(name: "abc") == ["attach-session", "-E", "-t", "=abc"])
    }

    @Test func configurationHasTheSpecsSettings() {
        let expected = [
            "set -g prefix None", "unbind C-b", "bind -n 'C-\\' detach-client", "set -g status off",
            "set -g mouse on", "set -g history-limit 50000", "set -g default-terminal tmux-256color",
            "set -as terminal-features ',*:RGB'", "set -s extended-keys on",
            "set -as terminal-features ',*:extkeys'", "set -g window-size latest", "set -s exit-empty off",
            "set -s escape-time 10", "set -g set-titles off",
            // launchd gives the server's job `XPC_SERVICE_NAME`: the chats get none, as before the job.
            "set-environment -gu XPC_SERVICE_NAME",
        ]
        #expect(WorkdeckTmux.configuration == expected.joined(separator: "\n") + "\n")
    }

    /// Every pane of every session (`list-panes -a`): its session's name and its process, a tab between them, so a
    /// split session comes once per pane; a PID that does not read keeps the name.
    @Test func sessionsFromListOutput() {
        #expect(WorkdeckTmux.listPanes == ["list-panes", "-a", "-F", "#{session_name}\t#{pane_pid}"])
        #expect(WorkdeckTmux.sessions(fromList: "a\t101\nb\t202\na\t303\n\n") == [
            TmuxSession(name: "a", panePID: 101), TmuxSession(name: "b", panePID: 202), TmuxSession(name: "a", panePID: 303),
        ])
        #expect(WorkdeckTmux.sessions(fromList: "a\t\nb\tx\nc\n\t7\n") == [
            TmuxSession(name: "a"), TmuxSession(name: "b"), TmuxSession(name: "c"),
        ])
    }

    /// A listing and the server's process after it, in one call. Without that line, as from a tmux that stopped before it,
    /// the listing is whole and the process not known.
    @Test func theServersProcessComesWithAListing() {
        #expect(WorkdeckTmux.withServerProcess(["list-panes", "-a"]) == ["list-panes", "-a", ";", "display-message", "-p", "#{pid}"])
        func apart(_ output: String) -> [String] {
            let (listing, process) = WorkdeckTmux.serverProcess(after: output)
            return [listing, process.map(String.init) ?? "none"]
        }
        #expect(apart("a\t101\nb\t\n900\n") == ["a\t101\nb\t", "900"])
        #expect(apart("900\n") == ["", "900"], "an idle server")
        #expect(apart("a\t101\n") == ["a\t101\n", "none"])
        #expect(apart("") == ["", "none"])
    }

    /// One line per client: its terminal and its session, a tab between them; malformed lines are skipped.
    @Test func clientsFromListOutput() {
        #expect(WorkdeckTmux.listClients == ["list-clients", "-F", "#{client_tty}\t#{session_name}"])
        #expect(WorkdeckTmux.clients(fromList: "/dev/ttys003\ta\n/dev/ttys007\tb-2\n\n") == [
            TmuxClient(tty: "/dev/ttys003", sessionName: "a"), TmuxClient(tty: "/dev/ttys007", sessionName: "b-2"),
        ])
        #expect(WorkdeckTmux.clients(fromList: "/dev/ttys003\n\ta\n/dev/ttys004\t\n\n").isEmpty)
        #expect(WorkdeckTmux.clients(fromList: "").isEmpty)
    }

    /// A live session is in a tmux session when its process is the pane's, or its parent is (`claude` a child of the
    /// pane's login zsh); never by name, and never without a PID.
    @Test func aSessionIsFoundByItsPanesProcess() {
        let listed = [TmuxSession(name: "old-id", panePID: 500), TmuxSession(name: "other", panePID: 600)]
        var asked: [Int32] = []
        let parents: [Int32: Int32] = [700: 600, 800: 1]
        func name(_ pid: Int32?) -> String? {
            WorkdeckTmux.sessionName(runningProcess: pid, parent: { asked.append($0); return parents[$0] }, in: listed)
        }
        #expect(name(500) == "old-id")
        #expect(asked.isEmpty)
        #expect(name(700) == "other")
        #expect(name(800) == nil)
        #expect(name(900) == nil)
        #expect(name(nil) == nil)
        #expect(asked == [700, 800, 900])
        #expect(WorkdeckTmux.sessionName(runningProcess: 500, parent: { _ in nil }, in: [TmuxSession(name: "x")]) == nil)
    }

    /// A process deeper under the pane (a Codex installed through npm: the native binary under `node` under the pane's
    /// zsh, a shim between) is found up to `ancestorLimit` levels up, asking one parent at a time; a deeper one is not.
    @Test func aSessionIsFoundThroughItsAncestors() {
        #expect(WorkdeckTmux.ancestorLimit == 4)
        let listed = [TmuxSession(name: "codex", panePID: 100)]
        // 900 → 800 → 700 → 100 (the pane): depth 3. 960 → 950 → 940 → 930 → 920 → 100: depth 5, from 950 depth 4.
        let parents: [Int32: Int32] = [900: 800, 800: 700, 700: 100, 100: 1,
                                       960: 950, 950: 940, 940: 930, 930: 920, 920: 100]
        var asked: [Int32] = []
        func name(_ pid: Int32) -> String? {
            WorkdeckTmux.sessionName(runningProcess: pid, parent: { asked.append($0); return parents[$0] }, in: listed)
        }
        #expect(name(900) == "codex")
        #expect(asked == [900, 800, 700])
        asked = []
        #expect(name(950) == "codex")
        #expect(asked == [950, 940, 930, 920])
        asked = []
        #expect(name(960) == nil)
        #expect(asked == [960, 950, 940, 930])
        #expect(WorkdeckTmux.ancestors(of: 900, parent: { parents[$0] }) == [800, 700, 100])
        #expect(WorkdeckTmux.ancestors(of: 960, parent: { parents[$0] }) == [950, 940, 930, 920])
        #expect(WorkdeckTmux.ancestors(of: 1, parent: { parents[$0] }).isEmpty)
    }

    /// A cycle, a missing parent or PID 1 ends the walk; nothing is asked twice, and no list with a pane PID asks none.
    @Test func theAncestorWalkStopsSafely() {
        let listed = [TmuxSession(name: "chat", panePID: 100)]
        var asked: [Int32] = []
        let cycle: [Int32: Int32] = [500: 600, 600: 500]
        #expect(WorkdeckTmux.sessionName(runningProcess: 500, parent: { asked.append($0); return cycle[$0] }, in: listed) == nil)
        #expect(asked == [500, 600])
        asked = []
        #expect(WorkdeckTmux.sessionName(runningProcess: 500, parent: { asked.append($0); return $0 == 500 ? 500 : nil }, in: listed) == nil)
        #expect(asked == [500])
        asked = []
        #expect(WorkdeckTmux.sessionName(runningProcess: 500, parent: { asked.append($0); return $0 == 500 ? 1 : 100 }, in: listed) == nil)
        #expect(asked == [500])
        asked = []
        for sessions in [[], [TmuxSession(name: "x")]] {
            #expect(WorkdeckTmux.sessionName(runningProcess: 500, parent: { asked.append($0); return 100 }, in: sessions) == nil)
        }
        #expect(asked.isEmpty)
        #expect(WorkdeckTmux.ancestors(of: 500, parent: { cycle[$0] }) == [600])
        #expect(WorkdeckTmux.ancestors(of: 500, parent: { _ in nil }).isEmpty)
    }

    /// A chat's pane runs in true color: `COLORTERM=truecolor` through `env`, which replaces itself; the command stays
    /// separate arguments after it. The configuration passes 24-bit color to the terminal.
    @Test func thePaneCommandAnnouncesTrueColor() {
        let command = ["/bin/zsh", "-c", "x; y"]
        #expect(WorkdeckTmux.paneCommand(command) == ["/usr/bin/env", "COLORTERM=truecolor"] + command)
        #expect(WorkdeckTmux.configuration.contains("set -as terminal-features ',*:RGB'\n"))
    }

    /// Every live session with the chat's ID is tried, so a chat open in Terminal and in tmux is found in tmux.
    @Test func aChatIsFoundInTmuxWhateverElseRunsIt() {
        let listed = [TmuxSession(name: "chat", panePID: 500)]
        func live(_ id: String, _ pid: Int32?) -> ClaudeSession {
            var session = ClaudeSession(id: id, status: .idle, since: fixedNow, lastEventAt: fixedNow)
            session.pid = pid
            return session
        }
        let terminal = live("c1", 900), tmux = live("c1", 500), other = live("c2", 500)
        for sessions in [[terminal, tmux], [tmux, terminal]] {
            #expect(WorkdeckTmux.sessionName(runningChat: "c1", live: sessions, parent: { _ in nil }, in: listed) == "chat")
        }
        #expect(WorkdeckTmux.sessionName(runningChat: "c1", live: [terminal, other], parent: { _ in nil }, in: listed) == nil)
        #expect(WorkdeckTmux.sessionName(runningChat: "c1", live: [live("c1", nil)], parent: { _ in nil }, in: listed) == nil)
    }

    /// A session split into several panes is found by any of them, not only its active one; its name counts as taken
    /// once.
    @Test func aSplitSessionIsFoundByEveryPane() {
        let listed = WorkdeckTmux.sessions(fromList: "chat\t500\nchat\t510\nother\t600\n")
        #expect(WorkdeckTmux.sessionName(runningProcess: 510, parent: { _ in nil }, in: listed) == "chat")
        #expect(WorkdeckTmux.sessionName(runningProcess: 511, parent: { $0 == 511 ? 510 : nil }, in: listed) == "chat")
        #expect(WorkdeckTmux.sessionName(runningProcess: 500, parent: { _ in nil }, in: listed) == "chat")
        #expect(WorkdeckTmux.newSessionName(forChat: "chat", taken: Set(listed.map(\.name))) == "chat-2")
    }

    /// A new session takes the chat's ID while it is free, then the first free `<id>-N`; never an unsafe name.
    @Test func newSessionNamesSkipTakenOnes() {
        let id = "4f1e2d3c-1a2b-4c3d-8e9f-0a1b2c3d4e5f"
        #expect(WorkdeckTmux.newSessionName(forChat: id, taken: ["other"]) == id)
        #expect(WorkdeckTmux.newSessionName(forChat: id, taken: [id]) == id + "-2")
        #expect(WorkdeckTmux.newSessionName(forChat: id, taken: [id, id + "-2", id + "-4"]) == id + "-3")
        #expect(WorkdeckTmux.newSessionName(forChat: "a.b", taken: []) == nil)
        #expect(WorkdeckTmux.sessionName(forChat: id + "-2") == id + "-2")
    }
}
