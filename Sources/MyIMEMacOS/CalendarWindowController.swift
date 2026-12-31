@preconcurrency import AppKit
import MyIMECore

private final class CalendarPanel: NSPanel {
    var cancelAction: (() -> Void)?
    var scrollAction: ((NSEvent) -> Void)?
    /// Told of a press before any view gets it; true drops the click
    var pressAction: ((NSEvent) -> Bool)?
    private var dropsClick = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        cancelAction?()
    }

    /// Scrolling is handled here, once, whichever view of the calendar the
    /// pointer is over
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .scrollWheel:
            scrollAction?(event)
            return
        case .leftMouseDown:
            dropsClick = pressAction?(event) ?? false
            if dropsClick { return }
        case .leftMouseDragged where dropsClick:
            return
        case .leftMouseUp where dropsClick:
            dropsClick = false
            return
        default:
            break
        }
        super.sendEvent(event)
    }
}

private enum CalendarScrollAction {
    /// The page follows the fingers, this far from where it was
    case follow(CGFloat)
    /// The fingers left the trackpad; nil goes back to the page shown before
    case release(step: Int?)
    /// A device without phases asked for a step
    case step(Int)
}

/// Turns scroll events into the movement of a page and single steps to the
/// left or right: at most one step for each trackpad gesture, or for each run
/// of events from a device that reports no phases
private struct CalendarScrollTracker {
    /// Horizontal distance, in points, that a trackpad gesture has to have
    /// covered when it ends
    private static let gestureThreshold: CGFloat = 30
    /// Distance from which a trackpad gesture counts as horizontal
    private static let followThreshold: CGFloat = 4
    /// The same as the gesture threshold for point deltas without phases;
    /// line deltas count at once
    private static let phaselessThreshold: CGFloat = 10
    /// How many times the vertical travel the horizontal distance has to be
    private static let horizontalDominance: CGFloat = 2
    /// Phaseless events closer together than this are one run
    private static let phaselessRunGap: TimeInterval = 0.2

    private var distanceX: CGFloat = 0
    private var travelX: CGFloat = 0
    private var travelY: CGFloat = 0
    /// The gesture or run has had its step, or was given up
    private var isSpent = false
    private var isInGesture = false
    private var isFollowing = false
    private var lastPhaselessTimestamp: TimeInterval = 0
    private var discardedAt: TimeInterval = 0

    /// Drops the gesture or run under way; what is left of it does nothing
    mutating func discard() {
        let now = ProcessInfo.processInfo.systemUptime
        isInGesture = false
        isFollowing = false
        isSpent = true
        discardedAt = now
        lastPhaselessTimestamp = now
    }

    mutating func action(for event: NSEvent) -> CalendarScrollAction? {
        guard event.momentumPhase.isEmpty, event.timestamp > discardedAt else {
            return nil
        }
        return event.phase.isEmpty ? phaselessAction(for: event) : gestureAction(for: event)
    }

    private mutating func phaselessAction(for event: NSEvent) -> CalendarScrollAction? {
        if event.timestamp - lastPhaselessTimestamp > Self.phaselessRunGap {
            begin()
        }
        lastPhaselessTimestamp = event.timestamp
        guard !isSpent else { return nil }
        accumulate(event)
        let threshold = event.hasPreciseScrollingDeltas ? Self.phaselessThreshold : 0
        guard distanceX != 0, isHorizontal(atLeast: threshold) else { return nil }
        isSpent = true
        return .step(direction)
    }

    private mutating func gestureAction(for event: NSEvent) -> CalendarScrollAction? {
        let phase = event.phase
        if phase.contains(.ended) || phase.contains(.cancelled) {
            let wasFollowing = isFollowing
            isInGesture = false
            isFollowing = false
            guard wasFollowing else { return nil }
            let steps = !phase.contains(.cancelled)
                && abs(distanceX) >= Self.gestureThreshold
            return .release(step: steps ? direction : nil)
        }
        if phase.contains(.began) {
            // The end of the gesture before did not arrive
            let wasFollowing = isFollowing
            begin()
            isInGesture = true
            if wasFollowing { return .release(step: nil) }
        }
        guard isInGesture, !isSpent else { return nil }
        accumulate(event)
        if isFollowing {
            // It turned into a vertical scroll
            if travelY > travelX {
                isFollowing = false
                isSpent = true
                return .release(step: nil)
            }
            return .follow(distanceX)
        }
        guard isHorizontal(atLeast: Self.followThreshold) else { return nil }
        isFollowing = true
        return .follow(distanceX)
    }

