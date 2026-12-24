import AppKit
import SwiftTerm
import SwiftUI
import Testing
@testable import Workdeck

/// The panes of the other Mac's chats, as Control Room has them: its grid in a window off every screen, each pane with the `ssh`
/// that the app starts, over the link's own connection to the private `sshd`.
extension LiveMacsTests {
    private typealias Views = ControlRoomGridViewsTests

    /// Control Room here, over the link.
    @MainActor private final class Room {
        let macs: TwoMacs
        let grid: ControlRoomGridController
        let room: ControlRoomController
        let window: NSWindow
        /// How long each try to attach again was put off.
        let pauses: LockedValue<[Duration]>

        init(_ macs: TwoMacs, _ grid: ControlRoomGridController, _ room: ControlRoomController, _ window: NSWindow, _ pauses: LockedValue<[Duration]>) {
            (self.macs, self.grid, self.room, self.window, self.pauses) = (macs, grid, room, window, pauses)
        }

        func name(_ session: String = "t") -> String { MacChatID.make(macs.there.id, session)! }

        /// The terminals of the other Mac's chats that show `text`, the ones still behind a last screen too.
        func terminals(with text: String = "") -> [ControlRoomTerminal] {
            Views.terminals(in: window).filter { $0.showsAnotherMac && (text.isEmpty || Views.screen(of: $0).contains(text)) }
        }

        /// The one a pane shows, with the chat on it and nothing over it.
        func attached(_ text: String = "hello there", sourceLocation: SourceLocation = #_sourceLocation) async throws -> ControlRoomTerminal {
            func shown() -> ControlRoomTerminal? {
                terminals(with: text).first { $0.process.running && Views.dimming(of: $0, in: window) == 1 }
            }
            try await eventually("the chat shows", sourceLocation: sourceLocation) { shown() != nil }
            return try #require(shown())
        }

        func type(_ text: String) {
            for letter in text { Views.press(String(letter), characters: String(letter), modifiers: [], keyCode: letter == "\r" ? 36 : 0, in: window) }
        }

        /// Gives a chat's pane the keyboard, and waits for it.
        func focus(_ session: String, _ terminal: ControlRoomTerminal) async throws {
            grid.focus(try #require(grid.grid.slot(of: session)))
            try await eventually("the keyboard") { window.firstResponder === terminal }
        }
    }

    /// The `ssh` that this app runs: the link's, and one for each pane.
    private static func clientsHere() -> [Int32] {
        UserProcesses.all().filter { CodexProcess.parentPID($0) == getpid() && UserProcesses.file(of: $0) == "/usr/bin/ssh" }
    }

    /// Once the Macs are linked. `here`: this Mac's own chats, by their sessions in `tmuxHere`. The tries to attach again come ten
    /// times sooner than the app has them.
    private func inControlRoom(
        _ macs: TwoMacs, grid setup: ControlRoomGrid = ControlRoomGrid(layout: .twoByOne), here: [String] = [],
        tmuxHere: ChatTerminalRealTmuxTests.RealTmux? = nil, _ body: (Room) async throws -> Void
    ) async throws {
        let fixture = ControlRoomFixture(), defaults = makeTestDefaults(), pauses = LockedValue<[Duration]>([])
        fixture.lists.claude = here.map { ClaudeSession(id: $0, cwd: "/p/Workdeck", status: .idle, since: fixedNow, lastEventAt: fixedNow) }
        fixture.tmux.names = Dictionary(uniqueKeysWithValues: here.map { ($0, $0) })
        ControlRoomGridStore(defaults: defaults).save(setup)
        let room = fixture.makeController(otherMacs: macs.macs.others)
        let grid = ControlRoomGridController(
            controlRoom: room, store: ControlRoomGridStore(defaults: defaults), bringForward: {},
            sleep: {
                pauses.value += [$0]
                try await Task.sleep(for: $0 / 10)
            }
        )
        let adding = try ControlRoomMacsFixture()
        grid.macs = ControlRoomMacs(controller: macs.macs, adding: adding.sources, openMacsSettings: {})
        room.onOpenChange = { grid.windowOpenChanged($0) }
        macs.macs.others.onChange = { room.otherMacChanged($0) }
        room.isOpen = true
        defer { room.isOpen = false }
        await room.settle()
        // Never the socket of the user's own chats, which a pane of this Mac would open.
        let client = ControlRoomPaneTmux(binary: { WorkdeckTmuxController.installedTmux() }, socketName: tmuxHere?.socket ?? "workdeck-test-none")
        try #require(client.socketName.hasPrefix("workdeck-test-"))
        let view = ControlRoomGridView(grid: grid, controlRoom: room).environment(\.controlRoomPaneTmux, client)
        try await Views.show(view, size: CGSize(width: 1100, height: 700)) { try await body(Room(macs, grid, room, $0, pauses)) }
    }

