import Foundation
import Testing
@testable import Workdeck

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
        #expect(targets == [TmuxPaneTarget(sessionName: "a", panePID: 100, paneID: "%1", inMode: false),
                            TmuxPaneTarget(sessionName: "b", panePID: 200, paneID: "%2", inMode: true)])
    }
}

@MainActor
@Suite(.serialized)
struct ChatTerminalRealTmuxTests {
    struct RealTmux {
        let tmux = WorkdeckTmuxController.installedTmux() ?? URL(filePath: "/opt/homebrew/bin/tmux")
        let socket = "workdeck-test-" + String(format: "%08x", UInt32.random(in: .min ... .max))
        let folder = makeTemporaryDirectory()
        var available: Bool { FileManager.default.isExecutableFile(atPath: tmux.path) }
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
        guard tmux.available else { return }
        defer { tmux.finish() }
        let file = tmux.folder.appending(path: "in.txt")
        let pane = try tmux.start("stty raw -echo; cat > '\(file.path)'")
        try await Task.sleep(for: .milliseconds(300))
        #expect(await tmux.terminal.paste("hello there\nsecond line", pane: pane))
        let got = await tmux.recorded(file, containing: "second line")
        // tmux types a pasted line break as Return (CR), and the key after the paste is Return too.
        #expect(got == "hello there\rsecond line\r")
    }

    @Test func keysReachTheProgramInOrder() async throws {
        let tmux = RealTmux()
        guard tmux.available else { return }
        defer { tmux.finish() }
        let file = tmux.folder.appending(path: "in.txt")
        let pane = try tmux.start("stty raw -echo; cat > '\(file.path)'")
        try await Task.sleep(for: .milliseconds(300))
        #expect(await tmux.terminal.send(keys: ["2", "Space", "1", "Enter"], pane: pane))
        let got = await tmux.recorded(file, containing: "2 1")
        #expect(got?.hasPrefix("2 1") == true)
    }

    @Test func aCaptureReturnsTheScreen() async throws {
        let tmux = RealTmux()
        guard tmux.available else { return }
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
        guard tmux.available else { return }
        defer { tmux.finish() }
        let file = tmux.folder.appending(path: "in.txt")
        let pane = try tmux.start("stty raw -echo; cat > '\(file.path)'")
        try await Task.sleep(for: .milliseconds(300))
        #expect(await tmux.terminal.paste("gone soon", pane: pane))
        #expect(tmux.call(["list-buffers"])?.output.isEmpty == true)
        // A failed paste leaves none either.
        #expect(await tmux.terminal.paste("nowhere", pane: "%999") == false)
        #expect(tmux.call(["list-buffers"])?.output.isEmpty == true)
    }

    @Test func aPaneIsFoundByItsProcess() async throws {
        let tmux = RealTmux()
        guard tmux.available else { return }
        defer { tmux.finish() }
        let pane = try tmux.start("sleep 30")
        let list = try #require(tmux.call(WorkdeckTmux.listPaneTargets))
        let target = try #require(WorkdeckTmux.paneTargets(fromList: list.output).first)
        #expect(await tmux.terminal.pane(forProcess: target.panePID ?? 0) == pane)
        #expect(await tmux.terminal.pane(forProcess: 1) == nil)
    }
}
