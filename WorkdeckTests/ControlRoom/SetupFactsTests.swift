import Foundation
import Synchronization
import Testing
@testable import Workdeck

/// What the setup check reads of this Mac (other Macs clarity spec §6), with `dseditgroup` answering as a test says.
struct SetupFactsTests {
    /// `dseditgroup` without one.
    private final class Directory: SSHRunning {
        private struct Unused: Error {}
        /// `nil`: it was not done within its limit.
        let answer: SSHOutcome?
        private let state = Mutex<[(arguments: [String], limit: Duration)]>([])

        init(_ answer: SSHOutcome?) { self.answer = answer }

        var runs: [(arguments: [String], limit: Duration)] { state.withLock { $0 } }

        func start(_ arguments: [String], environment: [String: String]) throws -> any SSHProcess { throw Unused() }

        func run(_ arguments: [String], limit: Duration) async -> SSHOutcome? {
            state.withLock { $0.append((arguments, limit)) }
            return answer
        }
    }

    private static func outcome(_ status: Int32, _ output: String = "", errors: String = "") -> SSHOutcome {
        SSHOutcome(status: status, output: output, errors: errors)
    }

    /// The answers as macOS 27 gives them.
    @Test func theGroupSaysWhoMaySignIn() async throws {
        let answers: [(SSHOutcome?, RemoteLoginAccess)] = [
            (Self.outcome(0, "yes sam.rivers is a member of com.apple.access_ssh\n"), .allowed),
            (Self.outcome(67, "no sam.rivers is NOT a member of com.apple.access_ssh\n"), .notAllowed),
            // Every user is let in.
            (Self.outcome(64, errors: "Group not found.\n"), .allowed),
            (Self.outcome(64, errors: "Unable to find the user record\n"), .unknown),
            (Self.outcome(1, errors: "Something else\n"), .unknown), (Self.outcome(255), .unknown), (nil, .unknown),
        ]
        for (answer, access) in answers {
            let directory = Directory(answer)
            let facts = SystemSetupFacts(userName: "sam.rivers; ls", directory: directory)
            #expect(await facts.remoteLogin(isOn: true) == access, "\(String(describing: answer))")
            let run = try #require(directory.runs.first)
            #expect(run.arguments == ["-o", "checkmember", "-m", "sam.rivers; ls", "com.apple.access_ssh"])
            #expect(run.limit == .seconds(5) && directory.runs.count == 1)
        }
    }

    @Test func nothingRunsUnlessRemoteLoginIsOn() async {
        let directory = Directory(Self.outcome(0))
        let facts = SystemSetupFacts(userName: "sam.rivers", directory: directory)
        #expect(await facts.remoteLogin(isOn: false) == .off)
        #expect(await facts.remoteLogin(isOn: nil) == .unknown)
        #expect(directory.runs.isEmpty)
    }

    @Test func brewIsLookedForInItsTwoPlacesOnly() {
        let looked = Mutex<[String]>([])
        func brew(_ installed: Set<String>) -> String? {
            looked.withLock { $0 = [] }
            return SystemSetupFacts(userName: "sam.rivers", isExecutable: { path in
                looked.withLock { $0.append(path) }
                return installed.contains(path)
            }, directory: Directory(nil)).brew()
        }
        #expect(brew(["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]) == "/opt/homebrew/bin/brew")
        #expect(brew(["/usr/local/bin/brew"]) == "/usr/local/bin/brew")
        #expect(brew(["/opt/local/bin/brew"]) == nil)
        #expect(looked.withLock { $0 } == ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"])
    }

    @Test func codexIsThereWithItsFolder() throws {
        let home = makeTemporaryDirectory()
        let facts = SystemSetupFacts(userName: "sam.rivers", home: home, directory: Directory(nil))
        #expect(!facts.hasCodex())
        try FileManager.default.createDirectory(at: home.appending(path: ".codex"), withIntermediateDirectories: true)
        #expect(facts.hasCodex())
    }
}
