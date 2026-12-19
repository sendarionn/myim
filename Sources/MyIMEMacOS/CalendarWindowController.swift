@preconcurrency import AppKit
import MyIMECore

private final class CalendarPanel: NSPanel {
    var cancelAction: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        cancelAction?()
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

private final class CalendarGridView: NSView, NSTextFieldDelegate {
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
    private let titleLabel = NSButton(title: "", target: nil, action: nil)
    private let yearField = NSTextField()
    private let monthField = NSTextField()
    private let applyDateButton = NSButton(title: "移動", target: nil, action: nil)
    private let previousYearButton = NSButton(title: "«", target: nil, action: nil)
    private let previousButton = NSButton(title: "‹", target: nil, action: nil)
    private let nextButton = NSButton(title: "›", target: nil, action: nil)
    private let nextYearButton = NSButton(title: "»", target: nil, action: nil)
    private let shortcutLabel = NSTextField(
        labelWithString: ""
    )
    private var weekdayLabels: [NSTextField] = []
    private var dayButtons: [NSButton] = []
    private var dates: [Date] = []
    private let dayTrackingView = CalendarDayTrackingView()
    /// The day the mouse was pressed on, while the button is held
    private var dragAnchorDate: Date?
    /// The Esc that cancelled the year and month input, so the same key
    /// reaching the grid by another route does not also close the panel
    private var cancelledEscapeTimestamp: TimeInterval?
    private var isEditingYearMonth: Bool { !yearField.isHidden }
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
        titleLabel.action = #selector(showYearMonthMenu)
        titleLabel.toolTip = "年と月を選択"
        addSubview(titleLabel)
        for field in [yearField, monthField] {
            field.alignment = .center
            field.font = .systemFont(ofSize: 12)
            field.focusRingType = .none
            field.isHidden = true
            field.target = self
            field.action = #selector(applyEnteredYearMonth)
            field.delegate = self
            addSubview(field)
        }
        yearField.placeholderString = "年"
        monthField.placeholderString = "月"
        yearField.nextKeyView = monthField
        monthField.nextKeyView = yearField
        applyDateButton.font = .systemFont(ofSize: 11)
        applyDateButton.bezelStyle = .regularSquare
        applyDateButton.isHidden = true
        applyDateButton.target = self
        applyDateButton.action = #selector(applyEnteredYearMonth)
        addSubview(applyDateButton)
        for button in [previousYearButton, previousButton, nextButton, nextYearButton] {
            button.bezelStyle = .inline
            button.isBordered = false
            button.font = .systemFont(ofSize: 17)
            addSubview(button)
        }
        previousYearButton.target = self
        previousYearButton.action = #selector(showPreviousYear)
        previousButton.target = self
        previousButton.action = #selector(showPreviousMonth)
        nextButton.target = self
        nextButton.action = #selector(showNextMonth)
        nextYearButton.target = self
        nextYearButton.action = #selector(showNextYear)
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
    }

    required init?(coder: NSCoder) { nil }

