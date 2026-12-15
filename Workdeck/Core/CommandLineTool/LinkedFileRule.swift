import Foundation

/// The app link's rule for symbolic links (CLI settings spec §6.3): Workdeck may hold privacy grants (TCC) that the
/// command does not, so for the command's requests a link in the home folder is followed only when its target is
/// inside the home folder and outside the folders macOS protects. Checked before anything is read; what goes back to
/// the command is read again through the path the rule checked (`LinkSafeRead`). The Settings window follows links as
/// before.
nonisolated enum LinkedFileRule {
    /// The folders macOS protects, relative to the home folder: all of `~/Library`, which holds iCloud Drive, cloud
    /// storage, other apps' containers, Mail, Messages and Safari.
    static let protectedFolders = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Library"]

    /// The links macOS follows in one path. A path with more, or a loop, never shows where it ends, so it is not shown
    /// to stay in the home folder.
    static let maxLinks = 32

    enum Resolution: Equatable {
        /// Where the path really leads, every link replaced by its target, the system's above the home folder as well;
        /// a part that does not exist yet is kept as it is. Opening it without following any link (`LinkSafeRead`)
        /// reaches what the rule checked, or fails.
        case allowed(realPath: String)
        /// The text the command shows.
        case refused(String)
    }

    /// `nil` when every symbolic link in the home folder on the way to `url`, its folders' as well as its own, leads
    /// inside the home folder and outside the protected folders; else the text the command shows. Only where a link
    /// leads is checked: the path the app built may itself be in `~/Library`. Only links are read: nothing in a folder
    /// the rule refuses, and nothing past a refused link.
    static func refusal(for url: URL, home: URL) -> String? {
        guard case let .refused(text) = resolve(url, home: home) else { return nil }
        return text
    }

    /// The rule's walk of `url` (see `refusal(for:home:)`), with where it ends when the rule allows it.
    static func resolve(_ url: URL, home: URL) -> Resolution {
        let homePath = home.path
        var realHome = homePath
        if case let .reached(path) = walk(homePath, home: nil) {
            realHome = path
        }
        let checked = Home(path: homePath, real: realHome, protectedFolders: protectedFolders.compactMap { folder in
            FileID(path: realHome + "/" + folder).map { (name: folder, id: $0) }
        })
        // Not standardized: after a link, `..` leads up from the link's target, as macOS follows it.
        switch walk(url.path, home: checked) {
        case .reached(let path):
            return .allowed(realPath: path)
        case let .refused(origin, place):
            let link = displayPath("/" + url.path.split(separator: "/").prefix(origin + 1).joined(separator: "/"), home: home)
            switch place {
            case .protected(let folder):
                return .refused("\(link) links into ~/\(folder), which macOS protects. Change it in Settings on this Mac.")
            case .outside:
                return .refused("\(link) links outside your home folder. Change it in Settings on this Mac.")
            }
        }
    }

    /// `account-add` adds an existing `~/.claude-<name>` as it is: a link there is refused wherever it points.
    static func accountFolderRefusal(_ instance: ClaudeInstance, home: URL) -> String? {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: instance.directory.path)) != nil else { return nil }
        return accountFolderText(instance, home: home)
    }

    /// Why `account-add` does not take the `~/.claude-<name>` that is there.
    static func accountFolderText(_ instance: ClaudeInstance, home: URL) -> String {
        "\(instance.displayPath(home: home)) is a link; add this account in Settings on this Mac."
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

    /// The home folder as the walk checks a link's target against it.
    private struct Home {
        /// As given.
        let path: String
        /// With every link replaced by its target.
        let real: String
        /// Each of `protectedFolders` that exists, with what it is on disk.
        let protectedFolders: [(name: String, id: FileID)]
    }

    /// What a path is on disk: its volume and inode, the link itself for a symbolic link (`lstat`). The volume ignores
    /// case and folds more than `lowercased()` does (`~/Documentſ`, with a long s, is `~/Documents`), so only this
    /// shows which folder a spelling reaches.
    private struct FileID: Equatable {
        let device: dev_t
        let inode: ino_t

        init?(path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    private enum Place {
        /// One of `protectedFolders`.
        case protected(String)
        case outside
    }

    private enum Walk {
        /// Where the path really leads, every link replaced by its target.
        case reached(String)
        /// A link reached from the path's component at `origin` leads to `place`.
        case refused(origin: Int, Place)
    }

    private enum Step {
        /// `inTarget`: part of where a link in the home folder leads.
        case component(String, origin: Int, inTarget: Bool)
        /// Where a link in the home folder leads ends here.
        case targetEnd(origin: Int)
    }

    /// Follows `path` one component at a time as macOS does, replacing each symbolic link by its target; a component
    /// that does not exist is kept as it is, since a write would create it there. With `home`, each place in the
    /// target of a link in the home folder is checked before it is looked at, and so is where the target ends; the
    /// system's own links above the home folder (`/var` → `/private/var`) are followed as they are.
    private static func walk(_ path: String, home: Home?) -> Walk {
        // A stack, last component first: a link's target goes on top. Each part remembers the path's component it came
        // from, to name the link the user knows.
        var steps: [Step] = path.split(separator: "/").enumerated().map { .component(String($0.element), origin: $0.offset, inTarget: false) }
        steps.reverse()
        var current = ""
        var links = 0
        while let step = steps.popLast() {
            let name: String
            let origin: Int
            let inTarget: Bool
            switch step {
            case let .targetEnd(origin):
                if let home, !contains(home.real, current.isEmpty ? "/" : current) {
                    return .refused(origin: origin, .outside)
                }
                continue
            case let .component(part, partOrigin, partInTarget):
                (name, origin, inTarget) = (part, partOrigin, partInTarget)
            }
            switch name {
            case "", ".":
                continue
            case "..":
                current = String(current[..<(current.lastIndex(of: "/") ?? current.startIndex)])
                continue
            default:
                break
            }
            let candidate = current + "/" + name
            if let home, inTarget, let place = refusedPlace(candidate, home: home) {
                return .refused(origin: origin, place)
            }
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: candidate) else {
                current = candidate
                continue
            }
            links += 1
            guard links <= maxLinks else { return .refused(origin: origin, .outside) }
            if destination.hasPrefix("/") {
                current = ""
            }
            let isHomeLink = home.map { contains($0.real, candidate) } ?? false
            if isHomeLink {
                steps.append(.targetEnd(origin: origin))
            }
            steps += destination.split(separator: "/")
                .map { .component(String($0), origin: origin, inTarget: inTarget || isHomeLink) }
                .reversed()
        }
        return .reached(current.isEmpty ? "/" : current)
    }

    /// A place in a link's target: in a protected folder, or out of the home folder other than on the way down to it.
    /// In the home folder, the folder the place is in is compared with the protected ones by spelling, for a place that
    /// does not exist yet, and by what it is on disk, for any spelling the volume reaches them by.
    private static func refusedPlace(_ candidate: String, home: Home) -> Place? {
        if contains(home.real, candidate) {
            if let folder = protectedFolders.first(where: { contains(home.real + "/" + $0, candidate) }) {
                return .protected(folder)
            }
            let parts = candidate.split(separator: "/")
            let depth = home.real.split(separator: "/").count
            guard parts.count > depth, let id = FileID(path: "/" + parts.prefix(depth + 1).joined(separator: "/")) else {
                return nil
            }
            return home.protectedFolders.first { $0.id == id }.map { .protected($0.name) }
        }
        // On the way down to the home folder, as its own path or as the system resolves it (`/var` → `/private/var`).
        return contains(candidate, home.path) || contains(candidate, home.real) ? nil : .outside
    }

    /// `path` is `root` or inside it. Without regard to case: the Mac's volumes usually ignore it, so a link spelling
    /// `~/DOCUMENTS` reaches `~/Documents`. A spelling the volume folds further is caught by `FileID`.
    private static func contains(_ root: String, _ path: String) -> Bool {
        let root = root.lowercased()
        let path = path.lowercased()
        return path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }
}
