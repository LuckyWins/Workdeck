import Foundation

nonisolated enum CommandLineToolLinkStatus: Equatable {
    case installed
    case missing
    /// A link into another copy of Workdeck (the path it points to).
    case otherCopy(String)
    /// Something at the link's path that is not a link into a Workdeck.
    case foreignFile
    /// The app runs from a randomized App Translocation path; a link into it would break.
    case translocated
}

nonisolated struct CommandLineToolLinkError: LocalizedError, Equatable {
    var message: String
    var errorDescription: String? { message }
}

/// The symbolic link `~/.local/bin/workdeck` to the `workdeck` command embedded in the app.
nonisolated struct CommandLineToolLink {
    let linkURL: URL
    let toolURL: URL

    static func standard(home: URL, bundle: Bundle) -> CommandLineToolLink {
        CommandLineToolLink(
            linkURL: home.appending(path: ".local/bin/workdeck"),
            toolURL: bundle.bundleURL.appending(path: "Contents/Helpers/workdeck")
        )
    }

    /// Whether an app's file is where macOS runs an app that was not moved yet: gone once it quits.
    static func isTranslocated(_ file: URL) -> Bool { file.path.contains("/AppTranslocation/") }

    private var isTranslocated: Bool { Self.isTranslocated(toolURL) }

    func status() -> CommandLineToolLinkStatus {
        let manager = FileManager.default
        guard let attributes = try? manager.attributesOfItem(atPath: linkURL.path) else {
            return isTranslocated ? .translocated : .missing
        }
        guard attributes[.type] as? FileAttributeType == .typeSymbolicLink,
              let destination = try? manager.destinationOfSymbolicLink(atPath: linkURL.path) else { return .foreignFile }
        let target = destination.hasPrefix("/")
            ? destination
            : linkURL.deletingLastPathComponent().appending(path: destination).standardizedFileURL.path
        if target == toolURL.path { return .installed }
        if target.hasSuffix("/Contents/Helpers/workdeck") { return isTranslocated ? .translocated : .otherCopy(target) }
        return .foreignFile
    }

    /// Creates the folder and the link, or points a link into another copy here. Never replaces anything else.
    func install() throws {
        let manager = FileManager.default
        switch status() {
        case .installed:
            return
        case .foreignFile:
            throw CommandLineToolLinkError(message: "\(linkURL.path) is not Workdeck's; it was left as it is.")
        case .translocated:
            throw CommandLineToolLinkError(message: "Move Workdeck to Applications first.")
        case .missing:
            break
        case .otherCopy:
            try manager.removeItem(at: linkURL)
        }
        try manager.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: linkURL, withDestinationURL: toolURL)
    }
}