    func setDate(_ date: Date, range: CalendarDateRangeSelection? = nil) {
        // A year and month input left open when the panel closed does not
        // come back with the next display
        endYearMonthInput()
        cancelledEscapeTimestamp = nil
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
        let buttonWidth: CGFloat = 24
        let headerY = bounds.height - padding - headerHeight
        previousYearButton.frame = NSRect(x: padding, y: headerY, width: buttonWidth, height: headerHeight)
        previousButton.frame = NSRect(x: padding + buttonWidth, y: headerY, width: buttonWidth, height: headerHeight)
        nextYearButton.frame = NSRect(x: bounds.width - padding - buttonWidth, y: headerY, width: buttonWidth, height: headerHeight)
        nextButton.frame = NSRect(x: bounds.width - padding - buttonWidth * 2, y: headerY, width: buttonWidth, height: headerHeight)
        titleLabel.frame = NSRect(x: padding + buttonWidth * 2, y: headerY, width: bounds.width - padding * 2 - buttonWidth * 4, height: headerHeight)
        let inputX = padding + buttonWidth * 2
        yearField.frame = NSRect(x: inputX, y: headerY + 3, width: 50, height: headerHeight - 6)
        monthField.frame = NSRect(x: inputX + 53, y: headerY + 3, width: 32, height: headerHeight - 6)
        applyDateButton.frame = NSRect(x: inputX + 88, y: headerY + 1, width: 38, height: headerHeight - 2)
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

    /// Esc first cancels the year and month input, then clears a range back
    /// to the day it started from, and closes the calendar only when no
    /// range is chosen
    func handleEscape(_ event: NSEvent? = nil) {
        let timestamp = (event ?? NSApp.currentEvent)?.timestamp
        if let timestamp, timestamp == cancelledEscapeTimestamp {
            return
        }
        if isEditingYearMonth {
            cancelledEscapeTimestamp = timestamp
            cancelYearMonthInput()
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
        titleLabel.title = formatter.string(from: displayedMonth)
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

    @objc private func showPreviousMonth() { changeMonth(by: -1) }
    @objc private func showNextMonth() { changeMonth(by: 1) }
    @objc private func showPreviousYear() { change(component: .year, by: -1) }
    @objc private func showNextYear() { change(component: .year, by: 1) }

    @objc private func showYearMonthMenu() {
        yearField.stringValue = String(calendar.component(.year, from: displayedMonth))
        monthField.stringValue = String(calendar.component(.month, from: displayedMonth))
        titleLabel.isHidden = true
        yearField.isHidden = false
        monthField.isHidden = false
        applyDateButton.isHidden = false
        window?.makeFirstResponder(yearField)
        yearField.selectText(nil)
    }

    func moveDisplayedMonthForRuntimeVerification() {
        changeMonth(by: 1)
    }

    func showYearMonthInputForRuntimeVerification() {
        showYearMonthMenu()
    }

    func finishYearMonthInputForRuntimeVerification() {
        applyEnteredYearMonth()
    }

    /// Esc in a field arrives here from the field editor and stops there,
    /// so it neither reaches the panel nor the app being typed into
    func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else {
            return false
        }
        handleEscape()
        return true
    }

    /// Discards the typed year and month; the month, day and range shown
    /// before the input stay
    private func cancelYearMonthInput() {
        yearField.abortEditing()
        monthField.abortEditing()
        endYearMonthInput()
        window?.makeFirstResponder(self)
        reload()
    }

    private func endYearMonthInput() {
        titleLabel.isHidden = false
        yearField.isHidden = true
        monthField.isHidden = true
        applyDateButton.isHidden = true
    }

    @objc private func applyEnteredYearMonth() {
        guard let year = Int(yearField.stringValue),
              let month = Int(monthField.stringValue),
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
        endYearMonthInput()
        window?.makeFirstResponder(self)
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
    private let panel: CalendarPanel
    private let formatKeyPanel: FormatKeyPanel
    private let calendarView: CalendarGridView
    private var result: CalendarPanelResult?
    private var outsideLocalMonitor: Any?
    private var outsideGlobalMonitor: Any?
    private var outsideClickTimer: Timer?
    private var requestsEmoji = false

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
        calendarView.confirmAction = { [weak self] in
            self?.confirmSelection()
        }
        calendarView.cancelAction = { [weak self] in
            self?.cancelSelection()
        }
        calendarView.emojiAction = { [weak self] in
            self?.switchToEmoji()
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

        calendarView.showYearMonthInputForRuntimeVerification()
        panel.contentView?.layoutSubtreeIfNeeded()
        results.append(panel.inputPanelRuntimeSnapshot(label: "calendar-year-month-input"))

        calendarView.finishYearMonthInputForRuntimeVerification()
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
        panel.setFrame(placement.frame, display: panel.isVisible)
        return placement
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
