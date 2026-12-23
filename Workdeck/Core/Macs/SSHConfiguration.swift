import Foundation

/// How `ssh` gets to another Mac: one of its own addresses, or what `ssh` makes of a host of the user's configuration.
nonisolated struct SSHRoute: Equatable, Sendable {
    var host: String
    var port: Int
    var user: String
    var way: Way
    /// The name its key goes by in the user's `known_hosts`, when their configuration gives it one.
    var keyAlias: String?
    /// How the user's configuration has the Mac's key checked; `nil` when it was not asked.
    var keyCheck: KeyCheck?

    nonisolated struct KeyCheck: Equatable, Sendable {
        /// The user's `known_hosts` files, and the system's.
        var files: [String]
        var systemFiles: [String]
        /// A key that is not known is refused.
        var isStrict = false
        /// Their `KnownHostsCommand`, as `ssh` printed it.
        var command: String?
        /// Their `RevokedHostKeys`.
        var revoked: String?
    }

    nonisolated enum Way: Equatable, Sendable {
        case direct
        /// Each `user@host:port`, or as much of it as was given; the first is gone through first.
        case jumps([String])
        /// The user's own `ProxyCommand`, as `ssh` printed it.
        case command(String)
    }

    /// The names of the jump hosts on the way, for the user to read; `nil` without one.
    var through: String? {
        guard case .jumps(let jumps) = way else { return nil }
        return jumps.map { SSHConfiguration.jump($0)?.host ?? $0 }.joined(separator: ", ")
    }
}

/// The files `ssh` gets for the added Macs (other Macs spec §4). A Mac goes by its ID in both, whatever address it answers at.
nonisolated enum SSHConfiguration {
    /// Workdeck's key and no other, no forwarding, no agent and nothing of the user's own, for `ssh -F <file> <ID>`. `nil` for a
    /// value that `ssh`, or the shell it runs a `ProxyCommand` with, could read as more than itself.
    static func text(_ route: SSHRoute, id: MacID, folder: MacsFolder) -> String? {
        guard SSHAddress("[\(route.host)]:\(route.port)") != nil, SSHAddress.isUser(route.user),
              let key = quoted(folder.keyURL), let knownHosts = quoted(folder.knownHostsURL), let control = quoted(folder.controlURL(id))
        else { return nil }
        let proxy: String?
        switch route.way {
        case .direct: proxy = nil
        case .jumps(let jumps):
            guard let command = jumpCommand(jumps) else { return nil }
            proxy = command
        case .command(let command):
            // Quotes are the user's: `ssh` reads this value to the end of its line, as it is.
            guard !command.isEmpty, !command.hasControlCharacters else { return nil }
            proxy = command
        }
        // The jump's words come on the same pipe, and at ERROR `ssh` does not add its own when the jump ends: a key refused
        // by the jump would read as refused by the Mac (`SSHFailure`).
        return """
        Host \(id.text)
          HostName \(escaped(route.host))
          Port \(route.port)
          User \(route.user)
          IdentityFile \(key)
          IdentitiesOnly yes
          IdentityAgent none
          PreferredAuthentications publickey
          HostKeyAlias \(id.text)
          UserKnownHostsFile \(knownHosts)
          GlobalKnownHostsFile /dev/null
          StrictHostKeyChecking yes
          UpdateHostKeys no
          BatchMode yes
          ConnectTimeout 5
          ControlPath \(control)
          ControlPersist no
          ForwardAgent no
          ForwardX11 no
          ClearAllForwardings yes
          PermitLocalCommand no
          EscapeChar none
          Compression yes
          LogLevel \(proxy == nil ? "ERROR" : "INFO")

        """ + (proxy.map { "  ProxyCommand \($0)\n" } ?? "")
    }

    /// An `ssh` of its own with the user's configuration, since a `ProxyJump` in our file would go by our file. `ssh` hands it to
    /// a shell.
    static func jumpCommand(_ jumps: [String]) -> String? {
        let parsed = jumps.compactMap(jump)
        guard let last = parsed.last, parsed.count == jumps.count else { return nil }
        var parts = ["/usr/bin/ssh -oBatchMode=yes"]
        if jumps.count > 1 { parts.append("-J \(escaped(jumps.dropLast().joined(separator: ",")))") }
        if let user = last.user { parts.append("-l \(user)") }
        if let port = last.port { parts.append("-p \(port)") }
        return (parts + ["-W [%h]:%p \(escaped(last.host))"]).joined(separator: " ")
    }

    /// A user or port that was not given stays out: the user's configuration may have one for this host.
    static func jump(_ text: String) -> (user: String?, host: String, port: Int?)? {
        // `ssh -G` puts a numeric address without a port in brackets.
        let bracketed = text.hasSuffix("]")
        guard let (user, address) = SSHAddress.login(bracketed ? "\(text):22" : text) else { return nil }
        let hasPort = !bracketed && text != (user.map { "\($0)@" } ?? "") + address.host
        return (user, address.host, hasPort ? address.port : nil)
    }

    static func knownHosts(_ macs: [AddedMac]) -> String {
        macs.flatMap { mac in mac.hostKeys.map { "\(mac.id.text) \($0.line)\n" } }.joined()
    }

    /// A path as one value; `nil` when it holds what cannot be written there.
    static func quoted(_ url: URL) -> String? { quoted(url.path, hasTokens: true) }

    /// The system's `known_hosts` are named without tokens, so a `%` is one there.
    static func quoted(_ path: String, hasTokens: Bool) -> String? {
        guard !path.contains("\""), !hasTokens || !path.contains("${"), !path.hasControlCharacters else { return nil }
        return "\"\((hasTokens ? escaped(path) : path).replacing("\\", with: "\\\\"))\""
    }

    /// `%` starts a token of `ssh`'s.
    private static func escaped(_ text: String) -> String { text.replacing("%", with: "%%") }
}

private nonisolated extension String {
    var hasControlCharacters: Bool { unicodeScalars.contains { $0.properties.generalCategory == .control } }
}
