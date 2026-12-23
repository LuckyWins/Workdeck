import Foundation
import Testing
@testable import Workdeck

/// Workdeck's lines in `authorized_keys` (other Macs spec §11), in a temporary home folder. The user's own logins depend on
/// the rest of that file.
@MainActor
struct AuthorizedKeysTests {
    private let home = makeTemporaryDirectory()
    private let mini = MacID("0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50")!
    private let studio = MacID("3d2c1b0a-52d4-4c1a-9f6e-2a8d7b1c4e50")!
    private let key = SSHKeyPair(seed: Data(0..<32))!.publicKey
    private let otherKey = SSHKeyPair(seed: Data(32..<64))!.publicKey
    private let studioKey = SSHKeyPair(seed: Data(64..<96))!.publicKey
    private let invitedKey = SSHKeyPair(seed: Data(96..<128))!.publicKey

    private var folder: URL { home.appending(path: ".ssh") }
    private var file: URL { folder.appending(path: "authorized_keys") }
    private var keys: AuthorizedKeys { keys(at: "/Applications/Workdeck.app/Contents/Helpers/workdeck") }

    private func keys(at command: String) -> AuthorizedKeys { AuthorizedKeys(home: home, command: URL(filePath: command)) }

    /// The line for a Mac, as the spec has it.
    private func line(_ id: MacID, _ name: String, _ key: SSHPublicKey) -> String {
        #"restrict,pty,command="'/Applications/Workdeck.app/Contents/Helpers/workdeck' remote --mac \#(id.text) --key \#(key.fingerprint)" "#
            + "\(key.line) workdeck-mac:\(id.text) \(name)"
    }

