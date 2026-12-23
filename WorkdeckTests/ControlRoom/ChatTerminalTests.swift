import Foundation
import Testing
@testable import Workdeck

enum RealTmuxAvailability {
    static var installed: Bool {
        WorkdeckTmuxController.installedTmux().map { FileManager.default.isExecutableFile(atPath: $0.path) } ?? false
    }
}

struct ChatTerminalCommandsTests {
    @Test func noTextReachesAnArgument() {
        let secret = "the secret message"
        let name = ChatTerminalCommands.newBufferName()
        let all = [ChatTerminalCommands.load(name: name), ChatTerminalCommands.paste(name: name, pane: "%3"),
                   ChatTerminalCommands.keys(["Enter"], pane: "%3")!, ChatTerminalCommands.capture(pane: "%3"),
                   ChatTerminalCommands.deleteBuffer(name: name)]
        #expect(all.flatMap { $0 }.allSatisfy { !$0.contains(secret) })
        #expect(ChatTerminalCommands.load(name: name) == ["load-buffer", "-b", name, "-"])
        #expect(ChatTerminalCommands.paste(name: name, pane: "%3") == ["paste-buffer", "-p", "-d", "-b", name, "-t", "%3"])
        #expect(ChatTerminalCommands.capture(pane: "%3") == ["capture-pane", "-p", "-e", "-t", "%3"])
        #expect(ChatTerminalCommands.keys(["1", "Space", "Enter"], pane: "%3") == ["send-keys", "-t", "%3", "1", "Space", "Enter"])
    }

    @Test func theBufferNameIsRandomAndSafe() {
        let a = ChatTerminalCommands.newBufferName()
        let b = ChatTerminalCommands.newBufferName()
        #expect(a != b)
        #expect(a.hasPrefix("workdeck-"))
        #expect(a.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
    }

    @Test func onlyKeyNamesAndPaneIDsAreAccepted() {
        #expect(ChatTerminalCommands.keys(["-l"], pane: "%3") == nil)
        #expect(ChatTerminalCommands.keys(["a b"], pane: "%3") == nil)
        #expect(ChatTerminalCommands.keys([], pane: "%3") == nil)
        #expect(ChatTerminalCommands.keys(["Enter"], pane: "-t") == nil)
        #expect(ChatTerminalCommands.isPaneID("%12"))
        #expect(!ChatTerminalCommands.isPaneID("12"))
    }

    @Test func thePaneListingParsesTheModeField() {
        let targets = WorkdeckTmux.paneTargets(fromList: "a\t100\t%1\t0\nb\t200\t%2\t1\nbad\n")
        #expect(WorkdeckTmux.paneTargets(fromList: "a\tb\t100\t%1\t0") == [TmuxPaneTarget(sessionName: "a\tb", panePID: 100, paneID: "%1", inMode: false)])
        #expect(targets == [TmuxPaneTarget(sessionName: "a", panePID: 100, paneID: "%1", inMode: false),
                            TmuxPaneTarget(sessionName: "b", panePID: 200, paneID: "%2", inMode: true)])
    }
}

