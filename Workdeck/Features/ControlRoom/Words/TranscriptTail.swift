import Foundation

/// Reads a transcript's lines from its end backwards in chunks, within a byte limit. Nothing is decoded here and
/// nothing is kept; the file is only read.
nonisolated enum TranscriptTail {
    /// Calls `visit` with each complete line, newest first, skipping empty ones. Stops when `visit` returns `false`,
    /// at the file's start, or after `maxBytes` have been read. A first piece cut by the limit is never visited; the
    /// last piece of the file may be half written, and `visit` must cope with a line that does not decode.
    static func scan(_ url: URL, maxBytes: Int, chunkBytes: Int = 256 << 10, visit: (Data) -> Bool) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        var carry = Data()
        var offset = size
        var read = 0
        while offset > 0, read < maxBytes {
            let length = min(UInt64(min(chunkBytes, maxBytes - read)), offset)
            offset -= length
            read += Int(length)
            guard (try? handle.seek(toOffset: offset)) != nil, let chunk = try? handle.read(upToCount: Int(length)) else { return }
            var buffer = chunk
            buffer.append(carry)
            var lines = buffer.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            // The first piece may be cut by the chunk; keep it for the next, earlier chunk unless this is the file's start.
            if offset > 0, let head = lines.first {
                carry = Data(head)
                lines.removeFirst()
            } else {
                carry = Data()
            }
            for line in lines.reversed() where !line.isEmpty {
                if !visit(Data(line)) { return }
            }
        }
    }
}
