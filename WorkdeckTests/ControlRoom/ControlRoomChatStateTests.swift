import Foundation
import SwiftUI
import Testing
@testable import Workdeck

/// What a chat reads as, asked by all that say it: a chat that its plan limit stopped works nowhere (dialogs spec §5).
/// That its rows say so, and when, is `ControlRoomControllerTests`'.
@MainActor
struct ControlRoomChatStateTests {
    private typealias State = ControlRoomChatState
    private let limit = ChatLimit(account: "main", window: .fiveHour, resetsAt: fixedNow.addingTimeInterval(4800), stoppedMidTask: true)

    private func session(_ status: SessionStatus, silentFor seconds: TimeInterval) -> ClaudeSession {
        let last = fixedNow.addingTimeInterval(-seconds)
        return ClaudeSession(id: "s1", cwd: "/p/api-server", status: status, since: last.addingTimeInterval(-600), lastEventAt: last)
    }

    private func row(_ id: String = "s1", _ status: SessionStatus? = .working, stop: State.Stop? = .atLimit) -> ControlRoomChat {
        ControlRoomChat(
            chat: FeedChat(sessionID: id, agent: .claudeCode, project: "api-server", account: nil), title: "Fix the limiter",
            status: status, tmuxSession: id, lastActivity: fixedNow, preview: nil, stop: stop
        )
    }

    private func tmuxRow(stop: State.Stop? = .atLimit) -> ControlRoomTmuxChat {
        ControlRoomTmuxChat(
            sessionName: "s1", chat: row().chat, title: "Fix the limiter", status: .working, since: fixedNow.addingTimeInterval(-22 * 60),
            lastActivity: fixedNow, isBlank: false, stop: stop
        )
    }

    @Test func aLimitStopsAChatThatWorksOnceItIsSilent() {
        func stops(_ status: SessionStatus, _ seconds: TimeInterval, at limit: ChatLimit?) -> Bool {
            State.stop(of: session(status, silentFor: seconds), at: limit, stoppedAt: nil, now: fixedNow) == .atLimit
        }
        for status in [SessionStatus.working, .compacting] {
            #expect(!stops(status, 0, at: limit) && !stops(status, 29.9, at: limit), "\(status): a call may still run")
            #expect(stops(status, 30, at: limit) && stops(status, 3600, at: limit), "\(status)")
            #expect(!stops(status, 3600, at: nil), "\(status) at no limit is silent through a long call")
        }
        // One that waits for you, or is idle, says so.
        #expect(!stops(.waiting, 3600, at: limit) && !stops(.idle, 3600, at: limit))
    }

    /// No limit holds it any more, and its last event is still the one before it stopped.
    @Test func afterItsLimitAChatStaysStoppedUntilItsNextEvent() {
        func stop(_ status: SessionStatus, after seconds: TimeInterval, at limit: ChatLimit? = nil) -> State.Stop? {
            State.stop(of: session(status, silentFor: 600), at: limit, stoppedAt: fixedNow.addingTimeInterval(-600 - seconds), now: fixedNow)
        }
        #expect(stop(.working, after: 0) == .afterLimit && stop(.compacting, after: 0) == .afterLimit)
        #expect(stop(.working, after: 0, at: limit) == .atLimit, "the next window filled too")
        #expect(stop(.working, after: 1) == nil, "something came of it since")
        #expect(stop(.idle, after: 0) == nil && stop(.waiting, after: 0) == nil)
    }

