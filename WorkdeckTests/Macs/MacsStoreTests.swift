import Foundation
import Testing
@testable import Workdeck

/// What Workdeck keeps of itself and of the Macs added to it (other Macs spec §4 and §11), in a temporary folder.
@MainActor
struct MacsStoreTests {
    private struct Facts: MacFacts {
        var computerName = "MacBook Pro"
        var userName = "sam"
        var model = "Mac16,7"
        var chip = "M5 Pro"
        var hardwareID = "HARDWARE-ONE"
        var appVersion = "1.5.0"
        var addresses = ["macbook-pro.local"]
    }

    private let folder = MacsFolder(supportDirectory: makeTemporaryDirectory())
    private let studio = MacID("3d2c1b0a-52d4-4c1a-9f6e-2a8d7b1c4e50")!

    private func store(hardwareID: String = "HARDWARE-ONE") -> MacsStore {
        MacsStore(folder: folder, facts: Facts(hardwareID: hardwareID))
    }

    private func mac(_ name: String = "Mac mini", id: String = "0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50") -> AddedMac {
        AddedMac(id: MacID(id)!, name: name, chip: "M5", user: "sam", version: "1.5.0",
                 addresses: [SSHAddress("mac-mini.local")!, SSHAddress("[fd00::2]:2222")!], configHost: "mini",
                 hostKeys: [SSHKeyPair(seed: Data(0..<32))!.publicKey], lastContact: Date(timeIntervalSinceReferenceDate: 800_000_000.25))
    }

