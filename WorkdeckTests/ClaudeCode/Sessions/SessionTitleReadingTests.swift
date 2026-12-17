import Foundation
import Synchronization
import Testing
@testable import Workdeck

struct SessionTitleReadingTests {
    let root = makeTemporaryDirectory()

    private func line(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)! + "\n"
    }

    private func transcript(_ id: String, _ text: String) throws -> URL {
        let folder = root.appending(path: "projects/-p")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "\(id).jsonl")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private var projects: URL { root.appending(path: "projects") }

    @Test func cleanMakesOneLineAndDropsEmptyTitles() {
        #expect(SessionTitleText.clean("Fix the\nnotch\tflash") == "Fix the notch flash")
        #expect(SessionTitleText.clean("  \u{7}  ") == nil)
        #expect(SessionTitleText.clean(nil) == nil)
    }

    @Test func claudeTitleIsTheNewestTitleLine() throws {
        _ = try transcript("abc", line(["type": "ai-title", "aiTitle": "Auto"]) + line(["type": "custom-title", "customTitle": "Mine"]))
        #expect(ClaudeSessionTitle.read(sessionID: "abc", projectsDirectory: projects) == "Mine")
    }

    @Test func claudeTitleIsNilWithoutTranscriptOrTitle() throws {
        #expect(ClaudeSessionTitle.read(sessionID: "missing", projectsDirectory: projects) == nil)
        _ = try transcript("abc", line(["type": "user", "message": "hi"]))
        #expect(ClaudeSessionTitle.read(sessionID: "abc", projectsDirectory: projects) == nil)
    }

    @Test func claudeTitleReadStaysBoundedOnAHugeTranscript() throws {
        let filler = line(["type": "assistant", "text": String(repeating: "x", count: 4000)])
        var text = String(repeating: filler, count: 20 * 1024 * 1024 / filler.utf8.count)
        text += line(["type": "ai-title", "aiTitle": "The end"])
        let url = try transcript("big", text)
        #expect(ClaudeSessionTitle.read(sessionID: "big", projectsDirectory: projects) == "The end")
        let decoded = Mutex(0)
        let title = TranscriptPeek.title(url) { data in
            decoded.withLock { $0 += 1 }
            return TranscriptPeek.decodeObject(data)
        }
        #expect(title == "The end")
        #expect(decoded.withLock { $0 } == 1)
    }

    private func index(_ lines: [String]) throws -> URL {
        let url = root.appending(path: "session_index.jsonl")
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func codexNameIsTheLastLineForItsID() throws {
        let url = try index([
            #"{"id":"a","thread_name":"One"}"#, #"{"id":"b","thread_name":"Other"}"#,
            "garbage", #"{"id":"a","thread_name":"Two"}"#,
        ])
        let names = CodexThreadNames(indexFile: url)
        #expect(names.name(of: "a") == "Two")
        #expect(names.name(of: "b") == "Other")
        #expect(names.name(of: "c") == nil)
    }

    @Test func codexIndexIsReadAgainOnlyWhenItChanges() throws {
        let url = try index([#"{"id":"a","thread_name":"One"}"#])
        let reads = Mutex(0)
        let names = CodexThreadNames(indexFile: url) { file in
            reads.withLock { $0 += 1 }
            return try? Data(contentsOf: file)
        }
        #expect(names.name(of: "a") == "One")
        #expect(names.name(of: "a") == "One")
        #expect(reads.withLock { $0 } == 1)
        try #"{"id":"a","thread_name":"Newer"}"#.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        #expect(names.name(of: "a") == "Newer")
        #expect(reads.withLock { $0 } == 2)
    }

    @Test func codexMissingIndexGivesNoName() {
        let names = CodexThreadNames(indexFile: root.appending(path: "none.jsonl"))
        #expect(names.name(of: "a") == nil)
    }

    @Test func claudeCustomTitleWithControlCharactersComesBackOnOneLine() throws {
        _ = try transcript("abc", line(["type": "custom-title", "customTitle": "Fix\nthe\tnotch"]))
        #expect(ClaudeSessionTitle.read(sessionID: "abc", projectsDirectory: projects) == "Fix the notch")
    }

    @Test func codexNameIsCleaned() throws {
        let url = try index([#"{"id":"a","thread_name":"One\ntwo\u0007 three"}"#])
        #expect(CodexThreadNames(indexFile: url).name(of: "a") == "One two three")
    }

    @Test func codexLaterEmptyNameErasesTheEarlierOne() throws {
        let url = try index([#"{"id":"a","thread_name":"One"}"#, #"{"id":"a","thread_name":"  "}"#])
        #expect(CodexThreadNames(indexFile: url).name(of: "a") == nil)
    }

    @Test func codexLineThatIsNotAnObjectIsSkipped() throws {
        let url = try index(["[1,2]", "\"text\"", "42", #"{"id":"a","thread_name":"One"}"#])
        #expect(CodexThreadNames(indexFile: url).name(of: "a") == "One")
    }

    @Test func codexIndexDeletedAfterAReadGivesNoName() throws {
        let url = try index([#"{"id":"a","thread_name":"One"}"#])
        let names = CodexThreadNames(indexFile: url)
        #expect(names.name(of: "a") == "One")
        try FileManager.default.removeItem(at: url)
        #expect(names.name(of: "a") == nil)
    }

    @Test func codexFailedReadKeepsNamesAndRetries() throws {
        let url = try index([#"{"id":"a","thread_name":"One"}"#])
        let failing = Mutex(false)
        let reads = Mutex(0)
        let names = CodexThreadNames(indexFile: url) { file in
            reads.withLock { $0 += 1 }
            return failing.withLock { $0 } ? nil : try? Data(contentsOf: file)
        }
        #expect(names.name(of: "a") == "One")
        try #"{"id":"a","thread_name":"Newer"}"#.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        failing.withLock { $0 = true }
        #expect(names.name(of: "a") == "One")
        failing.withLock { $0 = false }
        #expect(names.name(of: "a") == "Newer")
        #expect(reads.withLock { $0 } == 3)
    }
}
