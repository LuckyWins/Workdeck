import Foundation

/// A chat's title and project folder, read with bounded reads (spec §5.2). Never stored or logged.
nonisolated enum TranscriptPeek {
    struct Peek: Equatable, Sendable {
        var title: String?
        var cwd: String?
    }

    static let window = 512 * 1024
    /// Claude Code appends the titles again as a chat goes on, but a long turn can write megabytes between them.
    static let titleSearchLimit = 16 * 1024 * 1024
    static let maxTitleLength = 80

    /// A kind of title line: `{"type":"ai-title","aiTitle":…}` or `{"type":"custom-title","customTitle":…}`.
    private nonisolated struct TitleKind {
        let type: String
        let key: String

        /// The type's name anywhere in a line: what `peek` looks for before decoding.
        var named: Data { Data(type.utf8) }
        /// The type as a JSON key and its value: inside a string value the quotes are escaped, so a prompt that
        /// quotes them cannot hold this.
        var keyed: [Data] { [#""type":"\#(type)""#, #""type": "\#(type)""#].map { Data($0.utf8) } }
    }

    private static let aiTitle = TitleKind(type: "ai-title", key: "aiTitle")
    private static let customTitle = TitleKind(type: "custom-title", key: "customTitle")
    private static let cwdMarker = Data("\"cwd\"".utf8)

    /// The newest title in the file's last `titleSearchLimit` bytes, read backwards `window` bytes at a time, else the
    /// newest in its first `window` bytes; the first `cwd` in its first `window` bytes, else in its last. A file that
    /// fits in the window is read once.
    static func peek(_ url: URL, window: Int = window, titleSearchLimit: Int = titleSearchLimit) -> Peek {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Peek() }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return Peek() }
        try? handle.seek(toOffset: 0)
        let headLines = lines((try? handle.read(upToCount: window)) ?? Data())
        var cwd = headLines.lazy.compactMap(cwd(in:)).first
        func newest(_ lines: [Data]) -> String? {
            newestTitle(in: lines, keyed: false, decode: decodeObject)
        }
        guard size > UInt64(window) else {
            return Peek(title: newest(headLines), cwd: cwd)
        }
        let title = newestTitleFromEnd(handle, size: size, window: window, titleSearchLimit: titleSearchLimit, newest: newest) { tail in
            cwd = cwd ?? tail.lazy.compactMap(cwd(in:)).first
        }
        return Peek(title: title ?? newest(headLines), cwd: cwd)
    }

    /// The title alone, found where `peek` finds it, for Control Room: a line is decoded only when it carries a title's
    /// `"type"` as a JSON key and value, so no other line (a prompt above all) is ever parsed, and no `cwd` is looked
    /// for. `decode` is for tests, which count what is decoded.
    static func title(
        _ url: URL, window: Int = window, titleSearchLimit: Int = titleSearchLimit,
        decode: (Data) -> [String: Any]? = decodeObject
    ) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        func newest(_ lines: [Data]) -> String? {
            newestTitle(in: lines, keyed: true, decode: decode)
        }
        if size > UInt64(window), let title = newestTitleFromEnd(handle, size: size, window: window, titleSearchLimit: titleSearchLimit, newest: newest, tail: { _ in }) {
            return title
        }
        try? handle.seek(toOffset: 0)
        return newest(lines((try? handle.read(upToCount: window)) ?? Data()))
    }

    static func decodeObject(_ line: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: line) as? [String: Any]
    }

    /// The newest title in the last `titleSearchLimit` bytes, read backwards a window at a time; `tail` gets the lines
    /// of the last window.
    private static func newestTitleFromEnd(
        _ handle: FileHandle, size: UInt64, window: Int, titleSearchLimit: Int,
        newest: ([Data]) -> String?, tail: ([Data]) -> Void
    ) -> String? {
        let floor = size - min(size, UInt64(titleSearchLimit))
        var end = size
        var title: String?
        while title == nil, end > floor {
            let start = max(floor, end - min(end, UInt64(window)))
            try? handle.seek(toOffset: start)
            var chunk = (try? handle.read(upToCount: Int(end - start))) ?? Data()
            let isTail = end == size
            // The chunk cuts its first line, which the next chunk reads whole; a line longer than the window is skipped.
            if start > 0 {
                guard let newline = chunk.firstIndex(of: UInt8(ascii: "\n")), chunk.index(after: newline) < chunk.endIndex else {
                    end = start
                    continue
                }
                end = start + UInt64(chunk.distance(from: chunk.startIndex, to: newline) + 1)
                chunk = chunk[chunk.index(after: newline)...]
            } else {
                end = 0
            }
            let chunkLines = lines(chunk)
            title = newest(chunkLines)
            if isTail {
                tail(chunkLines)
            }
        }
        return title
    }

    private static func lines(_ data: Data) -> [Data] {
        data.split(separator: UInt8(ascii: "\n")).map { Data($0) }
    }

    /// The newest title the user gave the chat, else the newest Claude Code generated: it keeps appending both.
    /// `keyed` decodes only lines that carry a title's type as a JSON key and value.
    private static func newestTitle(in lines: [Data], keyed: Bool, decode: (Data) -> [String: Any]?) -> String? {
        var newestAITitle: String?
        for line in lines.reversed() {
            if let title = title(in: line, kind: customTitle, keyed: keyed, decode: decode) {
                return title
            }
            newestAITitle = newestAITitle ?? title(in: line, kind: aiTitle, keyed: keyed, decode: decode)
        }
        return newestAITitle
    }

    private static func title(in line: Data, kind: TitleKind, keyed: Bool, decode: (Data) -> [String: Any]?) -> String? {
        let marked = keyed ? kind.keyed.contains { line.range(of: $0) != nil } : line.range(of: kind.named) != nil
        guard marked,
              let object = decode(line),
              object["type"] as? String == kind.type,
              let raw = object[kind.key] as? String else { return nil }
        let title = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !title.isEmpty else { return nil }
        return title.count > maxTitleLength ? String(title.prefix(maxTitleLength - 1)) + "…" : title
    }

    private static func cwd(in line: Data) -> String? {
        guard line.range(of: cwdMarker) != nil else { return nil }
        if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
            guard let cwd = object["cwd"] as? String, !cwd.isEmpty else { return nil }
            return cwd
        }
        return rawCWD(in: line)
    }

    private static let rawCWDMarker = Data(#""cwd":""#.utf8)

    /// The `cwd` string of a line the window cut, e.g. a first message with a pasted screenshot: Claude Code writes
    /// `cwd` before `message`, so the value is usually complete even when the line is not.
    private static func rawCWD(in line: Data) -> String? {
        guard let marker = line.range(of: rawCWDMarker) else { return nil }
        var index = marker.upperBound
        var escaped = false
        while index < line.endIndex {
            let byte = line[index]
            if escaped {
                escaped = false
            } else if byte == UInt8(ascii: "\\") {
                escaped = true
            } else if byte == UInt8(ascii: "\"") {
                let quoted = Data("\"".utf8) + line[marker.upperBound..<index] + Data("\"".utf8)
                guard let cwd = try? JSONSerialization.jsonObject(with: quoted, options: .fragmentsAllowed) as? String,
                      !cwd.isEmpty else { return nil }
                return cwd
            }
            index = line.index(after: index)
        }
        return nil
    }
}
