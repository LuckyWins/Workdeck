import Foundation

/// A Mac's name where there is little room (spec "Clear which Mac", §1): the user's, else one made of the computer's own.
nonisolated enum MacShortName {
    /// In characters.
    static let limit = 12
    /// What a name of nothing but spaces gives.
    private static let none = "Mac"
    /// Twelve of the longest emoji fit.
    private static let maxScalars = 256

    /// "Mac mini — sam.rivers" and "Sam’s Mac mini" are "mini". The computer's name may be another Mac's word for itself.
    static func suggested(_ computerName: String) -> String {
        // macOS itself puts a no-break space before the dash in some languages.
        var name = String(MacName.clean(computerName).map { $0.isWhitespace ? " " : $0 }).trimmingCharacters(in: .whitespaces)
        if let end = [" — ", " - ", " ("].compactMap({ name.range(of: $0)?.lowerBound }).min() { name = String(name[..<end]) }
        if let owner = ["’s ", "'s "].compactMap({ name.range(of: $0)?.upperBound }).min() { name = String(name[owner...]) }
        let words = name.split(separator: " ")
        if words.count > 1, words[0].lowercased() == "mac", ["mini", "studio", "pro"].contains(words[1].lowercased()) {
            name = words.dropFirst().joined(separator: " ")
        }
        let short = clean(name)
        return short.isEmpty ? none : short
    }

    /// As the user typed it, in as many characters as there is room for; empty when nothing of it would show.
    static func clean(_ typed: String) -> String {
        let name = cut(MacName.clean(typed, limit: maxScalars).trimmingCharacters(in: .whitespacesAndNewlines), to: limit)
        return MacName.isUnseen(name) ? "" : name
    }

    /// Every one after the first of its name gets a number that no other has. Only for the screen.
    static func distinct(_ names: [String]) -> [String] {
        var (taken, seen) = (Set(names), Set<String>())
        return names.map { name in
            guard !seen.insert(name).inserted else { return name }
            var number = 2
            func numbered() -> String { cutByWord(name, to: limit - "\(number)".count - 1) + " \(number)" }
            while taken.contains(numbered()) { number += 1 }
            taken.insert(numbered())
            return numbered()
        }
    }

    /// A last word there is no room for goes whole: "MacBook 2", not "MacBook Pr 2". The first is cut.
    private static func cutByWord(_ name: String, to count: Int) -> String {
        let short = cut(name, to: count)
        guard let next = name.dropFirst(count).first, !next.isWhitespace, name.prefix(count).last?.isWhitespace == false,
              let space = short.lastIndex(where: \.isWhitespace) else { return short }
        return cut(String(short[..<space]), to: count)
    }

    private static func cut(_ name: String, to count: Int) -> String {
        String(name.prefix(count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