    /// -1 for a scroll to the left, 1 to the right. A negative delta scrolls
    /// to the right; the system has already applied the natural scrolling
    /// setting to it
    private var direction: Int { distanceX < 0 ? 1 : -1 }

    private func isHorizontal(atLeast threshold: CGFloat) -> Bool {
        abs(distanceX) >= threshold
            && abs(distanceX) >= travelY * Self.horizontalDominance
    }

    private mutating func accumulate(_ event: NSEvent) {
        distanceX += event.scrollingDeltaX
        travelX += abs(event.scrollingDeltaX)
        travelY += abs(event.scrollingDeltaY)
    }

    private mutating func begin() {
        distanceX = 0
        travelX = 0
        travelY = 0
        isSpent = false
        isFollowing = false
    }
}

/// The year and month over the calendar, drawn as one button
private final class CalendarTitleButton: NSButton {
    override class var cellClass: AnyClass? {
        get { CalendarTitleButtonCell.self }
        set {}
    }

    /// The label with the margins of the background
    var fittingWidth: CGFloat { ceil(cell?.cellSize.width ?? 0) + 20 }
}

private final class CalendarTitleButtonCell: NSButtonCell {
    override var isHighlighted: Bool {
        didSet { controlView?.needsDisplay = true }
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        NSColor.textColor.withAlphaComponent(isHighlighted ? 0.28 : 0.18).setFill()
        NSBezierPath(roundedRect: cellFrame, xRadius: 6, yRadius: 6).fill()
        super.draw(withFrame: cellFrame, in: controlView)
    }

