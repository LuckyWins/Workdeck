import CryptoKit
import Foundation

/// Ties a confirmation from the command line to the diff it was shown, without sending the files back (CLI settings
/// spec §6.2).
nonisolated enum SettingsReviewDigest {
    /// Lowercase hex SHA-256 over each change's account, path, original bytes (empty when the file does not exist)
    /// and planned text, in order. Each field goes in as its 8-byte big-endian length, then its bytes, so two
    /// different plans never hash the same bytes.
    static func digest(_ changes: [SettingsChange]) -> String {
        var hasher = SHA256()
        for change in changes {
            for field in [Data(change.account.utf8), Data(change.url.path.utf8), change.original ?? Data(), Data(change.after.utf8)] {
                withUnsafeBytes(of: UInt64(field.count).bigEndian) { hasher.update(bufferPointer: $0) }
                hasher.update(data: field)
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
