import Foundation
import Testing
@testable import Workdeck

/// The rules of a reached plan limit (dialogs spec §5), without the window.
struct ChatLimitTests {
    private let hour: TimeInterval = 3600
    /// The chat's account reached a limit, and nothing says which.
    private let unnamed = ChatLimit(account: "main", window: nil, resetsAt: nil, stoppedMidTask: true)

    private func at(_ seconds: TimeInterval) -> Date { fixedNow.addingTimeInterval(seconds) }

    private func session(_ status: SessionStatus = .idle, instance: String? = nil) -> ClaudeSession {
        var session = ClaudeSession(id: "s", status: status, since: fixedNow, lastEventAt: fixedNow)
        session.instance = instance
        return session
    }

    /// A window that ends `hours` after `fixedNow`.
    private func fiveHour(_ percent: Double, until hours: Double = 1) -> UsageWindow { window(.fiveHour, percent, resetsIn: hours * hour) }
    private func week(_ percent: Double, until hours: Double = 90) -> UsageWindow { window(.sevenDay, percent, resetsIn: hours * hour) }

    /// A look at the account's usage `hours` after `fixedNow`: captured then, or at `captured`.
    private struct Look {
        var now: Date
        var usage: UsageSnapshot?
    }

    private func look(_ hours: Double, captured: Double? = nil, _ windows: UsageWindow...) -> Look {
        Look(now: at(hours * hour), usage: UsageSnapshot(
            capturedAt: at((captured ?? hours) * hour),
            fiveHour: windows.first { $0.kind == .fiveHour }, sevenDay: windows.first { $0.kind == .sevenDay }
        ))
    }

    private func noUsage(_ hours: Double) -> Look { Look(now: at(hours * hour)) }

    /// The limit at the last of `looks`, made one after another, of a chat whose turn `sign` cut short at `fixedNow`.
    private func marked(_ looks: Look..., by sign: LimitMark.Sign = .failure) -> ChatLimit? {
        var mark = LimitMark(at: fixedNow, sign: sign)
        var full = FullWindows()
        for look in looks {
            full.update(usage: look.usage, lastWorkAt: nil, now: look.now)
            mark.update(usage: look.usage, now: look.now)
        }
        return ChatLimit.of(session(), full: full.stopping, mark: mark)
    }

    /// The same of a chat nothing was said of.
    private func unmarked(_ look: Look, _ status: SessionStatus = .idle) -> ChatLimit? {
        var full = FullWindows()
        full.update(usage: look.usage, lastWorkAt: nil, now: look.now)
        return ChatLimit.of(session(status), full: full.stopping, mark: nil)
    }

    // MARK: A full window

