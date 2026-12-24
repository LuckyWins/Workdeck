import Foundation

/// What the running programs are called, worked out once a file: taking the paths of some 400 processes apart at each
/// reading took 30 ms (load bar spec §3).
nonisolated struct LoadNames: Sendable, LoadUntold {
    struct Program: Hashable, Sendable, LoadUntold {
        let owner: LoadOwner
        var isFromBuild = false
    }

    struct Name: Sendable, LoadUntold {
        let file: String
        /// The outermost app the file is in, else the file.
        let program: Program
    }

    private var names: [String: Name] = [:]

    var count: Int { names.count }

    /// The names of these, and of no file that none of them has.
    mutating func read(_ processes: [LoadProcess]) {
        var known: [String: Name] = [:]
        for file in Set(processes.compactMap(\.file)) { known[file] = names[file] ?? Self.name(file) }
        names = known
    }

    func of(_ file: String?) -> Name? { file.flatMap { names[$0] } }

    private static func name(_ path: String) -> Name {
        let parts = path.split(separator: "/")
        // Of a file that is only a version, as Claude Code's `claude/versions/2.1.357`, the folder's that holds the versions.
        let named = parts.last { $0 != "versions" && !isVersion($0) }
        let file = (named ?? parts.last).map(String.init) ?? path
        guard let app = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return Name(file: file, program: Program(owner: .program(file))) }
        let folder = "/" + parts[..<app].joined(separator: "/") + "/"
        return Name(file: file, program: Program(owner: .program(String(parts[app].dropLast(4))),
                                                 isFromBuild: folder.contains("/DerivedData/") || folder.contains("/Build/Products/")))
    }

    private static func isVersion(_ name: Substring) -> Bool {
        name.first?.isNumber == true && name.wholeMatch(of: /\d+(\.\d+)+(-[\w.]+)?/) != nil
    }
}
