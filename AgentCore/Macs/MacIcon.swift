import Foundation

/// The small picture of a Mac beside its short name (spec "Clear which Mac", §1; artboard 0X⁗).
nonisolated enum MacIcon: String, CaseIterable, Sendable {
    case display, macBook, mini, studio

    var symbol: String {
        switch self {
        case .display: "display"
        case .macBook: "laptopcomputer"
        case .mini: "macmini"
        case .studio: "macstudio"
        }
    }

    var title: String {
        switch self {
        case .display: "Display"
        case .macBook: "MacBook"
        case .mini: "Mac mini"
        case .studio: "Mac Studio"
        }
    }

    /// By the computer's own name: "Mac mini — sam.rivers" is a mini, "Attic" a display.
    static func suggested(_ computerName: String) -> MacIcon {
        let name = MacName.clean(computerName).lowercased()
        if name.contains("macbook") { return .macBook }
        let words = Set(name.split { !$0.isLetter })
        return words.contains("mini") ? .mini : words.contains("studio") ? .studio : .display
    }
}
