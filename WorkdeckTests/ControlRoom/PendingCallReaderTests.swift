import Testing
import Foundation
@testable import Workdeck

@Suite struct PendingCallReaderTests {
    private func json(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    private func write(_ lines: [String]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "calls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "t.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func assistant(_ blocks: [[String: Any]]) -> String {
        json(["type": "assistant", "timestamp": "2026-12-15T10:00:00.000Z", "message": ["role": "assistant", "content": blocks]])
    }

    private func toolUse(_ id: String, _ name: String, _ input: [String: Any]) -> [String: Any] {
        ["type": "tool_use", "id": id, "name": name, "input": input]
    }

    @Test func askUserQuestionByID() throws {
        let input: [String: Any] = ["questions": [
            ["header": "Scope", "question": "Which parts?", "multiSelect": false,
             "options": [["label": "All", "description": "Everything"], ["label": "None"]]],
            ["header": "Extras", "question": "Which extras?", "multiSelect": true,
             "options": [["label": "Docs", "description": "Write docs"], ["label": "Tests"]]],
        ]]
        let url = try write([assistant([["type": "text", "text": "Asking"], toolUse("toolu_1", "AskUserQuestion", input)])])
        let call = PendingCallReader.claudeCall(in: url, id: "toolu_1")
        let expected = PendingCall.questions([
            AskedQuestion(header: "Scope", question: "Which parts?",
                          options: [AskedOption(label: "All", detail: "Everything"), AskedOption(label: "None", detail: nil)], allowsSeveral: false),
            AskedQuestion(header: "Extras", question: "Which extras?",
                          options: [AskedOption(label: "Docs", detail: "Write docs"), AskedOption(label: "Tests", detail: nil)], allowsSeveral: true),
        ])
        #expect(call == expected)
    }

    @Test func bashCommandByID() throws {
        let url = try write([assistant([toolUse("toolu_1", "Bash", ["command": "make test"])])])
        #expect(PendingCallReader.claudeCall(in: url, id: "toolu_1") == .command("make test"))
    }

    @Test func anotherCallsIDIsNotTaken() throws {
        let url = try write([assistant([toolUse("toolu_1", "Bash", ["command": "make test"])])])
        #expect(PendingCallReader.claudeCall(in: url, id: "toolu_2") == nil)
    }

    @Test func otherToolsGiveNothing() throws {
        let url = try write([assistant([toolUse("toolu_1", "Read", ["file_path": "/tmp/x"])])])
        #expect(PendingCallReader.claudeCall(in: url, id: "toolu_1") == nil)
    }

    @Test func codexFunctionCall() throws {
        func item(_ payload: [String: Any]) -> String {
            json(["type": "response_item", "timestamp": "2026-12-15T10:00:00.000Z", "payload": payload])
        }
        func arguments(_ object: [String: Any]) -> String { json(object) }
        let url = try write([
            item(["type": "function_call", "name": "exec_command", "call_id": "call_1", "arguments": arguments(["cmd": "ls -la"])]),
            item(["type": "function_call", "name": "shell", "call_id": "call_2", "arguments": arguments(["command": ["bash", "-lc", "make test"]])]),
            item(["type": "local_shell_call", "call_id": "call_3", "action": ["type": "exec", "command": ["git", "status"]]]),
        ])
        #expect(PendingCallReader.codexCall(in: url, id: "call_1") == .command("ls -la"))
        #expect(PendingCallReader.codexCall(in: url, id: "call_2") == .command("make test"))
        #expect(PendingCallReader.codexCall(in: url, id: "call_3") == .command("git status"))
        #expect(PendingCallReader.codexCall(in: url, id: "call_4") == nil)
    }

    @Test func pendingCallKeepsTextOutOfDescriptions() {
        let secret = "zebra-secret"
        let option = AskedOption(label: secret, detail: secret)
        let question = AskedQuestion(header: secret, question: secret, options: [option], allowsSeveral: false)
        let values: [Any] = [PendingCall.questions([question]), PendingCall.command(secret), question, option]
        for value in values {
            #expect(!String(describing: value).contains(secret))
            #expect(Mirror(reflecting: value).children.count == 0)
        }
    }
}
