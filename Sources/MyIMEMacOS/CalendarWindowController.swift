@preconcurrency import AppKit
import MyIMECore

private final class CalendarPanel: NSPanel {
    var cancelAction: (() -> Void)?
    var scrollAction: ((NSEvent) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        cancelAction?()
    }

    /// Scrolling is handled here, once, whichever view of the calendar the
    /// pointer is over
    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel {
            scrollAction?(event)
            return
        }
        super.sendEvent(event)
    }
}

/// Turns scroll events into single steps to the left or right: at most one
/// for each trackpad gesture, or for each run of events from a device that
/// reports no phases
private struct CalendarScrollStepper {
    /// Horizontal distance, in points, that a trackpad gesture has to cover
    private static let gestureThreshold: CGFloat = 30
    /// The same for point deltas without phases; line deltas count at once
    private static let phaselessThreshold: CGFloat = 10
    /// How many times the vertical travel the horizontal distance has to be
    private static let horizontalDominance: CGFloat = 2
    /// Phaseless events closer together than this are one run
    private static let phaselessRunGap: TimeInterval = 0.2

    private var distanceX: CGFloat = 0
    private var travelY: CGFloat = 0
    private var hasStepped = false
    private var isInGesture = false
    private var lastPhaselessTimestamp: TimeInterval = 0
    private var discardedAt: TimeInterval = 0

    /// Drops the gesture or run under way; what is left of it does not step
    mutating func discard() {
        let now = ProcessInfo.processInfo.systemUptime
        isInGesture = false
        hasStepped = true
        discardedAt = now
        lastPhaselessTimestamp = now
    }

    /// -1 for a scroll to the left, 1 to the right, nil when the event does
    /// not complete a step
    mutating func step(for event: NSEvent) -> Int? {
        guard event.momentumPhase.isEmpty, event.timestamp > discardedAt else {
            return nil
        }
        let phase = event.phase
        let threshold: CGFloat
        if phase.isEmpty {
            if event.timestamp - lastPhaselessTimestamp > Self.phaselessRunGap {
                begin()
            }
            lastPhaselessTimestamp = event.timestamp
            threshold = event.hasPreciseScrollingDeltas ? Self.phaselessThreshold : 0
        } else {
            if phase.contains(.ended) || phase.contains(.cancelled) {
                isInGesture = false
                return nil
            }
            if phase.contains(.began) {
                begin()
                isInGesture = true
            }
            guard isInGesture else { return nil }
            threshold = Self.gestureThreshold
        }
        guard !hasStepped else { return nil }
        distanceX += event.scrollingDeltaX
        travelY += abs(event.scrollingDeltaY)
        guard distanceX != 0,
              abs(distanceX) >= threshold,
              abs(distanceX) >= travelY * Self.horizontalDominance
        else { return nil }
        hasStepped = true
        // A negative delta scrolls to the right; the system has already
        // applied the natural scrolling setting to it
        return distanceX < 0 ? 1 : -1
    }

    private mutating func begin() {
        distanceX = 0
        travelY = 0
        hasStepped = false
    }
}

/// Lies over the day cells and takes their mouse events, so a press, a
/// drag across cells, and the release are followed as one gesture; the
/// cells below only draw
private final class CalendarDayTrackingView: NSView {
    var began: ((NSPoint) -> Void)?
    var moved: ((NSPoint) -> Void)?
    var ended: ((NSPoint) -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }
    override var isOpaque: Bool { false }

    override func mouseDown(with event: NSEvent) {
        began?(event.locationInWindow)
    }

    override func mouseDragged(with event: NSEvent) {
        moved?(event.locationInWindow)
    }

    override func mouseUp(with event: NSEvent) {
        ended?(event.locationInWindow)
    }
}