    /// Drawn here so the label keeps its full contrast while pressed
    override func drawTitle(
        _ title: NSAttributedString,
        withFrame frame: NSRect,
        in controlView: NSView
    ) -> NSRect {
        let text = NSMutableAttributedString(attributedString: title)
        text.addAttribute(
            .foregroundColor,
            value: NSColor.textColor,
            range: NSRange(location: 0, length: text.length)
        )
        let height = ceil(text.size().height)
        let textFrame = NSRect(
            x: controlView.bounds.minX,
            y: controlView.bounds.midY - height / 2,
            width: controlView.bounds.width,
            height: height
        )
        text.draw(in: textFrame)
        return textFrame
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

/// The weekdays and days of one month. Two of them lie side by side while the
/// calendar slides to another month
private final class CalendarDayPageView: NSView {
    /// Space between the header and the weekdays
    private static let topSpacing: CGFloat = 6
    private static let weekdayHeight: CGFloat = 16
    /// Space between the weekdays and the separator
    private static let separatorTopSpacing: CGFloat = 3
    private static let separatorHeight: CGFloat = 1
    /// Space between the separator and the day cells, which keeps the
    /// background of a selected day off the line
    private static let separatorBottomSpacing: CGFloat = 2
    /// Everything above the day cells
    private static let gridTopInset = topSpacing + weekdayHeight
        + separatorTopSpacing + separatorHeight + separatorBottomSpacing

    var selected: ((Date) -> Void)?
    var footerHeight: CGFloat = 0 {
        didSet { if footerHeight != oldValue { needsLayout = true } }
    }
    private let calendar: Calendar
    private var weekdayLabels: [NSTextField] = []
    private let separator = NSBox()
    private var dayButtons: [NSButton] = []
    private var dates: [Date] = []

    init(calendar: Calendar) {
        self.calendar = calendar
        super.init(frame: .zero)
        for name in ["日", "月", "火", "水", "木", "金", "土"] {
            let label = NSTextField(labelWithString: name)
            label.alignment = .center
            label.font = .systemFont(ofSize: 11, weight: .medium)
            weekdayLabels.append(label)
            addSubview(label)
        }
        separator.boxType = .custom
        separator.titlePosition = .noTitle
        separator.borderWidth = 0
        separator.fillColor = .separatorColor
        addSubview(separator)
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
    }

    required init?(coder: NSCoder) { nil }

    private var cellSize: CGFloat {
        let padding = InputPanelPositioning.outerPadding
        return max(min(
            (bounds.width - padding * 2) / 7,
            (bounds.height - Self.gridTopInset - padding - footerHeight) / 6
        ), 0)
    }

    /// The day cells, without the weekdays and the separator
    var gridRect: NSRect {
        let size = cellSize
        return NSRect(
            x: (bounds.width - size * 7) / 2,
            y: bounds.height - Self.gridTopInset - size * 6,
            width: size * 7,
            height: size * 6
        )
    }

    override func layout() {
        super.layout()
        let grid = gridRect
        let size = cellSize
        for (column, label) in weekdayLabels.enumerated() {
            label.frame = NSRect(
                x: grid.minX + CGFloat(column) * size,
                y: bounds.height - Self.topSpacing - Self.weekdayHeight,
                width: size,
                height: Self.weekdayHeight
            )
        }
        separator.frame = backingAlignedRect(
            NSRect(
                x: grid.minX,
                y: grid.maxY + Self.separatorBottomSpacing,
                width: grid.width,
                height: Self.separatorHeight
            ),
            options: .alignAllEdgesNearest
        )
        for (index, button) in dayButtons.enumerated() {
            button.frame = NSRect(
                x: grid.minX + CGFloat(index % 7) * size,
                y: grid.maxY - CGFloat(index / 7 + 1) * size,
                width: size,
                height: size
            )
        }
    }

    /// The day of the cell under a point in window coordinates; outside the
    /// cells, the nearest cell's day
    func date(atWindowPoint windowPoint: NSPoint) -> Date? {
        let point = convert(windowPoint, from: nil)
        let grid = gridRect
        let size = cellSize
        guard size > 0, dates.count == dayButtons.count else { return nil }
        let column = min(max(Int(floor((point.x - grid.minX) / size)), 0), 6)
        let row = min(max(Int(floor((grid.maxY - point.y) / size)), 0), 5)
        return dates[row * 7 + column]
    }

    func show(
        displayedMonth: Date,
        selectedDate: Date,
        range: CalendarDateRangeSelection?
    ) {
        dates = CalendarGridNavigator.gridDates(displayedMonth: displayedMonth, calendar: calendar)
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
    }

    @objc private func selectDay(_ sender: NSButton) {
        guard dates.indices.contains(sender.tag) else { return }
        selected?(dates[sender.tag])
    }
}

/// The twelve months of one year in the month picker
private final class CalendarYearPageView: NSView {
    var chosen: ((Int) -> Void)?
    private let calendar: Calendar
    private var monthCells: [CalendarMonthCellView] = []

    init(calendar: Calendar) {
        self.calendar = calendar
        super.init(frame: .zero)
        for month in 1...12 {
            let cell = CalendarMonthCellView()
            cell.calendar = calendar
            cell.clicked = { [weak self] in self?.chosen?(month) }
            monthCells.append(cell)
            addSubview(cell)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let padding = InputPanelPositioning.outerPadding
        let spacing: CGFloat = 4
        let width = (bounds.width - padding * 2 - spacing * 2) / 3
        let height = (bounds.height - padding - spacing * 3) / 4
        for (index, cell) in monthCells.enumerated() {
            cell.frame = NSRect(
                x: padding + CGFloat(index % 3) * (width + spacing),
                y: bounds.height - CGFloat(index / 3 + 1) * height
                    - CGFloat(index / 3) * spacing,
                width: max(width, 0),
                height: max(height, 0)
            )
        }
    }

    func show(year: Int, focusedMonth: Int, displayedMonth: Date) {
        let displayedYear = calendar.component(.year, from: displayedMonth)
        let displayedMonthNumber = calendar.component(.month, from: displayedMonth)
        for (index, cell) in monthCells.enumerated() {
            let month = index + 1
            if let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)) {
                cell.month = start
            }
            cell.isFocused = month == focusedMonth
            cell.isDisplayedMonth = year == displayedYear && month == displayedMonthNumber
        }
    }
}

private final class CalendarGridView: NSView {
    private static let slideDuration: TimeInterval = 0.2

