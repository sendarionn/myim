import Foundation
import Testing
@testable import MyIMECore

@Suite
struct CalendarDateRangeSelectionTests {
    private func calendar(_ timeZone: String = "Asia/Tokyo") -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: timeZone)!
        return value
    }

    private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12,
                     in calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour
        ))!
    }

    private func texts(_ range: CalendarDateRangeSelection, _ calendar: Calendar) -> [String] {
        [
            CalendarDateRangeSelection.dayText(range.startDate, calendar: calendar),
            CalendarDateRangeSelection.dayText(range.endDate, calendar: calendar)
        ]
    }

    @Test
    func shiftRightThreeTimesSelectsFourDaysIncludingBothEnds() {
        let calendar = calendar()
        var range = CalendarDateRangeSelection(anchorDate: day(2026, 12, 1, in: calendar), calendar: calendar)
        for _ in 0..<3 { range.moveFocus(byDays: 1, calendar: calendar) }
        #expect(texts(range, calendar) == ["2026-12-01", "2026-12-04"])
        #expect(range.contains(day(2026, 12, 4, hour: 23, in: calendar), calendar: calendar))
        #expect(!range.contains(day(2026, 12, 5, hour: 0, in: calendar), calendar: calendar))
    }

    @Test
    func theAnchorStaysWhileTheFocusGoesBackAndPastIt() {
        let calendar = calendar()
        var range = CalendarDateRangeSelection(anchorDate: day(2026, 12, 10, in: calendar), calendar: calendar)
        range.moveFocus(byDays: 2, calendar: calendar)
        range.moveFocus(byDays: -1, calendar: calendar)
        #expect(texts(range, calendar) == ["2026-12-10", "2026-12-11"])
        range.moveFocus(byDays: -7, calendar: calendar)
        #expect(texts(range, calendar) == ["2026-12-04", "2026-12-10"])
        #expect(CalendarDateRangeSelection.dayText(range.anchorDate, calendar: calendar) == "2026-12-10")
        range.moveFocus(byDays: 6, calendar: calendar)
        #expect(range.isSingleDay)
    }

    @Test
    func crossesMonthsAndYears() {
        let calendar = calendar()
        var range = CalendarDateRangeSelection(anchorDate: day(2026, 12, 30, in: calendar), calendar: calendar)
        range.moveFocus(byDays: 4, calendar: calendar)
        #expect(range.parameters(calendar: calendar) == ["start": "2026-12-30", "end": "2027-01-03"])
        range.moveFocus(byDays: -7 - 4, calendar: calendar)
        #expect(texts(range, calendar) == ["2026-12-23", "2026-12-30"])
    }

    /// A day late in the evening stays that day in the calendar's time zone
    @Test
    func daysDoNotShiftWithTheTimeOfDayOrTimeZone() {
        for zone in ["Asia/Tokyo", "America/Los_Angeles", "UTC"] {
            let calendar = calendar(zone)
            let late = day(2026, 12, 1, hour: 23, in: calendar)
            let range = CalendarDateRangeSelection(anchorDate: late, calendar: calendar)
            #expect(range.parameters(calendar: calendar) == ["start": "2026-12-01", "end": "2026-12-01"])
        }
    }

    @Test
    func aRangeBackToOneDayIsThatDay() {
        let calendar = calendar()
        let date = day(2026, 12, 1, in: calendar)
        var range = CalendarDateRangeSelection(anchorDate: date, calendar: calendar)
        range.moveFocus(byDays: 1, calendar: calendar)
        #expect(CalendarPanelResult.from(selectedDate: date, range: range) == .range(range))
        range.moveFocus(byDays: -1, calendar: calendar)
        #expect(CalendarPanelResult.from(selectedDate: date, range: range) == .date(date))
        #expect(CalendarPanelResult.from(selectedDate: date, range: nil) == .date(date))
    }
}
