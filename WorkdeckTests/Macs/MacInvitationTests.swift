import CryptoKit
import Foundation
import Testing
@testable import Workdeck

/// The invitation's text (other Macs spec §5): made on one Mac, pasted on another, so read as a stranger's.
struct MacInvitationTests {
    private func invitation(name: String = "Mac mini", user: String = "sam",
                            addresses: [String] = ["mac-mini.local", "10.0.0.2", "[fd00::2]:2222"]) -> MacInvitation {
        MacInvitation(mac: MacID("0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50")!, name: name, user: user,
                      addresses: addresses.map { SSHAddress($0)! }, hostKey: SSHKeyPair(seed: Data(0..<32))!.publicKey,
                      key: SSHKeyPair(seed: Data(32..<64))!, until: Date(timeIntervalSince1970: 1_798_000_000))
    }

    /// `text` with bytes of its content replaced and its check made anew, as someone who means harm would write it.
    private func forged(_ text: String, _ bytes: String, by others: String) throws -> String {
        var base64 = text.dropFirst(MacInvitation.prefix.count).replacing("-", with: "+").replacing("_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        var content = try #require(Data(base64Encoded: String(base64))).dropLast(4)
        content.replaceSubrange(try #require(content.firstRange(of: Data(bytes.utf8))), with: Data(others.utf8))
        let forged = content + SHA256.hash(data: content).prefix(4)
        return MacInvitation.prefix + forged.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }

    @Test func anInvitationComesBackWhole() {
        let text = invitation().text
        #expect(text.hasPrefix("workdeck-invite-"))
        #expect(text.dropFirst("workdeck-invite-".count).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        #expect(MacInvitation.read(text) == .success(invitation()))
        #expect(MacInvitation.read(invitation(name: "", addresses: []).text) == .success(invitation(name: "", addresses: [])))
    }

    @Test func itHoldsFourAddressesAndAShortName() throws {
        let many = invitation(name: "Sam\u{2019}s \u{1F469}\u{200D}\u{1F4BB}\n" + String(repeating: "x", count: 80),
                              addresses: ["mac-mini.local"] + (1...7).map { "10.0.0.\($0)" })
        let read = try MacInvitation.read(many.text).get()
        #expect(read.addresses == ["mac-mini.local", "10.0.0.1", "10.0.0.2", "10.0.0.3"].map { SSHAddress($0) })
        #expect(read.name.hasPrefix("Sam\u{2019}s \u{1F469}\u{200D}\u{1F4BB}xxx"))
        #expect(read.name.unicodeScalars.count == 63)
    }

    @Test func lineBreaksAndSpacesInAPasteAreIgnored() {
        let text = invitation().text
        let lines = stride(from: 0, to: text.count, by: 40).map { String(text.dropFirst($0).prefix(40)) }
        #expect(MacInvitation.read("  " + lines.joined(separator: " \r\n\t ") + "\n") == .success(invitation()))
    }

    @Test func aCutInvitationIsIncomplete() {
        let text = invitation().text
        for length in MacInvitation.prefix.count..<text.count {
            #expect(MacInvitation.read(String(text.prefix(length))) == .failure(.incomplete), "\(length)")
        }
        #expect(MacInvitation.read(text + "A") == .failure(.incomplete))
        for other in ["", "sam@mac.local", "workdeck", String(text.dropFirst(5))] {
            #expect(MacInvitation.read(other) == .failure(.notOne), "\(other)")
        }
    }

    @Test func anInvitationWithABadUserOrHostIsRefused() throws {
        for user in ["-oProxyCommand=x", "sam\nroot", "sam b", "", "sam@x"] {
            #expect(MacInvitation.read(invitation(user: user).text) == .failure(.notOne), "\(user)")
        }
        let text = invitation().text
        #expect(try MacInvitation.read(forged(text, "mac-mini.local", by: "mac-mono.local")).get().addresses.first?.host == "mac-mono.local")
        for host in ["-oProxyCmd=xyz", "mac-mini\nlocal", "mac-mini local", "mac-mini;local"] {
            #expect(try MacInvitation.read(forged(text, "mac-mini.local", by: host)) == .failure(.notOne), "\(host)")
        }
    }

    @Test func descriptionsHoldNoSecret() throws {
        let pair = SSHKeyPair()
        var open = invitation()
        open.key = pair
        for value in [pair, open, [open], Result<MacInvitation, MacInvitation.ReadError>.success(open)] as [Any] {
            var dumped = ""
            dump(value, to: &dumped)
            for said in ["\(value)", String(reflecting: value), dumped] {
                #expect(!said.contains("32 bytes"), "\(said)")
                #expect(!said.contains(pair.seed.base64EncodedString()))
                #expect(!said.contains(pair.publicKey.blob.base64EncodedString()))
                #expect(!said.contains("sam") && !said.contains("mac-mini"), "\(said)")
            }
        }
    }
}
