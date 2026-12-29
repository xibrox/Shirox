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

    func testFiveWeeksFromLastWeeksStart() {
        let days = UpcomingCalendarViewModel.calendarDays(now: date(12, 26, hour: 14), calendar: calendar)
        XCTAssertEqual(days.count, 35)
        XCTAssertEqual(days.first, date(12, 14))
        XCTAssertEqual(days.last, date(1, 17, year: 2027))
    }

    /// Every day starts at midnight, also after the clocks change on 25 October.
    func testDaysStayAtMidnightAcrossAClockChange() {
        let days = UpcomingCalendarViewModel.calendarDays(now: date(10, 20), calendar: calendar)
        XCTAssertTrue(days.allSatisfy { calendar.startOfDay(for: $0) == $0 })
        XCTAssertEqual(Set(days).count, 35)
    }

    /// Episodes that are out stay on the day, but it opens with what's still to come.
    func testADayOpensWithTheNextEpisodeToCome() {
        func episode(_ number: Int, in hours: Double) -> AiringEpisode {
            let media = Media(id: number, idMal: nil, provider: .anilist,
                              title: MediaTitle(romaji: "Show", english: nil, native: nil),
                              coverImage: MediaCoverImage(large: nil, extraLarge: nil), bannerImage: nil, description: nil,
                              episodes: nil, status: nil, averageScore: nil, genres: nil, season: nil, seasonYear: nil,
                              nextAiringEpisode: nil, relations: nil, type: nil, format: nil)
            return AiringEpisode(media: media, episode: number, airingAt: Date().addingTimeInterval(hours * 3_600))
        }
        XCTAssertEqual(AiringEpisode.lead(of: [episode(1, in: -3), episode(2, in: 1), episode(3, in: 2)])?.episode, 2)
        XCTAssertEqual(AiringEpisode.lead(of: [episode(1, in: -3), episode(2, in: -1)])?.episode, 2)
    }

    func testAWeeklySlotAirsOncePerWeek() {
        let next = date(12, 28, hour: 16)
        let slot = { (from: Date, to: Date) in UpcomingCalendarViewModel.weeklySlot(next, from: from, to: to) }
        XCTAssertEqual(slot(date(12, 26, hour: 14), date(1, 2, year: 2027)), next)
        XCTAssertEqual(slot(date(1, 2, year: 2027), date(1, 9, year: 2027)), date(1, 4, hour: 16, year: 2027))
        XCTAssertEqual(slot(date(12, 16), date(12, 23)), date(12, 21, hour: 16), "The days just gone have it too")
        XCTAssertNil(slot(date(12, 29), date(1, 4, year: 2027)), "The last chunk can be shorter than a week")
    }
}
