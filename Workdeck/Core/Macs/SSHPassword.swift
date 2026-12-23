import Foundation

/// How the password of another Mac gets to `ssh` (other Macs spec §5): through a named pipe, so it is in no argument, variable
/// or file. `ssh` starts `ssh-askpass.sh` with each of its questions, and only that Mac's own has the script read the pipe.
enum SSHPassword {
    /// In the app's bundle.
    static let script = Bundle.main.bundleURL.appending(path: "Contents/Resources/ssh-askpass.sh")
    /// Before every way there: what `ssh` starts for one has its variables, and must not ask with them.
    static let withoutAsking = "/usr/bin/env -u SSH_ASKPASS -u SSH_ASKPASS_REQUIRE "
    /// How often it is looked whether the script reads.
    static let interval: Duration = .milliseconds(50)

    /// For this user's eyes only, in a folder that is too.
    static func makePipe(in folder: URL) throws -> URL {
        let pipe = folder.appending(path: "password")
        guard mkfifo(pipe.path, 0o600) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return pipe
    }

    /// `host` as `ssh` was given it: its questions name the user and, in lowercase, the host.
    static func environment(user: String, host: String, pipe: URL) -> [String: String] {
        ["SSH_ASKPASS": script.path, "SSH_ASKPASS_REQUIRE": "force",
         "WORKDECK_LOGIN": "\(user)@\(host.lowercased())", "WORKDECK_PASSWORD_PIPE": pipe.path]
    }

    /// Writes it once, for the first that reads the pipe. Until then nothing waits inside a call: opening a pipe that nobody
    /// reads fails at once, so a cancelled task ends here even if the script never comes.
    static func handOver(_ password: String, through pipe: URL, clock: any Clock<Duration>) async {
        while !Task.isCancelled {
            let end = open(pipe.path, O_WRONLY | O_NONBLOCK | O_CLOEXEC)
            if end >= 0 {
                // First, so that a second question finds no pipe instead of one that nobody writes to any more.
                unlink(pipe.path)
                _ = fcntl(end, F_SETNOSIGPIPE, 1)
                let line = Data((password + "\n").utf8)
                _ = line.withUnsafeBytes { write(end, $0.baseAddress, $0.count) }
                close(end)
                return
            }
            guard errno == ENXIO || errno == EINTR else { return }
            try? await clock.sleep(for: interval)
        }
    }
}
