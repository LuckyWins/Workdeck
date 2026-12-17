import Darwin
import Foundation
import Testing
@testable import Workdeck

/// The starter against the real launchd and tmux, on a socket and a label of the test's own (`workdeck-test-…`,
/// `com.appcreators.workdeck.tmux-test-…`, the job file in a temporary folder): never Workdeck's `workdeck` server or
/// its job. Its server must be a launchd job of its own, not the test host's: when an app quits or crashes while it
/// is in front, loginwindow ends the processes of the app's coalition, and a server started as its child is one.
@Suite(.enabled(if: WorkdeckTmuxController.installedTmux() != nil, "needs tmux"))
struct TmuxServerJobTests {
    @Test func theServerRunsAsALaunchdJobOfItsOwn() throws {
        let tmux = try #require(WorkdeckTmuxController.installedTmux())
        let suffix = UUID().uuidString.prefix(8).lowercased()
        let socketName = "workdeck-test-\(suffix)"
        let label = "com.appcreators.workdeck.tmux-test-\(suffix)"
        let service = "gui/\(getuid())/\(label)"
        let folder = makeTemporaryDirectory()
        defer {
            // Only what this test started: its own job, which ends its server, and its own server after a fallback.
            _ = TmuxSessions.runProcess(["/bin/launchctl", "bootout", service])
            _ = TmuxSessions.runProcess(WorkdeckTmux.clientArguments(tmux, ["kill-server"], socketName: socketName))
            // tmux leaves its socket file when it ends.
            unlink("/tmp/tmux-\(getuid())/\(socketName)")
            try? FileManager.default.removeItem(at: folder)
        }
        // With what an agent's shell would hand the app: none of it reaches the server.
        let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin:" + tmux.deletingLastPathComponent().path,
                           "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8", "GIT_EDITOR": "true", "CLAUDECODE": "1",
                           "MAKEFLAGS": "-j", "TERM_PROGRAM": "Apple_Terminal"]
        let starter = TmuxServerStarter(supportDirectory: folder.appending(path: "Support"), environment: environment,
                                        socketName: socketName, label: label)
        #expect(starter.start() == nil)

        let serverPID = try #require(Self.serverPID(tmux, socketName))
        let printed = try #require(TmuxSessions.runProcess(["/bin/launchctl", "print", service]))
        #expect(printed.status == 0)
        #expect(Self.jobPID(in: printed.output) == serverPID)
        #expect(CodexProcess.parentPID(serverPID) == 1)
        // A coalition of its own, not the test host's (the app's, in use).
        if let server = Self.coalition(of: serverPID), let host = Self.coalition(of: getpid()) {
            #expect(server != host)
        }
        print("TmuxServerJob: server pid \(serverPID), launchd job pid \(Self.jobPID(in: printed.output) ?? -1), "
              + "parent \(CodexProcess.parentPID(serverPID) ?? -1), coalition \(Self.coalition(of: serverPID) ?? 0), "
              + "test host's \(Self.coalition(of: getpid()) ?? 0)")

        // launchd sets the job's `XPC_SERVICE_NAME`; the configuration keeps it from the chats.
        let shown = TmuxSessions.runProcess(WorkdeckTmux.clientArguments(
            tmux, ["show-environment", "-g", "XPC_SERVICE_NAME"], socketName: socketName))
        #expect(shown?.status == 1)
        let global = try #require(TmuxSessions.runProcess(WorkdeckTmux.clientArguments(
            tmux, ["show-environment", "-g"], socketName: socketName)))
        let names = Set(global.output.split(whereSeparator: \.isNewline).map { $0.split(separator: "=").first.map(String.init) ?? "" })
        #expect(names.isDisjoint(with: ["GIT_EDITOR", "CLAUDECODE", "MAKEFLAGS", "TERM_PROGRAM"]))
        #expect(names.isSuperset(of: ["PATH", "HOME", "LANG"]))
        print("TmuxServerJob: the server's global environment has \(names.sorted().joined(separator: " "))")

        // A server that answers is left alone.
        #expect(starter.start() == nil)
        #expect(Self.serverPID(tmux, socketName) == serverPID)
    }

    private static func serverPID(_ tmux: URL, _ socketName: String) -> Int32? {
        guard let result = TmuxSessions.runProcess(WorkdeckTmux.clientArguments(
            tmux, ["display-message", "-p", "#{pid}"], socketName: socketName)), result.status == 0 else { return nil }
        return Int32(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The job's `pid = N` line in `launchctl print`.
    private static func jobPID(in output: String) -> Int32? {
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("pid = ") { return Int32(trimmed.dropFirst("pid = ".count)) }
        }
        return nil
    }

    /// The process's resource coalition: `proc_pidinfo`'s `PROC_PIDCOALITIONINFO` (20, a flavor without a public
    /// header), whose first field is it. `nil` when it cannot be read.
    private static func coalition(of pid: pid_t) -> UInt64? {
        var info = [UInt64](repeating: 0, count: 5)
        let size = Int32(info.count * MemoryLayout<UInt64>.size)
        guard proc_pidinfo(pid, 20, 0, &info, size) == size else { return nil }
        return info[0]
    }
}