/// One month of the month picker: its name and the days under their
/// weekdays, Sunday first, with the days of other months left blank. A
/// click anywhere on it chooses the month, not a day
private final class CalendarMonthCellView: NSView {
    var clicked: (() -> Void)?
    var calendar = Calendar.current
    var month = Date() { didSet { needsDisplay = true } }
    var isFocused = false { didSet { needsDisplay = true } }
    /// The month the calendar showed when the picker was opened
    var isDisplayedMonth = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        clicked?()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "yyyy年M月"
        return formatter.string(from: month)
    }
    override func isAccessibilitySelected() -> Bool { isFocused }
    override func accessibilityPerformPress() -> Bool {
        clicked?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 1, dy: 1)
        let shape = NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5)
        if isFocused {
            NSColor.controlAccentColor.withAlphaComponent(0.25).setFill()
            shape.fill()
        }
        if isDisplayedMonth {
            NSColor.controlAccentColor.setStroke()
            shape.lineWidth = 1.5
            shape.stroke()
        }

        let titleHeight: CGFloat = 15
        let monthNumber = calendar.component(.month, from: month)
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: isDisplayedMonth ? NSColor.controlAccentColor : NSColor.labelColor
        ]
        let title = "\(monthNumber)月" as NSString
        let titleSize = title.size(withAttributes: titleAttributes)
        title.draw(
            at: NSPoint(x: box.midX - titleSize.width / 2, y: box.minY + 2),
            withAttributes: titleAttributes
        )

        let dates = CalendarGridNavigator.gridDates(displayedMonth: month, calendar: calendar)
        guard dates.count == 42 else { return }
        let gridRect = NSRect(
            x: box.minX + 3,
            y: box.minY + titleHeight + 2,
            width: box.width - 6,
            height: box.height - titleHeight - 4
        )
        let columnWidth = gridRect.width / 7
        let rowHeight = gridRect.height / 6
        let font = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular)
        for (index, date) in dates.enumerated()
        where calendar.isDate(date, equalTo: month, toGranularity: .month) {
            let isToday = calendar.isDateInToday(date)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: isToday
                    ? NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .bold)
                    : font,
                .foregroundColor: isToday ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
            ]
            let text = String(calendar.component(.day, from: date)) as NSString
            let size = text.size(withAttributes: attributes)
            let cell = NSRect(
                x: gridRect.minX + CGFloat(index % 7) * columnWidth,
                y: gridRect.minY + CGFloat(index / 7) * rowHeight,
                width: columnWidth,
                height: rowHeight
            )
            text.draw(
                at: NSPoint(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2),
                withAttributes: attributes
            )
        }
    }
}

private final class CalendarGridView: NSView {
    var confirmAction: (() -> Void)?
    var cancelAction: (() -> Void)?
    var passthroughAction: ((NSEvent) -> Void)?
    var emojiAction: (() -> Void)?
    private(set) var selectedDate = Date()
    /// Days chosen with Shift and the arrow keys; `selectedDate` is its
    /// moving end. Plain arrows, Option and clicks end it
    private(set) var range: CalendarDateRangeSelection?
    private var displayedMonth = Date()
    private var calendar: Calendar = {
        var value = Calendar.current
        value.firstWeekday = 1
        return value
    }()
    /// The panel asks for the size of the month picker while it is shown and
    /// for the size it had before once it is closed
    var monthPickerVisibilityChanged: ((Bool) -> Void)?
    private let titleLabel = NSButton(title: "", target: nil, action: nil)
    private let shortcutLabel = NSTextField(
        labelWithString: ""
    )
    private var weekdayLabels: [NSTextField] = []
    private var dayButtons: [NSButton] = []
    private var dates: [Date] = []
    private let dayTrackingView = CalendarDayTrackingView()
    /// The day the mouse was pressed on, while the button is held
    private var dragAnchorDate: Date?
    private var scrollStepper = CalendarScrollStepper()
    /// The Esc that cancelled the month picker, so the same key reaching the
    /// grid by another route does not also clear the range or close the panel
    private var cancelledEscapeTimestamp: TimeInterval?
    private var monthCells: [CalendarMonthCellView] = []
    /// The year listed by the month picker while it is shown; browsing it
    /// leaves the displayed month, the selected day and the range as they were
    private var pickerYear: Int?
    /// The month, 1 to 12, of `pickerYear` that the arrow keys move to
    private var pickerFocusedMonth = 1
    private var isPickingMonth: Bool { pickerYear != nil }
    var isDragging: Bool { dragAnchorDate != nil }

    override var acceptsFirstResponder: Bool { true }