    var confirmAction: (() -> Void)?
    var cancelAction: (() -> Void)?
    var passthroughAction: ((NSEvent) -> Void)?
    var emojiAction: (() -> Void)?
    private(set) var selectedDate = Date()
    /// Days chosen with Shift and the arrow keys; `selectedDate` is its
    /// moving end. Plain arrows, Option and clicks end it
    private(set) var range: CalendarDateRangeSelection?
    private var displayedMonth = Date()
    private let calendar: Calendar = {
        var value = Calendar.current
        value.firstWeekday = 1
        return value
    }()
    /// The panel asks for the size of the month picker while it is shown and
    /// for the size it had before once it is closed
    var monthPickerVisibilityChanged: ((Bool) -> Void)?
    private let titleLabel = CalendarTitleButton(frame: .zero)
    private let shortcutLabel = NSTextField(
        labelWithString: ""
    )
    /// Clips the pages; only what is inside it slides
    private let pageArea = NSView()
    /// The page of the confirmed state, and the one beside it that is visible
    /// only during a slide
    private var dayPage: CalendarDayPageView
    private var adjacentDayPage: CalendarDayPageView
    private var yearPage: CalendarYearPageView
    private var adjacentYearPage: CalendarYearPageView
    /// Side of the adjacent page: -1 left, 1 right, 0 while there is none
    private var adjacentSide = 0
    /// How far the current page is from its place
    private var pageOffset: CGFloat = 0
    /// The pages follow a gesture that has not been decided
    private var isPreviewing = false
    private var slideTimer: Timer?
    private var slideStart: TimeInterval = 0
    private var slideStartOffset: CGFloat = 0
    private let dayTrackingView = CalendarDayTrackingView()
    /// The day the mouse was pressed on, until the button is released or a
    /// key takes over
    private var dragAnchorDate: Date?
    private var isDayPressed = false
    private var scrollTracker = CalendarScrollTracker()
    /// The Esc that cancelled the month picker, so the same key reaching the
    /// grid by another route does not also clear the range or close the panel
    private var cancelledEscapeTimestamp: TimeInterval?
    /// The year listed by the month picker while it is shown; browsing it
    /// leaves the displayed month, the selected day and the range as they were
    private var pickerYear: Int?
    /// The month, 1 to 12, of `pickerYear` that the arrow keys move to
    private var pickerFocusedMonth = 1
    private var isPickingMonth: Bool { pickerYear != nil }
    /// The button pressed on the days is still down
    var isDragging: Bool { isDayPressed }

    override var acceptsFirstResponder: Bool { true }

    func updateShortcutGuide() {
        shortcutLabel.isHidden = true
        shortcutLabel.stringValue = ""
        needsLayout = true
    }

    override init(frame frameRect: NSRect) {
        dayPage = CalendarDayPageView(calendar: calendar)
        adjacentDayPage = CalendarDayPageView(calendar: calendar)
        yearPage = CalendarYearPageView(calendar: calendar)
        adjacentYearPage = CalendarYearPageView(calendar: calendar)
        super.init(frame: frameRect)
        titleLabel.alignment = .center
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.isBordered = false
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

        pageArea.wantsLayer = true
        pageArea.clipsToBounds = true
        addSubview(pageArea)
        for page in [dayPage, adjacentDayPage] {
            page.selected = { [weak self, weak page] date in
                guard let self, page === self.dayPage else { return }
                self.selectDay(date)
            }
            pageArea.addSubview(page)
        }
        for page in [yearPage, adjacentYearPage] {
            page.chosen = { [weak self, weak page] month in
                guard let self, page === self.yearPage else { return }
                self.chooseMonth(month)
            }
            pageArea.addSubview(page)
        }
        dayTrackingView.began = { [weak self] point in self?.beginDayDrag(at: point) }
        dayTrackingView.moved = { [weak self] point in self?.continueDayDrag(at: point) }
        dayTrackingView.ended = { [weak self] point in self?.endDayDrag(at: point) }
        addSubview(dayTrackingView)
        finishSlide()
    }

    required init?(coder: NSCoder) { nil }

    func setDate(_ date: Date) {
        endInteraction()
        range = nil
        selectedDate = date
        displayedMonth = CalendarGridNavigator.monthStart(
            containing: date,
            calendar: calendar
        ) ?? date
        reload()
    }