    /// One chat there, `t`, that the link told of.
    private func startTold(_ macs: TwoMacs) async throws {
        try macs.startChat()
        macs.chatsThere = .made([.made("chat-1", tmuxSession: "t")])
        try await macs.link()
    }

    /// This Mac has a session of the same name.
    @Test func aPanesKeysArriveThereOnly() async throws {
        try await onTwoMacs { macs in
            let local = ChatTerminalRealTmuxTests.RealTmux()
            defer { local.finish() }
            _ = try local.start("printf 'hello here'; exec cat")
            func screenHere() -> String { local.call(["capture-pane", "-p", "-t", "=t:"])?.output ?? "" }
            try await startTold(macs)
            try await inControlRoom(macs, here: ["t"], tmuxHere: local) { room in
                let theirs = try await room.attached()
                try await eventually("this Mac's chat") { Views.terminals(in: room.window).contains { Views.screen(of: $0).contains("hello here") } }
                let mine = try #require(Views.terminals(in: room.window).first { !$0.showsAnotherMac })
                try await room.focus(room.name(), theirs)
                room.type("for that Mac\r")
                try await eventually("it arrived there") { macs.screenThere().contains("for that Mac") && Views.screen(of: theirs).contains("for that Mac") }
                try await room.focus("t", mine)
                room.type("for this one\r")
                try await eventually("it arrived here") { screenHere().contains("for this one") }
                #expect(!screenHere().contains("that Mac") && !macs.screenThere().contains("this one"))
                #expect(!Views.screen(of: mine).contains("that Mac") && !Views.screen(of: theirs).contains("this one"))
            }
        }
    }

    @Test func aPanesNewSizeArrivesThere() async throws {
        try await onTwoMacs { macs in
            try await startTold(macs)
            try await inControlRoom(macs) { room in
                let terminal = try await room.attached()
                let slot = try #require(room.grid.grid.slot(of: room.name()))
                @MainActor func size() -> String { "\(terminal.terminalDimensions.cols)x\(terminal.terminalDimensions.rows)" }
                @MainActor func arrives(_ what: Comment, after old: String) async throws {
                    try await eventually(what, within: .seconds(5)) {
                        size() != old && macs.clients("#{client_width}x#{client_height} #{window_width}x#{window_height}") == ["\(size()) \(size())"]
                    }
                }
                try await arrives("the first size", after: "")
                // A border's drag, as its view hands it on.
                let equal = size()
                for step in 1...20 {
                    let share = 0.5 - 0.01 * Double(step)
                    let shape = try #require(ControlRoomGridShape(axis: .columns, lines: [.init(share: share, panes: [1]), .init(share: 1 - share, panes: [1])]))
                    room.grid.resize(to: shape, of: ControlRoomGridLayout.twoByOne.id)
                    try await Task.sleep(for: .milliseconds(10))
                }
                room.grid.resizeEnded()
                try await arrives("the dragged size", after: equal)
                let dragged = size()
                room.grid.toggleZoom(of: slot)
                try await arrives("the zoomed size", after: dragged)
                let zoomed = size()
                room.grid.toggleZoom(of: slot)
                try await arrives("the size before", after: zoomed)
                #expect(size() == dragged)
                // The same client all along.
                #expect(terminal.process.running && room.grid.attaches[room.name(), default: 0] == 0)
            }
        }
    }

