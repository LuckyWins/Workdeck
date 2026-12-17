import Testing
import Foundation
@testable import Workdeck

@Suite struct PendingCallReaderTests {
    private func json(_ object: [String: Any]) -> String { TranscriptFixtures.json(object) }
    private func write(_ lines: [String]) throws -> URL { try TranscriptFixtures.write(lines) }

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

    @Test func anAnsweredQuestionCarriesItsAnswers() throws {
        let input: [String: Any] = ["questions": [
            ["question": "Which parts?", "options": [["label": "All"], ["label": "None"]]],
            ["question": "Which extras?", "multiSelect": true, "options": [["label": "Docs"], ["label": "Tests"], ["label": "Lint"]]],
            ["question": "Which name?", "options": [["label": "A"], ["label": "B"]]],
            ["question": "Skipped?", "options": [["label": "Yes"]]],
        ]]
        let asked = assistant([toolUse("toolu_1", "AskUserQuestion", input)])
        let result = json([
            "type": "user", "timestamp": "2026-12-15T10:00:05.000Z",
            "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "toolu_1", "content": "answered"]]],
            "toolUseResult": [
                "answers": ["Which parts?": "None", "Which extras?": "Docs, Lint", "Which name?": "Something else"],
                "annotations": ["Which parts?": ["notes": "Keep it short"]],
            ],
        ])
        let other = json([
            "type": "user", "timestamp": "2026-12-15T10:00:06.000Z",
            "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "toolu_2", "content": "answers"]]],
            "toolUseResult": ["answers": ["Which parts?": "All"]],
        ])
        guard case let .questions(questions) = PendingCallReader.claudeCall(in: try write([asked, result, other]), id: "toolu_1") else {
            Issue.record("no questions")
            return
        }
        #expect(questions.map(\.answer) == [
            AskedAnswer(chosen: [1], typed: nil, note: "Keep it short"),
            AskedAnswer(chosen: [0, 2], typed: nil, note: nil),
            AskedAnswer(chosen: [], typed: "Something else", note: nil),
            nil,
        ])
        // Not answered yet: no answers.
        guard case let .questions(waiting) = PendingCallReader.claudeCall(in: try write([asked]), id: "toolu_1") else {
            Issue.record("no questions")
            return
        }
        #expect(waiting.allSatisfy { $0.answer == nil })
    }

    @Test func anAnswersTextIsMatchedToItsOptions() {
        let options = [AskedOption(label: "Docs", detail: nil), AskedOption(label: "Docs, extra", detail: nil), AskedOption(label: "Tests", detail: nil)]
        func answer(_ text: String, several: Bool = true, note: String? = nil) -> AskedAnswer? {
            AskedAnswer.from(text: text, note: note, options: options, allowsSeveral: several)
        }
        // A label holding another's text is taken whole.
        #expect(answer("Docs, extra, Tests") == AskedAnswer(chosen: [1, 2], typed: nil, note: nil))
        #expect(answer("Tests, Docs") == AskedAnswer(chosen: [0, 2], typed: nil, note: nil))
        // What is no label is typed text.
        #expect(answer("Docs, my own words") == AskedAnswer(chosen: [0], typed: "my own words", note: nil))
        // A question that takes one: a label whole, else typed text.
        #expect(answer("Docs, extra", several: false) == AskedAnswer(chosen: [1], typed: nil, note: nil))
        #expect(answer("Docs, Tests", several: false) == AskedAnswer(chosen: [], typed: "Docs, Tests", note: nil))
        // Nothing to show.
        #expect(answer("  ") == nil)
        #expect(answer("", note: " ") == nil)
        #expect(answer("", note: "Only a note") == AskedAnswer(chosen: [], typed: nil, note: "Only a note"))
        // Display only.
        let shown = answer("Docs, my own words", note: "secret note")
        for described in [String(describing: shown), String(reflecting: shown as Any)] {
            #expect(!described.contains("my own") && !described.contains("secret"))
        }
    }

    @Test func bashCommandByID() throws {
        let url = try write([assistant([toolUse("toolu_1", "Bash", ["command": "make test"])])])
        #expect(PendingCallReader.claudeCall(in: url, id: "toolu_1") == .command("make test"))
    }

    @Test func anotherCallsIDIsNotTaken() throws {
        let url = try write([assistant([toolUse("toolu_1", "Bash", ["command": "make test"])])])
        #expect(PendingCallReader.claudeCall(in: url, id: "toolu_2") == nil)
    }

    @Test func anEditOrAWriteGivesItsFilesName() throws {
        let url = try write([assistant([
            toolUse("toolu_1", "Edit", ["file_path": "/Users/me/garden/Sources/App.swift", "old_string": "a", "new_string": "b"]),
            toolUse("toolu_2", "Write", ["file_path": "/Users/me/garden/notes.md", "content": "hello"]),
            toolUse("toolu_3", "Edit", ["file_path": ""]),
            toolUse("toolu_4", "Write", ["content": "no path"]),
            toolUse("toolu_5", "Edit", ["file_path": "/"]),
        ])])
        let calls = PendingCallReader.claudeCalls(in: url, ids: ["toolu_1", "toolu_2", "toolu_3", "toolu_4", "toolu_5"])
        #expect(calls == ["toolu_1": .file("App.swift"), "toolu_2": .file("notes.md")])
        // What the message shows for it is the hook's summary, as before.
        #expect(NeedsYouLine.lines(request: "Edit App.swift", call: .file("App.swift")) == [.request("Edit App.swift")])
        // In memory only: the name stays out of the description and the mirror.
        #expect(!String(describing: PendingCall.file("zebra-secret.swift")).contains("zebra"))
        #expect(Mirror(reflecting: PendingCall.file("zebra-secret.swift")).children.isEmpty)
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

    @Test func codexCommandShapes() throws {
        func item(_ payload: [String: Any]) -> String {
            json(["type": "response_item", "timestamp": "2026-12-15T10:00:00.000Z", "payload": payload])
        }
        let url = try write([
            item(["type": "function_call", "name": "shell_command", "call_id": "c1", "arguments": json(["command": "pwd"])]),
            item(["type": "function_call", "name": "local_shell", "call_id": "c2", "arguments": json(["command": ["git", "log", "-1"]])]),
            item(["type": "custom_tool_call", "name": "exec", "call_id": "c3", "input": "tools.exec_command({cmd: \"ls\"})"]),
        ])
        #expect(PendingCallReader.codexCall(in: url, id: "c1") == .command("pwd"))
        #expect(PendingCallReader.codexCall(in: url, id: "c2") == .command("git log -1"))
        #expect(PendingCallReader.codexCall(in: url, id: "c3") == .command("tools.exec_command({cmd: \"ls\"})"))
    }

    @Test func codexCallsOfOtherToolsShowNothing() throws {
        func item(_ payload: [String: Any]) -> String {
            json(["type": "response_item", "timestamp": "2026-12-15T10:00:00.000Z", "payload": payload])
        }
        let url = try write([
            item(["type": "function_call", "name": "send_message", "call_id": "c1", "arguments": json(["message": "hi", "command": "not a command"])]),
            item(["type": "function_call", "call_id": "c2", "arguments": json(["cmd": "ls"])]),
            item(["type": "custom_tool_call", "name": "apply_patch", "call_id": "c3", "input": "*** Begin Patch"]),
            item(["type": "custom_tool_call", "call_id": "c4", "input": "ls"]),
            item(["type": "function_call", "name": "exec_command", "call_id": "c5", "arguments": json(["cmd": "make test"])]),
        ])
        #expect(PendingCallReader.codexCalls(in: url, ids: ["c1", "c2", "c3", "c4", "c5"]) == ["c5": .command("make test")])
    }

    @Test func severalClaudeCallsInOneScan() throws {
        let url = try write([
            assistant([toolUse("toolu_1", "Bash", ["command": "make test"])]),
            // Calls made together share a line.
            assistant([toolUse("toolu_2", "Bash", ["command": "swift build"]), toolUse("toolu_3", "Read", ["file_path": "/tmp/x"])]),
        ])
        let calls = PendingCallReader.claudeCalls(in: url, ids: ["toolu_1", "toolu_2", "toolu_3", "toolu_4"])
        #expect(calls == ["toolu_1": .command("make test"), "toolu_2": .command("swift build")])
    }

    @Test func severalCodexCallsInOneScan() throws {
        func item(_ payload: [String: Any]) -> String {
            json(["type": "response_item", "timestamp": "2026-12-15T10:00:00.000Z", "payload": payload])
        }
        let url = try write([
            item(["type": "function_call", "name": "exec_command", "call_id": "call_1", "arguments": json(["cmd": "ls -la"])]),
            item(["type": "local_shell_call", "call_id": "call_2", "action": ["type": "exec", "command": ["git", "status"]]]),
        ])
        let calls = PendingCallReader.codexCalls(in: url, ids: ["call_1", "call_2", "call_9"])
        #expect(calls == ["call_1": .command("ls -la"), "call_2": .command("git status")])
    }

    @Test func anIDsNewestLineWins() throws {
        let url = try write([
            assistant([toolUse("toolu_1", "Bash", ["command": "older"])]),
            assistant([toolUse("toolu_1", "Bash", ["command": "newer"])]),
            assistant([toolUse("toolu_2", "Bash", ["command": "other"])]),
        ])
        #expect(PendingCallReader.claudeCalls(in: url, ids: ["toolu_1", "toolu_2"]) == ["toolu_1": .command("newer"), "toolu_2": .command("other")])
    }

    @Test func aLongerIDDoesNotMatchAShorterOne() throws {
        let url = try write([assistant([toolUse("toolu_12", "Bash", ["command": "make test"])])])
        #expect(PendingCallReader.claudeCall(in: url, id: "toolu_1") == nil)
    }

    @Test func questionsWithoutTextGiveNothing() {
        #expect(PendingCallReader.call(tool: "AskUserQuestion", input: ["questions": [["header": "H", "options": []], ["question": ""]]]) == nil)
        #expect(PendingCallReader.call(tool: "AskUserQuestion", input: [:]) == nil)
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
