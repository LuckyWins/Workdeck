import Foundation

/// Reads a file for the app link without following any link the rule did not check (CLI settings spec §6.3, "Check,
/// then use"): `LinkedFileRule` walks the path and gives where it really leads, and that path is opened with
/// `O_NOFOLLOW_ANY`, so a link put in its way after the walk makes the open fail instead of reaching another file.
/// For the reads whose content goes back to the command: `review`'s files and `settings`' emails.
nonisolated enum LinkSafeRead {
    enum Outcome: Equatable {
        case bytes(Data)
        case missing
        /// The text the command shows: the rule's, or `changedText` when the path changed under the read.
        case refused(String)
    }

    /// `url` as the user knows it, read whole through the path the rule resolved.
    static func data(at url: URL, home: URL) -> Outcome {
        switch LinkedFileRule.resolve(url, home: home) {
        case .refused(let text):
            return .refused(text)
        case .allowed(let realPath):
            return read(realPath: realPath, shownAs: url, home: home)
        }
    }

    /// Why a read for the command gave up: what is at `url` changed while it was read.
    static func changedText(_ url: URL, home: URL) -> String {
        "\(LinkedFileRule.displayPath(url.path, home: home)) changed while Workdeck read it. Try again."
    }

    /// Opens `realPath` without following any link on it and reads it whole; only a regular file is read, and a named
    /// pipe is not waited for. A link on the path (`ELOOP`) or any other failure but a missing file is
    /// `changedText` for `url`.
    static func read(realPath: String, shownAs url: URL, home: URL) -> Outcome {
        let descriptor = open(realPath, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else {
            return errno == ENOENT ? .missing : .refused(changedText(url, home: home))
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            return .refused(changedText(url, home: home))
        }
        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count == 0 {
                return .bytes(data)
            }
            if count < 0 {
                if errno == EINTR {
                    continue
                }
                return .refused(changedText(url, home: home))
            }
            data.append(contentsOf: buffer[..<count])
        }
    }
}
