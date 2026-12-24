import Foundation
import Testing
@testable import Workdeck

/// The Macs Add a Mac offers (other Macs spec §5). Nothing here looks at the network or runs `ssh`.
@MainActor
struct MacFinderTests {
    private struct Facts: MacFacts {
        var computerName = "MacBook Pro"
        var userName = "sam"
        var model = "Mac16,7"
        var chip = "M5 Pro"
        var hardwareID = "HARDWARE-ONE"
        var appVersion = "1.5.0"
        var addresses = ["MacBook-Pro.local", "10.0.0.7"]
    }

    private final class Browser: ServiceBrowsing {
        /// One for each start.
        var onChange: [@MainActor ([FoundService], Bool) -> Void] = []
        var isLooking = false

        func start(_ onChange: @escaping @MainActor ([FoundService], _ refused: Bool) -> Void) {
            self.onChange.append(onChange)
            isLooking = true
        }

        func stop() { isLooking = false }
    }

    /// Answers `ssh -G` for the hosts it knows, once it is let.
    private nonisolated final class SSH: SSHRunning, @unchecked Sendable {
        private let lock = NSLock()
        private let answers: [String: String]
        private var stored: [String] = []
        private var held: [CheckedContinuation<Void, Never>]?

        init(_ answers: [String: String], isHeld: Bool = false) {
            self.answers = answers
            held = isHeld ? [] : nil
        }

        var asked: [String] { lock.withLock { stored } }

        /// Lets one go on, or all from now on.
        func release(all: Bool = false) {
            let released = lock.withLock {
                defer { held = all ? nil : held.map { Array($0.dropFirst()) } }
                return all ? held ?? [] : Array(held?.prefix(1) ?? [])
            }
            released.forEach { $0.resume() }
        }

        func start(_ arguments: [String], environment: [String: String]) throws -> any SSHProcess { throw CocoaError(.fileNoSuchFile) }

        func run(_ arguments: [String], limit: Duration) async -> SSHOutcome? {
            #expect(limit == .seconds(2))
            #expect(arguments.count == 5 && arguments[2...3] == ["-G", "--"])
            await withCheckedContinuation { continuation in
                let waits = lock.withLock {
                    stored.append(arguments[4])
                    held?.append(continuation)
                    return held != nil
                }
                if !waits { continuation.resume() }
            }
            return answers[arguments[4]].map { SSHOutcome(status: 0, output: $0, errors: "") }
        }
    }

    private let browser = Browser()

    /// `ssh -G`'s lines for a host.
    private func answer(_ host: String, user: String = "sam", port: Int = 22, _ more: String = "") -> String {
        "host x\nuser \(user)\nhostname \(host)\nport \(port)\n\(more)\n"
    }

    /// One whose configuration has these hosts.
    private func finder(hosts: [String] = [], ssh: SSH = SSH([:])) throws -> MacFinder {
        let home = makeTemporaryDirectory()
        let config = home.appending(path: "config")
        try Data(hosts.map { "Host \($0)\n" }.joined().utf8).write(to: config)
        return MacFinder(browser: browser, resolver: SSHResolver(ssh: ssh, configuration: config), facts: Facts(), home: home)
    }

    private func service(_ name: String, _ host: String, port: UInt16 = 22) throws -> FoundService {
        try #require(FoundService(name: name, host: host, port: port))
    }

    private func mac(_ addresses: [String], user: String = "sam", configHost: String? = nil) -> AddedMac {
        AddedMac(id: MacID("0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50")!, name: "Mac mini", chip: "M5", user: user, version: "1.5.0",
                 addresses: addresses.compactMap { SSHAddress($0) }, configHost: configHost, hostKeys: [])
    }

