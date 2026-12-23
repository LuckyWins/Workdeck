import Foundation

/// A file for this user's eyes only.
nonisolated enum PrivateFile {
    /// Writes a temporary file created with mode 0600, then renames it over `url`: no moment with a wider mode.
    /// `beforeRename` is the last look: when it throws, `url` stays as it is.
    static func write(_ data: Data, to url: URL, beforeRename: () throws -> Void = {}) throws {
        let temporary = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            // On the disk before the name is: a Mac that loses power never finds the file empty.
            try handle.synchronize()
            try handle.close()
            try beforeRename()
            guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }
}
