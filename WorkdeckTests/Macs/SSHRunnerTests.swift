import Foundation
import Testing
@testable import Workdeck

/// Running `ssh` and reading what it says (other Macs spec §4). System programs stand in for one that connects; `ssh` itself
/// only reads configurations here.
struct SSHRunnerTests {
    @Test func routesComeFromTheUsersConfig() async throws {
        let folder = makeTemporaryDirectory()
        let config = folder.appending(path: "config")
        try Data("Include \(folder.path)/more.conf\nHost *\n  User sam\n".utf8).write(to: config)
        try Data("""
        Host studio
          HostName studio.example.com
          Port 2222
          User lee
          ProxyJump gate,sam@10.0.0.9
        Host mini
          HostName 10.0.0.2
          ProxyCommand sh -c "nc %h %p"
        Host direct
          ProxyJump none
        """.utf8).write(to: folder.appending(path: "more.conf"))
        let resolver = SSHResolver(ssh: SystemSSH(), configuration: config)

        let studio = try #require(await resolver.route("studio"))
        #expect(studio.host == "studio.example.com")
        #expect(studio.port == 2222)
        #expect(studio.user == "lee")
        let id = MacID("0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50")!
        let text = SSHConfiguration.text(studio, id: id, folder: MacsFolder(url: folder))
        #expect(text?.contains("ProxyCommand /usr/bin/ssh -oBatchMode=yes -J gate -l sam -W [%h]:%p 10.0.0.9\n") == true)
        for (host, route) in [("mini", SSHRoute(host: "10.0.0.2", port: 22, user: "sam", way: .command(#"sh -c "nc %h %p""#))),
                              ("direct", SSHRoute(host: "direct", port: 22, user: "sam", way: .direct))] {
            var read = await resolver.route(host)
            read?.keyCheck = nil
            #expect(read == route)
        }

        for host in ["-V", "-oProxyCommand=id", "", "a;b"] {
            #expect(await resolver.route(host) == nil, "\(host)")
        }
        #expect(await SSHResolver(ssh: SystemSSH(), configuration: folder.appending(path: "none")).route("mini") == nil)
    }

    /// `ssh` prints paths without the quotes they need.
    @Test func howAKeyIsCheckedIsReadToo() async throws {
        let config = makeTemporaryDirectory().appending(path: "config")
        try Data("""
        Host strict
          UserKnownHostsFile "/Users/sam/my keys/100%%" /dev/null
          GlobalKnownHostsFile /etc/known "/etc/more keys"
          StrictHostKeyChecking yes
          KnownHostsCommand /usr/bin/printf "a b" %H
        Host none
          UserKnownHostsFile none
          GlobalKnownHostsFile none
          StrictHostKeyChecking no
          KnownHostsCommand none
        """.utf8).write(to: config)
        let resolver = SSHResolver(ssh: SystemSSH(), configuration: config)
        #expect(await resolver.route("strict")?.keyCheck == SSHRoute.KeyCheck(
            files: ["/Users/sam/my keys/100%", "/dev/null"], systemFiles: ["/etc/known", "/etc/more keys"], isStrict: true,
            command: #"/usr/bin/printf "a b" %H"#))
        #expect(await resolver.route("none")?.keyCheck == SSHRoute.KeyCheck(files: [], systemFiles: []))
    }

    /// In the app `ssh` reads the user's own configuration, and a name is never an option.
    @Test func aHostIsAskedOfSSHAsAName() async {
        final class Recorder: SSHRunning, @unchecked Sendable {
            var arguments: [String] = []
            func start(_ arguments: [String], environment: [String: String]) throws -> any SSHProcess { throw CocoaError(.fileNoSuchFile) }
            func run(_ arguments: [String], limit: Duration) async -> SSHOutcome? {
                self.arguments = arguments
                return nil
            }
        }
        let ssh = Recorder()
        #expect(await SSHResolver(ssh: ssh, configuration: nil).route("-V") == nil)
        #expect(ssh.arguments == ["-G", "--", "-V"])
    }

    @Test func failuresAreRead() {
        func read(_ errors: String, status: Int32 = 255) -> SSHFailure {
            SSHFailure.read(SSHOutcome(status: status, output: "", errors: errors))
        }
        for (words, failure) in [
            ("sam@10.0.0.2: Permission denied (publickey).", SSHFailure.refusedKey),
            ("Received disconnect from 10.0.0.2 port 22:2: Too many authentication failures\r\nDisconnected from 10.0.0.2 port 22", .tooManyTries),
            // A jump host's: the way ended before the Mac was reached.
            ("Received disconnect from 10.0.0.9 port 22:2: Too many authentication failures\r\nDisconnected from 10.0.0.9 port 22\r\nConnection closed by UNKNOWN port 65535", .noAnswer),
            // These words are the server's, before it has shown whose it is.
            ("Received disconnect from 10.0.0.2 port 22:2: sam@10.0.0.2: Permission denied (publickey).", .noAnswer),
            ("Received disconnect from 10.0.0.2 port 22:2: Bye\nsam@10.0.0.2: Permission denied (publickey).\r\nDisconnected from 10.0.0.2 port 22", .noAnswer),
            ("Disconnected from 10.0.0.2 port 22\nsam@10.0.0.2: Permission denied (publickey).", .noAnswer),
            ("Unable to negotiate with 10.0.0.2 port 22: no matching host key type found. Their offer: x\nsam@10.0.0.2: Permission denied (publickey).", .other),
            ("Bad packet: sam@10.0.0.2: Permission denied (publickey).", .other),
            ("sam@10.0.0.2: Permission denied (publickey). Bye", .other),
            ("sam@10.0.0.2: Permission denied (publickey,password,keyboard-interactive).", .refusedKey),
            // A Mac whose disk is still locked (`man apple_ssh_and_filevault`).
            ("sam@10.0.0.2: Permission denied (password,keyboard-interactive).", .refusedWithoutKeys),
            ("Host key verification failed.", .otherKey),
            ("No ED25519 host key is known for mac and you have requested strict checking.\r\nHost key verification failed.", .unknownKey),
            ("ssh: connect to host 10.0.0.2 port 22: Connection refused", .noAnswer),
            ("ssh: connect to host 10.0.0.2 port 22: Operation timed out", .noAnswer),
            ("Connection timed out during banner exchange", .noAnswer),
            ("ssh: connect to host 10.0.0.2 port 22: No route to host", .noAnswer),
            ("ssh: connect to host 10.0.0.2 port 22: Host is down", .noAnswer),
            ("ssh: Could not resolve hostname mac-mini.local: nodename nor servname provided, or not known", .noAnswer),
            ("Connection closed by 10.0.0.2 port 22", .noAnswer),
            ("Connection reset by 10.0.0.2 port 22", .noAnswer),
            ("banner exchange: Connection to UNKNOWN port 65535: Broken pipe", .noAnswer),
            ("mac.conf: line 3: Bad configuration option: x", .other),
            ("", .other),
        ] {
            #expect(read(words + "\r\n") == failure, "\(words)")
        }
        #expect(read("zsh:1: permission denied: /Applications/Workdeck.app", status: 126) == .noCommand)
        #expect(read("zsh:1: command not found: workdeck", status: 127) == .noCommand)
        // The command's own words are not `ssh`'s.
        #expect(read("Host key verification failed.", status: 1) == .other)
        // Nor are a jump's, which come first, nor what the shell there printed before the network went.
        #expect(read("sam@gate: Permission denied (publickey).\r\nConnection closed by UNKNOWN port 65535\r\n") == .noAnswer)
        #expect(read("Connection closed by 10.0.0.9 port 22\r\nHost key verification failed.\r\n") == .otherKey)
        #expect(read("touch: /etc/x: Permission denied\n") == .other)
    }

    /// The real `ssh`, whose way to the Mac ends before it has connected to anything.
    @Test func aJumpThatRefusesIsNotTheMacRefusing() async throws {
        let folder = MacsFolder(url: makeTemporaryDirectory())
        let id = MacID("0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50")!
        let jump = "/bin/sh -c 'echo \"sam@gate: Permission denied (publickey).\" >&2; exit 255'"
        let route = SSHRoute(host: "10.0.0.2", port: 22, user: "sam", way: .command(jump))
        try Data(#require(SSHConfiguration.text(route, id: id, folder: folder)).utf8).write(to: folder.configURL(id))
        let outcome = try #require(await SystemSSH().run(["-F", folder.configURL(id).path, "-T", id.text, "link"], limit: .seconds(50)))
        #expect(outcome.errors.contains("sam@gate: Permission denied (publickey)."))
        #expect(SSHFailure.read(outcome) == .noAnswer, "\(outcome.errors)")
    }

    /// As many bytes of a pipe, fewer only at its end.
    private func read(_ descriptor: Int32, _ count: Int) -> String {
        var (text, buffer) = (Data(), [UInt8](repeating: 0, count: count))
        while text.count < count {
            let got = Darwin.read(descriptor, &buffer, count - text.count)
            guard got > 0 else { break }
            text += buffer[..<got]
        }
        return String(decoding: text, as: UTF8.self)
    }

    @Test(.timeLimit(.minutes(1))) func aProcessGivesItsLinesAndItsEnd() async throws {
        let ssh = SystemSSH(program: URL(filePath: "/bin/cat"))
        let process = try ssh.start([], environment: [:])
        // One that started later holds none of its pipes.
        let later = try ssh.start([], environment: [:])
        #expect(write(process.write, "hello\nyou\n", 10) == 10)
        #expect(read(process.read, 10) == "hello\nyou\n")
        close(process.write)
        #expect(read(process.read, 1) == "")
        close(process.read)
        #expect(await process.ended().status == 0)
        // Asked again, it says the same.
        #expect(await process.ended().status == 0)

        // As when `ssh` itself cannot go on, and never a status of the command there.
        later.terminate()
        #expect(await later.ended().status == 255)
        // Writing to one that is gone fails, and does not end the app.
        #expect(write(later.write, "x", 1) == -1)
        close(later.write)
        close(later.read)
        #expect(throws: (any Error).self) { try SystemSSH(program: URL(filePath: "/usr/bin/none")).start([], environment: [:]) }
    }

    @Test func itsErrorsAreHeldToATail() async throws {
        let ssh = SystemSSH(program: URL(filePath: "/bin/sh"))
        let process = try ssh.start(["-c", "/usr/bin/head -c 200000 /dev/zero | /usr/bin/tr '\\0' x >&2; echo last >&2; exit 3"], environment: [:])
        let outcome = await process.ended()
        close(process.write)
        close(process.read)
        #expect(outcome.status == 3)
        #expect(outcome.errors.utf8.count == 65_536)
        #expect(outcome.errors.hasSuffix("xxlast\n"))
    }

    @Test(.timeLimit(.minutes(1))) func aRunEndsInTime() async {
        let ssh = SystemSSH(program: URL(filePath: "/bin/sh"))
        let outcome = await ssh.run(["-c", "/bin/cat; echo out; echo err >&2; exit 4"], limit: .seconds(50))
        #expect(outcome?.status == 4)
        #expect(outcome?.output == "out\n")
        #expect(outcome?.errors == "err\n")
        // Also one that would not go when asked.
        #expect(await ssh.run(["-c", "trap '' TERM; /bin/sleep 60"], limit: .milliseconds(100)) == nil)
    }

    /// As the `ssh` to a jump, which has the connection there.
    @Test(.timeLimit(.minutes(1))) func whatItStartedEndsWithIt() async throws {
        let ssh = SystemSSH(program: URL(filePath: "/bin/sh"))
        let process = try ssh.start(["-c", "/bin/sleep 60 & echo on; wait"], environment: [:])
        #expect(read(process.read, 3) == "on\n")
        process.terminate()
        // Its end comes only once all that could write are gone.
        #expect(read(process.read, 1) == "")
        #expect(await process.ended().status == 255)
        close(process.write)
        close(process.read)
    }

    @Test func sshGetsFewOfTheAppsVariables() async throws {
        let own = ["HOME": "/Users/sam", "USER": "sam", "LOGNAME": "sam"]
        let app = own.merging(["PATH": "/opt/x", "SSH_AUTH_SOCK": "/tmp/agent", "SSH_ASKPASS": "/opt/x/ask", "GIT_DIR": "/y"]) { $1 }
        let system = own.merging(["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]) { $1 }
        #expect(SSHEnvironment.variables(usersConfiguration: false, from: app) == system)
        // The user's `ProxyCommand` may name a program from Homebrew.
        #expect(SSHEnvironment.variables(usersConfiguration: true, from: app) == own.merging([
            "SSH_AUTH_SOCK": "/tmp/agent", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
        ]) { $1 })

        let env = SystemSSH(program: URL(filePath: "/usr/bin/env"))
        let ran = try #require(await env.run([], limit: .seconds(50)))
        let names = Set(ran.output.split(separator: "\n").map { String($0.prefix { $0 != "=" }) })
        #expect(names.isSubset(of: ["HOME", "USER", "LOGNAME", "PATH", "SSH_AUTH_SOCK"]), "\(names)")
        #expect(names.contains("PATH"))
    }
}