    enum Cut: CaseIterable {
        /// The connection breaks: both of `sshd`'s processes for it are gone.
        case connection
        /// The link's own `ssh` here, which holds the connection.
        case sshHere
    }

    @Test(arguments: Cut.allCases) func aCutPaneKeepsItsScreenAndComesBack(cut: Cut) async throws {
        try await onTwoMacs { macs in
            try await startTold(macs)
            let link = Self.clientsHere()
            try #require(link.count == 1)
            try await inControlRoom(macs) { room in
                let terminal = try await room.attached()
                let screen = Views.screen(of: terminal), old = Self.clientsHere(), logins = macs.logins
                try #require(old.count == 2)
                switch cut {
                case .connection: macs.sessions().filter { UserProcesses.file(of: $0) == "/usr/libexec/sshd-session" }.forEach { kill($0, SIGKILL) }
                case .sshHere: kill(link[0], SIGKILL)
                }
                try await eventually("offline", within: .seconds(2)) { macs.offline == .noAnswer }
                try await eventually("the last screen, dimmed", within: .seconds(1)) { Views.dimming(of: terminal, in: room.window) < 0.5 }
                try await eventually("no ssh of it is left here", within: .seconds(2)) { !old.contains { kill($0, 0) == 0 } }
                // Whatever `ssh` said as it ended is read by now, or until the next one draws.
                var changes: Set<String> = []
                try await eventually("another terminal") {
                    if Views.screen(of: terminal) != screen { changes.insert(Views.screen(of: terminal)) }
                    return terminal.window == nil || Views.dimming(of: terminal, in: room.window) == 0
                }
                #expect(changes.isEmpty, "\(changes)")
                let next = try await room.attached()
                #expect(next !== terminal && room.grid.attaches[room.name()] == 1 && room.pauses.value.count <= 1)
                try await eventually("one client there") { macs.clients("#{client_pid}").count == 1 }
                #expect(macs.logins == logins + 1 && Self.clientsHere().count == 2 && macs.chatRuns)
            }
        }
    }

    /// The link stays, so each try goes over the same connection.
    @Test func aPaneWhoseTerminalAloneEndsIsTriedAFewTimes() async throws {
        try await onTwoMacs { macs in
            try await startTold(macs)
            let link = macs.commands()
            try await inControlRoom(macs) { room in
                let name = room.name()
                for attempt in 0...4 {
                    _ = try await room.attached()
                    #expect(room.grid.attaches[name, default: 0] == attempt)
                    let theirs = macs.commands().filter { !link.contains($0) }
                    try #require(theirs.count == 1)
                    kill(theirs[0], SIGKILL)
                    try await eventually("it is over") { room.grid.attaches[name, default: 0] > attempt || room.grid.isDetached(name) }
                }
                #expect(room.grid.isDetached(name) && room.pauses.value == [1, 2, 5, 10].map { .seconds($0) })
                #expect(room.terminals(with: "hello there").count == 1, "the last screen stays")
                room.grid.attachAgain(name)
                _ = try await room.attached()
                #expect(macs.logins == 1 && macs.offline == nil && macs.commands().filter(link.contains) == link)
            }
        }
    }

