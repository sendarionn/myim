@preconcurrency import AppKit
import MyIMECore

final class InputPanelCoordinator {
    let primaryCandidatePanel = CandidatePanelController()
    /// The entry being registered, apart from the conversion candidates
    /// typed for it, which open beside it
    let dictionaryRegistrationPanel = CandidatePanelController()
    let bookmarkPanel = BookmarkPanelController()
    /// Made when the map is first opened, so MapKit is not loaded before
    lazy var map = MapPanelController()
    let candidateFilterPanel = CandidateFilterPanelController()
    /// Conversions of the text typed in the filter panel
    let candidateFilterDraft = CandidatePanelController()
    let calendar = CalendarWindowController()
    let time = TimeWindowController()
    let emoji = EmojiWindowController.shared
    let secondaryCandidatePanel = SecondaryCandidatePanelController()
    /// One panel per target language with results, nearest to the source
    /// first; panels beyond the current count are kept hidden for reuse
    private var translationCandidates: [CandidatePanelController] = []
    private var visibleTranslationCandidateCount = 0
    let externalInformation = ExternalInformationWindowController()
    let symbolTips = SymbolTipsWindowController()
    /// The next-input panel closes after this long without an operation
    static let nextInputDismissInterval: TimeInterval = 5
    private let nextInputDismissal = InactivityDismissal(
        interval: nextInputDismissInterval
    ) { interval, action in
        let timer = Timer.scheduledTimer(
            withTimeInterval: interval,
            repeats: false
        ) { _ in action() }
        return { timer.invalidate() }
    }
    private var nextInputOutsideLocalMonitor: Any?
    private var nextInputOutsideGlobalMonitor: Any?
    private var calendarAnchorFrame: NSRect?
    private var calendarReturnApplication: NSRunningApplication?
    private var timeAnchorFrame: NSRect?

    var visiblePanelKinds: Set<InputPanelKind> {
        var result = Set<InputPanelKind>()
        if primaryCandidatePanel.isVisible {
            result.insert(.primaryCandidatePanel)
        }
        if secondaryCandidatePanel.isVisible {
            result.insert(.secondaryCandidatePanel)
        }
        if translationCandidates.contains(where: \.isVisible) {
            result.insert(.translationCandidates)
        }
        if emoji.isVisible {
            result.insert(.emoji)
        }
        if externalInformation.isVisible {
            result.insert(.externalInformation)
        }
        if symbolTips.isVisible {
            result.insert(.symbolTips)
        }
        if candidateFilterDraft.isVisible {
            result.insert(.candidateFilterDraft)
        }
        if candidateFilterPanel.isVisible {
            result.insert(.candidateFilterConditions)
        }
        if calendar.isVisible {
            result.insert(.calendar)
        }
        if time.isVisible { result.insert(.time) }
        return result
    }

    deinit {
        stopNextInputLifecycle()
    }

    /// Counts the timeout again from now, for a newly shown panel or an
    /// operation on it
    func restartNextInputDismissal(onDismiss: @escaping () -> Void) {
        nextInputDismissal.restart(onDismiss: onDismiss)
    }

    /// Keeps a running countdown, for candidates added in the background
    func startNextInputDismissalIfIdle(onDismiss: @escaping () -> Void) {
        nextInputDismissal.startIfIdle(onDismiss: onDismiss)
    }

    func cancelNextInputDismissal() {
        nextInputDismissal.cancel()
    }

