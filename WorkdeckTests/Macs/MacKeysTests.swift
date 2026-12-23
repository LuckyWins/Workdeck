import Foundation
import Testing
@testable import Workdeck

/// Who a Mac is and how it is reached: IDs, keys, addresses and hellos (other Macs spec §4). What another Mac says is a
/// stranger's text, and some of it ends up in files `ssh` and `sshd` read.
struct MacKeysTests {
    private let id = MacID("0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50")!

    @Test func anIDIsALowercaseUUIDOnly() throws {
        #expect(id.text == "0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50")
        for text in ["", "0B7C3F1E-52D4-4C1A-9F6E-2A8D7B1C4E50", "0b7c3f1e52d44c1a9f6e2a8d7b1c4e50",
                     "0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50 ", "0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50\n", "../../etc"] {
            #expect(MacID(text) == nil, "\(text)")
        }
        #expect(try JSONDecoder().decode([MacID].self, from: Data(#"["\#(id.text)"]"#.utf8)) == [id])
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([MacID].self, from: Data(#"["x; id"]"#.utf8)) }
    }

    @Test func sshKeygenReadsOurPrivateKey() throws {
        let file = makeTemporaryDirectory().appending(path: "id_ed25519")
        for pair in [SSHKeyPair(), try #require(SSHKeyPair(seed: Data(0..<32)))] {
            try PrivateFile.write(Data(pair.privateFile().utf8), to: file)
            let read = try #require(TmuxSessions.runProcess(["/usr/bin/ssh-keygen", "-y", "-f", file.path]))
            #expect(read.status == 0)
            #expect(read.output == pair.publicKey.line + "\n")
        }
    }

    @Test func aPairComesBackFromItsFileOnly() throws {
        let pair = SSHKeyPair()
        #expect(SSHKeyPair(privateFile: pair.privateFile()) == pair)
        #expect(SSHKeyPair(privateFile: "") == nil)
        #expect(SSHKeyPair(privateFile: String(pair.privateFile().dropLast(60))) == nil)
        #expect(SSHKeyPair(seed: Data(1...31)) == nil)
    }

    @Test func aPublicKeysLineIsTakenApart() throws {
        let key = SSHKeyPair().publicKey
        #expect(key.type == "ssh-ed25519")
        #expect(SSHPublicKey(line: key.line) == key)
        // A comment is left out, whatever it holds.
        #expect(SSHPublicKey(line: key.line + " sam@mac\nssh-rsa AAAA")?.line == key.line)
        let ecdsa = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAAAEBAECAw=="
        #expect(SSHPublicKey(line: ecdsa)?.line == ecdsa)

        let base64 = key.blob.base64EncodedString()
        for line in ["", "ssh-ed25519", base64, "ssh-rsa \(base64)", "command=\"id\" \(key.line)", "ssh-ed25519 \(base64.dropLast(4))",
                     "ssh-ed25519\n\(base64)", "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAAgEC"] {
            #expect(SSHPublicKey(line: line) == nil, "\(line)")
        }
        // Its bytes agree with it, but the type is two lines.
        let split = Data([0, 0, 0, 7]) + Data("ssh\nrsa".utf8) + Data([0, 0, 0, 1, 1])
        #expect(SSHPublicKey(line: "ssh\nrsa \(split.base64EncodedString())") == nil)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([SSHPublicKey].self, from: Data(#"["ssh-rsa x"]"#.utf8)) }
    }

    @Test func addressesParse() throws {
        func parts(_ text: String) -> [String]? { SSHAddress(text).map { [$0.host, "\($0.port)", $0.text] } }
        #expect(parts("mac.local") == ["mac.local", "22", "mac.local"])
        #expect(parts("10.0.0.2:2222") == ["10.0.0.2", "2222", "10.0.0.2:2222"])
        #expect(parts("[fe80::1%en0]:22") == ["fe80::1%en0", "22", "fe80::1%en0"])
        #expect(parts("[fd00::2]:2222") == ["fd00::2", "2222", "[fd00::2]:2222"])
        // As a Mac names its own in a hello.
        #expect(parts("fd00::2") == ["fd00::2", "22", "fd00::2"])
        for text in ["", ":22", "mac.local:", "mac.local:0", "mac.local:65536", "mac.local:+22", "mac.local:22x", "-oProxyCommand=x", "-mac",
                     "mac local", "mac.local\n", "mac\"", "mac;id", "$(id)", "[fd00::2", "[]:22", "[fd00::2]22", "m\u{E4}c.local",
                     String(repeating: "a", count: 256)] {
            #expect(SSHAddress(text) == nil, "\(text)")
        }

        // A name is the same in capitals, but `ssh` finds a host of the user's configuration only as it was typed.
        #expect(SSHAddress("Mac.local") == SSHAddress("mac.local") && SSHAddress("Mac.local:23") != SSHAddress("mac.local"))
        #expect(Set(["Mac.local", "mac.local"].map { SSHAddress($0) }).count == 1)
        #expect(parts("Mac.local:23") == ["Mac.local", "23", "Mac.local:23"])

        let login = try #require(SSHAddress.login("sam@mac.local"))
        #expect(login.user == "sam")
        #expect(login.address == SSHAddress("mac.local"))
        let port = try #require(SSHAddress.login("sam.b-1_x@[fd00::2]:2222"))
        #expect(port.user == "sam.b-1_x")
        #expect(port.address.port == 2222)
        let bare = try #require(SSHAddress.login("mac.local"))
        #expect(bare.user == nil)
        for text in ["@mac.local", "sam@", "-lroot@mac.local", "sam b@mac.local", "sam@x@mac.local", "sam\n@mac.local"] {
            #expect(SSHAddress.login(text) == nil, "\(text)")
        }

        let added = ["mac.local", "[fd00::2]:2222"].compactMap { SSHAddress($0) }
        #expect(try JSONDecoder().decode([SSHAddress].self, from: JSONEncoder().encode(added)) == added)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([SSHAddress].self, from: Data(#"["-oX"]"#.utf8)) }
    }

    private func hello(name: String = "Mac mini", user: String = "sam", oldest: Int = 1, newest: Int = 1,
                       addresses: [String] = ["mac-mini.local"]) -> MacHello {
        MacHello(id: id, name: name, user: user, model: "Mac16,10", chip: "M5 Pro", version: "1.5.0", oldest: oldest, newest: newest,
                 addresses: addresses, hostKeys: [SSHKeyPair(seed: Data(0..<32))!.publicKey])
    }

    private func read(_ hello: MacHello) throws -> MacHello {
        try JSONDecoder().decode(MacHello.self, from: JSONEncoder().encode(hello))
    }

    @Test func theHighestVersionBothSpeakIsUsed() {
        #expect(MacHello.common(hello(oldest: 1, newest: 3), hello(oldest: 2, newest: 5)) == 3)
        #expect(MacHello.common(hello(oldest: 2, newest: 5), hello(oldest: 1, newest: 3)) == 3)
        #expect(MacHello.common(hello(oldest: 1, newest: 1), hello(oldest: 2, newest: 3)) == nil)
        #expect(MacHello.common(hello(oldest: 4, newest: 1), hello(oldest: 1, newest: 2)) == nil)
    }

    @Test func aStrangersHelloIsChecked() throws {
        #expect(try read(hello()) == hello())
        #expect(try read(hello(name: "Mac\u{1B}[31m\r\nmini\u{202E}")).name == "Mac[31mmini")
        #expect(try read(hello(name: String(repeating: "x", count: 80))).name.count == 63)
        #expect(try read(hello(addresses: ["-oX", "mac-mini.local", "a b"] + (1...9).map { "10.0.0.\($0)" })).addresses
            == ["mac-mini.local"] + (1...7).map { "10.0.0.\($0)" })
        #expect(throws: DecodingError.self) { try read(hello(user: "-oProxyCommand=x")) }
    }

    /// They are kept, and written for `ssh`.
    @Test func aStrangersHostKeysHaveALimit() throws {
        func rsa(bytes: Int) throws -> SSHPublicKey {
            let blob = Data([0, 0, 0, 7]) + Data("ssh-rsa".utf8) + withUnsafeBytes(of: UInt32(bytes - 15).bigEndian) { Data($0) }
                + Data(repeating: 1, count: bytes - 15)
            return try #require(SSHPublicKey(line: "ssh-rsa \(blob.base64EncodedString())"))
        }
        let keys = (0..<9).map { SSHKeyPair(seed: Data(repeating: $0, count: 32))!.publicKey }
        var given = hello()
        given.hostKeys = [try rsa(bytes: 4097), try rsa(bytes: 4096)] + keys
        #expect(try read(given).hostKeys == [try rsa(bytes: 4096)] + keys[..<7])
    }

    @Test func aFingerprintIsWhatSSHSays() throws {
        let key = SSHKeyPair(seed: Data(0..<32))!.publicKey
        let file = makeTemporaryDirectory().appending(path: "key.pub")
        try Data((key.line + "\n").utf8).write(to: file)
        let said = try #require(TmuxSessions.runProcess(["/usr/bin/ssh-keygen", "-l", "-f", file.path])).output
        #expect(said.split(separator: " ").dropFirst().first.map(String.init) == key.fingerprint)
        #expect(SSHPublicKey.isFingerprint(key.fingerprint))
    }

    /// Whatever network this runs on.
    @Test func thisMacsFactsCanBeSaid() {
        let facts = SystemMacFacts()
        #expect(!facts.computerName.isEmpty)
        #expect(!facts.userName.isEmpty)
        #expect(!facts.model.isEmpty)
        #expect(!facts.chip.isEmpty)
        #expect(!facts.chip.hasPrefix("Apple"))
        #expect(UUID(uuidString: facts.hardwareID) != nil)
        #expect(!facts.appVersion.isEmpty)
        #expect(facts.addresses.count <= 8)
        for address in facts.addresses {
            #expect(SSHAddress(address)?.host == address)
            #expect(!["127.", "::1", "169.254.", "fe80:"].contains { address.hasPrefix($0) })
        }
    }
}