    private func waitUntil(_ condition: () -> Bool) async {
        var time = OwnTime(.seconds(10))
        while !condition(), time.isLeft() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    @Test func codeHostsAreLeftOut() async throws {
        let ssh = SSH(["github.com": answer("github.com", user: "git"), "studio": answer("10.0.0.2"),
                       "odd": answer("a b"), "mini": answer("fd00::2", port: 2222)])
        let finder = try finder(hosts: ["github.com", "studio", "unknown", "odd", "mini"], ssh: ssh)
        finder.start(leavingOut: [])
        await waitUntil { finder.candidates.count == 2 && ssh.asked.count == 5 }
        #expect(finder.candidates == [
            MacCandidate(id: "config/studio", name: "studio", detail: "10.0.0.2", kind: .config),
            MacCandidate(id: "config/mini", name: "mini", detail: "[fd00::2]:2222", kind: .config),
        ])
        #expect(finder.target("config/studio") == .configHost("studio"))
        #expect(finder.target("config/github.com") == nil)
        #expect(finder.target("studio") == nil)
    }

    @Test func aJumpIsNamed() async throws {
        let ssh = SSH(["office": answer("10.0.0.2", "proxyjump sam@gate.example.com:2222"),
                       "far": answer("10.0.0.3", "proxyjump gate,[10.0.0.9]"),
                       "tunnel": answer("tunnel.example.com", "proxycommand nc %h %p")])
        let finder = try finder(hosts: ["office", "far", "tunnel"], ssh: ssh)
        finder.start(leavingOut: [])
        await waitUntil { finder.candidates.count == 3 }
        #expect(finder.candidates.map(\.detail) == ["through gate.example.com", "through gate, 10.0.0.9", "tunnel.example.com"])
    }

    @Test func aMacWhoseNameDoesNotShowGoesByItsHost() throws {
        let finder = try finder()
        finder.start(leavingOut: [])
        browser.onChange[0]([try service("\u{2800}", "mac-mini.local.")], false)
        #expect(finder.candidates.map(\.name) == ["mac-mini.local"])
    }

    @Test func macsOnTheNetworkAreListed() throws {
        let finder = try finder()
        finder.start(leavingOut: [])
        // On two interfaces it is there twice, and the network gives any order and any name.
        browser.onChange[0]([
            try service("Studio 10", "studio-10.local."), try service("Studio 9", "Studio-9.local.", port: 2222),
            try service("Mac mini", "mac-mini.local."), try service("\u{7}", "nameless.local."), try service("Mac mini", "mac-mini.local."),
            try service("Mac\u{1B}[31m Pro\n\u{202E}", "mac-pro.local."),
        ], false)
        #expect(finder.candidates == [
            MacCandidate(id: "network/nameless.local", name: "nameless.local", detail: "nameless.local", kind: .network),
            MacCandidate(id: "network/mac-mini.local", name: "Mac mini", detail: "mac-mini.local", kind: .network),
            MacCandidate(id: "network/mac-pro.local", name: "Mac[31m Pro", detail: "mac-pro.local", kind: .network),
            MacCandidate(id: "network/Studio-9.local:2222", name: "Studio 9", detail: "Studio-9.local", kind: .network),
            MacCandidate(id: "network/studio-10.local", name: "Studio 10", detail: "studio-10.local", kind: .network),
        ])
        #expect(finder.target("network/Studio-9.local:2222") == .found(name: "Studio 9", address: SSHAddress("Studio-9.local:2222")!))
        for host in ["", ".", "-oProxyCommand=id.local.", "a b.local.", "a\\032b.local.", "$(id).local.", "a\n.local."] {
            #expect(FoundService(name: "Mac mini", host: host, port: 22) == nil, "\(host)")
        }
        #expect(FoundService(name: "Mac mini", host: "mac-mini.local.", port: 0) == nil)
    }

    @Test func thisMacAndAddedOnesAreLeftOut() async throws {
        let ssh = SSH(["me": answer("macbook-pro.local"), "mini": answer("mac-mini.local"), "lee": answer("mac-mini.local", user: "lee"),
                       "far-mini": answer("mac-mini.local", "proxyjump gate"), "studio": answer("10.0.0.2"), "other": answer("10.0.0.3")])
        let finder = try finder(hosts: ["me", "mini", "lee", "far-mini", "studio", "other"], ssh: ssh)
        finder.start(leavingOut: [mac(["10.0.0.3", "Mac-mini.local"]), mac(["10.0.0.2"], configHost: "studio")])
        browser.onChange[0]([try service("MacBook Pro", "macbook-pro.local."), try service("Mac mini", "mac-mini.local."),
                             try service("Studio", "studio.local.")], false)
        await waitUntil { finder.candidates.count == 4 }
        // Another user of an added Mac is another one to add, and an added Mac's IP address may be someone else's here.
        #expect(finder.candidates.map(\.id) == ["network/studio.local", "config/lee", "config/far-mini", "config/other"])

        // One that was added meanwhile goes without looking anew.
        finder.start(leavingOut: [mac(["studio.local"]), mac(["mac-mini.local"], user: "lee", configHost: "other")])
        #expect(finder.candidates.map(\.id) == ["config/mini", "config/far-mini", "config/studio"])
        #expect(browser.onChange.count == 1)
    }

    @Test func aServiceThatWentIsGone() throws {
        let finder = try finder()
        finder.start(leavingOut: [])
        browser.onChange[0]([try service("Mac mini", "mac-mini.local."), try service("Studio", "studio.local.")], false)
        #expect(finder.candidates.map(\.name) == ["Mac mini", "Studio"])
        browser.onChange[0]([try service("Studio", "studio.local.")], false)
        #expect(finder.candidates.map(\.name) == ["Studio"])
        #expect(finder.target("network/mac-mini.local") == nil)
    }

    @Test func aRefusalIsTold() async throws {
        let finder = try finder(hosts: ["studio"], ssh: SSH(["studio": answer("10.0.0.2")]))
        #expect(!finder.isRefused)
        finder.start(leavingOut: [])
        browser.onChange[0]([], true)
        #expect(finder.isRefused)
        // The configuration's hosts need no leave to be listed.
        await waitUntil { finder.candidates.map(\.name) == ["studio"] }
        browser.onChange[0]([], false)
        #expect(!finder.isRefused)
    }

    @Test func fourHostsAreAskedAtATime() async throws {
        let hosts = (1...6).map { "mac\($0)" }
        let ssh = SSH(Dictionary(uniqueKeysWithValues: hosts.map { ($0, answer("\($0).example.com")) }), isHeld: true)
        let finder = try finder(hosts: hosts, ssh: ssh)
        finder.start(leavingOut: [])
        await waitUntil { ssh.asked.count == 4 }
        #expect(finder.candidates.isEmpty)
        ssh.release()
        // Each shows as soon as it is known, and the next is asked.
        await waitUntil { ssh.asked.count == 5 && finder.candidates.count == 1 }
        ssh.release(all: true)
        await waitUntil { finder.candidates.map(\.name) == hosts }
    }

    @Test func nothingIsLookedForAfterStop() async throws {
        let hosts = (1...6).map { "mac\($0)" }
        let ssh = SSH(Dictionary(uniqueKeysWithValues: hosts.map { ($0, answer("\($0).example.com")) }), isHeld: true)
        let finder = try finder(hosts: hosts, ssh: ssh)
        finder.start(leavingOut: [])
        browser.onChange[0]([try service("Mac mini", "mac-mini.local.")], true)
        await waitUntil { ssh.asked.count == 4 }
        finder.stop()
        #expect(!browser.isLooking)
        #expect(finder.candidates.isEmpty)
        #expect(!finder.isRefused)

        // What was on the way comes to nothing, also once it looks again.
        finder.start(leavingOut: [])
        #expect(browser.isLooking)
        browser.onChange[0]([try service("Mac mini", "mac-mini.local.")], true)
        #expect(finder.candidates.isEmpty)
        #expect(!finder.isRefused)
        await waitUntil { ssh.asked.count == 8 }
        ssh.release(all: true)
        await waitUntil { finder.candidates.count == 6 }
        // The first search asked no more than it had, the second all.
        #expect(ssh.asked.count == 10)
        finder.stop()
        #expect(finder.candidates.isEmpty)
    }

    @Test func targetsAreDescribedByTheirCaseOnly() {
        let address = SSHAddress("mac-mini.local")!
        for (target, words) in [(MacTarget.found(name: "Mac mini", address: address), "found"), (.configHost("mini"), "configHost"),
                                (.address(user: "sam", address), "address")] {
            var dumped = ""
            dump(target, to: &dumped)
            #expect("\(target)" == words)
            #expect(String(reflecting: target) == words)
            #expect(!dumped.lowercased().contains("mini") && !dumped.contains("sam"), "\(dumped)")
        }
    }

    /// Without the service in it macOS refuses the search, and it asks the user with the words.
    @Test func theInfoPlistNamesTheService() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String] == ["_ssh._tcp"])
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String
            == "Workdeck looks for your other Macs while you add one, and connects to those you added.")
    }
}