    func startNextInputOutsideClickMonitoring(
        onDismiss: @escaping () -> Void
    ) {
        stopNextInputOutsideClickMonitoring()
        let mouseEvents: NSEvent.EventTypeMask = [
            .leftMouseDown, .rightMouseDown, .otherMouseDown
        ]
        nextInputOutsideLocalMonitor = NSEvent.addLocalMonitorForEvents(
            matching: mouseEvents
        ) { [weak self] event in
            self?.dismissNextInputIfClickedOutside(onDismiss: onDismiss)
            return event
        }
        nextInputOutsideGlobalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: mouseEvents
        ) { [weak self] _ in
            DispatchQueue.main.async {
                self?.dismissNextInputIfClickedOutside(onDismiss: onDismiss)
            }
        }
    }

    func stopNextInputLifecycle() {
        cancelNextInputDismissal()
        stopNextInputOutsideClickMonitoring()
    }

    private func stopNextInputOutsideClickMonitoring() {
        if let monitor = nextInputOutsideLocalMonitor {
            NSEvent.removeMonitor(monitor)
            nextInputOutsideLocalMonitor = nil
        }
        if let monitor = nextInputOutsideGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            nextInputOutsideGlobalMonitor = nil
        }
    }

    private func dismissNextInputIfClickedOutside(
        onDismiss: () -> Void
    ) {
        guard !primaryCandidatePanel.contains(screenPoint: NSEvent.mouseLocation) else {
            return
        }
        onDismiss()
    }

    func beginCalendarSelection(
        near anchorFrame: NSRect,
        returnTo application: NSRunningApplication?
    ) -> CalendarPanelResult? {
        calendarAnchorFrame = anchorFrame == .zero ? nil : anchorFrame
        calendarReturnApplication = application
        return calendar.runSelection(
            near: calendarAnchorFrame ?? anchorFrame,
            returnTo: calendarReturnApplication
        )
    }

    /// Reopens the calendar where it was, at the day or range chosen before
    func resumeCalendarSelection(
        at previous: CalendarPanelResult,
        fallback: NSRect
    ) -> CalendarPanelResult? {
        calendar.runSelection(
            near: calendarAnchorFrame ?? fallback,
            returnTo: calendarReturnApplication,
            resuming: previous
        )
    }

    /// The candidate panel, which shows the formats, takes the mouse during
    /// the modal session that takes the keys
    func runCalendarFormatSelection(
        candidateCount: Int,
        fallbackLocation: NSRect,
        directionalSelection: @escaping (Int?, CandidateNavigationDirection) -> Int?,
        selectionChanged: @escaping (Int?) -> Void
    ) -> CalendarFormatSelectionOutcome {
        primaryCandidatePanel.takesMouseWhenModal = true
        defer { primaryCandidatePanel.takesMouseWhenModal = false }
        return calendar.runFormatSelection(
            candidateCount: candidateCount,
            near: calendarInputLocation(fallback: fallbackLocation),
            returnTo: calendarReturnApplication,
            ownsClick: { [primaryCandidatePanel] point in
                primaryCandidatePanel.contains(screenPoint: point)
            },
            directionalSelection: directionalSelection,
            selectionChanged: selectionChanged
        )
    }

    func calendarInputLocation(fallback: NSRect) -> NSRect {
        calendarAnchorFrame ?? fallback
    }

    func clearCalendarPresentation() {
        calendarAnchorFrame = nil
        calendarReturnApplication = nil
        calendar.hide()
    }

    func beginTimeSelection(
        near anchorFrame: NSRect,
        actions: TimeWindowController.Actions
    ) {
        timeAnchorFrame = anchorFrame == .zero ? nil : anchorFrame
        time.begin(near: anchorFrame, actions: actions)
    }

    /// Shows the rail where it was, at the time or range chosen before
    func resumeTimeSelection(at previous: TimePanelResult, fallback: NSRect) {
        time.resume(at: previous, near: timeInputLocation(fallback: fallback))
    }

    func timeInputLocation(fallback: NSRect) -> NSRect {
        timeAnchorFrame ?? fallback
    }

    func clearTimePresentation() {
        timeAnchorFrame = nil
        time.hide()
    }

    /// The width kept beside the primary panel while the filter is open
    func candidateFilterReservedWidth(
        for content: CandidateFilterPanelController.Content
    ) -> CGFloat {
        candidateFilterPanel.width(for: content)
            + CandidateFilterPanelController.spacing
    }

    func showCandidateFilter(
        _ content: CandidateFilterPanelController.Content,
        near inputFrame: NSRect
    ) {
        primaryCandidatePanel.makeRoomOnRight(
            width: candidateFilterPanel.width(for: content),
            spacing: CandidateFilterPanelController.spacing
        )
        candidateFilterPanel.show(
            content,
            beside: primaryCandidatePanel.visibleFrame,
            inputFrame: inputFrame
        )
    }

    /// Which side of the candidates the filter was placed on; with no
    /// candidates on screen, the side it was on when they were last shown
    var isCandidateFilterRightOfCandidates: Bool {
        candidateFilterPanel.frame.midX >= primaryCandidatePanel.frame.midX
    }

    func hideCandidateFilter() {
        candidateFilterPanel.hide()
        candidateFilterDraft.hide()
    }

    func prepareAnchorForSecondaryCandidatePanel(
        width: CGFloat,
        spacing: CGFloat
    ) -> NSRect {
        primaryCandidatePanel.makeRoomOnRight(width: width, spacing: spacing)
        return primaryCandidatePanel.frame
    }

    func alignSecondaryCandidatePanelToPrimary() {
        guard secondaryCandidatePanel.isVisible else { return }
        primaryCandidatePanel.makeRoomOnRight(
            width: secondaryCandidatePanel.panelWidth,
            spacing: secondaryCandidatePanel.spacingFromCandidatePanel
        )
        secondaryCandidatePanel.reposition(
            near: primaryCandidatePanel.frame,
            avoidingFrames: [primaryCandidatePanel.frame] + primaryCandidatePanel.auxiliaryFrames
        )
    }

    static let translationPanelSpacing: CGFloat = 8

    var visibleTranslationCandidateFrames: [NSRect] {
        translationCandidates.prefix(visibleTranslationCandidateCount)
            .compactMap(\.visibleFrame)
    }

    /// Keeps room for `languageCount` panels before any translation has
    /// arrived, so panels appearing later do not push the candidates aside
    func reserveTranslationCandidateSpace(
        languageCount: Int,
        onLeft: Bool
    ) {
        guard visibleTranslationCandidateCount == 0 else {
            keepCandidateGroupInsideScreen()
            return
        }
        guard let groupFrame = conversionGroupFrame(),
              let visibleFrame = NSScreen.inputScreen(
                containing: primaryCandidatePanel.frame
              )?.visibleFrame else { return }
        let reservedWidth = HorizontalPanelGroupPlacement.reservedWidth(
            panelCount: languageCount,
            panelWidth: CandidatePanelItemStyle.maximumWidth,
            spacing: Self.translationPanelSpacing,
            groupWidth: groupFrame.width,
            visibleWidth: visibleFrame.width
        )
        keepCandidateGroupInsideScreen(
            reservedLeftWidth: onLeft ? reservedWidth : 0,
            reservedRightWidth: onLeft ? 0 : reservedWidth
        )
    }

    /// Shows one panel per group, extending away from `sourceFrame`, and
    /// returns how many fit on the screen; the outermost ones are dropped
    /// rather than shrunk when the screen is too narrow
    @discardableResult
    func showTranslationCandidates(
        _ panels: [(candidates: [String], caption: String?)],
        beside sourceFrame: NSRect,
        onLeft: Bool,
        near anchorFrame: NSRect,
        onRowClick: ((TranslationCandidateSelection) -> Void)? = nil
    ) -> Int {
        // Reuse the panels already on screen when the source changes.
        for window in translationCandidates.dropFirst(panels.count) {
            window.hide()
        }
        while translationCandidates.count < panels.count {
            translationCandidates.append(CandidatePanelController())
        }
        var previousFrame = sourceFrame
        for (groupIndex, (window, panel)) in zip(translationCandidates, panels).enumerated() {
            window.show(
                candidates: panel.candidates,
                selectedIndex: nil,
                near: anchorFrame,
                caption: panel.caption,
                isAccented: false,
                onRowClick: onRowClick.map { handler in
                    { row in
                        handler(TranslationCandidateSelection(
                            groupIndex: groupIndex,
                            candidateIndex: row
                        ))
                    }
                }
            )
            if onLeft {
                window.placeLeft(
                    of: previousFrame,
                    spacing: Self.translationPanelSpacing
                )
            } else {
                window.placeRight(
                    of: previousFrame,
                    spacing: Self.translationPanelSpacing
                )
            }
            previousFrame = window.frame
        }
        visibleTranslationCandidateCount = panels.count
        if let groupFrame = conversionGroupFrame(),
           let visibleFrame = NSScreen.inputScreen(
            containing: primaryCandidatePanel.frame
           )?.visibleFrame {
            let fitting = HorizontalPanelGroupPlacement.fittingPanelCount(
                panelWidths: translationCandidates.prefix(panels.count)
                    .map { ($0.visibleFrame ?? $0.frame).width },
                spacing: Self.translationPanelSpacing,
                groupWidth: groupFrame.width,
                visibleWidth: visibleFrame.width
            )
            translationCandidates[fitting..<panels.count].forEach {
                $0.hide()
            }
            visibleTranslationCandidateCount = fitting
        }
        keepCandidateGroupInsideScreen()
        return visibleTranslationCandidateCount
    }

    func selectTranslationCandidate(_ selection: TranslationCandidateSelection) {
        for (groupIndex, window) in translationCandidates
            .prefix(visibleTranslationCandidateCount).enumerated() {
            if groupIndex == selection.groupIndex {
                window.select(index: selection.candidateIndex)
            } else {
                window.clearSelection()
            }
        }
    }

    func clearTranslationCandidateSelection() {
        translationCandidates.forEach { $0.clearSelection() }
    }

    func hideTranslationCandidates() {
        translationCandidates.forEach { $0.hide() }
        visibleTranslationCandidateCount = 0
    }

    /// Primary, secondary and filter panels, without translations
    private func conversionGroupFrame() -> NSRect? {
        let frames = [
            primaryCandidatePanel.visibleFrame,
            secondaryCandidatePanel.visibleFrame,
            candidateFilterPanel.visibleFrame
        ].compactMap { $0 }
        guard let first = frames.first else { return nil }
        return frames.dropFirst().reduce(first) { $0.union($1) }
    }

    func keepCandidateGroupInsideScreen(
        reservedLeftWidth: CGFloat = 0,
        reservedRightWidth: CGFloat = 0
    ) {
        let frames = [
            primaryCandidatePanel.visibleFrame,
            secondaryCandidatePanel.visibleFrame,
            candidateFilterPanel.visibleFrame
        ].compactMap { $0 } + visibleTranslationCandidateFrames
        guard let firstFrame = frames.first,
              let visibleFrame = NSScreen.inputScreen(
                containing: primaryCandidatePanel.frame
              )?.visibleFrame else { return }
        let groupFrame = frames.dropFirst().reduce(firstFrame) {
            $0.union($1)
        }
        let offset = HorizontalPanelGroupPlacement.offset(
            groupMinX: groupFrame.minX,
            groupMaxX: groupFrame.maxX,
            visibleMinX: visibleFrame.minX,
            visibleMaxX: visibleFrame.maxX,
            reservedLeftWidth: reservedLeftWidth,
            reservedRightWidth: reservedRightWidth
        )
        offsetCandidateGroup(by: offset)
    }

    private func offsetCandidateGroup(by offset: CGFloat) {
        primaryCandidatePanel.offsetHorizontally(by: offset)
        secondaryCandidatePanel.offsetHorizontally(by: offset)
        candidateFilterPanel.offsetHorizontally(by: offset)
        translationCandidates.prefix(visibleTranslationCandidateCount)
            .forEach { $0.offsetHorizontally(by: offset) }
    }

    // MARK: Bookmark search

    /// Room the first panel leaves for the lists of the ⌥B search, so
    /// placing them does not push it aside after it is shown
    var bookmarkListNeighbors: CandidatePanelNeighbors? {
        bookmarkPanel.size.flatMap {
            $0.widths.isEmpty ? nil : CandidatePanelNeighbors(
                width: BookmarkPanelLayout.spacing
                    + BookmarkPanelLayout.rowWidth($0.widths),
                captionHeight: $0.captionHeight
            )
        }
    }

    /// The rows of the translation panels, without their captions
    var translationCandidateRowsFrames: [NSRect] {
        translationCandidates.prefix(visibleTranslationCandidateCount).map(\.frame)
    }

    /// Shows the lists of the ⌥B search that have something to show beside
    /// every conversion panel on screen, or in a row of their own when the
    /// screen is too narrow. The whole group is laid out before anything
    /// moves
    func showBookmarkLists(
        _ contents: BookmarkPanelController.Contents,
        inputFrames: [NSRect],
        translationsOnLeft: Bool
    ) {
        guard let inputFrame = inputFrames.last else { return }
        realignTranslationCandidates(onLeft: translationsOnLeft)
        let isRegistering = dictionaryRegistrationPanel.isVisible
        let groupFrames = [
            primaryCandidatePanel.visibleFrame,
            secondaryCandidatePanel.visibleFrame,
            candidateFilterPanel.visibleFrame,
            isRegistering ? dictionaryRegistrationPanel.visibleFrame : nil
        ].compactMap { $0 } + visibleTranslationCandidateFrames
        let shownCount = bookmarkPanel.size?.widths.count ?? 0
        let size = bookmarkPanel.measure(contents)
        // Moved aside for a list that is gone, the conversion panels go
        // back to the input before the room is counted again
        let leadingFrame = primaryCandidatePanel.isVisible
            ? primaryCandidatePanel.frame : secondaryCandidatePanel.rowsFrame
        let returnOffset = !isRegistering && size.widths.count < shownCount
            ? leadingFrame.map { inputFrame.minX - $0.minX } ?? 0 : 0
        let layout = BookmarkPanelLayout.resolve(BookmarkPanelLayout.Request(
            visibleFrame: NSScreen.inputScreen(containing: inputFrame)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 800, height: 600),
            inputFrames: inputFrames,
            groupFrames: groupFrames.map { $0.offsetBy(dx: returnOffset, dy: 0) },
            groupTop: primaryCandidatePanel.isVisible
                ? primaryCandidatePanel.frame.maxY
                : secondaryCandidatePanel.rowsFrame?.maxY,
            movesGroup: !isRegistering,
            otherFrames: [
                symbolTips.visibleFrame,
                candidateFilterDraft.visibleFrame?.offsetBy(dx: returnOffset, dy: 0)
            ].compactMap { $0 },
            rowsHeight: size.rowsHeight,
            captionHeight: size.captionHeight,
            widths: size.widths
        ))
        // Off the screen first, so nothing moves onto a list being closed
        bookmarkPanel.hidePanels(notIn: contents)
        let groupOffset = returnOffset + layout.groupOffset
        offsetCandidateGroup(by: groupOffset)
        candidateFilterDraft.offsetHorizontally(by: groupOffset)
        bookmarkPanel.show(contents, size: size, at: layout.lists, near: inputFrame)
    }

    /// The panel translated from may have been placed again since the
    /// translations were put beside it
    private func realignTranslationCandidates(onLeft: Bool) {
        let source = onLeft
            ? (primaryCandidatePanel.isVisible ? primaryCandidatePanel.frame : nil)
            : secondaryCandidatePanel.rowsFrame
        guard var previousFrame = source else { return }
        for window in translationCandidates.prefix(visibleTranslationCandidateCount) {
            if onLeft {
                window.placeLeft(of: previousFrame, spacing: Self.translationPanelSpacing)
            } else {
                window.placeRight(of: previousFrame, spacing: Self.translationPanelSpacing)
            }
            previousFrame = window.frame
        }
    }

    /// Whether a click there is on the candidates of the text being typed,
    /// which another panel open with them does not take as one outside
    func ownsCandidateClick(at screenPoint: NSPoint) -> Bool {
        ([
            primaryCandidatePanel.visibleFrame,
            secondaryCandidatePanel.visibleFrame,
            candidateFilterPanel.visibleFrame,
            candidateFilterDraft.visibleFrame
        ].compactMap { $0 } + visibleTranslationCandidateFrames)
            .contains { $0.contains(screenPoint) }
    }

    /// Everything shown for the input, which a preview must not cover
    var occupiedFrames: [NSRect] {
        [
            primaryCandidatePanel.visibleFrame,
            secondaryCandidatePanel.visibleFrame,
            candidateFilterPanel.visibleFrame,
            candidateFilterDraft.visibleFrame,
            dictionaryRegistrationPanel.visibleFrame,
            symbolTips.visibleFrame
        ].compactMap { $0 } + visibleTranslationCandidateFrames
            + bookmarkPanel.visibleFrames
    }

    func hideConversionPanels() {
        primaryCandidatePanel.hide()
        secondaryCandidatePanel.hide()
        hideTranslationCandidates()
        externalInformation.hide()
    }

    func dismissNextInputPresentation() {
        stopNextInputLifecycle()
        primaryCandidatePanel.hide()
        externalInformation.hide()
    }

    func dismiss(
        using policy: InputPanelDismissalPolicy,
        hidesSharedEmoji: Bool
    ) {
        stopNextInputLifecycle()
        for panel in policy.panelsToDismiss {
            switch panel {
            case .primaryCandidatePanel:
                primaryCandidatePanel.hide()
            case .secondaryCandidatePanel:
                secondaryCandidatePanel.hide()
            case .translationCandidates:
                hideTranslationCandidates()
            case .emoji:
                if hidesSharedEmoji {
                    emoji.hide()
                }
            case .externalInformation:
                externalInformation.hide()
            case .symbolTips:
                symbolTips.hide()
            case .candidateFilterDraft:
                candidateFilterDraft.hide()
            case .candidateFilterConditions:
                candidateFilterPanel.hide()
            case .calendar:
                clearCalendarPresentation()
            case .time:
                clearTimePresentation()
            }
        }
    }

    func dismissAll(hidesSharedEmoji: Bool) {
        dismiss(
            using: .inputBecameEmpty,
            hidesSharedEmoji: hidesSharedEmoji
        )
    }
}
