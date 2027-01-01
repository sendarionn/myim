import Foundation

/// The formats as they were set for each use: a date, the current time, a
/// time, and whole ranges such as `M/D〜M/D`. Nil for those not set, which
/// stand for the default ones of that time
struct FormerDateTimeFormats {
    typealias Kind = StandardFeatureSettings.FormatKind

    var date: [String]?
    var currentTime: [String]?
    var time: [String]?
    var dateRange: [String]?
    var timeRange: [String]?

    private static let defaultDate = ["YYYYMMDD", "M/D(E)"]
    private static let defaultCurrentTime = ["H:m", "H時m分"]
    private static let defaultTime = ["H時m分", "HH:mm", "H時半"]
    private static let defaultDateRange = [
        "M/D〜M/D", "YYYY/M/D〜YYYY/M/D", "M月D日〜M月D日", "M/D(E)〜M/D(E)"
    ]
    private static let defaultTimeRange = [
        "H〜H時", "HからH時", "H時m分〜H時m分", "HH:mm〜HH:mm",
        "H時半〜H時半", "HH:mm - HH:mm", "H時半からH時半", "H:mm〜H:mm"
    ]

    /// The formats of a date and of a time with those at both ends of the
    /// ranges, and the separators between them. Formats of ranges that
    /// cannot be set apart are kept whole. None is left out, even when there
    /// are more than can be added in the settings. Only the kinds something
    /// was set for are given; the scripts' own formats apply to the others
    func unified() -> [Kind: [String]] {
        var dates = Self.unique(date ?? Self.defaultDate)
        var times = Self.unique(time ?? Self.defaultTime)
        var separators: [String] = []
        var dateRanges: [String] = []
        var timeRanges: [String] = []
        var hours: [(hour: String, format: String)] = []

        for format in dateRange ?? Self.defaultDateRange {
            if let parts = Self.repeatedParts(
                of: format,
                isEnd: Self.isDate,
                unitsNotInSeparator: "YMDEHms"
            ) {
                Self.add(parts.end, to: &dates)
                Self.add(parts.separator, to: &separators)
            } else {
                Self.add(format, to: &dateRanges)
            }
        }
        for format in timeRange ?? Self.defaultTimeRange {
            if let parts = Self.hourParts(of: format) {
                Self.add(parts.separator, to: &separators)
                hours.append((parts.hour, format))
            } else if let parts = Self.repeatedParts(
                of: format,
                isEnd: Self.isTime,
                unitsNotInSeparator: "Hm"
            ) {
                Self.add(parts.end, to: &times)
                Self.add(parts.separator, to: &separators)
            } else {
                Self.add(format, to: &timeRanges)
            }
        }
        // After those of the ranges, whose text it can repeat: the history
        // of the current time finds its own formats in any place
        for format in currentTime ?? Self.defaultCurrentTime {
            Self.add(format, to: &times)
        }
        // `time.js` offers the hours alone from these formats of a time
        for (hour, format) in hours
        where !["時", "時m分", "時mm分"].contains(where: {
            times.contains(hour + $0)
        }) {
            Self.add(format, to: &timeRanges)
        }
        var unified: [Kind: [String]] = [:]
        if date != nil || dateRange != nil { unified[.date] = dates }
        if time != nil || currentTime != nil || timeRange != nil {
            unified[.time] = times
        }
        if dateRange != nil || timeRange != nil {
            unified[.separator] = separators
        }
        if dateRange != nil { unified[.formerDateRange] = dateRanges }
        if timeRange != nil { unified[.formerTimeRange] = timeRanges }
        return unified
    }

    // MARK: Formats of ranges

    /// Of a format such as `HH:mm - HH:mm`, what both ends are written with
    /// and the text between them
    private static func repeatedParts(
        of format: String,
        isEnd: (String) -> Bool,
        unitsNotInSeparator units: String
    ) -> (end: String, separator: String)? {
        let characters = Array(format)
        guard characters.count >= 3 else { return nil }
        for length in stride(
            from: (characters.count - 1) / 2,
            through: 1,
            by: -1
        ) where characters.prefix(length) == characters.suffix(length) {
            let end = String(characters.prefix(length))
            let separator = String(
                characters[length..<(characters.count - length)]
            )
            if isEnd(end), isSeparator(separator, without: units) {
                return (end, separator)
            }
        }
        return nil
    }

    /// Of a format such as `H〜H時`, the unit of the hour and the separator
    private static func hourParts(
        of format: String
    ) -> (hour: String, separator: String)? {
        for hour in ["HH", "H"] {
            let end = hour + "時"
            guard format.hasPrefix(hour), format.hasSuffix(end),
                  format.count > hour.count + end.count else { continue }
            let separator = String(
                format.dropFirst(hour.count).dropLast(end.count)
            )
            if isSeparator(separator, without: "Hm") {
                return (hour, separator)
            }
        }
        return nil
    }

    private static func isSeparator(
        _ text: String,
        without units: String
    ) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !text.contains(where: units.contains)
    }

    /// Whether the format gives the same text for a date as at the end of a
    /// range, with every unit at most once
    private static func isDate(_ format: String) -> Bool {
        isTrimmed(format)
            && !format.contains(where: "Hms".contains)
            && hasUnit("Y", in: format, lengths: [0, 2, 4])
            && hasUnit("M", in: format, lengths: [0, 1, 2])
            && hasUnit("D", in: format, lengths: [0, 1, 2])
            && hasUnit("E", in: format, lengths: [0, 1])
            && format.contains(where: "YMDE".contains)
    }

    private static func isTime(_ format: String) -> Bool {
        isTrimmed(format)
            && !format.contains(where: "YMDEs".contains)
            && hasUnit("H", in: format, lengths: [1, 2])
            && hasUnit("m", in: format, lengths: [0, 1, 2])
    }

    private static func isTrimmed(_ format: String) -> Bool {
        format == format.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether the letters of the unit are together and as many as one of
    /// the lengths
    private static func hasUnit(
        _ unit: Character,
        in format: String,
        lengths: Set<Int>
    ) -> Bool {
        let count = format.filter { $0 == unit }.count
        return lengths.contains(count)
            && (count == 0
                || format.contains(String(repeating: unit, count: count)))
    }

    // MARK: Lists

    private static func add(_ format: String, to formats: inout [String]) {
        if !formats.contains(format) { formats.append(format) }
    }

    private static func unique(_ formats: [String]) -> [String] {
        var result: [String] = []
        for format in formats { add(format, to: &result) }
        return result
    }
}