    @Test func aFullWindowIsTheLimit() {
        #expect(unmarked(look(0, fiveHour(100), week(40)))
                == ChatLimit(account: "main", window: .fiveHour, resetsAt: at(hour), stoppedMidTask: false))
        #expect(unmarked(look(0, fiveHour(12), week(100)))?.window == .sevenDay)
        // Both: the one that holds the chat longer.
        #expect(unmarked(look(0, fiveHour(100), week(100)))?.window == .sevenDay)
        #expect(unmarked(look(0, fiveHour(99.4), week(98))) == nil)
        #expect(unmarked(look(0)) == nil)
        #expect(unmarked(noUsage(0)) == nil)
        // It reset since it was read.
        #expect(unmarked(look(1, captured: 0, fiveHour(100))) == nil)
    }

    @Test func theAccountIsTheChatsInstance() {
        #expect(ChatLimit.of(session(instance: "work"), full: fiveHour(100), mark: nil)?.account == "work")
    }

    @Test func workingMeansStoppedMidTask() {
        let full = look(0, fiveHour(100))
        #expect(unmarked(full, .working)?.stoppedMidTask == true)
        #expect(unmarked(full, .waiting)?.stoppedMidTask == true)
        #expect(unmarked(full, .idle)?.stoppedMidTask == false)
        // Compacting goes on with what it interrupted.
        var compacting = session(.compacting)
        #expect(ChatLimit.of(compacting, full: fiveHour(100), mark: nil)?.stoppedMidTask == true)
        compacting.statusBeforeCompact = .idle
        #expect(ChatLimit.of(compacting, full: fiveHour(100), mark: nil)?.stoppedMidTask == false)
        // What said the limit was reached cut a turn short, though the chat reads as idle since.
        #expect(marked(full)?.stoppedMidTask == true)
        #expect(marked(noUsage(0))?.stoppedMidTask == true)
    }

    // MARK: An account that goes on past a full window

    /// Whether the full window still stops the account's chats, once a chat of it last worked `worked` seconds after
    /// `fixedNow`, when the window was first seen full.
    private func stops(worked: TimeInterval?) -> Bool {
        var full = FullWindows()
        full.update(usage: look(0, fiveHour(100)).usage, lastWorkAt: worked.map { min(at($0), fixedNow) }, now: fixedNow)
        full.update(usage: look(0.5, fiveHour(100)).usage, lastWorkAt: worked.map(at), now: at(0.5 * hour))
        return full.stopping != nil
    }

    @Test func anAccountThatWorksOnIsNotStoppedByItsFullWindow() {
        #expect(stops(worked: nil))
        #expect(stops(worked: -300))
        // What was under way as it filled may end within the minute.
        #expect(stops(worked: 59))
        #expect(!stops(worked: 60))
    }

    @Test func workingOnCountsUntilTheReset() {
        var full = FullWindows()
        full.update(usage: look(0, fiveHour(100), week(100)).usage, lastWorkAt: nil, now: fixedNow)
        full.update(usage: look(0.1, fiveHour(100), week(100)).usage, lastWorkAt: at(120), now: at(0.1 * hour))
        #expect(full.stopping == nil, "both windows")
        // Nothing more happens; the reset time of one period differs a little between its sources.
        full.update(usage: look(0.9, fiveHour(100, until: 1.05), week(100)).usage, lastWorkAt: nil, now: at(0.9 * hour))
        #expect(full.stopping == nil)
        // The next 5-hour window is another one.
        full.update(usage: look(3, fiveHour(100, until: 6), week(100)).usage, lastWorkAt: at(120), now: at(3 * hour))
        #expect(full.stopping?.kind == .fiveHour)
        // So is one the usage names before the last was over by its own time: another account, or a reset before it.
        var other = FullWindows()
        other.update(usage: look(0, fiveHour(100)).usage, lastWorkAt: at(60), now: fixedNow)
        #expect(other.stopping == nil)
        other.update(usage: look(0.5, fiveHour(100, until: 4)).usage, lastWorkAt: at(60), now: at(0.5 * hour))
        #expect(other.stopping?.resetsAt == at(4 * hour))
        // The week fills later than the work seen.
        var weekLater = FullWindows()
        weekLater.update(usage: look(0, fiveHour(100)).usage, lastWorkAt: nil, now: fixedNow)
        weekLater.update(usage: look(0.5, fiveHour(100), week(100)).usage, lastWorkAt: at(120), now: at(0.5 * hour))
        #expect(weekLater.stopping?.kind == .sevenDay)
    }

    @Test func aMarkStillStopsAChatOfAnAccountThatWorksOn() {
        var mark = LimitMark(at: fixedNow, sign: .failure)
        mark.update(usage: look(0.1, fiveHour(100)).usage, now: at(0.1 * hour))
        #expect(ChatLimit.of(session(), full: nil, mark: mark)
                == ChatLimit(account: "main", window: .fiveHour, resetsAt: at(hour), stoppedMidTask: true))
    }

    // MARK: A mark

    @Test func aMarkIsAboutTheWindowNearestItsEnd() {
        #expect(marked(look(0, fiveHour(30), week(98)))
                == ChatLimit(account: "main", window: .sevenDay, resetsAt: at(90 * hour), stoppedMidTask: true))
        #expect(marked(look(0, fiveHour(99), week(98)))?.window == .fiveHour)
        // Usage not read, or read before much of it was used: no window is named.
        #expect(marked(noUsage(0)) == unnamed)
        #expect(marked(look(0, fiveHour(60), week(40))) == unnamed)
        // Usage read later names it.
        #expect(marked(noUsage(0), look(0.1, fiveHour(100)))?.window == .fiveHour)
        // A window that ended before the mark, read before it, says nothing of it.
        #expect(marked(look(0, captured: -2, fiveHour(100, until: -1))) == unnamed)
    }

    @Test func aMarkEndsAtItsWindowsReset() {
        let next = fiveHour(3, until: 6)
        #expect(marked(look(0, fiveHour(99), week(40)), look(0.9, fiveHour(99), week(40))) != nil)
        // The snapshot still holds the old window, or the next one; also when Control Room opened only after the reset.
        #expect(marked(look(0, fiveHour(99), week(40)), look(1, captured: 0, fiveHour(99), week(40))) == nil)
        #expect(marked(look(1.1, captured: 0, fiveHour(99), week(40))) == nil)
        #expect(marked(look(0, fiveHour(99), week(40)), look(1.1, next, week(40))) == nil)
        #expect(marked(look(1.1, next, week(40))) == nil)
        #expect(marked(look(1.1, next)) == nil)
    }

    /// Opened after a reset, the normal moment: a window that reset and was not used since is absent from the snapshot.
    @Test func openedAfterAResetNothingIsMarked() {
        // The 5-hour window reset at 0.5 h.
        #expect(marked(look(0.6, week(40))) == nil)
        #expect(marked(look(4.9, week(40))) == nil)
        // The week reset 20 h ago, and nothing was used since.
        #expect(marked(look(110)) == nil)
        // A new week, and no 5-hour window.
        #expect(marked(look(200, week(1, until: 268))) == nil)
        // The same for the line on a screen, and for a window known before.
        #expect(marked(look(0.6, week(40)), by: .screen) == nil)
        #expect(marked(look(0, fiveHour(100, until: 0.5)), look(0.4, week(40))) == nil)
    }

    @Test func usageCapturedBeforeTheMarkSaysNothingOfAReset() {
        // A window absent then may have filled since; time alone does not end the mark.
        for hours in [0.1, 4.9, 9, 60] {
            #expect(marked(look(hours, captured: -0.1, week(40))) == unnamed, "\(hours) h")
            #expect(marked(look(hours, captured: -0.1)) == unnamed, "\(hours) h")
            #expect(marked(noUsage(hours)) == unnamed, "\(hours) h")
        }
    }

    @Test func aFailureWithRoomInBothWindowsIsNoLimit() {
        // A passing API limit has the same name.
        #expect(marked(look(0.1, fiveHour(79.9), week(79.9))) == nil)
        #expect(marked(look(0.1, fiveHour(30))) == nil, "an absent window has room")
        #expect(marked(look(0.1, fiveHour(80), week(40))) == unnamed)
        #expect(marked(look(0.1, fiveHour(40), week(80))) == unnamed)
        // Usage read before the failure never overrules it, however long ago.
        #expect(marked(look(0.1, captured: 0, fiveHour(30), week(40))) == unnamed)
        #expect(marked(look(0.1, captured: -0.5, fiveHour(30), week(40))) == unnamed)
        // Once overruled it stays so when the account fills later.
        #expect(marked(look(0.1, fiveHour(30), week(40)), look(0.9, fiveHour(95), week(45))) == nil)
        // The line on the screen is only about the plan.
        #expect(marked(look(0.1, fiveHour(30), week(40)), by: .screen) == unnamed)
    }

    @Test func afterAFiveHourResetTheWeekExplainsAMarkOnlyFrom98Percent() {
        // Opened after the reset: which of the two it was is not known any more.
        #expect(marked(look(1.1, week(92))) == nil)
        #expect(marked(look(1.1, week(97.9))) == nil)
        #expect(marked(look(1.1, week(98)))
                == ChatLimit(account: "main", window: .sevenDay, resetsAt: at(90 * hour), stoppedMidTask: true))
        #expect(marked(look(1.1, fiveHour(3, until: 6), week(97)), by: .screen) == nil)
        // Open meanwhile it is the same, whichever was nearer.
        #expect(marked(look(0, fiveHour(60), week(92)), look(1.1, week(92))) == nil)
        #expect(marked(look(0, fiveHour(60), week(98)), look(1.1, week(98)))?.window == .sevenDay)
        // While that 5-hour window runs, 90 % is enough.
        #expect(marked(look(0.5, fiveHour(60), week(92)))?.window == .sevenDay)
    }

    @Test func aMarkThatEndedDoesNotComeBack() {
        let next = fiveHour(3, until: 6)
        // The weekly window fills since: it did not stop this chat.
        #expect(marked(look(0, fiveHour(100), week(95)), look(1, next, week(99))) == nil)
        #expect(marked(look(0, fiveHour(99), week(40)), look(1, next, week(40)), look(2, next, week(99))) == nil)
        #expect(marked(look(1, next, week(40)), look(2, next, week(99))) == nil)
        // The next window is full: the chat is at the limit again, and still in the middle of its task.
        #expect(marked(look(0, fiveHour(100)), look(1), look(2, fiveHour(100, until: 6)))
                == ChatLimit(account: "main", window: .fiveHour, resetsAt: at(6 * hour), stoppedMidTask: true))
    }
}
