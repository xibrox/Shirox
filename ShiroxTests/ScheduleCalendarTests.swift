import XCTest
@testable import Shirox

/// Which days the Upcoming calendar has, and where a weekly slot falls in its later weeks.
final class ScheduleCalendarTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        calendar.firstWeekday = 2
        return calendar
    }

    private func date(_ month: Int, _ day: Int, hour: Int = 0, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testFiveWeeksFromThisWeeksStart() {
        let days = UpcomingCalendarViewModel.calendarDays(now: date(12, 26, hour: 14), calendar: calendar)
        XCTAssertEqual(days.count, 35)
        XCTAssertEqual(days.first, date(12, 21))
        XCTAssertEqual(days.last, date(1, 24, year: 2027))
    }

    /// Every day starts at midnight, also after the clocks change on 25 October.
    func testDaysStayAtMidnightAcrossAClockChange() {
        let days = UpcomingCalendarViewModel.calendarDays(now: date(10, 20), calendar: calendar)
        XCTAssertTrue(days.allSatisfy { calendar.startOfDay(for: $0) == $0 })
        XCTAssertEqual(Set(days).count, 35)
    }

    func testAWeeklySlotAirsOncePerWeek() {
        let next = date(12, 28, hour: 16)
        let slot = { (from: Date, to: Date) in UpcomingCalendarViewModel.weeklySlot(next, from: from, to: to) }
        XCTAssertEqual(slot(date(12, 26, hour: 14), date(1, 2, year: 2027)), next)
        XCTAssertEqual(slot(date(1, 2, year: 2027), date(1, 9, year: 2027)), date(1, 4, hour: 16, year: 2027))
        XCTAssertNil(slot(date(12, 29), date(1, 4, year: 2027)), "The last chunk can be shorter than a week")
    }
}
