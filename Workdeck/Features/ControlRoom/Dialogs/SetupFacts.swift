import Foundation

/// Whether the user of this Mac may sign in to it through Remote Login.
nonisolated enum RemoteLoginAccess: Equatable, Sendable {
    case off, notAllowed, allowed, unknown
}

/// What the setup check reads of this Mac besides Workdeck's own state. Nothing here changes anything.
nonisolated protocol SetupFactsReading: Sendable {
    /// `isOn` as `VisitorsController` knows it.
    func remoteLogin(isOn: Bool?) async -> RemoteLoginAccess
    /// Homebrew's command; `nil` without it.
    func brew() -> String?
    /// Codex was used on this Mac.
    func hasCodex() -> Bool
}

nonisolated struct SystemSetupFacts: SetupFactsReading {
    /// Those Remote Login lets in, while it does not let in every user: macOS has no such group then.
    static let group = "com.apple.access_ssh"
    static let limit: Duration = .seconds(5)

    let userName: String
    var home = FileManager.default.homeDirectoryForCurrentUser
    var isExecutable: @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    /// Runs `dseditgroup`; it only looks here.
    var directory: any SSHRunning = SystemSSH(program: URL(filePath: "/usr/sbin/dseditgroup"))

    func remoteLogin(isOn: Bool?) async -> RemoteLoginAccess {
        guard let isOn else { return .unknown }
        guard isOn else { return .off }
        // Groups within the group count too, which is why macOS is asked and the group's list not read.
        guard let answer = await directory.run(["-o", "checkmember", "-m", userName, Self.group], limit: Self.limit) else { return .unknown }
        switch answer.status {
        case 0: return .allowed
        case 67: return .notAllowed
        // The same status as for a user it does not find, so by its words.
        case 64 where answer.errors.contains("Group not found"): return .allowed
        default: return .unknown
        }
    }

    func brew() -> String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: isExecutable)
    }

    func hasCodex() -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: home.appending(path: ".codex").path, isDirectory: &isFolder) && isFolder.boolValue
    }
}
