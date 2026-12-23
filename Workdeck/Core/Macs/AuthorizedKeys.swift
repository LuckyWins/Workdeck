import Foundation

nonisolated enum AuthorizedKeysError: Error, Equatable {
    /// It is there but cannot be read; writing would lose the user's lines.
    case unreadable
    /// A link leads out of the home folder, or into a folder macOS protects.
    case linkOutside
    /// Someone else wrote it meanwhile, twice.
    case changed
    /// Every Workdeck's key is an ed25519 one.
    case wrongKeyType
    /// The key is on another line already, one of the user's logins perhaps. `sshd` goes by the first, so ours could take its place.
    case keyInUse
    /// The app runs from an App Translocation path, which is gone once it quits.
    case translocated
    case writeFailed
}

/// The Macs that see this one: each has a line in this user's `~/.ssh/authorized_keys`, and those lines are the list (other
/// Macs spec §10, §11). The user's own logins are in the same file, so all of it is work on bytes, and every line that is
/// not Workdeck's stays as it is.
/// On the main actor, so that no two changes run at once: one could bring back a line the other removed.
struct AuthorizedKeys {
    nonisolated struct Entry: Equatable, Sendable {
        let id: MacID
        let name: String
    }

    let home: URL
    /// The `workdeck` that a key's line runs, whatever the other Mac asks for.
    let command: URL

    /// A Mac with several lines, copied by hand, comes once.
    func entries() throws(AuthorizedKeysError) -> [Entry] {
        var ids = Set<MacID>()
        return try read().lines.compactMap { line in
            guard let own = OwnLine(line), case let .mac(id) = own.owner, ids.insert(id).inserted else { return nil }
            return Entry(id: id, name: own.name)
        }
    }

    /// Of the keys that let this Mac in now: one, unless its line was copied by hand.
    func fingerprints(of id: MacID) throws(AuthorizedKeysError) -> [String] {
        try read().lines.compactMap { line in
            guard let own = OwnLine(line), own.owner == .mac(id) else { return nil }
            return own.key?.fingerprint
        }
    }

    /// The name is another Mac's word: cleaned, it cannot end the line.
    func add(_ id: MacID, name: String, key: SSHPublicKey) throws(AuthorizedKeysError) {
        let options = Self.options(for: id, key, command: try commandOption())
        try put(options, key, "\(OwnLine.macMarker)\(id.text) \(MacName.clean(name))", of: .mac(id))
    }

    /// A Mac's new name. The rest of its line stays, whatever the user made of it.
    func rename(_ id: MacID, to name: String) throws(AuthorizedKeysError) {
        let name = MacName.clean(name)
        try change { lines in
            lines.map { line in
                guard let own = OwnLine(line), own.owner == .mac(id), own.name != name else { return line }
                return own.beforeName + Data(" \(name)".utf8) + (line.last == UInt8(ascii: "\r") ? line.suffix(1) : Data())
            }
        }
    }

    func remove(_ id: MacID) throws(AuthorizedKeysError) {
        try change { Self.dropping($0) { $0.owner == .mac(id) } }
    }

    /// A key that can only pair, and that `sshd` itself refuses after `until`. `id` is 16 hex digits.
    func addInvitation(_ id: String, key: SSHPublicKey, until: Date) throws(AuthorizedKeysError) {
        guard OwnLine.isInvitation(id) else { throw .writeFailed }
        let time = until.formatted(.iso8601.dateSeparator(.omitted).timeSeparator(.omitted)).replacing("T", with: "")
        let options = "restrict,\(try commandOption()) remote --invitation \(id)\",expiry-time=\"\(time)\""
        try put(options, key, "\(OwnLine.invitationMarker)\(id)", of: .invitation(id))
    }

    func invitations() throws(AuthorizedKeysError) -> [String] {
        try read().lines.compactMap { OwnLine($0)?.invitation }
    }

    func removeInvitations(where isOver: (String) -> Bool) throws(AuthorizedKeysError) {
        try change { Self.dropping($0) { $0.invitation.map(isOver) ?? false } }
    }

    /// After the app has moved. A line the user gave other options keeps them, its old path too.
    func correctPaths() throws(AuthorizedKeysError) {
        let command = try commandOption()
        try change { lines in
            lines.map { line in
                guard let own = OwnLine(line), case let .mac(id) = own.owner, let key = own.key, own.hasOurOptions(for: id, key) else { return line }
                return line[..<own.options.startIndex] + Data(Self.options(for: id, key, command: command).utf8) + line[own.options.endIndex...]
            }
        }
    }

    // MARK: - Lines