struct ChatTerminalPasteTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [[String]] = []
        func add(_ a: [String]) { lock.lock(); list.append(a); lock.unlock() }
        var all: [[String]] { lock.lock(); defer { lock.unlock() }; return list }
    }

    /// A terminal whose tmux calls answer 0 until the one with `failing` in it.
    func terminal(failing: String?, _ calls: Calls) -> TmuxChatTerminal {
        TmuxChatTerminal(tmux: URL(filePath: "/x/tmux"), run: { args, _ in
            calls.add(args)
            return TmuxCallResult(status: failing.map { args.contains($0) } == true ? 1 : 0, output: "")
        })
    }

    @Test func pasteableKeepsOnlyNewlineAndTab() {
        #expect(ChatTerminalCommands.pasteable("a\u{1B}[201~b") == "a[201~b")
        #expect(ChatTerminalCommands.pasteable("a\u{07}b\u{7F}d\u{85}e\u{9F}f") == "abdef")
        #expect(ChatTerminalCommands.pasteable("a\r\nb\rc\n\rd") == "a\nb\nc\n\nd")
        #expect(ChatTerminalCommands.pasteable("a\u{2028}b") == "a\u{2028}b")
        #expect(ChatTerminalCommands.pasteable("x\ny\tz é") == "x\ny\tz é")
        #expect(ChatTerminalCommands.pasteable("\u{1B}\u{07}\u{7F}") == "")
    }

    /// A tmux call waits on a semaphore for up to `TmuxSessions.callTimeout`: it must not hold a thread of the
    /// cooperative pool (`WorkdeckTmuxController.offThePool`'s rule).
    @Test func tmuxRunsOffTheCooperativePool() async {
        let labels = Calls()
        let terminal = TmuxChatTerminal(tmux: URL(filePath: "/x/tmux"), run: { _, _ in
            labels.add([String(cString: __dispatch_queue_get_label(nil))])
            return TmuxCallResult(status: 0, output: "")
        })
        _ = await terminal.capture(pane: "%1")
        _ = await terminal.send(keys: ["1"], pane: "%1")
        #expect(labels.all.count == 2)
        #expect(labels.all.allSatisfy { !$0[0].contains("cooperative") }, "\(labels.all)")
    }

    @Test func eachOutcomeIsTold() async {
        var calls = Calls()
        #expect(await terminal(failing: nil, calls).paste("hi", pane: "%1", submitIf: { true }) == .sent)
        calls = Calls()
        #expect(await terminal(failing: "send-keys", calls).paste("hi", pane: "%1", submitIf: { true }) == .pastedNotSubmitted)
        #expect(!calls.all.contains { $0.contains("delete-buffer") })
        calls = Calls()
        #expect(await terminal(failing: "paste-buffer", calls).paste("hi", pane: "%1", submitIf: { true }) == .failed)
        #expect(calls.all.contains { $0.contains("delete-buffer") })
        calls = Calls()
        #expect(await terminal(failing: nil, calls).paste("\u{1B}\u{7F}", pane: "%1", submitIf: { true }) == .empty)
        #expect(calls.all.isEmpty)
    }

    /// The check before Enter is asked once the paste is in, and Enter goes out only when it passes (C47).
    @Test func enterWaitsForTheCheckAfterThePaste() async {
        let calls = Calls()
        #expect(await terminal(failing: nil, calls).paste("hi", pane: "%1", submitIf: { calls.add(["check"]); return true }) == .sent)
        #expect(calls.all.map { $0.first { ["load-buffer", "paste-buffer", "send-keys", "check"].contains($0) } }
                == ["load-buffer", "paste-buffer", "check", "send-keys"])

        let refused = Calls()
        #expect(await terminal(failing: nil, refused).paste("hi", pane: "%1", submitIf: { false }) == .pastedNotSubmitted)
        #expect(!refused.all.contains { $0.contains("send-keys") })
        // The buffer went with the paste: nothing to delete.
        #expect(!refused.all.contains { $0.contains("delete-buffer") })

        // A paste that failed asks no check.
        let failed = Calls()
        #expect(await terminal(failing: "load-buffer", failed).paste("hi", pane: "%1", submitIf: { failed.add(["check"]); return true }) == .failed)
        #expect(!failed.all.contains(["check"]))
    }
}

@MainActor
@Suite(.serialized, .enabled(if: RealTmuxAvailability.installed, "tmux is not installed"))
struct ChatTerminalRealTmuxTests {
    struct RealTmux {
        let tmux = WorkdeckTmuxController.installedTmux() ?? URL(filePath: "/opt/homebrew/bin/tmux")
        var socket = "workdeck-test-" + String(format: "%08x", UInt32.random(in: .min ... .max))
        let folder = makeTemporaryDirectory()
        var terminal: TmuxChatTerminal { TmuxChatTerminal(tmux: tmux, socketName: socket) }

        func call(_ command: [String]) -> TmuxCallResult? {
            TmuxSessions.runProcess(WorkdeckTmux.clientArguments(tmux, command, socketName: socket))
        }

        func start(_ command: String) throws -> String {
            #expect(socket != WorkdeckTmux.socketName)
            let configuration = folder.appending(path: "tmux.conf")
            try WorkdeckTmux.configuration.write(to: configuration, atomically: true, encoding: .utf8)
            let start = ["/usr/bin/env", "-u", "TMUX", "-u", "TMUX_TMPDIR", tmux.path, "-u", "-L", socket, "-f", configuration.path,
                         "new-session", "-d", "-s", "t", "-x", "80", "-y", "24", command]
            try #require(TmuxSessions.runProcess(start)?.status == 0)
            let list = try #require(call(WorkdeckTmux.listPaneTargets))
            return try #require(WorkdeckTmux.paneTargets(fromList: list.output).first?.paneID)
        }

        func finish() {
            _ = call(["kill-server"])
            try? FileManager.default.removeItem(at: folder)
            guard socket.hasPrefix("workdeck-test-") else { return }
            try? FileManager.default.removeItem(atPath: "/tmp/tmux-\(getuid())/\(socket)")
        }

