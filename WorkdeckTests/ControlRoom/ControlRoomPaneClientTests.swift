import AppKit
import SwiftTerm
import Testing
@testable import Workdeck

/// What a pane runs, and what it takes from another Mac's chat (other Macs spec §6, §7).
@MainActor
struct ControlRoomPaneClientTests {
    private let tmux = URL(filePath: "/opt/homebrew/bin/tmux")

    /// The pane's client is `workdeck attach`'s: Workdeck's server, never started (`-N`), the exact session by name and
    /// nothing else of the chat.
    @Test func aPaneAttachesWithTheSessionNameOnly() {
        let command = ControlRoomPaneClient.command(tmux: tmux, session: "abc")
        #expect(command.executable == "/usr/bin/env")
        #expect(command.arguments == ["-u", "TMUX", "-u", "TMUX_TMPDIR", tmux.path,
                                      "-N", "-u", "-L", "workdeck", "attach-session", "-E", "-t", "=abc"])
        #expect([command.executable] + command.arguments
            == WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.attach(name: "abc")))
        let test = ControlRoomPaneClient.command(tmux: tmux, session: "abc", socketName: "workdeck-test-1")
        #expect(Array(test.arguments.suffix(8)) == ["-N", "-u", "-L", "workdeck-test-1", "attach-session", "-E", "-t", "=abc"])
    }

    @Test func theEnvironmentDropsTmuxAndAsksForColor() {
        let lines = ControlRoomPaneClient.environment([
            "TMUX": "/tmp/tmux-501/default,1,0", "TMUX_TMPDIR": "/x", "TERM": "dumb", "HOME": "/Users/test", "LANG": "C",
        ])
        #expect(lines.sorted() == ["COLORTERM=truecolor", "HOME=/Users/test", "LANG=C", "TERM=xterm-256color"])
    }

    // MARK: Another Mac's chat

    @Test func itsCommandNamesTheSessionOnly() {
        let command = ControlRoomPaneClient.remote(config: URL(filePath: "/tmp/macs/config"), mac: .mini, session: "chat-1")
        #expect(command.executable == "/usr/bin/ssh")
        #expect(command.arguments == ["-F", "/tmp/macs/config", "-oControlMaster=no", "-oProxyCommand=/usr/bin/false", "-oLogLevel=ERROR",
                                      "-tt", MacID.mini.text, "attach chat-1"])
    }

    /// With the socket of the link's connection gone, `ssh` ends at once and connects nowhere: a listener at the address it
    /// was given hears nothing.
    @Test(.hangGuard) func aConnectionThatIsGoneMakesNoNewOne() async throws {
        let folder = makeTemporaryDirectory()
        let config = folder.appending(path: "config")
        // Short, as a socket's path must be; nothing is there.
        let socket = "/tmp/workdeck-test-none/s"
        let listener = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { close(listener) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                bind(listener, address, size) == 0 && listen(listener, 1) == 0 && getsockname(listener, address, &size) == 0
            }
        } ? UInt16(bigEndian: address.sin_port) : 0
        try #require(port != 0)
        _ = fcntl(listener, F_SETFL, O_NONBLOCK)
        try """
        Host \(MacID.mini.text)
          HostName 127.0.0.1
          Port \(port)
          ControlPath \(socket)
          ControlMaster auto
          ConnectTimeout 3
          UserKnownHostsFile /dev/null
        """.write(to: config, atomically: true, encoding: .utf8)
        let command = ControlRoomPaneClient.remote(config: config, mac: .mini, session: "chat-1")
        let process = Process()
        process.executableURL = URL(filePath: command.executable)
        process.arguments = command.arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let begin = ContinuousClock.now
        let status = try await withCheckedThrowingContinuation { (done: CheckedContinuation<Int32, any Error>) in
            process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { done.resume(throwing: error) }
        }
        #expect(status == 255)
        // Within a second on a Mac at rest; this one runs other tests as well.
        #expect(ContinuousClock.now - begin < .seconds(5))
        #expect(accept(listener, nil, nil) == -1 && errno == EWOULDBLOCK, "it connected")
    }

    /// A pasteboard of its own: the user's is never touched.
    private func pasteboard() -> NSPasteboard {
        let board = NSPasteboard.withUniqueName()
        board.setString("mine", forType: .string)
        return board
    }

    /// What another Mac copies is taken only right after the user's own mouse or key in the pane, and up to 1 MB.
    @Test func aCopyOfAnotherMacNeedsTheUsersHand() throws {
        let terminal = ControlRoomTerminal()
        let window = ControlRoomTerminalTests.window(holding: terminal)
        defer { window.close() }
        let board = pasteboard()
        defer { board.releaseGlobally() }
        var time: TimeInterval = 1_000
        var event: NSEvent?
        terminal.pasteboard = board
        terminal.uptime = { time }
        terminal.currentEvent = { event }
        terminal.showsAnotherMac = true
        func copied(_ text: String) -> Bool {
            terminal.clipboardCopy(source: terminal, content: Data(text.utf8))
            return board.string(forType: .string) == text
        }
        #expect(!copied("unasked"))

        terminal.mouseUp(with: try ControlRoomTerminalTests.mouse(.leftMouseUp, CGPoint(x: 20, y: 20), in: window))
        time += 1
        #expect(copied("selected"))
        #expect(!copied(String(repeating: "a", count: ControlRoomTerminal.copyLimit + 1)))
        #expect(copied(String(repeating: "a", count: ControlRoomTerminal.copyLimit)))
        time += 1.5
        #expect(!copied("later"))

        func key(at time: TimeInterval) -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: time, windowNumber: window.windowNumber, context: nil,
                             characters: "y", charactersIgnoringModifiers: "y", isARepeat: false, keyCode: 16)
        }
        time = 2_000
        // The program's question answered by the pane itself, long after the last key: no hand of the user's.
        event = key(at: 1_990)
        window.makeFirstResponder(terminal)
        terminal.send(source: terminal, data: [0x1B])
        #expect(!copied("asked"))
        // A key typed elsewhere in the window.
        event = key(at: 2_000)
        window.makeFirstResponder(nil)
        terminal.send(source: terminal, data: [0x79])
        #expect(!copied("elsewhere"))
        window.makeFirstResponder(terminal)
        terminal.send(source: terminal, data: [0x79])
        #expect(copied("yanked"))
    }

    @Test func aCopyOfThisMacIsTakenAsBefore() {
        let terminal = ControlRoomTerminal()
        let board = pasteboard()
        defer { board.releaseGlobally() }
        terminal.pasteboard = board
        terminal.clipboardCopy(source: terminal, content: Data("tmux".utf8))
        #expect(board.string(forType: .string) == "tmux")
    }

    /// A path that another Mac shows names a file of that Mac; here only the web's links are links.
    @Test func onlyWebLinksOfAnotherMacOpen() {
        let terminal = ControlRoomTerminal()
        terminal.showsAnotherMac = true
        for link in ["/etc/hosts", "notes.txt", "file:///etc/hosts", "ssh://example.com", "x-apple.systempreferences:"] {
            #expect(!terminal.opens(link), "\(link)")
        }
        #expect(terminal.opens("https://example.com/a") && terminal.opens("HTTP://example.com"))
        terminal.showsAnotherMac = false
        #expect(terminal.opens("/etc/hosts"))
    }

    /// Off by SwiftTerm's defaults, which an update may change: no program in a pane reads or writes the pasteboard through Kitty's
    /// protocol, nor has a file of this Mac read or removed as an image.
    @Test(arguments: [true, false]) func noKittyClipboardAndNoFilesAsImages(isAnotherMacs: Bool) {
        let options = ControlRoomTerminal.options(showsAnotherMac: isAnotherMacs)
        #expect(options.kittyClipboardPolicy.isEmpty && options.kittyGraphics.localMediaPolicy.isEmpty)
    }

    /// What a stranger sends stays small, with room for the copy that may come (`copyLimit`, in base64).
    @Test func anotherMacGetsLittleMemory() {
        let options = ControlRoomTerminal.options(showsAnotherMac: true)
        #expect(options.kittyGraphics.storageLimitBytesPerScreen == 0)
        #expect(options.maximumOscBytes <= 2 << 20 && options.maximumOscBytes > ControlRoomTerminal.copyLimit * 4 / 3 + 64)
        #expect(options.inlineImages.maximumDecodedBytes <= 16 << 20)
        let own = ControlRoomTerminal.options(showsAnotherMac: false)
        #expect(own.kittyGraphics.storageLimitBytesPerScreen > 0 && own.maximumOscBytes > options.maximumOscBytes)
    }
}
