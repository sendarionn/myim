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

@Suite
struct CalendarEscapeActionTests {
    private let calendar = Calendar(identifier: .gregorian)

    private func day(_ month: Int, _ day: Int, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    @Test
    func escapeClearsARangeToItsStartDayBeforeClosing() {
        var range = CalendarDateRangeSelection(anchorDate: day(12, 2), calendar: calendar)
        range.moveFocus(byDays: 3, calendar: calendar)
        #expect(CalendarEscapeAction.action(for: range) == .clearRange(restoring: day(12, 2)))
        #expect(CalendarEscapeAction.action(for: nil) == .close)
    }

    /// Ranges before the start day, across a year, or back to one day all
    /// go back to the day they started from
    @Test
    func escapeRestoresTheStartDayWhereverTheOtherEndIs() {
        var before = CalendarDateRangeSelection(anchorDate: day(12, 2), calendar: calendar)
        before.moveFocus(byDays: -7, calendar: calendar)
        #expect(CalendarEscapeAction.action(for: before) == .clearRange(restoring: day(12, 2)))

        var acrossYear = CalendarDateRangeSelection(anchorDate: day(12, 30), calendar: calendar)
        acrossYear.moveFocus(byDays: 7, calendar: calendar)
        #expect(CalendarEscapeAction.action(for: acrossYear) == .clearRange(restoring: day(12, 30)))

        var backToOneDay = CalendarDateRangeSelection(anchorDate: day(12, 2), calendar: calendar)
        backToOneDay.moveFocus(byDays: 1, calendar: calendar)
        backToOneDay.moveFocus(byDays: -1, calendar: calendar)
        #expect(CalendarEscapeAction.action(for: backToOneDay) == .clearRange(restoring: day(12, 2)))
    }
}

@Suite
struct CalendarDragRangeTests {
    private let calendar = Calendar(identifier: .gregorian)

    private func day(_ month: Int, _ day: Int, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    @Test
    func draggingFromOneDayToAnotherSelectsBothAndBetween() {
        let range = CalendarDateRangeSelection.dragged(from: day(12, 1), to: day(12, 4), calendar: calendar)
        #expect(range?.anchorDate == day(12, 1))
        #expect(range?.parameters(calendar: calendar) == ["start": "2026-12-01", "end": "2026-12-04"])
    }

    @Test
    func draggingBackwardsAndIntoTheNextMonthAndYear() {
        let backwards = CalendarDateRangeSelection.dragged(from: day(12, 4), to: day(11, 30), calendar: calendar)
        #expect(backwards?.anchorDate == day(12, 4))
        #expect(backwards?.parameters(calendar: calendar) == ["start": "2026-11-30", "end": "2026-12-04"])
        let nextYear = CalendarDateRangeSelection.dragged(from: day(12, 30), to: day(1, 2, year: 2027), calendar: calendar)
        #expect(nextYear?.parameters(calendar: calendar) == ["start": "2026-12-30", "end": "2027-01-02"])
    }

    /// Released on the day it was pressed on, it is one day
    @Test
    func releasingOnTheSameDayIsOneDay() {
        #expect(CalendarDateRangeSelection.dragged(from: day(12, 1), to: day(12, 1), calendar: calendar) == nil)
    }

    /// Shift and the arrows go on from a dragged range's anchor
    @Test
    func aDraggedRangeIsAdjustedFromItsAnchor() {
        var range = CalendarDateRangeSelection.dragged(from: day(12, 1), to: day(12, 4), calendar: calendar)!
        range.moveFocus(byDays: 1, calendar: calendar)
        #expect(range.parameters(calendar: calendar) == ["start": "2026-12-01", "end": "2026-12-05"])
        #expect(CalendarEscapeAction.action(for: range) == .clearRange(restoring: day(12, 1)))
    }
}
