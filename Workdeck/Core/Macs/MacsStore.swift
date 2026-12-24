import CryptoKit
import Foundation
import OSLog

/// A Mac added here. `macs.json` keeps this much of it and nothing of its chats (other Macs spec §11).
nonisolated struct AddedMac: Codable, Equatable, Sendable {
    let id: MacID
    /// The computer's own.
    var name: String
    /// The name the user gave it here.
    var givenName: String?
    /// The `MacIcon` picked here, by its raw value, as a newer version may have more of them.
    var givenIcon: String?
    var chip: String
    var user: String
    /// Workdeck's there.
    var version: String
    /// The one that worked last is first.
    var addresses: [SSHAddress]
    /// Its name in `~/.ssh/config`, when it was added by that.
    var configHost: String?
    /// The one it was added at, which the Mac there may not know of: a name of the user's for it, or a VPN's address.
    var addedAddress: SSHAddress?
    var hostKeys: [SSHPublicKey]
    var lastContact: Date?
}

/// `Macs/` in the support folder: this Mac's key, the Macs added to it, and `ssh`'s files for them.
nonisolated struct MacsFolder: Sendable {
    let url: URL
    /// Of this Mac only, for the sockets' names.
    var salt = ""

    init(url: URL) {
        self.url = url
    }

    init(supportDirectory: URL) {
        self.init(url: supportDirectory.appending(path: "Macs", directoryHint: .isDirectory))
    }

    var keyURL: URL { url.appending(path: "id_ed25519") }
    var listURL: URL { url.appending(path: "macs.json") }
    var identityURL: URL { url.appending(path: "identity.json") }
    var knownHostsURL: URL { url.appending(path: "known_hosts") }
    func configURL(_ id: MacID) -> URL { url.appending(path: "\(id.text).conf") }

    /// The socket of the connection its terminals share. A socket's path has room for 103 bytes and `ssh` first makes one 17
    /// longer, so in a home folder with a long name it goes to the user's temporary folder.
    func controlURL(_ id: MacID) -> URL {
        // Of the ID's own characters another Mac could choose the same ones.
        let name = String((salt + id.text).sha256.prefix(8))
        let control = url.appending(path: name)
        return control.path.utf8.count <= 86 ? control : FileManager.default.temporaryDirectory.appending(path: "workdeck-\(name)")
    }
}

/// Who this installation is to other Macs, and which were added to it (other Macs spec §4 and §11). What cannot be written is
/// logged and holds until Workdeck quits.
final class MacsStore {
    let id: MacID
    let publicKey: SSHPublicKey
    /// Random, and told to nobody.
    let salt: String
    var macs: [AddedMac] { list.macs }
    /// When the Macs that see this one were last here.
    var visitorsSeen: [MacID: Date] { list.visitorsSeen }

    private let folder: MacsFolder
    private var list: Saved

    private nonisolated struct Identity: Codable {
        var id: MacID
        /// The SHA-256 of the hardware's ID.
        var hardware: String
        var salt: String
    }

    private nonisolated struct Saved: Codable {
        var macs: [AddedMac] = []
        var visitorsSeen: [MacID: Date] = [:]
    }

    init(folder: MacsFolder, facts: any MacFacts) {
        self.folder = folder
        Self.logged("folder") {
            try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.url.path)
        }
        let identity = Self.identity(in: folder, hardwareID: facts.hardwareID)
        (id, salt) = (identity.id, identity.salt)
        publicKey = Self.key(in: folder).publicKey
        list = Self.list(in: folder)
    }

    /// Adds it, or puts it in the place of the one with its ID.
    func save(_ mac: AddedMac) throws {
        var changed = list
        if let index = macs.firstIndex(where: { $0.id == mac.id }) {
            changed.macs[index] = mac
        } else {
            changed.macs.append(mac)
        }
        try write(changed)
    }

    func remove(_ id: MacID) throws {
        var changed = list
        changed.macs.removeAll { $0.id == id }
        try write(changed)
    }

    /// `nil` forgets it.
    func noteVisitor(_ id: MacID, at date: Date?) throws {
        var changed = list
        changed.visitorsSeen[id] = date
        try write(changed)
    }

    private func write(_ changed: Saved) throws {
        try PrivateFile.write(try JSONEncoder().encode(changed), to: folder.listURL)
        list = changed
    }

    /// The ID kept for this hardware, else a new one, which needs a new key: the Macs there know the old key by the old ID.
    private static func identity(in folder: MacsFolder, hardwareID: String) -> Identity {
        let kept = try? JSONDecoder().decode(Identity.self, from: Data(contentsOf: folder.identityURL))
        // The system may not have said which hardware this is: no sign of a copy, and nothing to know one by later.
        if let kept, hardwareID.isEmpty || kept.hardware == hardwareID.sha256 { return kept }
        let new = Identity(id: MacID(UUID().uuidString.lowercased())!, hardware: hardwareID.sha256, salt: UUID().uuidString)
        // The identity is last: an end in between only has this done again. A copy's list belongs to the Mac it came from.
        if kept != nil { try? FileManager.default.removeItem(at: folder.listURL) }
        try? FileManager.default.removeItem(at: folder.keyURL)
        if !hardwareID.isEmpty { logged("identity") { try PrivateFile.write(try JSONEncoder().encode(new), to: folder.identityURL) } }
        return new
    }

    /// The key in its file, else a new one. It stays out of backups, so one restored from a backup has none: the Macs there then
    /// say "removed there" until they are added again.
    private static func key(in folder: MacsFolder) -> SSHKeyPair {
        let kept = (try? String(contentsOf: folder.keyURL, encoding: .utf8)).flatMap { SSHKeyPair(privateFile: $0) }
        let key = kept ?? SSHKeyPair()
        logged("key") {
            if kept == nil { try PrivateFile.write(Data(key.privateFile().utf8), to: folder.keyURL) }
            var (file, values) = (folder.keyURL, URLResourceValues())
            values.isExcludedFromBackup = true
            try file.setResourceValues(values)
        }
        return key
    }

    /// One that cannot be read (a newer version's, a damaged one) is moved aside, so that the next change does not end it.
    private static func list(in folder: MacsFolder) -> Saved {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.listURL.path) else { return Saved() }
        if let saved = try? JSONDecoder().decode(Saved.self, from: Data(contentsOf: folder.listURL)) { return saved }
        let aside = folder.listURL.appendingPathExtension("unreadable")
        let free = sequence(first: 1) { $0 + 1 }.lazy.map { $0 == 1 ? aside : URL(filePath: "\(aside.path)-\($0)") }
            .first { !manager.fileExists(atPath: $0.path) }!
        logged("unreadable list") { try manager.moveItem(at: folder.listURL, to: free) }
        return Saved()
    }

    /// The error itself names paths, so the log gets only what it was about.
    private static func logged(_ what: String, _ work: () throws -> Void) {
        do {
            try work()
        } catch {
            WorkdeckLog.macs.error("The \(what, privacy: .public) of the Macs could not be written")
        }
    }
}

private nonisolated extension String {
    var sha256: String { SHA256.hash(data: Data(utf8)).map { String(format: "%02x", $0) }.joined() }
}
