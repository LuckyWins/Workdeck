import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// Why another Mac shows no chats, and what How to… says (other Macs clarity spec §3).
@MainActor
@Suite(.serialized)
struct ControlRoomMacNoteTests {
    private typealias Views = ControlRoomGridViewsTests
    private typealias Cards = ControlRoomNewChatCardTests
    private typealias Rows = ControlRoomMacRowsTests

    private func state(tmux: Bool = true, claude: Bool = true, codex: Bool = true) -> MacState {
        MacState(chats: [], hasTmux: tmux, hasClaudeHooks: claude, hasCodexHooks: codex)
    }

    @Test func itSaysWhatIsMissing() {
        #expect(ControlRoomMacNote.of(nil) == nil)
        for tmux in [true, false] { #expect(ControlRoomMacNote.of(state(tmux: tmux, claude: false, codex: false)) == .hooksOff) }
        #expect(ControlRoomMacNote.of(state(tmux: false, codex: false)) == .noTmux)
        #expect(ControlRoomMacNote.of(state(tmux: false, claude: false)) == .noTmux)
        for (claude, codex) in [(true, true), (true, false), (false, true)] {
            #expect(ControlRoomMacNote.of(state(claude: claude, codex: codex)) == nil)
        }
        #expect(ControlRoomMacNote.hooksOff.text == "Session hooks are off there, so its chats do not show.")
        #expect(ControlRoomMacNote.noTmux.text == "No tmux there: its terminals do not open here.")
    }

    @Test func theStepsAreForThatMac() {
        func steps(_ note: ControlRoomMacNote, on name: String = "mini") -> [String] {
            ControlRoomMacHelp(name: name, note: note).steps.map { String($0.characters) }
        }
        #expect(steps(.hooksOff) == [
            "On mini: open Workdeck → Settings → Claude Code → Session hooks → Connect…",
            "On mini: open Workdeck → Settings → Codex → Session hooks → Connect…",
        ])
        #expect(steps(.noTmux) == ["On mini: run brew install tmux in Terminal, or choose Install tmux… in Workdeck's Set up Control Room."])
        #expect(steps(.noTmux, on: "*a*")[0].hasPrefix("On *a*: "), "a name is no Markdown")
        let help = ControlRoomMacHelp(name: "mini", note: .noTmux)
        #expect(!"\(help)".contains("mini") && Mirror(reflecting: help).children.isEmpty)
    }

    /// The line under the heading, there while it is so, and its card.
    @Test func theLineOpensItsCard() async throws {
        let macs = try ControlRoomMacsFixture()
        let others = OtherMacs(clock: ContinuousClock())
        func mac(_ status: MacStatus) -> SeenMac { SeenMac(id: .mini, name: "mini", fullName: "Mac mini — sam.rivers", version: "1.5.1", status: status) }
        others.update([mac(.connected(since: fixedNow))])
        others.receive(state(claude: false, codex: false), from: .mini)
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let room = fixture.makeController(otherMacs: others)
        let grid = fixture.makeGrid(for: room)
        others.onChange = { room.otherMacChanged($0) }
        grid.macs = macs.macs
        try await Views.show(ControlRoomWindow(controller: room, grid: grid).preferredColorScheme(.dark), size: CGSize(width: 1400, height: 900)) { window in
            window.appearance = NSAppearance(named: .darkAqua)
            @MainActor func lines() -> [Cards.Line] { (try? Rows.list(in: window)) ?? [] }
            var button: Cards.Line?
            await Views.expectSoon("no line: \(lines().map(\.text))") {
                button = lines().first { $0.shows("How to") }
                return button != nil && ["Session hooks are off", "do not show"].allSatisfy { words in lines().contains { $0.shows(words) } }
            }
            Views.click(at: try #require(button).frame.center, in: window)
            await Views.expectSoon("no card") { Views.shownCardFrame(in: window) != nil }
            guard case let .macHelp(help) = grid.dialogs.open else { return #expect(Bool(false), "it opened no card") }
            #expect(help == ControlRoomMacHelp(name: "mini", note: .hooksOff))
            #expect(!grid.openMacHelp(.mini, .noTmux), "one card at a time")
            let read = await Cards.lines(inTheCardOf: window, inPieces: true, untilOneShows: "On mini")
            for words in ["Session hooks are off there", "On mini: open Workdeck", "Done"] {
                #expect(read.contains { $0.shows(words) }, "no \(words): \(read.map(\.text))")
            }
            Cards.return(in: window)
            #expect(grid.dialogs.open == nil)
            // Offline, its heading says so and nothing else does.
            others.update([mac(.offline(.noAnswer, since: fixture.now))])
            await Views.expectSoon("it stays") { !lines().contains { $0.shows("How to") } && lines().contains { $0.shows("offline") } }
        }
        #expect(!grid.openMacHelp(.studio, .noTmux), "no such Mac")
    }
}