    /// The command says which key it came by: a connection stays open when its key's line goes, and may ask for a link again.
    private static func options(for id: MacID, _ key: SSHPublicKey, command: String) -> String {
        "restrict,pty,\(command) remote --mac \(id.text) --key \(key.fingerprint)\""
    }

    /// `command="'<path>'`, for the arguments and the closing `"` to follow. The path is one word of the shell; then, for
    /// `sshd`, a `"` in it is `\"`. Nothing else is special there: a `\` made two would reach the shell as two.
    private func commandOption() throws(AuthorizedKeysError) -> String {
        // No option can hold a line break.
        guard !command.path.utf8.contains(UInt8(ascii: "\n")) else { throw .writeFailed }
        guard !CommandLineToolLink.isTranslocated(command) else { throw .translocated }
        let path = command.path.unicodeScalars.map { scalar in
            switch scalar {
            case "'": #"'\''"#
            case "\"": #"\""#
            default: String(scalar)
            }
        }
        return "command=\"'\(path.joined())'"
    }

    /// In the place of the owner's line, any other of its lines dropped, or at the end. A line of ours that comes last has a
    /// line break, so nothing the user appends joins it.
    private func put(_ options: String, _ key: SSHPublicKey, _ comment: String, of owner: OwnLine.Owner) throws(AuthorizedKeysError) {
        // `OwnLine` would not find one with a very long type again.
        guard key.type == SSHPublicKey.ed25519 else { throw .wrongKeyType }
        try change(narrowsAlways: true) { lines throws(AuthorizedKeysError) in
            // In base64 an ed25519 key has one form only.
            let text = Data(key.blob.base64EncodedString().utf8)
            guard !lines.contains(where: { line in
                OwnLine(line)?.owner != owner && !Self.isTurnedOff(line) && line.firstRange(of: text) != nil
            }) else { throw .keyInUse }
            // An empty last one is what follows the file's last line break.
            let end = lines.last?.isEmpty == true ? lines.count - 1 : lines.count
            let place = lines.firstIndex { OwnLine($0)?.owner == owner } ?? end
            var kept = Self.dropping(lines) { $0.owner == owner }
            kept.insert(Data("\(options) \(key.line) \(comment)".utf8), at: place)
            return kept.last.flatMap(OwnLine.init) == nil ? kept : kept + [Data()]
        }
    }

    /// `lines` without those of ours that `isOver` names. The line break before a last one that had none of its own stays: it
    /// ends the user's line.
    private static func dropping(_ lines: [Data], where isOver: (OwnLine) -> Bool) -> [Data] {
        let isDropped = lines.map { OwnLine($0).map(isOver) ?? false }
        return zip(lines, isDropped).filter { !$0.1 }.map(\.0) + (isDropped.last == true ? [Data()] : [])
    }

    private static func isTurnedOff(_ line: Data) -> Bool {
        line.first { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") } == UInt8(ascii: "#")
    }

    // MARK: - The file

    private struct File: Equatable {
        /// Behind every link.
        let path: String
        /// `nil` when it is missing.
        let bytes: Data?

        var lines: [Data] { (bytes ?? Data()).split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) }
    }

    private func read() throws(AuthorizedKeysError) -> File {
        let url = home.appending(path: ".ssh/authorized_keys")
        guard case let .allowed(path) = LinkedFileRule.resolve(url, home: home) else { throw .linkOutside }
        switch LinkSafeRead.read(realPath: path, shownAs: url, home: home) {
        case .bytes(let bytes): return File(path: path, bytes: bytes)
        case .missing: return File(path: path, bytes: nil)
        case .refused: throw .unreadable
        }
    }

    /// Tried once more when the file changed meanwhile, from what it holds then. With `narrowsAlways`, `sshd` has to take the
    /// file afterwards even when no byte changes.
    private func change(narrowsAlways: Bool = false, _ edit: ([Data]) throws(AuthorizedKeysError) -> [Data]) throws(AuthorizedKeysError) {
        do throws(AuthorizedKeysError) {
            try changeOnce(narrowsAlways, edit)
        } catch {
            guard error == .changed else { throw error }
            try changeOnce(narrowsAlways, edit)
        }
    }

    private func changeOnce(_ narrowsAlways: Bool, _ edit: ([Data]) throws(AuthorizedKeysError) -> [Data]) throws(AuthorizedKeysError) {
        let file = try read()
        let bytes = Data(try edit(file.lines).joined(separator: [UInt8(ascii: "\n")]))
        let isChanged = bytes != file.bytes ?? Data()
        guard isChanged || narrowsAlways else { return }

        // `sshd` takes no key from a file or folder that others can write to; the other permissions are the user's. The folder is
        // the one the file really is in: behind a link to a file directly in the home folder, the home folder itself.
        let url = URL(filePath: file.path), folder = url.deletingLastPathComponent().path
        let mode = Self.mode(file.path) ?? 0o600
        guard Self.mode(folder) == nil ? mkdir(folder, 0o700) == 0 : Self.narrow(folder) else { throw .writeFailed }
        guard isChanged else {
            guard Self.narrow(file.path) else { throw .writeFailed }
            return
        }
        do {
            try PrivateFile.write(bytes, to: url) {
                guard try read() == file else { throw AuthorizedKeysError.changed }
            }
        } catch {
            throw error as? AuthorizedKeysError ?? .writeFailed
        }
        chmod(file.path, mode & ~0o022)
    }

