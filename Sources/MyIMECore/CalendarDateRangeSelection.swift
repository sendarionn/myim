import Foundation

/// Days chosen on the calendar with Shift and the arrow keys: the day the
/// selection started from stays fixed and the other end moves; both ends
/// are included and kept as calendar days, at the start of the day
public struct CalendarDateRangeSelection: Equatable, Sendable {
    public let anchorDate: Date
    public private(set) var focusDate: Date

    public init(anchorDate: Date, focusDate: Date? = nil, calendar: Calendar) {
        self.anchorDate = calendar.startOfDay(for: anchorDate)
        self.focusDate = calendar.startOfDay(for: focusDate ?? anchorDate)
    }

    public var startDate: Date { min(anchorDate, focusDate) }
    public var endDate: Date { max(anchorDate, focusDate) }
    public var isSingleDay: Bool { anchorDate == focusDate }

    /// Moves the moving end by whole days; months and years are crossed
    /// as the calendar counts them
    public mutating func moveFocus(byDays days: Int, calendar: Calendar) {
        guard let moved = calendar.date(byAdding: .day, value: days, to: focusDate)
        else { return }
        focusDate = calendar.startOfDay(for: moved)
    }

    /// The range dragged from `anchorDate` to `focusDate` with the mouse;
    /// nil while both are the same day, which is chosen as one day
    public static func dragged(
        from anchorDate: Date,
        to focusDate: Date,
        calendar: Calendar
    ) -> Self? {
        let range = Self(anchorDate: anchorDate, focusDate: focusDate, calendar: calendar)
        return range.isSingleDay ? nil : range
    }

    /// Whether `date` falls on one of the days from start to end
    public func contains(_ date: Date, calendar: Calendar) -> Bool {
        let day = calendar.startOfDay(for: date)
        return startDate <= day && day <= endDate
    }

    /// `YYYY-MM-DD` of a day as `calendar` counts it, so the time of day
    /// and the time zone do not move the date
    public static func dayText(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 0
        let month = components.month ?? 0
        let day = components.day ?? 0
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// The start and end passed to `calendarRangeFormats` in `datetime.js`
    public func parameters(calendar: Calendar) -> [String: String] {
        [
            "start": Self.dayText(startDate, calendar: calendar),
            "end": Self.dayText(endDate, calendar: calendar)
        ]
    }
}

/// What the calendar ended with: one day, or days chosen with Shift
public enum CalendarPanelResult: Equatable, Sendable {
    case date(Date)
    case range(CalendarDateRangeSelection)

    /// A range that came back to one day is that day
    public static func from(
        selectedDate: Date,
        range: CalendarDateRangeSelection?
    ) -> Self {
        guard let range, !range.isSingleDay else { return .date(selectedDate) }
        return .range(range)
    }
}

/// What Esc does on the calendar: a range, even one back to its start
/// day, is cleared to the day it started from; otherwise the calendar closes
public enum CalendarEscapeAction: Equatable, Sendable {
    case clearRange(restoring: Date)
    case close

    public static func action(for range: CalendarDateRangeSelection?) -> Self {
        guard let range else { return .close }
        return .clearRange(restoring: range.anchorDate)
    }
}

/// How choosing among the formats of the calendar's selection ended
public enum CalendarFormatSelectionOutcome: Equatable, Sendable {
    case selected(Int)
    /// Esc goes back to the calendar
    case returnToCalendar
    /// The panels were closed some other way
    case closed
}
