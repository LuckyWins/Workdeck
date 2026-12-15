import Foundation
import Testing
@testable import Workdeck

/// Records the calls and answers each with `answer`.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [[String]] = []
    let answer: @Sendable ([String]) -> TmuxCallResult?

    init(_ answer: @escaping @Sendable ([String]) -> TmuxCallResult?) { self.answer = answer }

    var calls: [[String]] { lock.withLock { stored } }

    var call: TmuxCall {
        { arguments in
            self.lock.withLock { self.stored.append(arguments) }
            return self.answer(arguments)
        }
    }
}

@Suite struct TmuxSessionsTests {
    let tmux = URL(filePath: "/fake/bin/tmux")

    @Test func panesParsesEveryPane() {
        let recorder = Recorder { _ in TmuxCallResult(status: 0, output: "a\t101\nb\t202\na\t303\n") }
        let panes = TmuxSessions.panes(tmux: tmux, call: recorder.call)
        #expect(panes == [TmuxSession(name: "a", panePID: 101), TmuxSession(name: "b", panePID: 202),
                          TmuxSession(name: "a", panePID: 303)])
        #expect(recorder.calls == [WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listPanes)])
    }

    @Test func clientsParsesTTYAndSession() {
        let recorder = Recorder { _ in TmuxCallResult(status: 0, output: "/dev/ttys003\tabc\n/dev/ttys007\tabc-2\n") }
        #expect(TmuxSessions.clients(tmux: tmux, call: recorder.call) ==
                [TmuxClient(tty: "/dev/ttys003", sessionName: "abc"),
                 TmuxClient(tty: "/dev/ttys007", sessionName: "abc-2")])
        #expect(recorder.calls == [WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.listClients)])
        #expect(TmuxSessions.clients(tmux: tmux, call: { _ in TmuxCallResult(status: 1, output: "") }) == nil)
        #expect(TmuxSessions.clients(tmux: tmux, call: { _ in nil }) == nil)
    }

    @Test func openTakesAFreeName() {
        let recorder = Recorder { arguments in
            arguments.contains("list-panes") ? TmuxCallResult(status: 0, output: "abc\t5\n") : TmuxCallResult(status: 0, output: "")
        }
        let folder = URL(filePath: "/work/a#b")
        let name = TmuxSessions.open(baseName: "abc", directory: folder, columns: 120, rows: 40,
                                     command: ["claude", "--resume", "abc"], tmux: tmux, call: recorder.call)
        #expect(name == "abc-2")
        let create = WorkdeckTmux.newSession(name: "abc-2", directory: folder, columns: 120, rows: 40,
                                             command: WorkdeckTmux.paneCommand(["claude", "--resume", "abc"]))
        #expect(recorder.calls.last == WorkdeckTmux.clientArguments(tmux, create))
        let arguments = recorder.calls.last ?? []
        #expect(Array(arguments.suffix(3)) == ["claude", "--resume", "abc"])
        #expect(arguments.contains("--"))
    }

    @Test func openFailsWithoutAServer() {
        let folder = URL(filePath: "/work")
        for answer in [nil, TmuxCallResult(status: 1, output: "")] {
            let result = TmuxSessions.open(baseName: "abc", directory: folder, columns: 80, rows: 24,
                                           command: ["claude"], tmux: tmux, call: { _ in answer })
            #expect(result == nil)
        }
        #expect(TmuxSessions.open(baseName: "a;b", directory: folder, columns: 80, rows: 24, command: ["claude"],
                                  tmux: tmux, call: { _ in TmuxCallResult(status: 0, output: "") }) == nil)
    }
}
