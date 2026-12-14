import Foundation

/// The app link's rule for symbolic links (CLI settings spec §6.3): Workdeck may hold privacy grants (TCC) that the
/// command does not, so for the command's requests a link is followed only when its target is inside the home folder
/// and outside the folders macOS protects. Checked before anything is read; the Settings window follows links as before.
nonisolated enum LinkedFileRule {
    /// The folders macOS protects, relative to the home folder.
    static let protectedFolders = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage"]

    /// More links than macOS itself follows in one path (32): a path past this fails in macOS before anything is read.
    static let maxLinks = 64

    /// `nil` when every symbolic link on the way to `url`, its folders' as well as its own, stays inside `home` and
    /// outside the protected folders; else the text the command shows. Only links are read: nothing in a folder the
    /// rule refuses, and nothing past a refused link.
    static func refusal(for url: URL, home: URL) -> String? {
        let homePath = home.path
        let realHome: String
        switch walk(homePath, allows: { _ in true }) {
        case .reached(let path): realHome = path
        case .stopped, .tooManyLinks: realHome = homePath
        }
        // Not standardized: after a link, `..` leads up from the link's target, as macOS follows it.
        let components = url.path.split(separator: "/").map(String.init)
        let walked = walk(url.path) { candidate in
            if contains(realHome, candidate) {
                return protectedFolder(of: candidate, realHome: realHome) == nil
            }
            // On the way down to the home folder, as its own path or as the system resolves it (`/var` → `/private/var`).
            return contains(candidate, homePath) || contains(candidate, realHome)
        }
        switch walked {
        case .tooManyLinks:
            return nil
        case let .stopped(candidate, origin):
            let link = "/" + components.prefix(origin + 1).joined(separator: "/")
            return text(link: displayPath(link, home: home), folder: folderName(candidate, realHome: realHome, home: home))
        case .reached(let path):
            guard !contains(realHome, path) else { return nil }
            return text(link: displayPath(url.path, home: home), folder: displayPath(path, home: home))
        }
    }

    /// `account-add` adds an existing `~/.claude-<name>` as it is: a link there is refused wherever it points.
    static func accountFolderRefusal(_ instance: ClaudeInstance, home: URL) -> String? {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: instance.directory.path)) != nil else { return nil }
        return "\(instance.displayPath(home: home)) is a link; add this account in Settings on this Mac."
    }

    /// "~/.claude/settings.json" for a path in `home`, else the path.
    static func displayPath(_ path: String, home: URL) -> String {
        let homePath = home.path
        if path == homePath {
            return "~"
        }
        guard path.hasPrefix(homePath + "/") else { return path }
        return "~" + path.dropFirst(homePath.count)
    }

    private static func text(link: String, folder: String) -> String {
        "\(link) links into \(folder), which macOS protects. Change it in Settings on this Mac."
    }

    /// "~/Documents" for a path in a protected folder, else the path where the walk left the home folder.
    private static func folderName(_ candidate: String, realHome: String, home: URL) -> String {
        if let folder = protectedFolder(of: candidate, realHome: realHome) {
            return "~/" + folder
        }
        return displayPath(candidate, home: home)
    }

    private static func protectedFolder(of path: String, realHome: String) -> String? {
        protectedFolders.first { contains(realHome + "/" + $0, path) }
    }

    /// `path` is `root` or inside it. Without regard to case: the Mac's volumes usually ignore it, so a link spelling
    /// `~/DOCUMENTS` reaches `~/Documents`.
    private static func contains(_ root: String, _ path: String) -> Bool {
        let root = root.lowercased()
        let path = path.lowercased()
        return path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    private enum Walk {
        /// Where the path really leads, every link replaced by its target.
        case reached(String)
        /// `allows` refused `candidate`, reached from the path's component at `origin`.
        case stopped(candidate: String, origin: Int)
        case tooManyLinks
    }

    /// Follows `path` one component at a time as macOS does, replacing each symbolic link by its target; a component
    /// that does not exist is kept as it is, since a write would create it there. Each place is shown to `allows`
    /// before it is looked at.
    private static func walk(_ path: String, allows: (String) -> Bool) -> Walk {
        // A stack, last component first: a link's target goes on top. Each part remembers the path's component it came
        // from, to name the link the user knows.
        var pending: [(name: String, origin: Int)] = path.split(separator: "/").enumerated().map { (String($0.element), $0.offset) }
        pending.reverse()
        var current = ""
        var links = 0
        while let part = pending.popLast() {
            switch part.name {
            case "", ".":
                continue
            case "..":
                current = String(current[..<(current.lastIndex(of: "/") ?? current.startIndex)])
                continue
            default:
                break
            }
            let candidate = current + "/" + part.name
            guard allows(candidate) else { return .stopped(candidate: candidate, origin: part.origin) }
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: candidate) else {
                current = candidate
                continue
            }
            links += 1
            guard links <= maxLinks else { return .tooManyLinks }
            if destination.hasPrefix("/") {
                current = ""
            }
            pending += destination.split(separator: "/").map { (name: String($0), origin: part.origin) }.reversed()
        }
        return .reached(current.isEmpty ? "/" : current)
    }
}
