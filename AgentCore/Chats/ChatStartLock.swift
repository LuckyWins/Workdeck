import Darwin
import Foundation
import Synchronization

/// One start of a chat at a time, across processes: two `claude` that write one transcript would spoil it, and for a second or
/// two after its start a new one has not told of itself. Control Room and `workdeck resume` take a chat's lock before their
/// last look whether it runs, and keep it until others can see that it does.
///
/// A lock is `flock` on a file named by the chat's ID in the support folder: the system lets go of it when the process ends,
/// however it ends, so a crash holds nobody up. The file is empty and goes with the lock.
nonisolated struct ChatStartLocks: Sendable {
    let folder: URL

    nonisolated enum Taken: Sendable {
        case taken(ChatStartLock)
        /// Another start of the chat has it.
        case busy
        /// There can be no lock here (the folder cannot be made, the ID is no file's name): the caller goes on without, as a
        /// chat that cannot be opened at all would be worse.
        case unavailable
    }

    init(folder: URL) {
        self.folder = folder
    }

    init(supportDirectory: URL) {
        self.init(folder: supportDirectory.appending(path: "chat-starts", directoryHint: .isDirectory))
    }

    /// Never waits.
    func take(_ id: String) -> Taken {
        guard let name = WorkdeckTmux.sessionName(forChat: id) else { return .unavailable }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = folder.appending(path: "\(name).lock").path(percentEncoded: false)
        // Again only when the one that had it removed the file in between; a few such in a row are no chance.
        for _ in 0..<20 {
            // Never a program's that is started meanwhile: it would keep the lock for as long as it runs.
            let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { return .unavailable }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                let isBusy = errno == EWOULDBLOCK
                close(descriptor)
                return isBusy ? .busy : .unavailable
            }
            if Self.isFile(descriptor, at: path) { return .taken(ChatStartLock(descriptor: descriptor, path: path)) }
            close(descriptor)
        }
        return .unavailable
    }

    /// Whether the file that is open is still the one everybody else finds at `path`.
    private static func isFile(_ descriptor: Int32, at path: String) -> Bool {
        var (opened, found) = (stat(), stat())
        return fstat(descriptor, &opened) == 0 && lstat(path, &found) == 0
            && opened.st_ino == found.st_ino && opened.st_dev == found.st_dev
    }
}

/// A chat's lock (`ChatStartLocks`), given back by `release` or with its last reference.
nonisolated final class ChatStartLock: Sendable {
    private let descriptor: Mutex<Int32?>
    private let path: String

    fileprivate init(descriptor: Int32, path: String) {
        self.descriptor = Mutex(descriptor)
        self.path = path
    }

    deinit { release() }

    func release() {
        descriptor.withLock { descriptor in
            guard let open = descriptor else { return }
            // Removed first: after it is closed the file may be another's lock.
            unlink(path)
            close(open)
            descriptor = nil
        }
    }

    /// Gives it back by itself, also while the caller's thread waits for a program it runs.
    func release(after delay: Duration) {
        let seconds = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { self.release() }
    }
}
