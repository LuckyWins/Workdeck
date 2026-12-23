import Foundation

/// What another Mac may have done on this one (other Macs spec §4, §5). `sshd` runs `workdeck remote` with the arguments its key's
/// line has. What that Mac asked for, its wish, comes beside them: it is compared as a whole with what is listed here and used
/// for nothing else.
nonisolated enum RemoteCommand: Equatable, Sendable {
    /// Its link. Only Try Now there starts Workdeck here: whoever quit it meant it.
    case link(MacID, startsApp: Bool)
    /// Letting its key in: it came by this invitation, or, without one, as someone who signed in to this Mac.
    case pair(invitation: String?)

    /// `arguments` are those after `remote`; `nil` for anything that is not listed.
    static func read(arguments: [String], wish: String?) -> RemoteCommand? {
        if arguments == ["pair"] { return .pair(invitation: nil) }
        guard arguments.count == 2 else { return nil }
        switch (arguments[0], wish) {
        case ("--mac", "link"): return MacID(arguments[1]).map { .link($0, startsApp: false) }
        case ("--mac", "link start"): return MacID(arguments[1]).map { .link($0, startsApp: true) }
        case ("--invitation", "pair") where isInvitation(arguments[1]): return .pair(invitation: arguments[1])
        default: return nil
        }
    }

    /// 16 hex digits, as the key's line has them.
    private static func isInvitation(_ id: String) -> Bool {
        id.utf8.count == 16 && id.utf8.allSatisfy { "0123456789abcdef".utf8.contains($0) }
    }
}