    /// Goes back to what was chosen in the month it was chosen in, which a
    /// day of the month before or after does not change
    func restore(_ previous: CalendarPanelResult) {
        endInteraction()
        switch previous {
        case let .date(date):
            range = nil
            selectedDate = date
        case let .range(previousRange):
            range = previousRange
            selectedDate = previousRange.focusDate
        }
        reload()
    }

    private func endInteraction() {
        // A month picker left open when the panel closed does not come back
        // with the next display
        endMonthPicker()
        cancelledEscapeTimestamp = nil
        dragAnchorDate = nil
        isDayPressed = false
        interruptSlide()
        scrollTracker.discard()
    }

    override func layout() {
        super.layout()
        let padding = InputPanelPositioning.outerPadding
        let headerHeight: CGFloat = 28
        let footerHeight: CGFloat = shortcutLabel.isHidden ? 0 : 28
        let headerY = bounds.height - padding - headerHeight
        let titleHeight: CGFloat = 24
        let titleWidth = min(titleLabel.fittingWidth, bounds.width - padding * 2)
        titleLabel.frame = backingAlignedRect(
            NSRect(
                x: (bounds.width - titleWidth) / 2,
                y: headerY + (headerHeight - titleHeight) / 2,
                width: titleWidth,
                height: titleHeight
            ),
            options: .alignAllEdgesNearest
        )
        shortcutLabel.frame = NSRect(
            x: padding,
            y: 2,
            width: bounds.width - padding * 2,
            height: footerHeight
        )
        pageArea.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(headerY, 0))
        dayPage.footerHeight = footerHeight
        adjacentDayPage.footerHeight = footerHeight
        let pages: [NSView] = [dayPage, adjacentDayPage, yearPage, adjacentYearPage]
        for page in pages where page.frame.size != pageArea.bounds.size {
            page.setFrameSize(pageArea.bounds.size)
            page.needsLayout = true
        }
        placePages()
        dayTrackingView.frame = dayPage.gridRect
    }

    /// The displayed month stays so the cells do not move under the pointer
    private func beginDayDrag(at point: NSPoint) {
        interruptSlide()
        guard let date = dayPage.date(atWindowPoint: point) else { return }
        dragAnchorDate = date
        isDayPressed = true
        scrollTracker.discard()
        range = nil
        selectedDate = date
        reload()
    }

    private func continueDayDrag(at point: NSPoint) {
        guard let anchor = dragAnchorDate,
              let date = dayPage.date(atWindowPoint: point) else { return }
        range = CalendarDateRangeSelection.dragged(from: anchor, to: date, calendar: calendar)
        selectedDate = range?.focusDate ?? anchor
        reload()
    }

    /// Releasing the button confirms the day or the range dragged, unless a
    /// key took over in between
    private func endDayDrag(at point: NSPoint) {
        isDayPressed = false
        guard dragAnchorDate != nil else { return }
        continueDayDrag(at: point)
        dragAnchorDate = nil
        confirmAction?()
    }

    override func keyDown(with event: NSEvent) {
        dragAnchorDate = nil
        interruptSlide()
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
        dragAnchorDate = nil
        interruptSlide()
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
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "yyyy年M月"
        let title = pickerYear.map { "\($0)年" }
            ?? formatter.string(from: displayedMonth)
        if titleLabel.title != title {
            titleLabel.title = title
            needsLayout = true
        }
        if let year = pickerYear {
            yearPage.show(
                year: year,
                focusedMonth: pickerFocusedMonth,
                displayedMonth: displayedMonth
            )
        }
        dayPage.show(displayedMonth: displayedMonth, selectedDate: selectedDate, range: range)
        needsDisplay = true
    }

    /// A day pressed through accessibility is chosen as by a click
    private func selectDay(_ date: Date) {
        interruptSlide()
        range = nil
        selectedDate = date
        reload()
        confirmAction?()
    }

    /// A horizontal scroll moves the day grid by a month and the month
    /// picker by a year; while days are dragged it does nothing
    func handleScroll(_ event: NSEvent) {
        guard !isDragging else {
            scrollTracker.discard()
            return
        }
        guard let action = scrollTracker.action(for: event) else { return }
        switch action {
        case let .follow(distance):
            followScroll(distance)
        case let .release(step):
            if let step {
                slide(by: step)
            } else {
                slideBack()
            }
        case let .step(step):
            slide(by: step)
        }
    }

