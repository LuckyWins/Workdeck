import Foundation
import Testing
@testable import Workdeck

/// The rules of a reached plan limit (dialogs spec §5), without the window.
struct ChatLimitTests {
    private let hour: TimeInterval = 3600

    private func at(_ seconds: TimeInterval) -> Date { fixedNow.addingTimeInterval(seconds) }

    private func session(_ status: SessionStatus = .idle, instance: String? = nil) -> ClaudeSession {
        var session = ClaudeSession(id: "s", status: status, since: fixedNow, lastEventAt: fixedNow)
        session.instance = instance
        return session
    }

    /// The limit `now` seconds after `fixedNow` of a chat marked at `marked`, its account's usage read as `readings` say,
    /// one after another; `nil` when it is at none.
    private func limit(
        status: SessionStatus = .idle, marked: TimeInterval? = nil, _ readings: (now: TimeInterval, windows: [UsageWindow])...
    ) -> ChatLimit? {
        var mark = marked.map { LimitMark(at: at($0)) }
        for reading in readings {
            mark?.update(windows: reading.windows, now: at(reading.now))
        }
        let last = readings.last ?? (0, [])
        return ChatLimit.of(session(status), windows: last.windows, mark: mark, now: at(last.now))
    }

    // MARK: A full window

    @Test func aFullWindowIsTheLimit() {
        #expect(limit((0, [window(.fiveHour, 100), window(.sevenDay, 40, resetsIn: 90 * hour)]))
                == ChatLimit(account: "main", window: .fiveHour, resetsAt: at(hour), stoppedMidTask: false))
        #expect(limit((0, [window(.fiveHour, 12), window(.sevenDay, 100, resetsIn: 90 * hour)]))?.window == .sevenDay)
        // Both: the one that holds the chat longer.
        #expect(limit((0, [window(.fiveHour, 100), window(.sevenDay, 100, resetsIn: 90 * hour)]))?.window == .sevenDay)
        #expect(limit((0, [window(.fiveHour, 99.4), window(.sevenDay, 98, resetsIn: 90 * hour)])) == nil)
        #expect(limit((0, [])) == nil)
        // It reset since it was read.
        #expect(limit((hour, [window(.fiveHour, 100)])) == nil)
    }

    @Test func theAccountIsTheChatsInstance() {
        #expect(ChatLimit.of(session(instance: "work"), windows: [window(.fiveHour, 100)], mark: nil, now: fixedNow)?.account == "work")
    }

    @Test func workingMeansStoppedMidTask() {
        let full = [window(.fiveHour, 100)]
        #expect(limit(status: .working, (0, full))?.stoppedMidTask == true)
        #expect(limit(status: .waiting, (0, full))?.stoppedMidTask == true)
        #expect(limit(status: .idle, (0, full))?.stoppedMidTask == false)
        // Compacting goes on with what it interrupted.
        var compacting = session(.compacting)
        #expect(ChatLimit.of(compacting, windows: full, mark: nil, now: fixedNow)?.stoppedMidTask == true)
        compacting.statusBeforeCompact = .idle
        #expect(ChatLimit.of(compacting, windows: full, mark: nil, now: fixedNow)?.stoppedMidTask == false)
        // What said the limit was reached cut a turn short, though the chat reads as idle since.
        #expect(limit(status: .idle, marked: 0, (0, full))?.stoppedMidTask == true)
        #expect(limit(status: .idle, marked: 0, (0, []))?.stoppedMidTask == true)
    }

    // MARK: A mark

    @Test func aMarkIsAboutTheWindowNearestItsEnd() {
        let weekly = window(.sevenDay, 98, resetsIn: 90 * hour)
        #expect(limit(marked: 0, (0, [window(.fiveHour, 30), weekly]))
                == ChatLimit(account: "main", window: .sevenDay, resetsAt: weekly.resetsAt, stoppedMidTask: true))
        #expect(limit(marked: 0, (0, [window(.fiveHour, 99), weekly]))?.window == .fiveHour)
        // Usage not read, or read before much of it was used: no window is named.
        let unknown = ChatLimit(account: "main", window: nil, resetsAt: nil, stoppedMidTask: true)
        #expect(limit(marked: 0, (0, [])) == unknown)
        #expect(limit(marked: 0, (0, [window(.fiveHour, 60), window(.sevenDay, 40, resetsIn: 90 * hour)])) == unknown)
        // Usage read later names it.
        #expect(limit(marked: 0, (0, []), (60, [window(.fiveHour, 100)]))?.window == .fiveHour)
        // A window that ended before the mark says nothing of it.
        #expect(limit(marked: 2 * hour, (2 * hour, [window(.fiveHour, 100)])) == unknown)
    }

    @Test func aMarkEndsAtItsWindowsReset() {
        let full = window(.fiveHour, 99)
        let weekly = window(.sevenDay, 40, resetsIn: 90 * hour)
        #expect(limit(marked: 0, (0, [full, weekly]), (hour - 1, [full, weekly])) != nil)
        // The snapshot still holds the old window, or the next one; also when the window opened only after the reset.
        let next = window(.fiveHour, 3, resetsIn: 6 * hour)
        #expect(limit(marked: 0, (0, [full, weekly]), (hour, [full, weekly])) == nil)
        #expect(limit(marked: 0, (hour + 60, [full, weekly])) == nil)
        #expect(limit(marked: 0, (0, [full, weekly]), (hour + 60, [next, weekly])) == nil)
        #expect(limit(marked: 0, (hour + 60, [next, weekly])) == nil)
        #expect(limit(marked: 0, (hour + 60, [next])) == nil)
    }

    @Test func aMarkThatEndedDoesNotComeBack() {
        let full = window(.fiveHour, 100)
        let next = window(.fiveHour, 3, resetsIn: 6 * hour)
        // The weekly window fills since: it did not stop this chat.
        let weekly = window(.sevenDay, 95, resetsIn: 90 * hour)
        #expect(limit(marked: 0, (0, [full, weekly]), (hour, [next, weekly])) == nil)
        #expect(limit(marked: 0, (0, [full, weekly]), (hour, [next, weekly]), (2 * hour, [next, weekly])) == nil)
        // Also when the week is nearly out only later, whether the mark's own window was known or not.
        let room = window(.sevenDay, 40, resetsIn: 90 * hour)
        let filled = window(.sevenDay, 99, resetsIn: 90 * hour)
        #expect(limit(marked: 0, (0, [window(.fiveHour, 99), room]), (hour, [next, room]), (2 * hour, [next, filled])) == nil)
        #expect(limit(marked: 0, (hour, [next, room]), (2 * hour, [next, filled])) == nil)
        // The next window is full: the chat is at the limit again, and still in the middle of its task.
        let fullAgain = window(.fiveHour, 100, resetsIn: 6 * hour)
        #expect(limit(marked: 0, (0, [full]), (hour, []), (2 * hour, [fullAgain]))
                == ChatLimit(account: "main", window: .fiveHour, resetsAt: fullAgain.resetsAt, stoppedMidTask: true))
    }

    @Test func aMarkNoWindowExplainsEndsWithTheFiveHours() {
        // Usage was read long before the failure, and the 5-hour window is not reported after its reset: with room in
        // the week it was the 5-hour one, which lasts 5 hours at most.
        let weekly = window(.sevenDay, 40, resetsIn: 90 * hour)
        #expect(limit(marked: 0, (4 * hour, [weekly])) != nil)
        #expect(limit(marked: 0, (5 * hour, [weekly])) == nil)
        #expect(limit(marked: 0, (4 * hour, [window(.fiveHour, 60), weekly])) == nil)
        // Nothing known: nothing says it is over.
        #expect(limit(marked: 0, (9 * hour, [])) != nil)
    }
}