    private func contents(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    @Test func theIDStaysTheSame() throws {
        let first = store()
        try first.save(mac())
        try first.noteVisitor(studio, at: Date(timeIntervalSinceReferenceDate: 5))
        let second = store()
        #expect(second.id == first.id)
        #expect(second.publicKey == first.publicKey)
        #expect(second.macs == [mac()])
        #expect(second.visitorsSeen == [studio: Date(timeIntervalSinceReferenceDate: 5)])
        #expect(try SSHKeyPair(privateFile: contents(folder.keyURL))?.publicKey == first.publicKey)
        // The file tells which hardware it is of, not its ID.
        #expect(try !contents(folder.identityURL).contains("HARDWARE"))
    }

    @Test func savedAndRemoved() throws {
        let store = store()
        try store.save(mac())
        try store.save(mac("Studio", id: studio.text))
        try store.save(mac("Mac mini 2"))
        #expect(store.macs.map(\.name) == ["Mac mini 2", "Studio"])
        try store.remove(mac().id)
        #expect(store.macs.map(\.name) == ["Studio"])
        try store.noteVisitor(studio, at: .now)
        try store.noteVisitor(studio, at: nil)
        #expect(self.store().visitorsSeen.isEmpty)
        #expect(self.store().macs == store.macs)
    }

    @Test func anotherMacsCopyStartsAnew() throws {
        let original = store()
        try original.save(mac())
        try original.noteVisitor(studio, at: .now)
        let copy = store(hardwareID: "HARDWARE-TWO")
        #expect(copy.id != original.id)
        #expect(copy.publicKey != original.publicKey)
        #expect(copy.macs.isEmpty)
        #expect(copy.visitorsSeen.isEmpty)
        // And stays so.
        let again = store(hardwareID: "HARDWARE-TWO")
        #expect(again.id == copy.id)
        #expect(again.publicKey == copy.publicKey)
        #expect(again.macs.isEmpty)
    }

    @Test(arguments: [nil, "", "-----BEGIN OPENSSH PRIVATE KEY-----\n"])
    func aLostKeyIsMadeAnewAndTheListStays(left: String?) throws {
        let first = store()
        try first.save(mac())
        try FileManager.default.removeItem(at: folder.keyURL)
        if let left { try Data(left.utf8).write(to: folder.keyURL) }
        let second = store()
        #expect(second.id == first.id)
        #expect(second.macs == [mac()])
        #expect(second.publicKey != first.publicKey)
        #expect(store().publicKey == second.publicKey)
    }

    /// Without it nothing tells whose the key is, but the Macs' names are still the user's.
    @Test func aLostIdentityKeepsTheList() throws {
        let first = store()
        try first.save(mac())
        try FileManager.default.removeItem(at: folder.identityURL)
        let second = store()
        #expect(second.id != first.id)
        #expect(second.publicKey != first.publicKey)
        #expect(second.macs == [mac()])
    }

    @Test func filesAreForTheUserOnly() throws {
        // One that was there with a wider mode is narrowed.
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try store().save(mac())
        func mode(_ url: URL) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        #expect(try mode(folder.url) == 0o700)
        for url in [folder.keyURL, folder.listURL, folder.identityURL] {
            #expect(try mode(url) == 0o600, "\(url.lastPathComponent)")
        }
        func isLeftOut(_ url: URL) throws -> Bool? { try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup }
        #expect(try isLeftOut(folder.keyURL) == true)
        #expect(try isLeftOut(folder.listURL) == false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted() == ["id_ed25519", "identity.json", "macs.json"])
    }

    @Test func anUnreadableListIsSetAside() throws {
        let aside = folder.url.appending(path: "macs.json.unreadable")
        let id = store().id
        try Data("{\"macs\": 1}".utf8).write(to: folder.listURL)
        let second = store()
        #expect(second.id == id)
        #expect(second.macs.isEmpty)
        try second.save(mac())
        #expect(try contents(aside) == "{\"macs\": 1}")
        #expect(store().macs == [mac()])
        // The next one does not take its place.
        try Data("later".utf8).write(to: folder.listURL)
        #expect(store().macs.isEmpty)
        #expect(try contents(aside) == "{\"macs\": 1}")
        #expect(try contents(folder.url.appending(path: "macs.json.unreadable-2")) == "later")
    }

    @Test func aChangeThatCannotBeWrittenIsNotKept() throws {
        let store = store()
        try store.save(mac())
        try FileManager.default.removeItem(at: folder.url)
        #expect(throws: (any Error).self) { try store.remove(mac().id) }
        #expect(store.macs == [mac()])
    }

    /// `ssh` adds to the path, and a socket's has little room.
    @Test func aLongFolderMovesTheControlPath() {
        let short = MacsFolder(url: URL(filePath: "/Users/sam/Library/Application Support/Workdeck/Macs"))
        #expect(short.controlURL(studio).path == "/Users/sam/Library/Application Support/Workdeck/Macs/" + short.controlURL(studio).lastPathComponent)
        #expect(short.controlURL(studio).lastPathComponent.count == 8)
        let long = MacsFolder(url: URL(filePath: "/Users/\(String(repeating: "s", count: 40))/Library/Application Support/Workdeck/Macs"))
        #expect(long.controlURL(studio).path.utf8.count <= 86)
        #expect(long.controlURL(studio).lastPathComponent.hasSuffix(short.controlURL(studio).lastPathComponent))
        #expect(long.controlURL(studio).path.hasPrefix(FileManager.default.temporaryDirectory.path))
    }

    /// The other Mac chooses its ID: it could take one that begins as another's does.
    @Test func noMacChoosesTheNameOfItsSocket() {
        var ours = folder, others = folder
        (ours.salt, others.salt) = (store().salt, "other")
        let twin = MacID("3d2c1b0a-0000-4c1a-9f6e-2a8d7b1c4e50")!
        #expect(ours.controlURL(studio) != ours.controlURL(twin))
        #expect(ours.controlURL(studio) != others.controlURL(studio))
        // It finds its own again.
        #expect(!ours.salt.isEmpty && store().salt == ours.salt)
    }

    /// The system does not always say which hardware this is.
    @Test func withoutTheHardwaresIDItIsNoCopy() throws {
        let first = store()
        try first.save(mac())
        let unsure = store(hardwareID: "")
        #expect(unsure.id == first.id && unsure.publicKey == first.publicKey)
        #expect(unsure.macs == [mac()])
        #expect(store().id == first.id)

        try FileManager.default.removeItem(at: folder.identityURL)
        _ = store(hardwareID: "")
        #expect(!FileManager.default.fileExists(atPath: folder.identityURL.path))
    }
}