    func updateShortcutGuide() {
        shortcutLabel.isHidden = true
        shortcutLabel.stringValue = ""
        needsLayout = true
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.alignment = .center
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.isBordered = false
        titleLabel.bezelStyle = .inline
        titleLabel.target = self
        titleLabel.action = #selector(toggleMonthPicker)
        titleLabel.refusesFirstResponder = true
        addSubview(titleLabel)
        shortcutLabel.alignment = .center
        shortcutLabel.font = .systemFont(ofSize: 9)
        shortcutLabel.textColor = .secondaryLabelColor
        shortcutLabel.maximumNumberOfLines = 2
        shortcutLabel.lineBreakMode = .byWordWrapping
        addSubview(shortcutLabel)

        for name in ["日", "月", "火", "水", "木", "金", "土"] {
            let label = NSTextField(labelWithString: name)
            label.alignment = .center
            label.font = .systemFont(ofSize: 11, weight: .medium)
            weekdayLabels.append(label)
            addSubview(label)
        }
        for index in 0..<42 {
            let button = NSButton(title: "", target: self, action: #selector(selectDay(_:)))
            button.tag = index
            button.bezelStyle = .regularSquare
            button.isBordered = false
            button.font = .systemFont(ofSize: 13)
            button.focusRingType = .none
            dayButtons.append(button)
            addSubview(button)
        }
        dayTrackingView.began = { [weak self] point in self?.beginDayDrag(at: point) }
        dayTrackingView.moved = { [weak self] point in self?.continueDayDrag(at: point) }
        dayTrackingView.ended = { [weak self] point in self?.endDayDrag(at: point) }
        addSubview(dayTrackingView)
        for month in 1...12 {
            let cell = CalendarMonthCellView()
            cell.calendar = calendar
            cell.isHidden = true
            cell.clicked = { [weak self] in self?.chooseMonth(month) }
            monthCells.append(cell)
            addSubview(cell)
        }
        updateTitleToolTip()
    }

    required init?(coder: NSCoder) { nil }

    func setDate(_ date: Date, range: CalendarDateRangeSelection? = nil) {
        // A month picker left open when the panel closed does not come back
        // with the next display
        endMonthPicker()
        cancelledEscapeTimestamp = nil
        dragAnchorDate = nil
        scrollStepper.discard()
        self.range = range
        selectedDate = range?.focusDate ?? date
        displayedMonth = CalendarGridNavigator.monthStart(
            containing: date,
            calendar: calendar
        ) ?? date
        reload()
    }

    override func layout() {
        super.layout()
        let padding = InputPanelPositioning.outerPadding
        let headerHeight: CGFloat = 28
        let weekdayHeight: CGFloat = 18
        let footerHeight: CGFloat = shortcutLabel.isHidden ? 0 : 28
        let gridTop = bounds.height - padding - headerHeight - weekdayHeight
        let cellSize = min(
            (bounds.width - padding * 2) / 7,
            (gridTop - padding - footerHeight) / 6
        )
        let gridLeft = (bounds.width - cellSize * 7) / 2
        let headerY = bounds.height - padding - headerHeight
        titleLabel.frame = NSRect(x: padding, y: headerY, width: bounds.width - padding * 2, height: headerHeight)
        let monthSpacing: CGFloat = 4
        let monthWidth = (bounds.width - padding * 2 - monthSpacing * 2) / 3
        let monthHeight = (headerY - padding - monthSpacing * 3) / 4
        for (index, cell) in monthCells.enumerated() {
            cell.frame = NSRect(
                x: padding + CGFloat(index % 3) * (monthWidth + monthSpacing),
                y: headerY - CGFloat(index / 3 + 1) * monthHeight
                    - CGFloat(index / 3) * monthSpacing,
                width: max(monthWidth, 0),
                height: max(monthHeight, 0)
            )
        }
        shortcutLabel.frame = NSRect(
            x: padding,
            y: 2,
            width: bounds.width - padding * 2,
            height: footerHeight
        )
        for column in 0..<7 {
            weekdayLabels[column].frame = NSRect(
                x: gridLeft + CGFloat(column) * cellSize,
                y: gridTop,
                width: cellSize,
                height: weekdayHeight
            )
        }
        for index in 0..<42 {
            let row = index / 7
            let column = index % 7
            dayButtons[index].frame = NSRect(
                x: gridLeft + CGFloat(column) * cellSize,
                y: gridTop - CGFloat(row + 1) * cellSize,
                width: cellSize,
                height: cellSize
            )
        }
        dayTrackingView.frame = NSRect(
            x: gridLeft,
            y: gridTop - cellSize * 6,
            width: cellSize * 7,
            height: cellSize * 6
        )
    }

    /// The day of the cell under a point in window coordinates; outside the
    /// cells, the nearest cell's day
    private func date(atWindowPoint windowPoint: NSPoint) -> Date? {
        let point = convert(windowPoint, from: nil)
        guard let first = dayButtons.first, dates.count == dayButtons.count else {
            return nil
        }
        let cellSize = first.frame.width
        guard cellSize > 0 else { return nil }
        let left = first.frame.minX
        let top = first.frame.maxY
        let column = min(max(Int(floor((point.x - left) / cellSize)), 0), 6)
        let row = min(max(Int(floor((top - point.y) / cellSize)), 0), 5)
        return dates[row * 7 + column]
    }

    /// A click chooses a day without confirming it; the displayed month
    /// stays so the cells do not move under the pointer
    private func beginDayDrag(at point: NSPoint) {
        guard let date = date(atWindowPoint: point) else { return }
        dragAnchorDate = date
        scrollStepper.discard()
        range = nil
        selectedDate = date
        reload()
    }

    private func continueDayDrag(at point: NSPoint) {
        guard let anchor = dragAnchorDate,
              let date = date(atWindowPoint: point) else { return }
        range = CalendarDateRangeSelection.dragged(from: anchor, to: date, calendar: calendar)
        selectedDate = range?.focusDate ?? anchor
        reload()
    }

    /// The dragged range stays chosen after release, until Return
    private func endDayDrag(at point: NSPoint) {
        continueDayDrag(at: point)
        dragAnchorDate = nil
    }

    override func keyDown(with event: NSEvent) {
        if MyIMFeatureShortcut.calendar.shortcut.matches(event) {
            cancelAction?()
            return
        }
        if MyIMFeatureShortcut.matchesEmoji(event) {
            emojiAction?()
            return
        }
        if isPickingMonth {
            monthPickerKeyDown(with: event)
            return
        }
        let arrowDays: [UInt16: Int] = [123: -1, 124: 1, 125: 7, 126: -7]
        if let days = arrowDays[event.keyCode] {
            let modifiers = event.modifierFlags
            if modifiers.contains(.shift), !modifiers.contains(.option) {
                extendRange(byDays: days)
                return
            }
            range = nil
        }
        switch event.keyCode {
        case 36, 76:
            confirmAction?()
        case 53:
            handleEscape(event)
        case 123, 124:
            let direction = event.keyCode == 123 ? -1 : 1
            if event.modifierFlags.contains(.option) {
                change(component: .month, by: direction)
                return
            }
            if let move = CalendarGridNavigator.horizontalMove(
                from: selectedDate,
                displayedMonth: displayedMonth,
                direction: direction,
                calendar: calendar
            ) {
                selectedDate = move.date
                displayedMonth = move.displayedMonth
                reload()
            }
        case 125, 126:
            if event.modifierFlags.contains(.option) {
                change(component: .year, by: event.keyCode == 125 ? 1 : -1)
                return
            }
            let days = event.keyCode == 125 ? 7 : -7
            if let date = calendar.date(byAdding: .day, value: days, to: selectedDate) {
                selectedDate = date
                if !calendar.isDate(date, equalTo: displayedMonth, toGranularity: .month) {
                    displayedMonth = CalendarGridNavigator.monthStart(containing: date, calendar: calendar) ?? date
                }
                reload()
            }
        default:
            passthroughAction?(event)
        }
    }

    /// In the month picker the arrows move between the months, crossing into
    /// the year before or after at its ends, and Return moves the calendar to
    /// the focused month
    private func monthPickerKeyDown(with event: NSEvent) {
        let monthSteps: [UInt16: Int] = [123: -1, 124: 1, 125: 3, 126: -3]
        if let step = monthSteps[event.keyCode] {
            moveMonthPickerFocus(by: step)
            return
        }
        switch event.keyCode {
        case 36, 76:
            chooseMonth(pickerFocusedMonth)
        case 53:
            handleEscape(event)
        default:
            passthroughAction?(event)
        }
    }

    /// Esc first closes the month picker, then clears a range back to the
    /// day it started from, and closes the calendar only when no range is
    /// chosen
    func handleEscape(_ event: NSEvent? = nil) {
        let timestamp = (event ?? NSApp.currentEvent)?.timestamp
        if let timestamp, timestamp == cancelledEscapeTimestamp {
            return
        }
        if isPickingMonth {
            cancelledEscapeTimestamp = timestamp
            cancelMonthPicker()
            return
        }
        switch CalendarEscapeAction.action(for: range) {
        case let .clearRange(anchor):
            range = nil
            selectedDate = anchor
            if !calendar.isDate(anchor, equalTo: displayedMonth, toGranularity: .month) {
                displayedMonth = CalendarGridNavigator.monthStart(
                    containing: anchor,
                    calendar: calendar
                ) ?? anchor
            }
            reload()
        case .close:
            cancelAction?()
        }
    }

    /// Starts from the selected day the first time, then moves the other end
    private func extendRange(byDays days: Int) {
        var extended = range
            ?? CalendarDateRangeSelection(anchorDate: selectedDate, calendar: calendar)
        extended.moveFocus(byDays: days, calendar: calendar)
        range = extended
        selectedDate = extended.focusDate
        if !calendar.isDate(selectedDate, equalTo: displayedMonth, toGranularity: .month) {
            displayedMonth = CalendarGridNavigator.monthStart(
                containing: selectedDate,
                calendar: calendar
            ) ?? selectedDate
        }
        reload()
    }

    private func reload() {
        dates = CalendarGridNavigator.gridDates(displayedMonth: displayedMonth, calendar: calendar)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "yyyy年M月"
        titleLabel.title = pickerYear.map { "\($0)年" }
            ?? formatter.string(from: displayedMonth)
        reloadMonthPicker()
        for (index, button) in dayButtons.enumerated() where index < dates.count {
            let date = dates[index]
            button.title = String(calendar.component(.day, from: date))
            let inMonth = calendar.isDate(date, equalTo: displayedMonth, toGranularity: .month)
            let isToday = calendar.isDateInToday(date)
            // Both ends of a range are shown as the selected day is, the
            // days between them with a lighter band
            let isSelected = calendar.isDate(date, inSameDayAs: selectedDate)
                || range.map { calendar.isDate(date, inSameDayAs: $0.anchorDate) } == true
            let isInRange = !isSelected
                && range?.contains(date, calendar: calendar) == true
            button.contentTintColor = isSelected
                ? .alternateSelectedControlTextColor
                : (isToday
                    ? .controlAccentColor
                    : (inMonth ? .labelColor : .tertiaryLabelColor))
            button.font = .systemFont(ofSize: 13, weight: isToday ? .bold : .regular)
            button.wantsLayer = true
            button.layer?.cornerRadius = 0
            button.layer?.backgroundColor = isSelected
                ? NSColor.controlAccentColor.cgColor
                : (isInRange
                    ? NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor
                    : NSColor.clear.cgColor)
            button.layer?.borderWidth = isToday && !isSelected ? 1.5 : 0
            button.layer?.borderColor = isToday ? NSColor.controlAccentColor.cgColor : nil
            button.isBordered = false
            button.bezelColor = nil
        }
        needsDisplay = true
    }

    @objc private func selectDay(_ sender: NSButton) {
        guard dates.indices.contains(sender.tag) else { return }
        range = nil
        selectedDate = dates[sender.tag]
        reload()
    }

    /// A horizontal scroll moves the day grid by a month and the month
    /// picker by a year; while days are dragged it does nothing
    func handleScroll(_ event: NSEvent) {
        guard !isDragging else {
            scrollStepper.discard()
            return
        }
        guard let step = scrollStepper.step(for: event) else { return }
        if isPickingMonth {
            changePickerYear(by: step)
        } else {
            changeMonth(by: step)
        }
    }

    func moveDisplayedMonthForRuntimeVerification() {
        changeMonth(by: 1)
    }

    func showMonthPickerForRuntimeVerification() {
        showMonthPicker()
    }

    /// Chooses the month after the displayed one in the next year's list
    func chooseMonthForRuntimeVerification() {
        changePickerYear(by: 1)
        chooseMonth(pickerFocusedMonth % 12 + 1)
    }

    private func updateTitleToolTip() {
        titleLabel.toolTip = isPickingMonth ? "月の一覧を閉じる" : "月の一覧を表示"
    }

    /// The title opens the month picker, and closes it again as Esc does
    @objc private func toggleMonthPicker() {
        if isPickingMonth {
            cancelMonthPicker()
        } else {
            showMonthPicker()
        }
    }

    private func showMonthPicker() {
        guard !isPickingMonth, !isDragging else { return }
        pickerYear = calendar.component(.year, from: displayedMonth)
        pickerFocusedMonth = calendar.component(.month, from: displayedMonth)
        setMonthPickerShown(true)
    }

    /// Closes the month picker; the month, day and range shown before it
    /// was opened stay as they were
    private func cancelMonthPicker() {
        guard isPickingMonth else { return }
        endMonthPicker()
        reload()
    }

    private func endMonthPicker() {
        guard isPickingMonth else { return }
        pickerYear = nil
        setMonthPickerShown(false)
    }

    /// Switches between the day grid and the month list in the same panel;
    /// the hidden one takes no clicks
    private func setMonthPickerShown(_ shown: Bool) {
        let dayViews: [NSView] = dayButtons + weekdayLabels + [dayTrackingView]
        for view in dayViews {
            view.isHidden = shown
        }
        for cell in monthCells {
            cell.isHidden = !shown
        }
        scrollStepper.discard()
        updateTitleToolTip()
        monthPickerVisibilityChanged?(shown)
        window?.makeFirstResponder(self)
        needsLayout = true
        reload()
    }

    private func reloadMonthPicker() {
        guard let year = pickerYear else { return }
        let displayedYear = calendar.component(.year, from: displayedMonth)
        let displayedMonthNumber = calendar.component(.month, from: displayedMonth)
        for (index, cell) in monthCells.enumerated() {
            let month = index + 1
            if let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)) {
                cell.month = start
            }
            cell.isFocused = month == pickerFocusedMonth
            cell.isDisplayedMonth = year == displayedYear && month == displayedMonthNumber
        }
    }

    private func changePickerYear(by offset: Int) {
        guard let year = pickerYear, (1...9999).contains(year + offset) else { return }
        pickerYear = year + offset
        reload()
    }

    private func moveMonthPickerFocus(by step: Int) {
        guard let year = pickerYear else { return }
        let index = (year * 12 + pickerFocusedMonth - 1) + step
        let targetYear = index / 12
        guard (1...9999).contains(targetYear) else { return }
        pickerYear = targetYear
        pickerFocusedMonth = index % 12 + 1
        reload()
    }

    /// Moves the calendar to a month of the listed year, keeping the day of
    /// the selected date or the month's last day; the range ends as with the
    /// other moves, and nothing is formatted or inserted yet
    private func chooseMonth(_ month: Int) {
        guard let year = pickerYear,
              let move = CalendarGridNavigator.selection(
                  date: selectedDate,
                  year: year,
                  month: month,
                  calendar: calendar
              )
        else { return }
        range = nil
        selectedDate = move.date
        displayedMonth = move.displayedMonth
        endMonthPicker()
        reload()
    }

    private func changeMonth(by offset: Int) {
        change(component: .month, by: offset)
    }

    private func change(component: Calendar.Component, by offset: Int) {
        guard let move = CalendarGridNavigator.shiftedSelection(
            date: selectedDate,
            displayedMonth: displayedMonth,
            component: component,
            value: offset,
            calendar: calendar
        ) else { return }
        range = nil
        displayedMonth = move.displayedMonth
        selectedDate = move.date
        reload()
    }
}