    @Test func aPaneThatGoesLeavesNoClient() async throws {
        try await onTwoMacs { macs in
            try await startTold(macs)
            let link = Self.clientsHere()
            @MainActor func onlyTheLinkIsLeft(_ what: Comment) async throws {
                try await eventually(what, within: .seconds(3)) { Self.clientsHere() == link && macs.clients("#{client_pid}").isEmpty }
                try await eventually("one command there", within: .seconds(3)) { macs.commandsThere() == 1 }
                #expect(macs.chatRuns)
            }
            // The panes on top are the user's to leave empty, so the chat stays in the third.
            let name = try #require(MacChatID.make(macs.there.id, "t"))
            let setup = ControlRoomGrid(layout: .twoByTwo, slots: [nil, nil, name], pinned: [0, 1, 2])
            try await inControlRoom(macs, grid: setup) { room in
                _ = try await room.attached()
                room.grid.setLayout(.twoByOne)
                try await onlyTheLinkIsLeft("a smaller layout")
                room.grid.setLayout(.twoByTwo)
                _ = try await room.attached()
                await room.grid.close(2, session: name)
                try await onlyTheLinkIsLeft("×")
                #expect(room.grid.show(session: name, isNew: false))
                _ = try await room.attached()
            }
            try await onlyTheLinkIsLeft("the window closed")
            try await inControlRoom(macs) { room in
                _ = try await room.attached()
                macs.macs.stop()
                try await eventually("quit", within: .seconds(3)) { Self.clientsHere().isEmpty && macs.clients("#{client_pid}").isEmpty && macs.commandsThere() == 0 }
                #expect(macs.chatRuns)
            }
        }
    }

    @Test func aPaneOfAMacThatRemovedThisOneIsNotTriedAgain() async throws {
        try await onTwoMacs { macs in
            try await startTold(macs)
            try await inControlRoom(macs) { room in
                let terminal = try await room.attached()
                let screen = Views.screen(of: terminal), started = ContinuousClock.now
                #expect(macs.visitors.remove(macs.here.id))
                try await eventually("the terminal is over there", within: .seconds(1)) { macs.clients("#{client_pid}").isEmpty && macs.commandsThere() == 0 }
                try await eventually("offline", within: .seconds(1)) {
                    if case .offline = room.grid.place(of: room.name()) { true } else { false }
                }
                #expect(ContinuousClock.now - started < .seconds(1.5))
                try await eventually("removed there") { macs.offline == .removedThere && Self.clientsHere().isEmpty }
                let connections = macs.log.count { $0.contains("Connection from ") }
                // The first pause would be over, of the link's tries and of the pane's.
                try await Task.sleep(for: .seconds(2))
                #expect(macs.log.count { $0.contains("Connection from ") } == connections && Self.clientsHere().isEmpty)
                #expect(room.grid.attaches[room.name(), default: 0] == 0)
                #expect(Views.screen(of: terminal) == screen && Views.dimming(of: terminal, in: room.window) < 0.5)
                #expect(macs.chatRuns)
            }
        }
    }

    @Test func sixPanesAndTheLinkShareOneLogin() async throws {
        try await onTwoMacs { macs in
            let names = (1...6).map { "chat-\($0)" }
            try macs.startChat()
            for name in names { try macs.startChat(in: name, "printf 'I am \(name).'; exec cat") }
            macs.chatsThere = .made(names.map { .made($0, tmuxSession: $0) })
            try await macs.link()
            try await inControlRoom(macs, grid: ControlRoomGrid(layout: .threeByTwo)) { room in
                for name in names { _ = try await room.attached("I am \(name).") }
                #expect(macs.clients("#{session_name}").sorted() == names && Self.clientsHere().count == 7)
                #expect(macs.logins == 1)
                // All come back with the next one.
                macs.sessions().filter { UserProcesses.file(of: $0) == "/usr/libexec/sshd-session" }.forEach { kill($0, SIGKILL) }
                try await eventually("offline") { macs.offline == .noAnswer }
                for name in names { _ = try await room.attached("I am \(name).") }
                #expect(macs.clients("#{session_name}").sorted() == names && Self.clientsHere().count == 7)
                #expect(macs.logins == 2)
            }
        }
    }