    /// A press puts the pages in their places first. While they follow a
    /// gesture or slide the press is dropped, as what is under the pointer
    /// is not where it will be
    func handlePress(_ event: NSEvent) -> Bool {
        let isOverMovingPage = (isPreviewing || slideTimer != nil)
            && pageArea.frame.contains(convert(event.locationInWindow, from: nil))
        interruptSlide()
        return isOverMovingPage
    }

    /// Shows the pages at the distance the gesture has covered; the
    /// displayed month or year, the selected day and the range stay
    private func followScroll(_ distance: CGFloat) {
        if !isPreviewing {
            finishSlide()
            isPreviewing = true
        }
        let side = distance < 0 ? 1 : -1
        if distance != 0, side != adjacentSide {
            adjacentSide = prepareAdjacentPage(on: side) ? side : 0
        }
        let width = pageArea.bounds.width
        pageOffset = adjacentSide == 0 ? 0 : min(max(distance, -width), width)
        placePages()
    }

    /// Fills the adjacent page with what a step to that side would show;
    /// false where the calendar ends
    private func prepareAdjacentPage(on side: Int) -> Bool {
        if let year = pickerYear {
            adjacentYearPage.isHidden = true
            guard (1...9999).contains(year + side) else { return false }
            adjacentYearPage.show(
                year: year + side,
                focusedMonth: pickerFocusedMonth,
                displayedMonth: displayedMonth
            )
            adjacentYearPage.isHidden = false
        } else {
            adjacentDayPage.isHidden = true
            guard let move = CalendarGridNavigator.shiftedSelection(
                date: selectedDate,
                displayedMonth: displayedMonth,
                component: .month,
                value: side,
                calendar: calendar
            ) else { return false }
            adjacentDayPage.show(
                displayedMonth: move.displayedMonth,
                selectedDate: move.date,
                range: nil
            )
            adjacentDayPage.isHidden = false
        }
        return true
    }

    /// Takes the step at once and lets the pages slide the rest of the way,
    /// so that whatever comes during the slide finds the new state
    private func slide(by step: Int) {
        if !isPreviewing || adjacentSide != step {
            finishSlide()
            guard prepareAdjacentPage(on: step) else { return }
        }
        isPreviewing = false
        if isPickingMonth {
            swap(&yearPage, &adjacentYearPage)
            changePickerYear(by: step)
        } else {
            swap(&dayPage, &adjacentDayPage)
            changeMonth(by: step)
        }
        adjacentSide = -step
        pageOffset += CGFloat(step) * pageArea.bounds.width
        startSlide()
    }

    private func slideBack() {
        isPreviewing = false
        startSlide()
    }

    /// Brings the current page to its place from where it is. A timer does
    /// it, as the main queue may not be served during the modal session
    private func startSlide() {
        placePages()
        guard adjacentSide != 0, pageOffset != 0 else {
            finishSlide()
            return
        }
        slideTimer?.invalidate()
        slideStart = ProcessInfo.processInfo.systemUptime
        slideStartOffset = pageOffset
        let timer = Timer(
            timeInterval: 1.0 / 120,
            target: self,
            selector: #selector(advanceSlide),
            userInfo: nil,
            repeats: true
        )
        slideTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
    }

    @objc private func advanceSlide() {
        let elapsed = ProcessInfo.processInfo.systemUptime - slideStart
        let remaining = 1 - min(elapsed / Self.slideDuration, 1)
        guard remaining > 0 else {
            finishSlide()
            return
        }
        pageOffset = slideStartOffset * CGFloat(remaining * remaining * remaining)
        placePages()
    }

    /// Ends a slide or a preview at once, leaving the confirmed state; the
    /// rest of the gesture that was followed is ignored
    func interruptSlide() {
        if isPreviewing {
            scrollTracker.discard()
        }
        finishSlide()
    }

    private func finishSlide() {
        slideTimer?.invalidate()
        slideTimer = nil
        isPreviewing = false
        adjacentSide = 0
        pageOffset = 0
        dayPage.isHidden = isPickingMonth
        yearPage.isHidden = !isPickingMonth
        adjacentDayPage.isHidden = true
        adjacentYearPage.isHidden = true
        placePages()
    }

