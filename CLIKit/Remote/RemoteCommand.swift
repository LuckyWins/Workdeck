import Foundation

/// What another Mac may have done on this one (other Macs spec §4, §5). `sshd` runs `workdeck remote` with the arguments its key's
/// line has. What that Mac asked for, its wish, comes beside them: it is compared as a whole with what is listed here and used
/// for nothing else, but for the session's name in `attach`.
nonisolated enum RemoteCommand: Equatable, Sendable {
    /// Its link; `key` is the fingerprint of the key that opened the connection. Only Try Now there starts Workdeck here:
    /// whoever quit it meant it.
    case link(MacID, key: String, startsApp: Bool)
    /// The terminal of a chat in Workdeck's tmux. The session's name is all that is taken from the other Mac's words.
    case attach(MacID, key: String, session: String)
    /// Letting its key in: it came by this invitation, or, without one, as someone who signed in to this Mac.
    case pair(invitation: String?)

    /// `arguments` are those after `remote`; `nil` for anything that is not listed.
    static func read(arguments: [String], wish: String?) -> RemoteCommand? {
        if arguments == ["pair"] { return .pair(invitation: nil) }
        if arguments.count == 2, arguments[0] == "--invitation", isInvitation(arguments[1]), wish == "pair" {
            return .pair(invitation: arguments[1])
        }
        guard arguments.count == 4, arguments[0] == "--mac", let id = MacID(arguments[1]),
              arguments[2] == "--key", SSHPublicKey.isFingerprint(arguments[3]) else { return nil }
        switch wish {
        case "link": return .link(id, key: arguments[3], startsApp: false)
        case "link start": return .link(id, key: arguments[3], startsApp: true)
        default: return session(in: wish).map { .attach(id, key: arguments[3], session: $0) }
        }
    }

    /// `attach <session>`: one space, and a name as `workdeck attach` takes it.
    private static func session(in wish: String?) -> String? {
        guard let wish, wish.hasPrefix("attach ") else { return nil }
        let name = String(wish.dropFirst(7))
        return WorkdeckTmux.sessionName(forChat: name) == name ? name : nil
    }

    /// 16 hex digits, as the key's line has them.
    private static func isInvitation(_ id: String) -> Bool {
        id.utf8.count == 16 && id.utf8.allSatisfy { "0123456789abcdef".utf8.contains($0) }
    }
}
