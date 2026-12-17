import Foundation
import Testing
@testable import Workdeck

@MainActor
struct ControlRoomGridFillTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func grid(_ slots: [String?], pinned: Set<Int> = []) -> ControlRoomGrid {
        ControlRoomGrid(layout: .twoByTwo, slots: slots, pinned: pinned)
    }

    private func chat(_ name: String, _ status: SessionStatus, at minutesAgo: Double, blank: Bool = false) -> ControlRoomTmuxChat {
        let last = now.addingTimeInterval(-minutesAgo * 60)
        return ControlRoomTmuxChat(
            sessionName: name, chat: FeedChat(sessionID: "id-\(name)", agent: .claudeCode, project: "P", account: nil),
            title: nil, status: status, since: last, lastActivity: last, isBlank: blank
        )
    }

    @Test func emptyAutomaticPanesTakeWaitingChatsFirstThenTheNewest() {
        let chats = ["old": chat("old", .idle, at: 30), "new": chat("new", .working, at: 1), "ask": chat("ask", .waiting, at: 50)]
        let result = ControlRoomGridFill.filled(grid([nil, nil, nil, nil]), chats: chats, ended: [], protected: [], zoomed: nil)
        #expect(result.slots.prefix(4) == ["ask", "new", "old", nil])
    }

    @Test func pinnedPanesAreNeverTouched() {
        let chats = ["a": chat("a", .waiting, at: 1)]
        let result = ControlRoomGridFill.filled(grid([nil, "x"], pinned: [0, 1]), chats: chats, ended: ["x"], protected: [], zoomed: nil)
        #expect(result.session(in: 0) == nil && result.session(in: 1) == "x")
        #expect(result.session(in: 2) == "a")
    }

    @Test func anEndedAutomaticPaneTakesTheNextChat() {
        let chats = ["b": chat("b", .idle, at: 5)]
        let result = ControlRoomGridFill.filled(grid(["a", "x", "y", "z"]), chats: chats, ended: ["a"], protected: [], zoomed: nil)
        #expect(result.session(in: 0) == "b")
    }

    @Test func aWaitingChatTakesTheIdlestAutomaticPane() {
        let chats = ["p": chat("p", .idle, at: 10), "q": chat("q", .idle, at: 40), "r": chat("r", .working, at: 90),
                     "s": chat("s", .idle, at: 60), "w": chat("w", .waiting, at: 1)]
        // s is idler than q but has the keyboard; r is older but works.
        let result = ControlRoomGridFill.filled(grid(["p", "q", "r", "s"]), chats: chats, ended: [], protected: [3], zoomed: nil)
        #expect(result.slots.prefix(4) == ["p", "w", "r", "s"])
        // q is protected too (the picker's pane): p, the idlest left, gives way.
        let two = ControlRoomGridFill.filled(grid(["p", "q", "r", "s"]), chats: chats, ended: [], protected: [1, 3], zoomed: nil)
        #expect(two.slots.prefix(4) == ["w", "q", "r", "s"])
    }

    @Test func aProtectedAutomaticPaneIsNotFilledEvenWhenEmptyOrEnded() {
        let chats = ["a": chat("a", .waiting, at: 1), "b": chat("b", .idle, at: 5)]
        let empty = ControlRoomGridFill.filled(grid([nil, nil], pinned: [2, 3]), chats: chats, ended: [], protected: [0], zoomed: nil)
        #expect(empty.session(in: 0) == nil && empty.session(in: 1) == "a")
        let ended = ControlRoomGridFill.filled(grid(["e", nil], pinned: [2, 3]), chats: chats, ended: ["e"], protected: [0], zoomed: nil)
        #expect(ended.session(in: 0) == "e" && ended.session(in: 1) == "a")
    }

    @Test func nothingGivesWayToAChatThatDoesNotWait() {
        let chats = ["p": chat("p", .idle, at: 90), "n": chat("n", .working, at: 0)]
        let start = grid(["p"], pinned: [1, 2, 3])
        #expect(ControlRoomGridFill.filled(start, chats: chats, ended: [], protected: [], zoomed: nil) == start)
    }

    @Test func theZoomedPaneAndAPaneWithoutAChatNeverGiveWay() {
        let chats = ["p": chat("p", .idle, at: 90), "b": chat("b", .idle, at: 99, blank: true), "w": chat("w", .waiting, at: 1)]
        // "gap" runs no chat (after /clear); p is zoomed; b is blank.
        let start = grid(["p", "gap", "b"], pinned: [3])
        let result = ControlRoomGridFill.filled(start, chats: chats, ended: [], protected: [], zoomed: 0)
        #expect(result == start)
    }

    @Test func aChatRememberedInAHiddenPinnedSlotIsNotACandidate() {
        let start = ControlRoomGrid(layout: .twoByOne, slots: [nil, nil, nil, nil, "h"], pinned: [4])
        let result = ControlRoomGridFill.filled(start, chats: ["h": chat("h", .waiting, at: 1)], ended: [], protected: [], zoomed: nil)
        #expect(result == start)
    }

    @Test func fillTwiceChangesNothing() {
        let chats = ["a": chat("a", .idle, at: 9), "b": chat("b", .working, at: 2), "c": chat("c", .waiting, at: 4)]
        let once = ControlRoomGridFill.filled(grid([nil, nil]), chats: chats, ended: [], protected: [], zoomed: nil)
        #expect(ControlRoomGridFill.filled(once, chats: chats, ended: [], protected: [], zoomed: nil) == once)
    }

    @Test func aNewerWorkingChatDoesNotReplaceAShownOne() {
        let chats = ["a": chat("a", .idle, at: 90), "b": chat("b", .working, at: 0)]
        let start = grid(["a"], pinned: [1, 2, 3])
        #expect(ControlRoomGridFill.filled(start, chats: chats, ended: [], protected: [], zoomed: nil) == start)
    }

    @Test func openTakesEmptyThenEndedThenIdlestThenOldestWorking() {
        let chats = ["i1": chat("i1", .idle, at: 5), "i2": chat("i2", .idle, at: 50), "w1": chat("w1", .working, at: 70), "w2": chat("w2", .working, at: 9)]
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["i1", nil]), chats: chats, ended: [], protected: []) == 1)
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["i1", "e", "i2", "w1"]), chats: chats, ended: ["e"], protected: []) == 1)
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["i1", "w1", "i2", "w2"]), chats: chats, ended: [], protected: []) == 2)
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["w2", "w1", "i2", "i1"]), chats: chats, ended: [], protected: [2]) == 3)
        // Ruling C49: a pinned pane left empty comes before a working chat is displaced.
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["w2", "w1"], pinned: [2, 3]), chats: chats, ended: [], protected: []) == 2)
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["w2", "w1", "x", "y"], pinned: [2, 3]), chats: chats, ended: [], protected: []) == 1)
    }

    @Test func openNeverTakesAPaneThatNeedsYouAPinnedChatOrTheKeyboards() {
        let chats = ["a": chat("a", .waiting, at: 1), "b": chat("b", .waiting, at: 2), "k": chat("k", .idle, at: 99)]
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["a", "b", "k", "x"], pinned: [3]), chats: chats, ended: [], protected: [2]) == nil)
        // Two protected panes, empty and idle: Open takes neither, but the pane left empty.
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["a", nil, "k"], pinned: [3]), chats: chats, ended: [], protected: [1, 2]) == 3)
        // The pane left empty comes before the idle chat's (ruling C49); with it showing a chat, the idle one gives way.
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["a", nil, "k"], pinned: [3]), chats: chats, ended: [], protected: [1]) == 3)
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["a", nil, "k", "x"], pinned: [3]), chats: chats, ended: [], protected: [1]) == 2)
    }

    @Test func aNewChatTakesAnEmptyOrEndedAutomaticPane() {
        #expect(ControlRoomGridFill.paneForNew(in: grid(["a", nil], pinned: [1]), ended: []) == 2)
        #expect(ControlRoomGridFill.paneForNew(in: grid(["a", "e", "c", "d"], pinned: [0]), ended: ["a", "e"]) == 1)
        #expect(ControlRoomGridFill.paneForNew(in: grid(["a", "b", "c", "d"]), ended: []) == nil)
    }

    /// Ruling C49: with no empty or ended automatic pane, Open takes a pinned pane that is empty, then one whose chat
    /// ended, before it displaces a chat (the idlest, then the quietest working automatic pane); the pinned pane stays
    /// pinned. Never a pinned pane showing a chat or one with no chat yet, nor a protected one.
    @Test func openTakesAPinnedEmptyThenEndedPaneBeforeDisplacingAChat() {
        let chats = ["a": chat("a", .waiting, at: 1), "p": chat("p", .idle, at: 99)]
        let all: Set<Int> = [0, 1, 2, 3]
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["p", "e", nil, "a"], pinned: all), chats: chats, ended: ["e"], protected: []) == 2)
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["p", "e", "q", "a"], pinned: all), chats: chats, ended: ["e"], protected: []) == 1)
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["p", "q", "r", "a"], pinned: all), chats: chats, ended: [], protected: []) == nil)
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["p", "e", nil, "a"], pinned: all), chats: chats, ended: ["e"], protected: [1, 2]) == nil)
        // Before the idle chat's automatic pane; an empty or ended automatic pane still comes first.
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["p", nil], pinned: [1, 2, 3]), chats: chats, ended: [], protected: []) == 1)
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["e", nil], pinned: [1, 2, 3]), chats: chats, ended: ["e"], protected: []) == 0)
        // No pinned pane free: the idle chat gives way. A hidden pinned pane is never taken.
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["p", "a", "q", "r"], pinned: [1, 2, 3]), chats: chats, ended: [], protected: []) == 0)
        let twoByOne = ControlRoomGrid(layout: .twoByOne, slots: ["p", "a"], pinned: [0, 1, 2])
        #expect(ControlRoomGridFill.paneForOpen(in: twoByOne, chats: chats, ended: [], protected: []) == nil)
    }

    /// The same for a new chat, whatever the pane's protection: a pinned empty pane, then a pinned ended one.
    @Test func withNoAutomaticPaneANewChatTakesAPinnedEmptyThenEndedPane() {
        let all: Set<Int> = [0, 1, 2, 3]
        #expect(ControlRoomGridFill.paneForNew(in: grid(["a", "e", nil, "d"], pinned: all), ended: ["e"]) == 2)
        #expect(ControlRoomGridFill.paneForNew(in: grid(["a", "e", "c", "d"], pinned: all), ended: ["e"]) == 1)
        #expect(ControlRoomGridFill.paneForNew(in: grid(["a", "b", "c", "d"], pinned: all), ended: []) == nil)
        #expect(ControlRoomGridFill.paneForNew(in: grid(["a", nil, "c", "d"], pinned: [1]), ended: []) == 1)
        #expect(ControlRoomGridFill.paneForNew(in: grid([nil, nil, "c", "d"], pinned: [0]), ended: []) == 1)
        let twoByOne = ControlRoomGrid(layout: .twoByOne, slots: ["a", "b"], pinned: [0, 1, 2])
        #expect(ControlRoomGridFill.paneForNew(in: twoByOne, ended: []) == nil)
    }

    @Test func aZoomedEmptyOrEndedPaneIsNotFilled() {
        let chats = ["a": chat("a", .idle, at: 5)]
        let empty = ControlRoomGridFill.filled(grid([nil, nil]), chats: chats, ended: [], protected: [], zoomed: 0)
        #expect(empty.session(in: 0) == nil && empty.session(in: 1) == "a")
        let ended = ControlRoomGridFill.filled(grid(["e", nil]), chats: chats, ended: ["e"], protected: [], zoomed: 0)
        #expect(ended.session(in: 0) == "e" && ended.session(in: 1) == "a")
    }

    @Test func twoWaitingChatsOneIdlePaneTheNewestTakesItAndNothingMoreChanges() {
        let chats = ["p": chat("p", .idle, at: 9), "w1": chat("w1", .waiting, at: 1), "w2": chat("w2", .waiting, at: 2)]
        let start = grid(["p"], pinned: [1, 2, 3])
        let once = ControlRoomGridFill.filled(start, chats: chats, ended: [], protected: [], zoomed: nil)
        #expect(once.session(in: 0) == "w1" && !once.slots.contains("w2"))
        #expect(ControlRoomGridFill.filled(once, chats: chats, ended: [], protected: [], zoomed: nil) == once)
    }

    @Test func tiesFillByNameAndGiveWayInSlotOrder() {
        let tied = ["a": chat("a", .idle, at: 5), "b": chat("b", .idle, at: 5)]
        let filled = ControlRoomGridFill.filled(grid([nil, nil], pinned: [2, 3]), chats: tied, ended: [], protected: [], zoomed: nil)
        #expect(filled.session(in: 0) == "a" && filled.session(in: 1) == "b")
        let chats = ["p": chat("p", .idle, at: 10), "q": chat("q", .idle, at: 10), "w": chat("w", .waiting, at: 1)]
        let result = ControlRoomGridFill.filled(grid(["p", "q"], pinned: [2, 3]), chats: chats, ended: [], protected: [], zoomed: nil)
        #expect(result.session(in: 0) == "w" && result.session(in: 1) == "q")
    }

    @Test func openSkipsAnEndedPaneThatHoldsTheKeyboard() {
        let chats = ["j": chat("j", .idle, at: 50)]
        #expect(ControlRoomGridFill.paneForOpen(in: grid(["e", "f", "j"], pinned: [3]), chats: chats, ended: ["e", "f"], protected: [0]) == 1)
    }
}
