import Foundation

/// Where a Mac may answer: `host`, `host:port` or `[v6]:port`, port 22 without one. Typed by the user or told by another Mac,
/// so nothing gets through that `ssh`, its configuration or a shell could read as more than a name. Capitals stay, as a `Host` of
/// the user's configuration is found only with them, but they make no other address.
nonisolated struct SSHAddress: RawRepresentable, Hashable, Codable, Sendable {
    let host: String
    let port: Int

    init?(_ text: String) {
        var host = text[...], port = "22"[...]
        if text.hasPrefix("[") {
            guard let end = text.range(of: "]:") else { return nil }
            (host, port) = (text[..<end.lowerBound].dropFirst(), text[end.upperBound...])
        } else if let colon = text.firstIndex(of: ":"), colon == text.lastIndex(of: ":") {
            // More than one is an IPv6 address by itself.
            (host, port) = (text[..<colon], text[colon...].dropFirst())
        }
        guard text.utf8.count <= 255, String(host).isPlain(with: ".-:%_"),
              port.allSatisfy({ ("0"..."9").contains($0) }), let number = UInt16(port), number > 0 else { return nil }
        self.host = String(host)
        self.port = Int(number)
    }

    static func == (a: Self, b: Self) -> Bool { a.port == b.port && a.host.lowercased() == b.host.lowercased() }

    func hash(into hasher: inout Hasher) {
        hasher.combine(host.lowercased())
        hasher.combine(port)
    }

    /// `host` alone with port 22, else the form that `init` reads.
    var text: String { port == 22 ? host : host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }

    var rawValue: String { text }
    init?(rawValue: String) { self.init(rawValue) }

    /// `user@host`, or a host alone.
    static func login(_ text: String) -> (user: String?, address: SSHAddress)? {
        guard let at = text.firstIndex(of: "@") else { return SSHAddress(text).map { (nil, $0) } }
        let user = String(text[..<at])
        guard isUser(user), let address = SSHAddress(String(text[text.index(after: at)...])) else { return nil }
        return (user, address)
    }

    static func isUser(_ text: String) -> Bool { text.utf8.count <= 255 && text.isPlain(with: "._-") }
}

nonisolated extension String {
    /// Only ASCII letters, digits and `others`, at least one of them, and no option of a command: those start with `-`.
    func isPlain(with others: String) -> Bool {
        !isEmpty && !hasPrefix("-") && unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "a"..."z", "A"..."Z", "0"..."9": true
            default: others.unicodeScalars.contains(scalar)
            }
        }
    }
}