final class CalendarWindowController: NSObject {
    /// Large enough for twelve small months to be read; the day grid keeps
    /// the size every input panel shares
    static let monthPickerSize = NSSize(width: 352, height: 412)
    private let panel: CalendarPanel
    private let formatKeyPanel: FormatKeyPanel
    private let calendarView: CalendarGridView
    private var result: CalendarPanelResult?
    private var outsideLocalMonitor: Any?
    private var outsideGlobalMonitor: Any?
    private var outsideClickTimer: Timer?
    private var requestsEmoji = false
    /// The panel frame while the month picker is shown in its place
    private var frameBeforeMonthPicker: NSRect?
    private var placementDirection: InputPanelVerticalPlacement = .below

    override init() {
        let gridSize = InputPanelPositioning.panelSize
        let calendarGrid = CalendarGridView(frame: NSRect(origin: .zero, size: gridSize))
        calendarView = calendarGrid

        panel = CalendarPanel(
            contentRect: NSRect(origin: .zero, size: gridSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        formatKeyPanel = FormatKeyPanel()
        super.init()

        panel.applyInputPanelStyle()
        panel.setContentSize(InputPanelPositioning.panelSize)
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [
            .moveToActiveSpace, .transient, .fullScreenAuxiliary
        ]
        calendarView.frame = panel.contentView?.bounds ?? calendarView.frame
        calendarView.autoresizingMask = [.width, .height]
        panel.contentView?.addSubview(calendarView)
        panel.cancelAction = { [weak self] in
            self?.calendarView.handleEscape()
        }
        panel.scrollAction = { [weak self] event in
            self?.calendarView.handleScroll(event)
        }
        calendarView.confirmAction = { [weak self] in
            self?.confirmSelection()
        }
        calendarView.cancelAction = { [weak self] in
            self?.cancelSelection()
        }
        calendarView.emojiAction = { [weak self] in
            self?.switchToEmoji()
        }
        calendarView.monthPickerVisibilityChanged = { [weak self] shown in
            self?.resizeForMonthPicker(shown)
        }
        calendarView.passthroughAction = { [weak self] event in
            self?.cancelSelection()
            guard let copiedEvent = event.cgEvent?.copy() else { return }
            DispatchQueue.main.async {
                copiedEvent.post(tap: .cgSessionEventTap)
            }
        }
    }

    func runtimePanelMeasurements(
        keepsPanelVisible: Bool = false,
        placementCases: [InputPanelPlacementCase] = []
    ) -> [InputPanelRuntimeSnapshot] {
        var results = [panel.inputPanelRuntimeSnapshot(label: "calendar-created")]
        panel.orderFrontRegardless()
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        results.append(panel.inputPanelRuntimeSnapshot(label: "calendar-visible"))

        for placementCase in placementCases {
            results.append(place(placementCase, label: "calendar-placement-\(placementCase.label)"))
        }

        calendarView.moveDisplayedMonthForRuntimeVerification()
        panel.contentView?.layoutSubtreeIfNeeded()
        results.append(panel.inputPanelRuntimeSnapshot(label: "calendar-month-moved"))

        calendarView.showMonthPickerForRuntimeVerification()
        panel.contentView?.layoutSubtreeIfNeeded()
        results.append(panel.inputPanelRuntimeSnapshot(label: "calendar-month-picker"))

        calendarView.chooseMonthForRuntimeVerification()
        panel.contentView?.layoutSubtreeIfNeeded()
        results.append(panel.inputPanelRuntimeSnapshot(label: "calendar-month-picked"))

        panel.orderOut(nil)
        panel.orderFrontRegardless()
        panel.contentView?.layoutSubtreeIfNeeded()
        results.append(panel.inputPanelRuntimeSnapshot(label: "calendar-redisplayed"))
        // Closed and shown again at the first place
        if let placementCase = placementCases.first {
            results.append(place(placementCase, label: "calendar-placement-redisplayed"))
        }
        if !keepsPanelVisible {
            panel.orderOut(nil)
        }
        return results
    }

    var isVisible: Bool {
        panel.isVisible
    }

    /// Ends the selection without a date; the input method then opens
    /// the emoji panel
    func switchToEmoji() {
        guard NSApp.modalWindow === panel else { return }
        requestsEmoji = true
        cancelSelection()
    }

    func takeEmojiSwitchRequest() -> Bool {
        defer { requestsEmoji = false }
        return requestsEmoji
    }

    func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard panel.isVisible else { return false }
        let handledKeyCodes: Set<UInt16> = [36, 53, 76, 123, 124, 125, 126]
        guard handledKeyCodes.contains(event.keyCode)
                || MyIMFeatureShortcut.calendar.shortcut.matches(event) else {
            hide()
            return false
        }
        calendarView.keyDown(with: event)
        return true
    }

    /// `initialRange` reopens the calendar at a range chosen before
    func runSelection(
        near anchorFrame: NSRect,
        returnTo _: NSRunningApplication?,
        initialDate: Date = Date(),
        initialRange: CalendarDateRangeSelection? = nil
    ) -> CalendarPanelResult? {
        result = nil
        requestsEmoji = false
        calendarView.setDate(initialDate, range: initialRange)
        calendarView.updateShortcutGuide()
        position(near: anchorFrame)

        let previousPolicy = NSApp.activationPolicy()
        if previousPolicy == .prohibited {
            _ = NSApp.setActivationPolicy(.accessory)
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(calendarView)
        startOutsideClickMonitoring()

        // A modal session lowers the panel to the modal level, below the
        // level the input panels share
        let sharedLevel = panel.level
        RunLoop.main.perform(inModes: [.modalPanel]) { [panel] in
            panel.level = sharedLevel
        }
        let response = NSApp.runModal(for: panel)
        stopOutsideClickMonitoring()
        panel.orderOut(nil)
        if NSApp.activationPolicy() != previousPolicy {
            _ = NSApp.setActivationPolicy(previousPolicy)
        }

        guard response == .OK else { return nil }
        return result
    }

    func hide() {
        stopOutsideClickMonitoring()
        if NSApp.modalWindow === panel {
            NSApp.abortModal()
        }
        panel.orderOut(nil)
        formatKeyPanel.orderOut(nil)
    }

    func runFormatSelection(
        candidateCount: Int,
        near anchorFrame: NSRect,
        returnTo _: NSRunningApplication?,
        directionalSelection: @escaping (
            Int?,
            CandidateNavigationDirection
        ) -> Int?,
        selectionChanged: @escaping (Int?) -> Void
    ) -> CalendarFormatSelectionOutcome {
        guard candidateCount > 0 else { return .closed }
        formatKeyPanel.candidateCount = candidateCount
        formatKeyPanel.selectedIndex = nil
        formatKeyPanel.directionalSelection = directionalSelection
        formatKeyPanel.selectionChanged = selectionChanged

        let previousPolicy = NSApp.activationPolicy()
        if previousPolicy == .prohibited {
            _ = NSApp.setActivationPolicy(.accessory)
        }
        formatKeyPanel.setFrameOrigin(anchorFrame.origin)
        formatKeyPanel.makeKeyAndOrderFront(nil)
        formatKeyPanel.makeFirstResponder(formatKeyPanel)

        let response = NSApp.runModal(for: formatKeyPanel)
        let selectedIndex = formatKeyPanel.selectedIndex
        formatKeyPanel.orderOut(nil)
        formatKeyPanel.directionalSelection = nil
        formatKeyPanel.selectionChanged = nil
        if NSApp.activationPolicy() != previousPolicy {
            _ = NSApp.setActivationPolicy(previousPolicy)
        }

        switch response {
        case .OK:
            return selectedIndex.map(CalendarFormatSelectionOutcome.selected) ?? .closed
        case .cancel:
            return .returnToCalendar
        default:
            return .closed
        }
    }

    private func place(
        _ placementCase: InputPanelPlacementCase,
        label: String
    ) -> InputPanelRuntimeSnapshot {
        let placement = position(
            near: placementCase.anchorFrame,
            avoiding: placementCase.avoidedFrames,
            screens: placementCase.screens,
            fallbackPoint: placementCase.fallbackPoint
        )
        panel.contentView?.layoutSubtreeIfNeeded()
        return panel.inputPanelRuntimeSnapshot(label: label, placement: placement)
    }

    @discardableResult
    private func position(
        near anchorFrame: NSRect,
        avoiding avoidedFrames: [NSRect] = [],
        screens: [InputPanelScreenGeometry] = NSScreen.screens
            .map(InputPanelPositioning.screenGeometry),
        fallbackPoint: NSPoint = NSEvent.mouseLocation
    ) -> InputPanelPlacement {
        let placement = InputPanelPositioning.placement(
            anchorFrame: InputPanelPositioning.resolvedAnchor(
                anchorFrame,
                fallbackPoint: fallbackPoint
            ),
            screens: screens,
            avoidedFrames: avoidedFrames,
            fallbackPoint: fallbackPoint
        )
        frameBeforeMonthPicker = nil
        placementDirection = placement.direction
        panel.setFrame(placement.frame, display: panel.isVisible)
        return placement
    }

    /// The month picker widens and lengthens the same panel from the edge
    /// facing the input position, kept on the visible part of the screen;
    /// closing it puts the panel back at the size and place it had
    private func resizeForMonthPicker(_ shown: Bool) {
        guard shown else {
            guard let frame = frameBeforeMonthPicker else { return }
            frameBeforeMonthPicker = nil
            panel.setFrame(frame, display: panel.isVisible)
            return
        }
        guard frameBeforeMonthPicker == nil else { return }
        let frame = panel.frame
        frameBeforeMonthPicker = frame
        let size = Self.monthPickerSize
        var expanded = NSRect(
            x: frame.minX,
            y: placementDirection == .above ? frame.minY : frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        let center = NSPoint(x: frame.midX, y: frame.midY)
        if let visible = (NSScreen.screens.first { $0.frame.contains(center) }
            ?? panel.screen ?? NSScreen.main)?.visibleFrame {
            expanded.origin.x = min(max(expanded.minX, visible.minX), max(visible.maxX - size.width, visible.minX))
            expanded.origin.y = min(max(expanded.minY, visible.minY), max(visible.maxY - size.height, visible.minY))
        }
        panel.setFrame(expanded, display: panel.isVisible)
    }

    private func startOutsideClickMonitoring() {
        stopOutsideClickMonitoring()
        let mouseEvents: NSEvent.EventTypeMask = [
            .leftMouseDown, .rightMouseDown, .otherMouseDown
        ]
        outsideLocalMonitor = NSEvent.addLocalMonitorForEvents(
            matching: mouseEvents
        ) { [weak self] event in
            self?.cancelIfClickIsOutsideCalendar(at: NSEvent.mouseLocation)
            return event
        }
        outsideGlobalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: mouseEvents
        ) { [weak self] _ in
            let screenPoint = NSEvent.mouseLocation
            DispatchQueue.main.async {
                self?.cancelIfClickIsOutsideCalendar(at: screenPoint)
            }
        }
        let timer = Timer(timeInterval: 0.03, repeats: true) {
            [weak self] _ in
            guard NSEvent.pressedMouseButtons != 0 else { return }
            self?.cancelIfClickIsOutsideCalendar(at: NSEvent.mouseLocation)
        }
        outsideClickTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
    }

    private func stopOutsideClickMonitoring() {
        if let monitor = outsideLocalMonitor {
            NSEvent.removeMonitor(monitor)
            outsideLocalMonitor = nil
        }
        if let monitor = outsideGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            outsideGlobalMonitor = nil
        }
        outsideClickTimer?.invalidate()
        outsideClickTimer = nil
    }

    private func cancelIfClickIsOutsideCalendar(at screenPoint: NSPoint) {
        // A drag begun on the days may leave the panel while the button
        // is held
        guard panel.isVisible,
              !calendarView.isDragging,
              !panel.frame.contains(screenPoint)
        else { return }
        cancelSelection()
    }

    private func confirmSelection() {
        result = CalendarPanelResult.from(
            selectedDate: calendarView.selectedDate,
            range: calendarView.range
        )
        NSApp.stopModal(withCode: .OK)
    }

    private func cancelSelection() {
        stopOutsideClickMonitoring()
        result = nil
        NSApp.stopModal(withCode: .cancel)
    }
}
