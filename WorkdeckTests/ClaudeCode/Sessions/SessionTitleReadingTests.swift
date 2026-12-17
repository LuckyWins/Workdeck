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

    @Test func cleanBreaksNoLineAndDropsFormatCharacters() {
        // Line and paragraph separators and every other newline character become spaces, as a newline does.
        #expect(SessionTitleText.clean("Fix\u{2028}the\u{2029}notch\u{85}flash\r\nnow\u{0B}\u{0C}too") == "Fix the notch flash now too")
        // Format characters (bidi overrides and isolates, marks, a soft hyphen, a zero-width space or BOM) are dropped.
        #expect(SessionTitleText.clean("abc\u{202E}fed\u{202C}") == "abcfed")
        #expect(SessionTitleText.clean("\u{2067}left\u{2069} \u{200F}right\u{200E}") == "left right")
        #expect(SessionTitleText.clean("co\u{AD}operate\u{200B}\u{FEFF}") == "cooperate")
        #expect(SessionTitleText.clean("\u{202E}\u{2028}\u{200B}") == nil)
        // A joiner inside an emoji stays: it breaks no line and reorders nothing.
        #expect(SessionTitleText.clean("Fix 👩\u{200D}💻 notch") == "Fix 👩\u{200D}💻 notch")
    }

    @Test func codexNameBreaksNoLine() throws {
        let index = root.appending(path: "session_index.jsonl")
        try line(["id": "t1", "thread_name": "Fix\u{2028}the\u{202E}notch"]).write(to: index, atomically: true, encoding: .utf8)
        #expect(CodexThreadNames(indexFile: index).name(of: "t1") == "Fix thenotch")
    }

    // MARK: The app's reader (ClaudeSessionTitleReader)

    private func session(_ id: String, instance: String? = nil) -> ClaudeSession {
        var session = ClaudeSession(id: id, cwd: "/p/docs", status: .working, since: fixedNow, lastEventAt: fixedNow)
        session.instance = instance
        return session
    }

    /// `<root>/<configDirectory>/projects/-p/<id>.jsonl` with an `ai-title` line.
    @discardableResult
    private func titled(_ id: String, _ title: String, in configDirectory: String = ".claude") throws -> URL {
        let folder = root.appending(path: "\(configDirectory)/projects/-p")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "\(id).jsonl")
        try line(["type": "ai-title", "aiTitle": title]).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func theReaderReadsTheMainAccountAndKnownInstancesOnly() throws {
        try titled("m", "Main chat")
        try titled("p", "Personal chat", in: ".claude-personal")
        let reader = ClaudeSessionTitleReader(home: root)
        #expect(reader.title(of: session("m")) == "Main chat")
        // An instance Workdeck does not know (an old hook entry) is not read.
        #expect(reader.title(of: session("p", instance: "personal")) == nil)
        reader.setInstances(["personal"])
        #expect(reader.title(of: session("p", instance: "personal")) == "Personal chat")
        reader.setInstances([])
        #expect(reader.title(of: session("p", instance: "personal")) == nil)
    }

    @Test func aKeptTranscriptIsOnlyForTheAccountItWasFoundIn() throws {
        try titled("s", "Main's")
        try titled("s", "Personal's", in: ".claude-personal")
        let reader = ClaudeSessionTitleReader(home: root)
        reader.setInstances(["personal"])
        #expect(reader.title(of: session("s")) == "Main's")
        #expect(reader.title(of: session("s", instance: "personal")) == "Personal's")
        #expect(reader.title(of: session("s")) == "Main's")
    }

    @Test func theReaderFindsATranscriptOnceUntilItIsGone() throws {
        let url = try titled("s", "One")
        let searches = Mutex(0)
        let reader = ClaudeSessionTitleReader(home: root) { id, projects in
            searches.withLock { $0 += 1 }
            return TranscriptLocator.claudeTranscript(sessionID: id, projectsDirectory: projects)
        }
        #expect(reader.title(of: session("s")) == "One")
        try titled("s", "Renamed")
        #expect(reader.title(of: session("s")) == "Renamed")
        #expect(searches.withLock { $0 } == 1)
        // Gone: looked for again, and again on every read while missing (a new chat's transcript comes later).
        try FileManager.default.removeItem(at: url)
        #expect(reader.title(of: session("s")) == nil)
        #expect(reader.title(of: session("s")) == nil)
        #expect(searches.withLock { $0 } == 3)
        try titled("s", "Back")
        #expect(reader.title(of: session("s")) == "Back")
        #expect(reader.title(of: session("s")) == "Back")
        #expect(searches.withLock { $0 } == 4)
        // A chat no longer listed is forgotten.
        reader.keep(["other"])
        #expect(reader.title(of: session("s")) == "Back")
        #expect(searches.withLock { $0 } == 5)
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
