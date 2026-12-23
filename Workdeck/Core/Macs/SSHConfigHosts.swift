import Foundation

/// The hosts of the user's SSH configuration to pick a Mac from (other Macs spec §5).
nonisolated enum SSHConfigHosts {
    /// The names after `Host`, without patterns, in the file's order and once each; those of included files at their place.
    /// 50 at most.
    static func read(_ file: URL, home: URL) -> [String] {
        var reading = Reading(home: home)
        reading.read(file.path, depth: 0)
        return reading.hosts
    }

    private nonisolated struct Reading {
        let home: URL
        var hosts: [String] = []
        /// A file read again has no new name, so a loop has an end.
        private var files: Set<String> = []

        init(home: URL) { self.home = home }

        /// As deep as `ssh` goes, which gives up beyond.
        mutating func read(_ path: String, depth: Int) {
            let file = URL(filePath: path).resolvingSymlinksInPath()
            // A pattern may match anything: opening a pipe would wait for its writer.
            guard depth <= 16, files.insert(file.path).inserted,
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let data = try? Data(contentsOf: file) else { return }
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let (keyword, values) = SSHConfigHosts.words(line)
                switch keyword {
                case "host":
                    for name in values where !name.isEmpty && !name.contains(where: "*?!".contains) && !hosts.contains(name) {
                        hosts.append(name)
                    }
                case "include":
                    for path in values.flatMap(paths) { read(path, depth: depth + 1) }
                default: break
                }
                if hosts.count >= 50 {
                    hosts = Array(hosts.prefix(50))
                    return
                }
            }
        }

        private func paths(_ pattern: String) -> [String] {
            let path = if pattern.hasPrefix("~/") {
                home.path + pattern.dropFirst()
            } else {
                pattern.hasPrefix("/") ? pattern : "\(home.path)/.ssh/\(pattern)"
            }
            var found = glob_t()
            defer { globfree(&found) }
            guard glob(path, 0, nil, &found) == 0 else { return [] }
            return (0..<Int(found.gl_pathc)).compactMap { found.gl_pathv[$0].map { String(cString: $0) } }
        }
    }

    /// A line's keyword in lowercase and its values, as `ssh` reads them: a `=` may stand between, quotes keep spaces, a
    /// backslash a quote or a space, and `#` begins a comment.
    private static func words(_ line: Substring) -> (keyword: String, values: [String]) {
        let line = line.drop(while: \.isWhitespace)
        let keyword = line.prefix { !$0.isWhitespace && $0 != "=" && $0 != "\"" }
        var rest = line[keyword.endIndex...].drop(while: \.isWhitespace)
        if rest.first == "=" { rest = rest.dropFirst() }
        var values: [String] = []
        var value: String?
        var quote: Character?
        while let character = rest.popFirst() {
            if character == "\\", let next = rest.first, "\\\"'".contains(next) || (next == " " && quote == nil) {
                value = (value ?? "") + String(rest.removeFirst())
            } else if character == quote {
                quote = nil
            } else if quote == nil, character == "\"" || character == "'" {
                quote = character
                value = value ?? ""
            } else if quote == nil, character.isWhitespace {
                if let value { values.append(value) }
                value = nil
            } else if quote == nil, value == nil, character == "#" {
                break
            } else {
                value = (value ?? "") + String(character)
            }
        }
        if let value { values.append(value) }
        return (keyword.lowercased(), values)
    }
}