    @Test func aStoppedChatIsNoneThatWorks() {
        let states: [(state: State, works: Bool, ring: SessionStatus?, word: String)] = [
            (State(.working, stop: nil), true, .working, "working"), (State(.working, stop: .atLimit), false, .idle, "limit"),
            (State(.compacting, stop: .atLimit), false, .idle, "limit"), (State(.waiting, stop: nil), false, .waiting, "waiting for you"),
            (State(.idle, stop: nil), false, .idle, "idle"), (State(nil, stop: nil), false, nil, "ended"),
            (State(.working, stop: .afterLimit), false, .idle, "stopped"), (State(nil, stop: .afterLimit), false, nil, "ended"),
        ]
        for (state, works, ring, word) in states {
            #expect(state.isWorking == works && state.ring == ring && state.word == word, "\(state)")
        }
        // The ring is gray and still, as an idle chat's.
        let motion = ControlRoomMotion(reduceMotion: false)
        #expect(motion.ring(for: State.stopped(.atLimit).ring) == .still && motion.ring(for: State.stopped(.afterLimit).ring) == .still
            && motion.ring(for: State.live(.working).ring) == .arc)
    }

    @Test func itsPaneSaysLimitAlone() throws {
        func look(isCurrent: Bool = true, isRunning: Bool = true, stop: State.Stop? = .atLimit) -> ControlRoomPaneLook {
            .make(slot: 1, chat: tmuxRow(stop: stop), hasKeyboard: false, isRunning: isRunning, now: fixedNow, isCurrent: isCurrent)
        }
        #expect(look(stop: nil).state == "working 22 min")
        // Once the limit is over no mark stands for it: the word does, in an idle chat's gray.
        #expect(look(stop: .afterLimit).state == "stopped" && look(stop: .afterLimit).stateTint == .secondary && !look(stop: .afterLimit).isAtLimit)
        #expect(look().state == "limit" && look().stateTint == .orange && look().border == .plain)
        #expect(look().spoken(isDetached: false) == "Pane 2, api-server, Fix the limiter, limit")
        #expect(look(isCurrent: false).state == "" && look(isRunning: false).state == "ended")
        // The mark is the word: it is not there twice, and nothing stands in its place.
        func pixels(_ look: ControlRoomPaneLook) throws -> ControlRoomPixels {
            let header = ControlRoomPaneHeader(
                look: look, isZoomed: false, isPinned: true, onPick: {}, onZoom: {}, onTogglePin: {}, onClose: {},
                limit: ControlRoomLimitMark(reason: "main reached its 5-hour limit", onContinue: {})
            )
            return try #require(ControlRoomPixels(header, width: 460, dark: true))
        }
        let (stopped, silent, working) = try (pixels(look()), pixels(look(isCurrent: false)), pixels(look(stop: nil)))
        func differences(_ other: ControlRoomPixels) -> Int {
            stride(from: CGFloat(200), to: 460, by: 1).count { x in
                stride(from: CGFloat(6), to: 24, by: 1).contains { y in
                    abs(stopped.color(at: CGPoint(x: x, y: y)).red - other.color(at: CGPoint(x: x, y: y)).red) > 0.05
                }
            }
        }
        #expect(differences(silent) == 0)
        #expect(differences(working) > 20)
    }

    @Test func noFeedSaysThatItWorks() {
        let (stopped, working) = (row(), row("s2", stop: nil))
        let after = row("s3", stop: .afterLimit)
        let everyone = FeedFilter(chat: nil, needsYouOnly: false)
        #expect(ControlRoomWorking.shown(filter: FeedFilter(chat: "s1", needsYouOnly: false), live: [stopped, working]) == nil)
        #expect(ControlRoomWorking.shown(filter: FeedFilter(chat: "s2", needsYouOnly: false), live: [stopped, working]) == .dots)
        #expect(ControlRoomWorking.shown(filter: FeedFilter(chat: "s3", needsYouOnly: false), live: [after, working]) == nil)
        #expect(ControlRoomWorking.shown(filter: everyone, live: [stopped, after]) == nil)
        #expect(ControlRoomWorking.shown(filter: everyone, live: [stopped, working]) == ControlRoomWorkingLine([working]).map(ControlRoomWorking.line))
        #expect(ControlRoomText.chatSubtitle(stopped.chat, state: stopped.state) == "api-server · Claude Code · limit")
        #expect(ControlRoomText.chatSubtitle(after.chat, state: after.state) == "api-server · Claude Code · stopped")
        #expect(ControlRoomText.chatSubtitle(working.chat, state: working.state) == "api-server · Claude Code · working")
    }

    /// The pane's picker, the composer's and ×.
    @Test func whatElseNamesItsStateSaysLimit() throws {
        let rows = ControlRoomPicker.sections(chats: ["s1": tmuxRow()], grid: ControlRoomGrid(), query: "", call: { _ in nil }, now: fixedNow)
        let picked = try #require(rows.first?.1.first)
        #expect(picked.state == .stopped(.atLimit) && picked.state.text(now: fixedNow) == "limit" && picked.state.isOrange)

        let after = ControlRoomPicker.sections(chats: ["s1": tmuxRow(stop: .afterLimit)], grid: ControlRoomGrid(), query: "", call: { _ in nil }, now: fixedNow)
        #expect(after.first?.1.first.map { $0.state.text(now: fixedNow) == "stopped" && !$0.state.isOrange } == true)

        var composer = ComposerModel()
        composer.edit("@", caret: 1, in: .everyone)
        let chat = ComposerChat(
            sessionID: "s1", project: "api-server", name: "Fix the limiter", status: .working, isInTmux: true, lastActivity: fixedNow, stop: .atLimit
        )
        let entry = try #require(composer.picker(in: .everyone, caret: 1, chats: [chat])?.entries.last)
        #expect(entry.note == "api-server · limit" && entry.dimmed == nil)

        for state in [State.stopped(.atLimit), .stopped(.afterLimit)] {
            #expect(ControlRoomPaneClose.decide(state: state, shared: false, screen: .promptEmpty) == .ask(.stoppedAtLimit))
            #expect(ControlRoomPaneClose.decide(state: state, shared: true, screen: .promptEmpty) == .ask(.sharedTerminal))
        }
        #expect(ControlRoomText.paneCloseCardMessage(.stoppedAtLimit) == "The agent stopped at its plan limit. Ending it stops the agent and closes its terminal.")
    }

    /// The rail has no line, so its help tag and label say the limit; the state is not said twice.
    @Test func theRailSaysTheLimit() {
        typealias Row = ControlRoomChatRow
        func text(_ chat: ControlRoomChat, limited: Bool = true) -> ControlRoomRowText {
            ControlRoomRowText(chat, waitingLine: "May I run the tests?", limitLine: limited ? "limit · resets 17:40" : nil, preview: "Done.")
        }
        let (stopped, working) = (row(), row(stop: nil))
        let (waiting, idle) = (row("s1", .waiting, stop: nil), row("s1", .idle, stop: nil))
        #expect(Row.railHelp(text(stopped)) == "Fix the limiter · limit · resets 17:40")
        #expect(Row.railHelp(text(waiting)) == "Fix the limiter · limit · resets 17:40", "the question has the row's line")
        #expect(Row.railHelp(text(working, limited: false)) == "Fix the limiter")
        func label(_ chat: ControlRoomChat, limited: Bool = true) -> String {
            Row.railLabel(text(chat, limited: limited), agent: .claudeCode, state: chat.state)
        }
        #expect(label(stopped) == "Fix the limiter, Claude Code, limit · resets 17:40")
        #expect(label(row(stop: .afterLimit), limited: false) == "Fix the limiter, Claude Code, stopped")
        #expect(label(working) == "Fix the limiter, Claude Code, working, limit · resets 17:40")
        #expect(label(waiting) == "Fix the limiter, Claude Code, waiting for you, limit · resets 17:40")
        #expect(label(idle) == "Fix the limiter, Claude Code, idle, limit · resets 17:40")
        #expect(label(idle, limited: false) == "Fix the limiter, Claude Code, idle")
        // Nothing of it in the full row but its line.
        #expect(text(stopped).line == "limit · resets 17:40" && text(waiting).line == "May I run the tests?")
    }
}