    /// Takes from others the right to write to `path`; `false` when they keep it.
    private static func narrow(_ path: String) -> Bool {
        guard let mode = mode(path) else { return false }
        return mode & 0o022 == 0 || chmod(path, mode & ~0o022) == 0
    }

    private static func mode(_ path: String) -> mode_t? {
        var info = stat()
        return stat(path, &info) == 0 ? info.st_mode & 0o7777 : nil
    }
}

/// A key's line that Workdeck wrote, told by its comment, whatever else the user made of it.
private nonisolated struct OwnLine {
    enum Owner: Equatable {
        case mac(MacID)
        case invitation(String)
    }

    static let macMarker = "workdeck-mac:"
    static let invitationMarker = "workdeck-invitation:"

    let owner: Owner
    /// To be shown: the file may hold anything by now.
    let name: String
    /// The line up to its marker's end.
    let beforeName: Data
    /// A slice of the line, before the key; empty when there are none.
    let options: Data
    /// `nil` for one that `sshd` takes no key from either.
    let key: SSHPublicKey?

    var invitation: String? { if case let .invitation(id) = owner { id } else { nil } }

    /// Taken apart as `sshd` does it, so that no line it takes a key from is missed. A line turned off with `#` is the user's.
    init?(_ line: Data) {
        var rest = line.last == UInt8(ascii: "\r") ? line.dropLast() : line
        let first = rest.takeWord()
        guard first.first != UInt8(ascii: "#") else { return nil }
        // Every key starts so: the length of its type, in four bytes. It comes after the type, options before that.
        let start = Data("AAAA".utf8)
        var type = first, blob = rest.takeWord()
        let hasOptions = !blob.starts(with: start)
        if hasOptions { (type, blob) = (blob, rest.takeWord()) }
        guard blob.starts(with: start) else { return nil }
        options = hasOptions ? first : first.prefix(0)
        key = SSHPublicKey(line: String(decoding: type + Data(" ".utf8) + blob, as: UTF8.self))

        let marker = String(decoding: rest.takeWord(), as: UTF8.self)
        beforeName = line[..<rest.startIndex]
        name = MacName.clean(String(decoding: rest.dropFirst(), as: UTF8.self))
        if marker.hasPrefix(Self.macMarker), let id = MacID(String(marker.dropFirst(Self.macMarker.count))) {
            owner = .mac(id)
        } else if marker.hasPrefix(Self.invitationMarker), Self.isInvitation(String(marker.dropFirst(Self.invitationMarker.count))) {
            owner = .invitation(String(marker.dropFirst(Self.invitationMarker.count)))
        } else {
            return nil
        }
    }

    static func isInvitation(_ id: String) -> Bool {
        id.utf8.count == 16 && id.utf8.allSatisfy { "0123456789abcdef".utf8.contains($0) }
    }

    /// Those `add` writes, with any path that is quoted as `add` quotes it.
    func hasOurOptions(for id: MacID, _ key: SSHPublicKey) -> Bool {
        let form = /restrict,pty,command="'(?:[^'"]|'\\''|\\")*' remote --mac ([0-9a-f\-]+) --key ([A-Za-z0-9+\/:]+)"/.matchingSemantics(.unicodeScalar)
        guard let match = String(decoding: options, as: UTF8.self).wholeMatch(of: form) else { return false }
        return match.1 == id.text && match.2 == key.fingerprint
    }
}

private nonisolated extension Data {
    /// Takes the next word off the front, up to a space or tab outside quotes, where `\"` is no quote.
    mutating func takeWord() -> Data {
        func isBlank(_ byte: UInt8) -> Bool { byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") }
        self = drop(while: isBlank)
        var end = startIndex, isQuoted = false
        while end < endIndex, isQuoted || !isBlank(self[end]) {
            if self[end] == UInt8(ascii: "\\"), self[(end + 1)...].first == UInt8(ascii: "\"") {
                end += 1
            } else if self[end] == UInt8(ascii: "\"") {
                isQuoted.toggle()
            }
            end += 1
        }
        defer { self = self[end...] }
        return self[..<end]
    }
}