    private func placePages() {
        let scale = window?.backingScaleFactor ?? 1
        let x = (pageOffset * scale).rounded() / scale
        let adjacentX = x + CGFloat(adjacentSide) * pageArea.bounds.width
        dayPage.setFrameOrigin(NSPoint(x: x, y: 0))
        yearPage.setFrameOrigin(NSPoint(x: x, y: 0))
        adjacentDayPage.setFrameOrigin(NSPoint(x: adjacentX, y: 0))
        adjacentYearPage.setFrameOrigin(NSPoint(x: adjacentX, y: 0))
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

    /// The title opens the month picker, and closes it again as Esc does
    @objc private func toggleMonthPicker() {
        interruptSlide()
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
        interruptSlide()
        dayTrackingView.isHidden = shown
        scrollTracker.discard()
        monthPickerVisibilityChanged?(shown)
        window?.makeFirstResponder(self)
        needsLayout = true
        reload()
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
        interruptSlide()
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
    private var ownsFormatClick: ((NSPoint) -> Bool)?
    private var ignoresHeldButton = false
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
        panel.pressAction = { [weak self] event in
            self?.calendarView.handlePress(event) ?? false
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

    /// `previous` reopens the calendar at the day or range chosen before
    func runSelection(
        near anchorFrame: NSRect,
        returnTo _: NSRunningApplication?,
        resuming previous: CalendarPanelResult? = nil
    ) -> CalendarPanelResult? {
        result = nil
        requestsEmoji = false
        if let previous {
            calendarView.restore(previous)
        } else {
            calendarView.setDate(Date())
        }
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
        calendarView.interruptSlide()
        panel.orderOut(nil)
        if NSApp.activationPolicy() != previousPolicy {
            _ = NSApp.setActivationPolicy(previousPolicy)
        }

        guard response == .OK else { return nil }
        return result
    }

    func hide() {
        stopOutsideClickMonitoring()
        if NSApp.modalWindow === panel || isSelectingFormat {
            NSApp.abortModal()
        }
        calendarView.interruptSlide()
        panel.orderOut(nil)
        formatKeyPanel.orderOut(nil)
    }

    /// The formats are being chosen in the candidate panel
    var isSelectingFormat: Bool {
        formatKeyPanel.isVisible && NSApp.modalWindow === formatKeyPanel
    }

    /// Keys the input method receives while the formats are chosen
    func handleFormatKey(_ event: NSEvent) {
        formatKeyPanel.keyDown(with: event)
    }

    /// Goes back to the calendar, as Esc does
    func leaveFormats() {
        guard isSelectingFormat else { return }
        NSApp.stopModal(withCode: .cancel)
    }

    /// Confirms a format clicked, as Return does the selected one
    func confirmFormat(at index: Int) {
        guard isSelectingFormat,
              (0..<formatKeyPanel.candidateCount).contains(index) else { return }
        formatKeyPanel.selectedIndex = index
        NSApp.stopModal(withCode: .OK)
    }

    /// Selects a format of another page without confirming it
    func selectFormat(at index: Int) {
        guard isSelectingFormat,
              (0..<formatKeyPanel.candidateCount).contains(index) else { return }
        formatKeyPanel.selectedIndex = index
        formatKeyPanel.selectionChanged?(index)
    }

    /// `ownsClick` tells whether a click there is on the formats; any other
    /// closes them
    func runFormatSelection(
        candidateCount: Int,
        near anchorFrame: NSRect,
        returnTo _: NSRunningApplication?,
        ownsClick: @escaping (NSPoint) -> Bool,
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
        ownsFormatClick = ownsClick
        startOutsideClickMonitoring()
        // A button held since before the formats is not a click outside
        ignoresHeldButton = NSEvent.pressedMouseButtons != 0

        let response = NSApp.runModal(for: formatKeyPanel)
        stopOutsideClickMonitoring()
        ownsFormatClick = nil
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
            guard NSEvent.pressedMouseButtons != 0 else {
                self?.ignoresHeldButton = false
                return
            }
            guard self?.ignoresHeldButton == false else { return }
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
        ignoresHeldButton = false
    }

    private func cancelIfClickIsOutsideCalendar(at screenPoint: NSPoint) {
        if isSelectingFormat {
            // From a timer too, where only aborting ends the session at once
            if ownsFormatClick?(screenPoint) == false { NSApp.abortModal() }
            return
        }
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