    private func write(_ bytes: Data, mode: Int = 0o600) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try bytes.write(to: file)
        try setMode(mode, file)
    }

    private func write(_ text: String, mode: Int = 0o600) throws { try write(Data(text.utf8), mode: mode) }

    private func text() throws -> String { try String(contentsOf: file, encoding: .utf8) }

    private func setMode(_ mode: Int, _ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    private func mode(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    /// Another one after each write, as the file is replaced whole.
    private func fileNumber() throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int
    }

    /// The keys OpenSSH itself finds in the file.
    private func keysFound() throws -> Int {
        try #require(TmuxSessions.runProcess(["/usr/bin/ssh-keygen", "-l", "-f", file.path])).output.split(separator: "\n").count
    }

    @Test func aMissingFolderAndFileAreMade() throws {
        #expect(try keys.entries().isEmpty)
        try keys.remove(mini)
        try keys.correctPaths()
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        try keys.add(mini, name: "Mac mini", key: key)
        #expect(try text() == line(mini, "Mac mini", key) + "\n")
        #expect(try mode(folder) == 0o700)
        #expect(try mode(file) == 0o600)
        #expect(try keys.entries() == [.init(id: mini, name: "Mac mini")])
        #expect(try keysFound() == 1)
    }

    @Test func theUsersLinesStayByteForByte() throws {
        let own = "\(otherKey.line) sam@laptop"
        let files = [
            Data(), Data("\n\n".utf8), Data(own.utf8), Data("\(own)\n".utf8),
            Data("# work\r\n\(own)\r\n\r\n  from=\"10.0.0.0/8\"\t\(own)\r\n".utf8),
            Data("# caf".utf8) + Data([0xE9, 0xFF, 0x00, 0x0A]) + Data(own.utf8) + Data([0x20, 0xC3, 0x0A]),
            // Lines that only speak of ours: turned off, in a comment's middle, in an option, with no ID.
            Data("""
            #\(line(mini, "Mac mini", key))
            # \(line(mini, "Mac mini", key))
            \(own) workdeck-mac:\(mini.text) Mac mini
            environment="A=ssh-ed25519 AAAA workdeck-mac:\(mini.text) x" \(own)
            \(otherKey.line) workdeck-mac:me
            workdeck-mac:\(mini.text)
            """.utf8),
        ]
        for bytes in files {
            try write(bytes)
            #expect(try keys.entries().isEmpty)
            try keys.correctPaths()
            try keys.remove(mini)
            #expect(try Data(contentsOf: file) == bytes)

            let ended = bytes.isEmpty || bytes.last == 0x0A ? bytes : bytes + [0x0A]
            try keys.add(mini, name: "Mac mini", key: key)
            #expect(try Data(contentsOf: file) == ended + Data((line(mini, "Mac mini", key) + "\n").utf8))
            #expect(try keys.entries() == [.init(id: mini, name: "Mac mini")])
            try keys.remove(mini)
            #expect(try Data(contentsOf: file) == ended)

            // An editor took the line break after ours: the one before it belongs to the user's last line.
            try write(ended + Data(line(mini, "Mac mini", key).utf8))
            try keys.remove(mini)
            #expect(try Data(contentsOf: file) == ended)
            try keys.addInvitation("0123456789abcdef", key: key, until: .now)
            try write(Data(contentsOf: file).dropLast())
            try keys.removeInvitations { _ in true }
            #expect(try Data(contentsOf: file) == ended)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["authorized_keys"])
    }

    @Test func addingAgainReplacesTheLine() throws {
        try write("# mine\n")
        try keys.add(mini, name: "Mac mini", key: key)
        try keys.add(studio, name: "Studio", key: studioKey)
        // A copy made by hand would keep the old key good.
        try write(text() + line(mini, "Copy", key))
        #expect(try keys.entries() == [.init(id: mini, name: "Mac mini"), .init(id: studio, name: "Studio")])
        try keys.add(mini, name: "Mini", key: otherKey)
        #expect(try text() == "# mine\n\(line(mini, "Mini", otherKey))\n\(line(studio, "Studio", studioKey))\n")

        let number = try fileNumber()
        try keys.add(mini, name: "Mini", key: otherKey)
        #expect(try fileNumber() == number)
    }

    /// What a link is let in by.
    @Test func theKeyThatLetsItInIsTheOneOnItsLineNow() throws {
        #expect(try keys.fingerprints(of: mini).isEmpty)
        try keys.add(mini, name: "Mac mini", key: key)
        #expect(try keys.fingerprints(of: mini) == [key.fingerprint])
        #expect(try keys.fingerprints(of: studio).isEmpty)
        // The key itself counts, not what the line's command says of it.
        try write(text().replacing(key.line, with: otherKey.line))
        #expect(try keys.fingerprints(of: mini) == [otherKey.fingerprint])
        try write(text().replacing(otherKey.line, with: "ssh-ed25519 AAAAx"))
        #expect(try keys.fingerprints(of: mini).isEmpty)
        #expect(try keys.entries().map(\.id) == [mini])
    }

    @Test func aNewNameChangesNothingElse() throws {
        try write("\(otherKey.line) sam\r\n")
        try keys.add(mini, name: "Mac mini", key: key)
        try keys.add(studio, name: "Studio", key: studioKey)
        let number = try fileNumber()
        try keys.rename(mini, to: "Mac mini")
        #expect(try fileNumber() == number)
        try keys.rename(mini, to: "Büro\n\(line(studio, "x", key))")
        #expect(try text() == "\(otherKey.line) sam\r\n\(line(mini, MacName.clean("Büro\(line(studio, "x", key))"), key))\n\(line(studio, "Studio", studioKey))\n")
        #expect(try keysFound() == 3)

        // One the user gave other options, and one without a name.
        let own = "from=\"10.0.0.0/8\"  \(key.line)\tworkdeck-mac:\(mini.text)"
        for (before, after) in [("\(own) Old\r\n", "\(own) Büro\r\n"), ("\(own)\n", "\(own) Büro\n")] {
            try write(before)
            try keys.rename(mini, to: "Büro")
            #expect(try text() == after)
        }
        try keys.rename(studio, to: "Studio")
        #expect(try text() == "\(own) Büro\n")
    }

    @Test func onlyThatMacsLineGoes() throws {
        try write("\(otherKey.line) sam\n")
        try keys.add(mini, name: "Mac mini", key: key)
        try keys.addInvitation("0123456789abcdef", key: invitedKey, until: .now)
        try keys.add(studio, name: "Studio", key: studioKey)
        let before = try text()
        try keys.remove(mini)
        #expect(try text() == before.replacing(line(mini, "Mac mini", key) + "\n", with: ""))
        #expect(try keys.entries() == [.init(id: studio, name: "Studio")])

        let number = try fileNumber()
        try keys.remove(mini)
        #expect(try fileNumber() == number)
    }

    /// The name is another Mac's word, and `sshd` reads what it is written into.
    @Test func aStrangersNameStaysOnItsLine() throws {
        for lineBreak in ["\n", "\r\n", "\r", "\u{2028}", "\u{85}", "\0"] {
            try keys.add(mini, name: "Mini\(lineBreak)\(otherKey.line) \u{1B}[31mroot\u{202E}", key: key)
            #expect(try text().utf8.count { $0 == 0x0A } == 1)
            #expect(try keysFound() == 1)
            let name = try #require(keys.entries().first?.name)
            #expect(name.hasPrefix("Minissh-ed25519 AAAA") && name.count == 63)
        }
        try keys.add(mini, name: " \" workdeck-mac:\(studio.text)", key: key)
        #expect(try keys.entries() == [.init(id: mini, name: " \" workdeck-mac:\(studio.text)")])
        try keys.add(mini, name: "", key: key)
        #expect(try keys.entries() == [.init(id: mini, name: "")])
    }

    /// Workdeck makes no other, and a line with a type this long could not be told as ours again.
    @Test func onlyAnEd25519KeyIsTaken() throws {
        let type = String(repeating: "x", count: 300)
        let long = Data([0, 0, 1, 44]) + Data(type.utf8) + Data([0, 0, 0, 1, 1])
        for other in ["ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAAAEBAECAw==", "\(type) \(long.base64EncodedString())"] {
            let other = try #require(SSHPublicKey(line: other))
            #expect(throws: AuthorizedKeysError.wrongKeyType) { try keys.add(mini, name: "Mac mini", key: other) }
            #expect(throws: AuthorizedKeysError.wrongKeyType) { try keys.addInvitation("0123456789abcdef", key: other, until: .now) }
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// `sshd` takes a key's first line: ours would end the user's own login by it.
    @Test func aKeyThatIsOnAnotherLineIsRefused() throws {
        try keys.addInvitation("0123456789abcdef", key: key, until: .now)
        let invitation = try text()
        for other in ["\(key.line)\n", "\(key.line) sam@laptop", "  from=\"10.0.0.0/8\",command=\"echo \\\"x y\\\"\"\t\(key.line) sam\r\n",
                      "cert-authority \(key.line)\n", "ssh-ed25519\t\(key.line.dropFirst(12))\tsam\n", line(studio, "Studio", key) + "\n", invitation] {
            // One of its own does not make it ours either.
            for before in ["", line(mini, "Mac mini", otherKey) + "\n"] {
                try write(before + other)
                #expect(throws: AuthorizedKeysError.keyInUse) { try keys.add(mini, name: "Mac mini", key: key) }
                #expect(try text() == before + other)
            }
        }
        // Turned off, it lets no one in.
        try write(" # \(key.line) sam\n")
        try keys.add(mini, name: "Mac mini", key: key)
        try keys.add(mini, name: "Mini", key: key)
        #expect(try text() == " # \(key.line) sam\n\(line(mini, "Mini", key))\n")
    }

    @Test func aLinkIsFollowedInsideTheHomeOnly() throws {
        let files = FileManager.default
        let target = home.appending(path: "dotfiles/keys")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(atPath: file.path, withDestinationPath: "../dotfiles/keys")
        // The first adds the file the link names, the second replaces it.
        try keys.add(mini, name: "Mac mini", key: key)
        try keys.add(studio, name: "Studio", key: studioKey)
        #expect(try String(contentsOf: target, encoding: .utf8) == "\(line(mini, "Mac mini", key))\n\(line(studio, "Studio", studioKey))\n")
        #expect(try files.destinationOfSymbolicLink(atPath: file.path) == "../dotfiles/keys")

        let outside = makeTemporaryDirectory().appending(path: "keys")
        try Data("mine\n".utf8).write(to: outside)
        try files.removeItem(at: file)
        try files.createSymbolicLink(at: file, withDestinationURL: outside)
        #expect(throws: AuthorizedKeysError.linkOutside) { try keys.entries() }
        #expect(throws: AuthorizedKeysError.linkOutside) { try keys.add(mini, name: "Mac mini", key: key) }
        #expect(try String(contentsOf: outside, encoding: .utf8) == "mine\n")
    }

    /// `sshd` takes no key from a file that others can write to.
    @Test func groupWritableIsNarrowed() throws {
        for (before, after) in [(0o666, 0o644), (0o660, 0o640), (0o644, 0o644), (0o400, 0o400)] {
            try? FileManager.default.removeItem(at: folder)
            try write("# mine\n", mode: before)
            try setMode(0o775, folder)
            // Nothing of ours to change: not Workdeck's to touch.
            try keys.correctPaths()
            #expect(try mode(file) == before)
            #expect(try mode(folder) == 0o775)
            try keys.add(mini, name: "Mac mini", key: key)
            #expect(try mode(file) == after)
            #expect(try mode(folder) == 0o755)

            // Widened since, with the line there already: `sshd` would refuse a Mac that was just added.
            let until = Date(timeIntervalSince1970: 1_798_067_109)
            try keys.addInvitation("0123456789abcdef", key: invitedKey, until: until)
            let number = try fileNumber()
            for add in [{ try keys.add(mini, name: "Mac mini", key: key) },
                        { try keys.addInvitation("0123456789abcdef", key: invitedKey, until: until) }] {
                try setMode(before, file)
                try setMode(0o775, folder)
                try add()
                #expect(try mode(file) == after)
                #expect(try mode(folder) == 0o755)
            }
            #expect(try fileNumber() == number)
        }
    }

    @Test func aFileThatCannotBeReadIsLeftAlone() throws {
        try write("# mine\n", mode: 0o200)
        #expect(throws: AuthorizedKeysError.unreadable) { try keys.entries() }
        #expect(throws: AuthorizedKeysError.unreadable) { try keys.add(mini, name: "Mac mini", key: key) }
        try setMode(0o600, file)
        #expect(try text() == "# mine\n")

        try setMode(0o500, folder)
        #expect(throws: AuthorizedKeysError.writeFailed) { try keys.add(mini, name: "Mac mini", key: key) }
        try setMode(0o700, folder)
        #expect(try text() == "# mine\n")
    }

    @Test func aMovedAppIsCorrected() throws {
        try write("\(otherKey.line) sam\r\n")
        for path in ["/Users/sam/Downloads/Workdeck.app/Contents/Helpers/workdeck", #"/Volumes/Sam's "Mac" a\b\/'/workdeck"#] {
            try keys(at: path).add(mini, name: "Mac mini", key: key)
            try keys(at: path).add(studio, name: "Studio", key: studioKey)
            try keys.correctPaths()
            #expect(try text() == "\(otherKey.line) sam\r\n\(line(mini, "Mac mini", key))\n\(line(studio, "Studio", studioKey))\n")
        }
        let number = try fileNumber()
        try keys.correctPaths()
        #expect(try fileNumber() == number)
    }

    @Test func anEditedLineIsListedAndNotCorrected() throws {
        try keys(at: "/old/workdeck").add(mini, name: "Mac mini", key: key)
        let ours = try text()
        let options = String(ours[..<ours.firstRange(of: "ssh-")!.lowerBound])
        for (part, other) in [
            ("restrict,", "from=\"10.0.0.0/8\",restrict,"), ("restrict,pty", "pty,restrict"), ("--mac \(mini.text)", "--mac \(studio.text)"), (key.fingerprint, otherKey.fingerprint),
            (" --key \(key.fingerprint)", ""),
            ("'/old/workdeck'", "/old/workdeck"), ("'/old/workdeck'", "'/bin/echo' 'a' && '/old/workdeck'"), ("\" ssh", "\",no-pty\tssh"),
            (options, "restrict "), (options, ""),
        ] {
            let edited = ours.replacing(part, with: other)
            try #require(edited != ours)
            try write("# mine\n" + edited)
            try keys.correctPaths()
            #expect(try text() == "# mine\n" + edited)
            #expect(try keys.entries() == [.init(id: mini, name: "Mac mini")], "\(edited)")
            try keys.remove(mini)
            #expect(try text() == "# mine\n")
        }
    }

    /// `sshd` takes the option's `\"` for `"` and nothing else, then the shell reads the command.
    @Test func aPathWithQuotesIsQuoted() throws {
        for path in ["/Applications/Workdeck.app/workdeck", #"/Users/sam/Sam's "Apps"/$HOME `id`;a\b\"c\'d/'/work'\''deck"#, "/e\u{301}'\u{301}/x"] {
            try keys(at: path).add(mini, name: "Mac mini", key: key)
            let option = try #require(try text().firstMatch(of: /command="((?:\\"|[^"])*)" ssh-/.matchingSemantics(.unicodeScalar)))
            let command = option.1.replacing("\\\"", with: "\"")
            let read = try #require(TmuxSessions.runProcess(["/bin/sh", "-c", "printf '%s\\n' \(command)"]))
            #expect(read.output == "\(path)\nremote\n--mac\n\(mini.text)\n--key\n\(key.fingerprint)\n")
            #expect(try keysFound() == 1)
        }
        #expect(throws: AuthorizedKeysError.writeFailed) { try keys(at: "/a\r\nb/workdeck").add(studio, name: "Studio", key: key) }
        #expect(try keys.entries() == [.init(id: mini, name: "Mac mini")])
    }

    /// The app's path there is gone once it quits.
    @Test func aTranslocatedPathIsNeverWritten() throws {
        let translocated = keys(at: "/private/var/folders/x/AppTranslocation/ABC/d/Workdeck.app/Contents/Helpers/workdeck")
        #expect(throws: AuthorizedKeysError.translocated) { try translocated.add(mini, name: "Mac mini", key: key) }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        try keys.add(mini, name: "Mac mini", key: key)
        #expect(throws: AuthorizedKeysError.translocated) { try translocated.correctPaths() }
        #expect(throws: AuthorizedKeysError.translocated) { try translocated.addInvitation("0123456789abcdef", key: otherKey, until: .now) }
        #expect(try text() == line(mini, "Mac mini", key) + "\n")
    }

    @Test func anInvitationHasItsTimeInUTC() throws {
        // 2026-12-23 23:05:09 UTC.
        try keys.addInvitation("0123456789abcdef", key: key, until: Date(timeIntervalSince1970: 1_798_067_109.7))
        #expect(try text() == #"restrict,command="'/Applications/Workdeck.app/Contents/Helpers/workdeck' remote --invitation "#
            + #"0123456789abcdef",expiry-time="20261223230509Z" \#(key.line) workdeck-invitation:0123456789abcdef"# + "\n")
        #expect(try keysFound() == 1)
        #expect(try keys.entries().isEmpty)

        try keys.addInvitation("fedcba9876543210", key: otherKey, until: .now)
        try keys.add(mini, name: "Mac mini", key: studioKey)
        #expect(try keys.invitations() == ["0123456789abcdef", "fedcba9876543210"])
        try keys.removeInvitations { $0.hasPrefix("0") }
        #expect(try keys.invitations() == ["fedcba9876543210"])
        try keys.removeInvitations { _ in true }
        #expect(try text() == line(mini, "Mac mini", studioKey) + "\n")

        for id in ["", "0123456789ABCDEF", "0123456789abcde", "0123456789abcdef0", "0123456789abcde\n", "0123456789abcde\""] {
            #expect(throws: AuthorizedKeysError.writeFailed) { try keys.addInvitation(id, key: key, until: .now) }
        }
        #expect(try text() == line(mini, "Mac mini", studioKey) + "\n")
    }

    /// Someone else writes the file between the read and the rename: here while Workdeck asks which lines go.
    @Test func aFileChangedMeanwhileIsReadAgain() throws {
        try keys.addInvitation("0123456789abcdef", key: key, until: .now)
        let invitation = try text()
        var asked = 0
        try keys.removeInvitations { _ in
            asked += 1
            if asked == 1 { try? write(invitation + "\(otherKey.line) sam\n") }
            return true
        }
        #expect(asked == 2)
        #expect(try text() == "\(otherKey.line) sam\n")

        // Again and again: theirs stays, and Workdeck says so.
        try write(invitation)
        asked = 0
        #expect(throws: AuthorizedKeysError.changed) {
            try keys.removeInvitations { _ in
                asked += 1
                try? write(invitation + "# \(asked)\n")
                return true
            }
        }
        #expect(try text() == invitation + "# 2\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["authorized_keys"])
    }
}
