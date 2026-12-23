import Foundation

/// Where a host of the user's `~/.ssh/config` is and how `ssh` gets there, asked of `ssh -G` (other Macs spec §4).
nonisolated struct SSHResolver: Sendable {
    let ssh: any SSHRunning
    /// `nil` reads the user's and the system's; tests give a file.
    let configuration: URL?

    /// `nil` when `ssh` cannot say, or not within `limit`.
    func route(_ host: String, within limit: Duration = .seconds(5)) async -> SSHRoute? {
        // After `--` a name is never an option.
        let arguments = (configuration.map { ["-F", $0.path] } ?? []) + ["-G", "--", host]
        guard let outcome = await ssh.run(arguments, limit: limit), outcome.status == 0 else { return nil }
        var values: [Substring: String] = [:]
        for line in outcome.output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            if parts.count == 2 { values[parts[0]] = String(parts[1]) }
        }
        guard let name = values["hostname"], let port = values["port"].flatMap({ Int($0) }), let user = values["user"] else { return nil }
        let way: SSHRoute.Way = if let jumps = values["proxyjump"] {
            .jumps(jumps.split(separator: ",").map(String.init))
        } else if let command = values["proxycommand"] {
            .command(command)
        } else {
            .direct
        }
        // An `ssh` that does not print them has the usual ones.
        let check = values["userknownhostsfile"].map { files in SSHRoute.KeyCheck(
            files: Self.files(files), systemFiles: Self.files(values["globalknownhostsfile"]),
            isStrict: values["stricthostkeychecking"] == "true", command: values["knownhostscommand"],
            revoked: values["revokedhostkeys"].flatMap { $0 == "none" ? nil : $0 }) }
        return SSHRoute(host: name, port: port, user: user, way: way, keyAlias: values["hostkeyalias"], keyCheck: check)
    }

    /// `ssh` prints them side by side without quotes. A space before a slash is taken for the end of one.
    private static func files(_ value: String?) -> [String] {
        guard let value, value != "none" else { return [] }
        return value.replacing(" /", with: "\n/").split(separator: "\n").map(String.init)
    }
}
