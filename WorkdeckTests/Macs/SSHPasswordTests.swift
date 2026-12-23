import Foundation
import Testing
@testable import Workdeck

/// The password on its way to `ssh` (other Macs spec §5): the real script under `/bin/sh`, and the pipe it reads.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SSHPasswordTests {
    private let folder = makeTemporaryDirectory()
    private let clock = ContinuousClock()

    /// What the script answers, with the password on its way meanwhile.
    private func answer(_ question: String, user: String = "sam", host: String = "Mac-mini.local") async throws -> String? {
        let pipe = try SSHPassword.makePipe(in: folder)
        let handing = Task { await SSHPassword.handOver("s3cret pass'\\$1", through: pipe, clock: clock) }
        let answer = try await FakeSSH.answer(question, SSHPassword.environment(user: user, host: host, pipe: pipe))
        handing.cancel()
        await handing.value
        // Still there for the one that asks for it.
        #expect(FileManager.default.fileExists(atPath: pipe.path) == (answer == nil))
        unlink(pipe.path)
        return answer
    }

    @Test(arguments: ["sam@mac-mini.local's password: ", "(sam@mac-mini.local) Password:", "(sam@mac-mini.local) Password:  ",
                      "(sam@mac-mini.local) mac-mini's password: "])
    func theMacsPasswordPromptIsAnswered(question: String) async throws {
        #expect(try await answer(question) == "s3cret pass'\\$1")
    }

    @Test(arguments: [
        "Enter passphrase for key '/Users/sam/.ssh/id_ed25519': ", "Enter passphrase for sam@mac-mini.local's password: ",
        "The authenticity of host 'mac-mini.local (10.0.0.2)' can't be established.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? ",
        "(sam@mac-mini.local) Verification code: ", "(sam@mac-mini.local) Password: 2nd factor", "(sam@mac-mini.local) ", "",
        // Another Mac, on the way there or of another user.
        "sam@gate.example.com's password: ", "(sam@gate.example.com) Password:", "root@mac-mini.local's password: ",
        "sam@mac-mini.local.example.com's password: ", "xsam@mac-mini.local's password: ", "Password:",
        "gate says (sam@mac-mini.local) Password:",
    ])
    func onlyTheMacsPasswordPromptIsAnswered(question: String) async throws {
        #expect(try await answer(question) == nil)
    }

    /// A name with what a shell would read as a pattern is that name only.
    @Test func aNameIsNoPattern() async throws {
        #expect(try await answer("(sam@fe80::1%en0) Password:", host: "fe80::1%en0") == "s3cret pass'\\$1")
        #expect(try await answer("sam@gate's password: ", host: "*") == nil)
        #expect(try await answer("sam@a's password: ", host: "[a-z]") == nil)
        let pipe = try SSHPassword.makePipe(in: folder)
        // Without a name nothing is that Mac's.
        #expect(try await FakeSSH.answer("'s password: ", ["SSH_ASKPASS": SSHPassword.script.path, "WORKDECK_PASSWORD_PIPE": pipe.path]) == nil)
    }

    @Test func aSecondQuestionGetsNothing() async throws {
        let pipe = try SSHPassword.makePipe(in: folder)
        let environment = SSHPassword.environment(user: "sam", host: "mac-mini.local", pipe: pipe)
        let handing = Task { await SSHPassword.handOver("s3cret", through: pipe, clock: clock) }
        #expect(try await FakeSSH.answer("(sam@mac-mini.local) Password:", environment) == "s3cret")
        // At once, not after a wait for one that writes no more.
        #expect(try await FakeSSH.answer("sam@mac-mini.local's password: ", environment) == nil)
        await handing.value
    }

    /// `ssh` never asked, or the card was closed.
    @Test func withoutAQuestionTheWaitEnds() async throws {
        let clock = ManualClock()
        let pipe = try SSHPassword.makePipe(in: folder)
        let handing = Task { await SSHPassword.handOver("s3cret", through: pipe, clock: clock) }
        #expect(await clock.holds([SSHPassword.interval]))
        handing.cancel()
        await handing.value
        #expect(await clock.holds([]))
        // The folder went first.
        unlink(pipe.path)
        await SSHPassword.handOver("s3cret", through: pipe, clock: clock)
    }

    @Test func onlyThisUserMayReadThePipe() throws {
        let pipe = try SSHPassword.makePipe(in: folder)
        var info = stat()
        #expect(lstat(pipe.path, &info) == 0)
        #expect(info.st_mode == S_IFIFO | 0o600)
        // One that is there already is somebody else's.
        #expect(throws: (any Error).self) { try SSHPassword.makePipe(in: folder) }
    }

    /// `ssh` starts it as a program.
    @Test func theAppHasTheScriptAndItMayRun() throws {
        #expect(SSHPassword.script.path.hasSuffix("Workdeck.app/Contents/Resources/ssh-askpass.sh"))
        #expect(FileManager.default.isExecutableFile(atPath: SSHPassword.script.path))
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Workdeck/Resources/ssh-askpass.sh")
        #expect(try Data(contentsOf: SSHPassword.script) == Data(contentsOf: source))
    }
}