        func waitForFile(_ file: URL) async -> Bool {
            for _ in 0..<100 {
                if FileManager.default.fileExists(atPath: file.path) { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }

        func recorded(_ file: URL, containing text: String) async -> String? {
            for _ in 0..<100 {
                if let s = try? String(contentsOf: file, encoding: .utf8), s.contains(text) { return s }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return try? String(contentsOf: file, encoding: .utf8)
        }
    }

    @Test func aPastedMessageReachesTheProgram() async throws {
        let tmux = RealTmux()
        defer { tmux.finish() }
        let file = tmux.folder.appending(path: "in.txt")
        let pane = try tmux.start("stty raw -echo; touch '\(tmux.folder.appending(path: "ready").path)'; cat > '\(file.path)'")
        #expect(await tmux.waitForFile(tmux.folder.appending(path: "ready")))
        #expect(await tmux.terminal.paste("hello there\nsecond line", pane: pane, submitIf: { true }) == .sent)
        let got = await tmux.recorded(file, containing: "second line")
        // tmux types a pasted line break as Return (CR), and the key after the paste is Return too.
        #expect(got == "hello there\rsecond line\r")
    }

    @Test func aRefusedCheckLeavesTheTextWithoutEnter() async throws {
        let tmux = RealTmux()
        defer { tmux.finish() }
        let file = tmux.folder.appending(path: "in.txt")
        let pane = try tmux.start("stty raw -echo; touch '\(tmux.folder.appending(path: "ready").path)'; cat > '\(file.path)'")
        #expect(await tmux.waitForFile(tmux.folder.appending(path: "ready")))
        #expect(await tmux.terminal.paste("stays in the box", pane: pane, submitIf: { false }) == .pastedNotSubmitted)
        #expect(await tmux.terminal.send(keys: ["x"], pane: pane))
        // The next key comes right after the text: no Return between them.
        #expect(await tmux.recorded(file, containing: "boxx") == "stays in the boxx")
    }

    @Test func keysReachTheProgramInOrder() async throws {
        let tmux = RealTmux()
        defer { tmux.finish() }
        let file = tmux.folder.appending(path: "in.txt")
        let pane = try tmux.start("stty raw -echo; touch '\(tmux.folder.appending(path: "ready").path)'; cat > '\(file.path)'")
        #expect(await tmux.waitForFile(tmux.folder.appending(path: "ready")))
        #expect(await tmux.terminal.send(keys: ["2", "Space", "1", "Enter"], pane: pane))
        let got = await tmux.recorded(file, containing: "2 1")
        #expect(got?.hasPrefix("2 1") == true)
    }

    @Test func aCaptureReturnsTheScreen() async throws {
        let tmux = RealTmux()
        defer { tmux.finish() }
        let pane = try tmux.start("printf 'hello pane'; sleep 30")
        var lines: [String]?
        for _ in 0..<50 {
            lines = await tmux.terminal.capture(pane: pane)
            if lines?.contains(where: { $0.contains("hello pane") }) == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(lines?.contains(where: { $0.contains("hello pane") }) == true)
        #expect(await tmux.terminal.isInMode(pane: pane) == false)
        #expect(await tmux.terminal.capture(pane: "%999") == nil)
    }

    @Test func theBufferIsGoneAfterThePaste() async throws {
        let tmux = RealTmux()
        defer { tmux.finish() }
        let file = tmux.folder.appending(path: "in.txt")
        let pane = try tmux.start("stty raw -echo; touch '\(tmux.folder.appending(path: "ready").path)'; cat > '\(file.path)'")
        #expect(await tmux.waitForFile(tmux.folder.appending(path: "ready")))
        #expect(await tmux.terminal.paste("gone soon", pane: pane, submitIf: { true }) == .sent)
        #expect(tmux.call(["list-buffers"])?.output.isEmpty == true)
        // A failed paste leaves none either.
        #expect(await tmux.terminal.paste("nowhere", pane: "%999", submitIf: { true }) == .failed)
        #expect(tmux.call(["list-buffers"])?.output.isEmpty == true)
    }

    /// tmux `-N` with no server ends without reading its standard input: a message larger than the pipe's buffer is
    /// written into a pipe nobody reads, which would raise SIGPIPE and end the app (and this test run) without
    /// `F_SETNOSIGPIPE`.
    @Test func aMessageToNoServerFailsWithoutEndingTheApp() async {
        let tmux = RealTmux()
        defer { tmux.finish() }
        #expect(tmux.socket != WorkdeckTmux.socketName)
        let big = String(repeating: "a long pasted log line\n", count: 20_000)
        #expect(big.utf8.count > 400_000)
        #expect(await tmux.terminal.paste(big, pane: "%1", submitIf: { true }) == .failed)
        #expect(!FileManager.default.fileExists(atPath: "/tmp/tmux-\(getuid())/\(tmux.socket)"))
    }

    @Test func aPaneIsFoundByItsProcess() async throws {
        let tmux = RealTmux()
        defer { tmux.finish() }
        let pane = try tmux.start("sleep 30")
        let list = try #require(tmux.call(WorkdeckTmux.listPaneTargets))
        let target = try #require(WorkdeckTmux.paneTargets(fromList: list.output).first)
        #expect(await tmux.terminal.pane(forProcess: target.panePID ?? 0) == pane)
        #expect(await tmux.terminal.pane(forProcess: 1) == nil)
        // Several at once, from one listing; a process in no pane is left out.
        let pid = try #require(target.panePID)
        #expect(await tmux.terminal.panes(forProcesses: [pid, 1]) == [pid: pane])
    }
}
