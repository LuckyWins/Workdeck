import Foundation
import Testing
@testable import Workdeck

/// The configuration `ssh` gets for another Mac (other Macs spec §4), read back by `ssh` itself where it can be: `ssh -G`
/// connects nowhere.
struct SSHConfigurationTests {
    private let id = MacID("0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50")!
    private let folder = MacsFolder(url: URL(filePath: "/Users/sam/Library/Application Support/Workdeck/Macs"))

    private func route(_ host: String = "mac-mini.local", port: Int = 22, user: String = "sam", way: SSHRoute.Way = .direct) -> SSHRoute {
        SSHRoute(host: host, port: port, user: user, way: way)
    }

    private func text(_ route: SSHRoute) -> String? { SSHConfiguration.text(route, id: id, folder: folder) }

    /// What `ssh` makes of the file, by its lowercase keys.
    private func values(_ route: SSHRoute, folder: MacsFolder? = nil) async throws -> [String: String] {
        let file = makeTemporaryDirectory().appending(path: "mac.conf")
        try Data(#require(SSHConfiguration.text(route, id: id, folder: folder ?? self.folder)).utf8).write(to: file)
        let outcome = try #require(await SystemSSH().run(["-F", file.path, "-G", id.text], limit: .seconds(60)))
        #expect(outcome.status == 0, "\(outcome.errors)")
        return Dictionary(outcome.output.split(separator: "\n").map { line in
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            return (parts[0], parts.count > 1 ? parts[1] : "")
        }, uniquingKeysWith: { "\($0)\n\($1)" })
    }

    @Test func sshReadsTheFileAsMeant() async throws {
        let read = try await values(route("10.0.0.2", port: 2222))
        let macs = "/Users/sam/Library/Application Support/Workdeck/Macs"
        for (key, value) in [
            "hostname": "10.0.0.2", "port": "2222", "user": "sam",
            "identityfile": "\(macs)/id_ed25519", "identitiesonly": "yes", "identityagent": "none", "preferredauthentications": "publickey",
            "hostkeyalias": id.text, "userknownhostsfile": "\(macs)/known_hosts", "globalknownhostsfile": "/dev/null",
            "stricthostkeychecking": "true", "updatehostkeys": "false", "batchmode": "yes", "connecttimeout": "5",
            "controlpath": "\(macs)/0b7c3f1e", "controlpersist": "no", "forwardagent": "no", "forwardx11": "no",
            "clearallforwardings": "yes", "permitlocalcommand": "no", "escapechar": "none", "compression": "yes", "loglevel": "ERROR",
        ] {
            #expect(read[key] == value, "\(key)")
        }
        #expect(read["proxycommand"] == nil)
        #expect(read["proxyjump"] == nil)
        // What `ssh` would take for a part of the text or a variable of its own.
        #expect(try await values(route("fe80::1%en0"))["hostname"] == "fe80::1%en0")
        let odd = try await values(route(), folder: MacsFolder(url: URL(filePath: "/Volumes/sam's 100%h \\ disk")))
        #expect(odd["userknownhostsfile"] == "/Volumes/sam's 100%h \\ disk/known_hosts")
        #expect(odd["controlpath"] == "/Volumes/sam's 100%h \\ disk/0b7c3f1e")
    }

    @Test func aStrangeValueMakesNoFile() {
        #expect(text(route()) != nil)
        for host in ["", "mac\"", "mac mini", "mac\n  User root", "-oProxyCommand=id", "$(id)", "mac;id", "a]:22"] {
            #expect(text(route(host)) == nil, "\(host)")
        }
        for user in ["", "sam\"", "sam b", "sam\nPort 1", "-lroot", "$(id)"] {
            #expect(text(route(user: user)) == nil, "\(user)")
        }
        #expect(text(route(port: 0)) == nil)
        #expect(text(route(port: 65_536)) == nil)
        for jumps in [[], [""], ["gate;id"], ["$(id)", "gate"], ["gate", "-oProxyCommand=id"], ["sam@gate\nid"], ["sam b@gate"], ["gate:0"],
                      ["`id`@gate"], ["gate", "gate]"], ["ssh://gate"]] {
            #expect(text(route(way: .jumps(jumps))) == nil, "\(jumps)")
        }
        for command in ["", "nc %h %p\n  User root", "nc %h %p\r", "nc\u{1B} %h"] {
            #expect(text(route(way: .command(command))) == nil, "\(command)")
        }
        for path in ["/Users/sam\"/Macs", "/Users/sam\n/Macs", "/Users/${HOME}/Macs"] {
            #expect(SSHConfiguration.text(route(), id: id, folder: MacsFolder(url: URL(filePath: path))) == nil, "\(path)")
        }
    }

    /// The last one is where that `ssh` goes. What a jump leaves out is the user's configuration's to say.
    @Test func jumpsGoThroughAnSSHOfTheirOwn() async throws {
        for (jumps, command) in [
            (["gate"], "-W [%h]:%p gate"),
            (["sam@gate.example.com:2222"], "-l sam -p 2222 -W [%h]:%p gate.example.com"),
            (["gate:22"], "-p 22 -W [%h]:%p gate"),
            (["gate", "sam@gate2.example.com:2222"], "-J gate -l sam -p 2222 -W [%h]:%p gate2.example.com"),
            (["sam@10.0.0.9:2200", "[fd00::2]:22", "gate"], "-J sam@10.0.0.9:2200,[fd00::2]:22 -W [%h]:%p gate"),
            // As `ssh -G` gives an address without a port.
            (["sam@[10.0.0.9]"], "-l sam -W [%h]:%p 10.0.0.9"),
            (["[fe80::1%en0]:2222"], "-p 2222 -W [%h]:%p fe80::1%%en0"),
        ] {
            let read = try await values(route("10.0.0.2", way: .jumps(jumps)))
            #expect(read["proxycommand"] == "/usr/bin/ssh -oBatchMode=yes \(command)")
            #expect(read["proxyjump"] == nil)
        }
    }

    @Test func theUsersOwnProxyCommandStays() async throws {
        for command in ["nc %h %p", #"sh -c "nc -X 5 '%h' %p" # mini"#, "/opt/tools/way --to=%h:%p --as %r 100%%"] {
            #expect(try await values(route(way: .command(command)))["proxycommand"] == command)
        }
    }

    @Test func aLongFolderMovesTheControlPath() async throws {
        let long = MacsFolder(url: URL(filePath: "/Users/\(String(repeating: "s", count: 40))/Library/Application Support/Workdeck/Macs"))
        let read = try await values(route(), folder: long)
        #expect(read["controlpath"] == FileManager.default.temporaryDirectory.appending(path: "workdeck-0b7c3f1e").path)
        #expect(read["identityfile"] == long.keyURL.path)
    }

    /// Whatever address it answers at, a Mac's keys are known by its ID.
    @Test func aMacsKeysAreKnownByItsID() throws {
        let other = MacID("3d2c1b0a-52d4-4c1a-9f6e-2a8d7b1c4e50")!
        let keys = (0..<3).map { _ in SSHKeyPair().publicKey }
        func mac(_ id: MacID, _ keys: [SSHPublicKey]) -> AddedMac {
            AddedMac(id: id, name: "Mac mini", chip: "M5 Pro", user: "sam", version: "1.8", addresses: [], hostKeys: keys)
        }
        let file = makeTemporaryDirectory().appending(path: "known_hosts")
        try Data(SSHConfiguration.knownHosts([mac(id, Array(keys[..<2])), mac(other, [keys[2]])]).utf8).write(to: file)
        for (id, keys) in [(id, keys[..<2]), (other, keys[2...])] {
            let found = try #require(TmuxSessions.runProcess(["/usr/bin/ssh-keygen", "-F", id.text, "-f", file.path]))
            #expect(found.output.split(separator: "\n").filter { !$0.hasPrefix("#") } == keys.map { "\(id.text) \($0.line)"[...] })
        }
        #expect(SSHConfiguration.knownHosts([]).isEmpty)
    }
}
