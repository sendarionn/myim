/// The value selected by the unified time rail
///
/// Handles identify the two ends of the selection: on the rail, `upper` is
/// where it started and `lower` the end that moves  Their chronological
/// start/end roles change only after one handle moves beyond the other
public struct TimeInputState: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        case time
        case range
    }

    public enum Handle: CaseIterable, Equatable, Sendable {
        case upper
        case lower
    }

    public enum Role: Equatable, Sendable {
        case start
        case end
    }

    public private(set) var mode: Mode
    public private(set) var upperMinutes: Int
    public private(set) var lowerMinutes: Int
    private var upperRoleAtEquality: Role

    public init(time: TimeSelectionState) {
        let minutes = Self.roundedTimeMinutes(time.hour * 60 + time.minute)
        mode = .time
        upperMinutes = minutes
        lowerMinutes = minutes
        upperRoleAtEquality = .start
    }

    public init(range: TimeRangeSelection) {
        mode = .range
        upperMinutes = range.start
        lowerMinutes = range.end
        upperRoleAtEquality = .start
    }

    public var start: Int { min(upperMinutes, lowerMinutes) }
    public var end: Int { max(upperMinutes, lowerMinutes) }

    public var timeSelection: TimeSelectionState? {
        guard mode == .time else { return nil }
        return TimeSelectionState(
            hour: upperMinutes / 60,
            minute: upperMinutes % 60
        )
    }

    public var rangeSelection: TimeRangeSelection? {
        guard mode == .range else { return nil }
        return TimeRangeSelection(start: start, end: end)
    }

    public func minutes(of handle: Handle) -> Int {
        handle == .upper ? upperMinutes : lowerMinutes
    }

    public func minutes(for role: Role) -> Int {
        role == .start ? start : end
    }

    public func role(of handle: Handle) -> Role {
        if upperMinutes == lowerMinutes {
            return handle == .upper
                ? upperRoleAtEquality
                : Self.opposite(upperRoleAtEquality)
        }
        let upperIsStart = upperMinutes < lowerMinutes
        if handle == .upper {
            return upperIsStart ? .start : .end
        }
        return upperIsStart ? .end : .start
    }

    public func handle(for role: Role) -> Handle {
        self.role(of: .upper) == role ? .upper : .lower
    }

    public func allowedMinutes(for handle: Handle) -> ClosedRange<Int> {
        if mode == .time, handle == .upper {
            return 0...(TimeRangeSelection.dayMinutes - TimeRangeSelection.dragStep)
        }
        return 0...TimeRangeSelection.dayMinutes
    }

    /// Applies a raw drag value after rounding it to the selectable step
    @discardableResult
    public mutating func move(_ handle: Handle, to minutes: Double) -> Bool {
        let step = Double(TimeRangeSelection.dragStep)
        let rounded = Int((minutes / step).rounded() * step)
        let bounds = allowedMinutes(for: handle)
        return set(
            handle,
            to: min(max(rounded, bounds.lowerBound), bounds.upperBound)
        )
    }

    /// Applies a value already expressed in minutes
    @discardableResult
    public mutating func set(_ handle: Handle, to minutes: Int) -> Bool {
        guard minutes.isMultiple(of: TimeRangeSelection.dragStep),
              allowedMinutes(for: handle).contains(minutes) else {
            return false
        }

        let previous = self.minutes(of: handle)
        guard previous != minutes else { return false }

        if mode == .time, handle == .upper {
            upperMinutes = minutes
            lowerMinutes = minutes
            upperRoleAtEquality = .start
            return true
        }

        let oldUpperRole = role(of: .upper)
        switch handle {
        case .upper:
            upperMinutes = minutes
        case .lower:
            lowerMinutes = minutes
            if mode == .time { mode = .range }
        }

        if upperMinutes == lowerMinutes {
            upperRoleAtEquality = oldUpperRole
        } else {
            upperRoleAtEquality = upperMinutes < lowerMinutes ? .start : .end
        }
        return true
    }

    @discardableResult
    public mutating func move(_ handle: Handle, by delta: Int) -> Bool {
        let bounds = allowedMinutes(for: handle)
        let value = min(max(minutes(of: handle) + delta, bounds.lowerBound),
                        bounds.upperBound)
        return set(handle, to: value)
    }

    /// Rounds a time anywhere on the day to the selectable step
    public static func rounded(_ minutes: Double) -> Int {
        let step = Double(TimeRangeSelection.dragStep)
        return min(
            max(Int((minutes / step).rounded() * step), 0),
            TimeRangeSelection.dayMinutes
        )
    }

    /// Selects from where a drag started to where it is, in either
    /// direction; both at the same time select that single time
    @discardableResult
    public mutating func select(from anchor: Int, to focus: Int) -> Bool {
        let day = 0...TimeRangeSelection.dayMinutes
        guard day.contains(anchor), day.contains(focus),
              anchor.isMultiple(of: TimeRangeSelection.dragStep),
              focus.isMultiple(of: TimeRangeSelection.dragStep) else {
            return false
        }
        let previous = self
        if anchor == focus {
            mode = .time
            upperMinutes = Self.roundedTimeMinutes(anchor)
            lowerMinutes = upperMinutes
            upperRoleAtEquality = .start
        } else {
            mode = .range
            upperMinutes = anchor
            lowerMinutes = focus
            upperRoleAtEquality = anchor < focus ? .start : .end
        }
        return self != previous
    }

    /// Moves a single time; a range is left for the time next to its
    /// moving end
    @discardableResult
    public mutating func moveTime(by delta: Int) -> Bool {
        let time = Self.roundedTimeMinutes(lowerMinutes + delta)
        return select(from: time, to: time)
    }

    /// Moves the moving end, with where the selection started fixed
    @discardableResult
    public mutating func extendRange(by delta: Int) -> Bool {
        select(
            from: upperMinutes,
            to: min(max(lowerMinutes + delta, 0), TimeRangeSelection.dayMinutes)
        )
    }

    /// Leaves range editing without discarding its chronological start
    @discardableResult
    public mutating func returnToTimeMode() -> Bool {
        guard mode == .range else { return false }
        let time = start
        mode = .time
        upperMinutes = time
        lowerMinutes = time
        upperRoleAtEquality = .start
        return true
    }

    private static func roundedTimeMinutes(_ minutes: Int) -> Int {
        let step = Double(TimeRangeSelection.dragStep)
        return min(
            max(Int((Double(minutes) / step).rounded()) * TimeRangeSelection.dragStep, 0),
            TimeRangeSelection.dayMinutes - TimeRangeSelection.dragStep
        )
    }

    private static func opposite(_ role: Role) -> Role {
        role == .start ? .end : .start
    }
}

/// What an arrow key moves on the rail and by how much: without Shift the
/// time (`upper`), with it the moving end of a range (`lower`); Option moves
/// 30 minutes instead of 5. ← and ↑ go back, → and ↓ forward
public struct TimeRailArrowMove: Equatable, Sendable {
    public static let fineStep = TimeRangeSelection.dragStep
    public static let coarseStep = 30

    public let handle: TimeInputState.Handle
    public let delta: Int

    public init(forward: Bool, shift: Bool, option: Bool) {
        handle = shift ? .lower : .upper
        let step = option ? Self.coarseStep : Self.fineStep
        delta = forward ? step : -step
    }

    /// The move of an arrow key code, or nil for other keys
    public init?(keyCode: UInt16, shift: Bool, option: Bool) {
        switch keyCode {
        case 123, 126: self.init(forward: false, shift: shift, option: option)
        case 124, 125: self.init(forward: true, shift: shift, option: option)
        default: return nil
        }
    }
}