    /// The Mac there knows its chats before it knows their sessions.
    @Test func aKeptPaneComesBackAfterARestartThere() async throws {
        try await onTwoMacs { macs in
            try await startTold(macs)
            let name = try #require(MacChatID.make(macs.there.id, "t"))
            try await inControlRoom(macs, grid: ControlRoomGrid(layout: .twoByOne, slots: [nil, name], pinned: [0, 1])) { room in
                _ = try await room.attached()
                macs.quitThere()
                try await eventually("not running") { macs.offline == .notRunning }
                try await eventually("no client there") { macs.clients("#{client_pid}").isEmpty }
                macs.chatsThere = nil
                try macs.reopenThere()
                macs.macs.tryAll()
                try await macs.areLinked()
                #expect(room.grid.place(of: name) == .connecting(mac: "Mac mini") && macs.clients("#{client_pid}").isEmpty)
                macs.chatsThere = .made([.made("t")])
                try await eventually("the chat without its session") { macs.macs.others.sessions.count == 1 }
                #expect(room.grid.place(of: name) == .connecting(mac: "Mac mini") && macs.clients("#{client_pid}").isEmpty)
                macs.chatsThere = .made([.made("t", tmuxSession: "t")])
                _ = try await room.attached()
                #expect(room.grid.grid.slot(of: name) == 1 && room.grid.isPinned(1) && macs.clients("#{client_pid}").count == 1)
            }
        }
    }

    /// The pasteboard is one of the check's own.
    @Test func onlyTheUsersOwnCopyIsTaken() async throws {
        try await onTwoMacs { macs in
            let copy = "printf 'by key' | '\(macs.tmux.tmux.path)' load-buffer -w -"
            try macs.startChat("printf 'hello there\\n'; while IFS= read -r line; do [ \"$line\" = copy ] && \(copy); echo \"said $line\"; done")
            macs.chatsThere = .made([.made("chat-1", tmuxSession: "t")])
            try await macs.link()
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            func copied() -> String? { pasteboard.string(forType: .string) }
            try await inControlRoom(macs) { room in
                let terminal = try await room.attached()
                terminal.pasteboard = pasteboard
                pasteboard.clearContents()
                /// Sent by tmux there, then a word that comes after it on the same stream.
                @MainActor func sendUnasked(_ word: String) async throws {
                    let client = try #require(macs.clients("#{client_name}").first)
                    #expect(macs.tmux.call(["set-buffer", "-w", "-t", client, "unasked"])?.status == 0)
                    _ = macs.tmux.call(["send-keys", "-t", "=t:", word, "Enter"])
                    try await eventually("what came after it") { Views.screen(of: terminal).contains("said \(word)") }
                }
                try await sendUnasked("one")
                #expect(copied() == nil)

                // Over the first word, as the chat's own drag: tmux there copies on release.
                let cell = CGSize(width: terminal.bounds.width / CGFloat(terminal.terminalDimensions.cols),
                                  height: terminal.bounds.height / CGFloat(terminal.terminalDimensions.rows))
                @MainActor func mouse(_ type: NSEvent.EventType, column: CGFloat) throws -> NSEvent {
                    let point = CGPoint(x: (column + 0.5) * cell.width, y: terminal.bounds.height - cell.height / 2)
                    return try ControlRoomTerminalTests.mouse(type, terminal.convert(point, to: nil), in: room.window)
                }
                terminal.mouseDown(with: try mouse(.leftMouseDown, column: 0))
                // At a hand's pace: tmux sends a copy to no client that it still has to draw anew.
                for column in 1...5 {
                    terminal.mouseDragged(with: try mouse(.leftMouseDragged, column: CGFloat(column)))
                    try await Task.sleep(for: .milliseconds(50))
                    try await eventually("tmux follows") {
                        macs.tmux.call(["display-message", "-p", "-t", "=t:", "#{selection_end_x}"])?.output == "\(column)\n"
                    }
                }
                terminal.mouseUp(with: try mouse(.leftMouseUp, column: 5))
                try await eventually("the dragged words") { copied() != nil }
                #expect(copied() == "hello")

                // The user has done nothing for longer than a copy may take.
                pasteboard.clearContents()
                try await Task.sleep(for: .seconds(ControlRoomTerminal.copyWindow + 0.2))
                try await sendUnasked("two")
                #expect(copied() == nil)

                try await room.focus(room.name(), terminal)
                room.type("copy")
                let key = try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: room.window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
                // AppKit names the key only while the app gets it from the system.
                terminal.currentEvent = { key }
                room.window.sendEvent(key)
                try await eventually("the chat's own copy") { copied() != nil }
                #expect(copied() == "by key")
            }
        }
    }
}
