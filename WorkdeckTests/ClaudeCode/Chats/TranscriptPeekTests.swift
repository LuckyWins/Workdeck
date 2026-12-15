import Foundation
import Testing
@testable import Workdeck

struct TranscriptPeekTests {
    let root = makeTemporaryDirectory()

    private func line(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)! + "\n"
    }

    private func title(_ text: String) -> String { line(["type": "ai-title", "aiTitle": text, "sessionId": "s"]) }
    private func renamed(_ text: String) -> String { line(["type": "custom-title", "customTitle": text, "sessionId": "s"]) }
    private func user(cwd: String) -> String { line(["type": "user", "cwd": cwd]) }
    private func filler(_ bytes: Int) -> String { line(["type": "assistant", "text": String(repeating: "x", count: bytes)]) }

    private func write(_ text: String) throws -> URL {
        let url = root.appending(path: "\(UUID().uuidString).jsonl")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func smallFileUsesTheLastTitleAndFirstCwd() throws {
        let url = try write(user(cwd: "/p/A") + title("First") + user(cwd: "/p/B") + title("Second"))
        #expect(TranscriptPeek.peek(url) == TranscriptPeek.Peek(title: "Second", cwd: "/p/A"))
    }

    @Test func largeFileTakesTheTitleFromTheEnd() throws {
        let url = try write(user(cwd: "/p/A") + title("Old") + filler(3000) + title("New") + filler(100))
        #expect(TranscriptPeek.peek(url, window: 1024) == TranscriptPeek.Peek(title: "New", cwd: "/p/A"))
    }

    @Test func titleOnlyAtTheStartIsUsed() throws {
        let url = try write(title("Early") + user(cwd: "/p/A") + filler(3000))
        #expect(TranscriptPeek.peek(url, window: 1024).title == "Early")
    }

    @Test func titlesBeyondTheSearchLimitAreNotRead() throws {
        let url = try write(filler(3000) + title("Middle") + filler(3000))
        #expect(TranscriptPeek.peek(url, window: 1024, titleSearchLimit: 2048) == TranscriptPeek.Peek())
    }

    @Test func aRenameWinsOverTheAITitleWrittenAfterIt() throws {
        // Claude Code appends `custom-title` and then `ai-title` each time it updates a renamed chat.
        let url = try write(title("Auto") + renamed("Renamed") + title("Auto again"))
        #expect(TranscriptPeek.peek(url).title == "Renamed")
    }

    @Test func aRenameAtTheEndOfALargeFileWins() throws {
        let url = try write(user(cwd: "/p/A") + title("Old") + filler(3000) + renamed("Renamed") + title("Auto") + filler(100))
        #expect(TranscriptPeek.peek(url, window: 1024) == TranscriptPeek.Peek(title: "Renamed", cwd: "/p/A"))
    }

    @Test func aRenameAtTheStartOfALargeFileWins() throws {
        let url = try write(renamed("Early") + title("Auto") + user(cwd: "/p/A") + filler(3000))
        #expect(TranscriptPeek.peek(url, window: 1024).title == "Early")
    }

    @Test func anEmptyRenameIsIgnored() throws {
        let url = try write(title("Auto") + renamed("  \n"))
        #expect(TranscriptPeek.peek(url).title == "Auto")
    }

    @Test func titlesAreSearchedBackwardsPastTheLastWindow() throws {
        // A long turn: more than a window of output since Claude Code last appended the titles.
        let output = String(repeating: filler(300), count: 10)
        let url = try write(user(cwd: "/p/A") + title("First") + filler(3000) + renamed("Renamed") + title("Auto") + output)
        #expect(TranscriptPeek.peek(url, window: 1024) == TranscriptPeek.Peek(title: "Renamed", cwd: "/p/A"))
    }

    @Test func titlesAreFoundBeforeLinesLongerThanTheWindow() throws {
        let url = try write(filler(3000) + title("Middle") + filler(3000))
        #expect(TranscriptPeek.peek(url, window: 1024).title == "Middle")
    }

    @Test func longTitlesAreShortenedAndWhitespaceCollapsed() throws {
        let url = try write(title("Fix\n  the   " + String(repeating: "a", count: 100)))
        let title = try #require(TranscriptPeek.peek(url).title)
        #expect(title.count == 80)
        #expect(title.hasPrefix("Fix the aaa"))
        #expect(title.hasSuffix("…"))
    }

    @Test func cwdIsFoundInAFirstLineLargerThanTheWindow() throws {
        // A first message with a pasted screenshot: Claude Code writes `cwd` before `message`.
        let first = #"{"parentUuid":null,"cwd":"/p/My \"App\"","type":"user","message":{"content":""# + String(repeating: "A", count: 3000) + #""}}"# + "\n"
        let url = try write(first + title("Shot"))
        #expect(TranscriptPeek.peek(url, window: 1024) == TranscriptPeek.Peek(title: "Shot", cwd: #"/p/My "App""#))
    }

    @Test func cwdFallsBackToTheEndOfTheFile() throws {
        let url = try write(filler(3000) + user(cwd: "/p/Late") + filler(100))
        #expect(TranscriptPeek.peek(url, window: 1024).cwd == "/p/Late")
    }

    // MARK: The title alone (Control Room)

    /// A prompt that names both title kinds, quoted as JSON and as words.
    private func trickyPrompt(cwd: String = "/p/A") -> String {
        line(["type": "user", "cwd": cwd, "message": ["role": "user", "content": #"set "type":"ai-title" and {"type": "custom-title"}, ai-title custom-title"#]])
    }

    @Test func theTitleAloneDecodesOnlyTitleLines() throws {
        var decoded: [String] = []
        func decode(_ line: Data) -> [String: Any]? {
            decoded.append(String(decoding: line, as: UTF8.self))
            return TranscriptPeek.decodeObject(line)
        }
        let small = try write(trickyPrompt() + title("First") + trickyPrompt() + renamed("Renamed") + title("Auto"))
        #expect(TranscriptPeek.title(small, decode: decode) == "Renamed")
        // A large file: from the end, then the head's window.
        let large = try write(trickyPrompt() + renamed("Early") + filler(3000) + trickyPrompt() + filler(100))
        #expect(TranscriptPeek.title(large, window: 1024, decode: decode) == "Early")
        let fromEnd = try write(trickyPrompt() + title("Old") + filler(3000) + title("New") + trickyPrompt())
        #expect(TranscriptPeek.title(fromEnd, window: 1024, decode: decode) == "New")
        #expect(!decoded.isEmpty)
        #expect(decoded.allSatisfy { !$0.contains(#""type":"user""#) }, "a prompt was decoded")
        // `peek` itself, for the Chats window, is as it was: it decodes the first prompt for its `cwd`.
        #expect(TranscriptPeek.peek(small) == TranscriptPeek.Peek(title: "Renamed", cwd: "/p/A"))
    }

    @Test func theTitleAloneMatchesPeeksTitle() throws {
        let files = [
            user(cwd: "/p/A") + title("Old") + filler(3000) + title("New") + filler(100),
            title("Early") + user(cwd: "/p/A") + filler(3000),
            user(cwd: "/p/A") + title("First") + filler(3000) + renamed("Renamed") + title("Auto") + String(repeating: filler(300), count: 10),
            filler(3000) + title("Middle") + filler(3000),
            title("Auto") + renamed("  \n"),
        ]
        for text in files {
            let url = try write(text)
            #expect(TranscriptPeek.title(url, window: 1024) == TranscriptPeek.peek(url, window: 1024).title)
        }
        #expect(TranscriptPeek.title(root.appending(path: "missing.jsonl")) == nil)
    }

    @Test func malformedLinesAndMissingFilesGiveNothing() throws {
        let url = try write("not json\n{\"type\":\"ai-title\"\n")
        #expect(TranscriptPeek.peek(url) == TranscriptPeek.Peek())
        #expect(TranscriptPeek.peek(root.appending(path: "missing.jsonl")) == TranscriptPeek.Peek())
    }
}
