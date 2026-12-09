import Foundation
import Testing
@testable import Workdeck

/// The state an open note's due date is drawn in (date colors spec §3): overdue, today, soon (tomorrow and the day
/// after), later. The clock reads Friday 2026-11-06 14:32 in Moscow.
struct DueStateTests {
    let calendar: Calendar
    let now: Date

    init() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
        calendar.locale = Locale(identifier: "ru_RU")
        self.calendar = calendar
        now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 14, minute: 32))!
    }

    @Test(arguments: [
        (DateComponents(year: 2026, month: 11, day: 5, hour: 10), true, DueState.overdue),            // yesterday
        (DateComponents(year: 2026, month: 11, day: 5), false, DueState.overdue),                     // yesterday, all-day
        (DateComponents(year: 2026, month: 11, day: 6, hour: 10), true, DueState.overdue),            // earlier today
        (DateComponents(year: 2026, month: 11, day: 6, hour: 14, minute: 32), true, DueState.today),  // this minute
        (DateComponents(year: 2026, month: 11, day: 6, hour: 18), true, DueState.today),              // later today
        (DateComponents(year: 2026, month: 11, day: 6), false, DueState.today),                       // today, all-day
        (DateComponents(year: 2026, month: 11, day: 7), false, DueState.soon),                        // tomorrow
        (DateComponents(year: 2026, month: 11, day: 8, hour: 23), true, DueState.soon),               // the day after tomorrow
        (DateComponents(year: 2026, month: 11, day: 9), false, DueState.later),                       // in three days
        (DateComponents(year: 2026, month: 11, day: 12), false, DueState.later),                      // in six days
        (DateComponents(year: 2026, month: 12, day: 24), false, DueState.later),
    ])
    func dueState(_ components: DateComponents, hasTime: Bool, expected: DueState) {
        let date = calendar.date(from: components)!
        #expect(NotesDateText.state(of: date, hasTime: hasTime, now: now, calendar: calendar) == expected)
    }

    @Test func allDayTodayTurnsOverdueAtMidnight() {
        let today = calendar.date(from: DateComponents(year: 2026, month: 11, day: 6))!
        let lastMinute = calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 23, minute: 59))!
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 11, day: 7))!
        #expect(NotesDateText.state(of: today, hasTime: false, now: lastMinute, calendar: calendar) == .today)
        #expect(NotesDateText.state(of: today, hasTime: false, now: midnight, calendar: calendar) == .overdue)
    }

    /// Berlin leaves summer time on Sunday 2026-10-25: that day has 25 hours, and the offsets still count days.
    @Test func daysCountAcrossAClockChange() {
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let saturdayNoon = berlin.date(from: DateComponents(year: 2026, month: 10, day: 24, hour: 12))!
        let day = { (day: Int) in berlin.date(from: DateComponents(year: 2026, month: 10, day: day))! }
        #expect(NotesDateText.state(of: day(25), hasTime: false, now: saturdayNoon, calendar: berlin) == .soon)
        #expect(NotesDateText.state(of: day(26), hasTime: false, now: saturdayNoon, calendar: berlin) == .soon)
        #expect(NotesDateText.state(of: day(27), hasTime: false, now: saturdayNoon, calendar: berlin) == .later)
        let sundayEarly = berlin.date(from: DateComponents(year: 2026, month: 10, day: 25, hour: 1))!
        let sundayLate = berlin.date(from: DateComponents(year: 2026, month: 10, day: 25, hour: 23, minute: 30))!
        #expect(NotesDateText.state(of: sundayLate, hasTime: true, now: sundayEarly, calendar: berlin) == .today)
    }
}
