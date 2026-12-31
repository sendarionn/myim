@preconcurrency import AppKit
import CoreGraphics
import MyIMECore

private final class TimeSliderAccessibilityElement: NSAccessibilityElement {
    var incrementAction: (() -> Bool)?
    var decrementAction: (() -> Bool)?

    override func accessibilityPerformIncrement() -> Bool {
        incrementAction?() ?? false
    }

    override func accessibilityPerformDecrement() -> Bool {
        decrementAction?() ?? false
    }
}

/// A single 24-hour rail used for both a time and a time range: a click
/// chooses a time and a drag a range, each when the button is released. The
/// time is shown right below the rail
final class TimeRangeView: NSView {
    /// The rail and the time below it
    static let height: CGFloat = 82

    var timeAction: ((TimeSelectionState) -> Void)?
    var rangeAction: ((TimeRangeSelection) -> Void)?
    var cancelAction: (() -> Void)?
    /// Delete closes the whole panel at once, unlike Esc's steps back
    var closeAction: (() -> Void)?

    private(set) var state = TimeInputState(
        time: TimeSelectionState(hour: 0, minute: 0)!
    )
    /// The time under the pointer, shown instead of `state` without
    /// changing it; keys and clicks act on what is shown, and leaving a
    /// zoomed rail selects it
    private var hoverMinutes: Int?
    /// Where the pointer was when the keys or the rail's opening took over;
    /// it takes no part until it moves away from there
    private var ignoredPointer: NSPoint?
    /// Where the drag started, until the button is released
    private var dragAnchor: Int?
    private var dragFocus = 0
    private var pressPoint: NSPoint = .zero
    /// A click that trembles stays a click
    private var hasDragged = false
    private var isButtonDown = false
    /// The hour shown instead of the whole day
    private var zoom: TimeRangeFineDrag?
    private var stillnessTimer: Timer?
    private var stillOrigin: NSPoint = .zero
    private var stillSince: TimeInterval = 0
    private var lastDragPoint: NSPoint = .zero
    private var ignoreDraggedEventsThrough: TimeInterval?
    /// From the pointer to the dragged time's place on the whole day, when
    /// the pointer could not be brought there as the zoom was released
    private var dragOffset: CGFloat = 0
    /// Where the drag went on after the zoom was released; leaving the rail
    /// upward or downward alone does not change the time
    private var releasedX: CGFloat?
    private var railTrackingArea: NSTrackingArea?
    private static let stillDuration: TimeInterval = 0.6
    private static let stillTolerance: CGFloat = 3
    /// How far above or below the rail a drag keeps its zoom
    private static let zoomReleaseMargin: CGFloat = 8
    private static let step = TimeRangeSelection.dragStep

    private let previewElement = NSAccessibilityElement()
    private let startElement = TimeSliderAccessibilityElement()
    private let endElement = TimeSliderAccessibilityElement()
    private let tickFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    private let previewFont = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        previewElement.setAccessibilityRole(.staticText)
        previewElement.setAccessibilityLabel("選択時刻")
        previewElement.setAccessibilityParent(self)
        for (element, role) in [(startElement, TimeInputState.Role.start),
                                (endElement, .end)] {
            element.setAccessibilityRole(.slider)
            element.setAccessibilityParent(self)
            element.incrementAction = { [weak self] in
                self?.adjust(role, by: Self.step) ?? false
            }
            element.decrementAction = { [weak self] in
                self?.adjust(role, by: -Self.step) ?? false
            }
        }
    }

    required init?(coder: NSCoder) { nil }
    /// The panel never has the keys, so every click is a first one
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isFlipped: Bool { false }

    func begin(with time: TimeSelectionState) {
        state = TimeInputState(time: time)
        resetInteraction()
    }

    func begin(with range: TimeRangeSelection) {
        state = TimeInputState(range: range)
        resetInteraction()
    }

    @discardableResult
    func returnToTimeMode() -> Bool {
        guard state.mode == .range else { return false }
        endDrag()
        ignoredPointer = NSEvent.mouseLocation
        _ = state.returnToTimeMode()
        selectionChanged()
        return true
    }

    private func selectionChanged() {
        updateAccessibility()
        needsDisplay = true
    }

    /// The button pressed on the rail is still down
    var isDragging: Bool { isButtonDown }

    private func resetInteraction() {
        endDrag()
        isButtonDown = false
        ignoredPointer = NSEvent.mouseLocation
        selectionChanged()
    }

    /// Drops the drag, the hover, the zoom and their timer, keeping the
    /// selection; a button released later then chooses nothing
    func endDrag() {
        stopStillnessTracking()
        ignoreDraggedEventsThrough = nil
        dragOffset = 0
        releasedX = nil
        dragAnchor = nil
        hoverMinutes = nil
        zoom = nil
        selectionChanged()
    }

    /// What the rail shows: the time under the pointer, or the selection
    private var shown: TimeInputState {
        guard let hoverMinutes else { return state }
        var hovered = state
        hovered.select(from: hoverMinutes, to: hoverMinutes)
        return hovered
    }

    // MARK: Keys

    func handleKey(_ event: NSEvent) {
        switch event.keyCode {
        case 53:
            cancelAction?()
        case 51:
            closeAction?()
        case 36, 76:
            guard !isButtonDown else { return }
            takeOverFromPointer()
            confirm()
        case 123, 124, 125, 126:
            let modifiers = event.modifierFlags
            guard !isButtonDown, let move = TimeRailArrowMove(
                keyCode: event.keyCode,
                shift: modifiers.contains(.shift),
                option: modifiers.contains(.option)
            ) else { return }
            takeOverFromPointer()
            if move.handle == .lower {
                state.extendRange(by: move.delta)
            } else {
                state.moveTime(by: move.delta)
            }
            selectionChanged()
        default:
            return
        }
    }

    /// The keys go on from the time shown, and the pointer resting on the
    /// rail does not take it back
    private func takeOverFromPointer() {
        state = shown
        endDrag()
        ignoredPointer = NSEvent.mouseLocation
    }

    private func adjust(_ role: TimeInputState.Role, by delta: Int) -> Bool {
        guard !isButtonDown else { return false }
        takeOverFromPointer()
        let changed: Bool
        if state.mode == .time {
            changed = role == .start
                ? state.moveTime(by: delta)
                : state.extendRange(by: delta)
        } else if role == .start {
            changed = state.select(from: state.start + delta, to: state.end)
        } else {
            changed = state.select(from: state.start, to: state.end + delta)
        }
        if changed { selectionChanged() }
        return changed
    }

    private func confirm() {
        switch state.mode {
        case .time:
            guard let time = state.timeSelection else { return }
            timeAction?(time)
        case .range:
            guard let range = state.rangeSelection else {
                NSSound.beep()
                return
            }
            rangeAction?(range)
        }
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let railTrackingArea { removeTrackingArea(railTrackingArea) }
        let area = NSTrackingArea(
            rect: railRect,
            options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved],
            owner: self
        )
        addTrackingArea(area)
        railTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { hover(with: event) }
    override func mouseMoved(with event: NSEvent) { hover(with: event) }
    override func mouseExited(with event: NSEvent) { endHover() }

    private func hover(with event: NSEvent) {
        guard !isButtonDown else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard railRect.contains(point) else {
            endHover()
            return
        }
        if let ignoredPointer {
            let pointer = NSEvent.mouseLocation
            guard hypot(pointer.x - ignoredPointer.x, pointer.y - ignoredPointer.y)
                > Self.stillTolerance else { return }
            self.ignoredPointer = nil
        }
        if hoverMinutes == nil {
            startStillnessTracking(at: point)
        } else {
            noteMovement(to: point)
        }
        showHover(at: point)
    }

    private func showHover(at point: NSPoint) {
        let minutes = min(
            TimeInputState.rounded(minutes(atX: point.x)),
            TimeRangeSelection.dayMinutes - Self.step
        )
        guard minutes != hoverMinutes else { return }
        hoverMinutes = minutes
        selectionChanged()
    }

    /// The selection comes back, unless the hour was zoomed: the time chosen
    /// there stays selected on the whole day
    private func endHover() {
        guard !isButtonDown, hoverMinutes != nil else { return }
        if zoom != nil { state = shown }
        endDrag()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard railRect.contains(point) else { return }
        // An hour zoomed by hovering stays for the drag
        let hoverZoom = zoom
        let pressed = minutes(atX: point.x)
        endDrag()
        ignoredPointer = nil
        isButtonDown = true
        hasDragged = false
        pressPoint = point
        let anchor = TimeInputState.rounded(pressed)
        dragAnchor = anchor
        dragFocus = anchor
        state.select(from: anchor, to: anchor)
        if let hoverZoom {
            zoom = TimeRangeFineDrag(
                minutes: pressed,
                windowStart: hoverZoom.windowStart,
                cursorX: Double(point.x),
                railWidth: Double(max(railRect.width, 1))
            )
        } else {
            startStillnessTracking(at: point)
        }
        lastDragPoint = point
        selectionChanged()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor = dragAnchor else { return }
        if let ignoreDraggedEventsThrough,
           event.timestamp <= ignoreDraggedEventsThrough {
            return
        }
        ignoreDraggedEventsThrough = nil
        let point = convert(event.locationInWindow, from: nil)
        lastDragPoint = point
        if !hasDragged {
            guard hypot(point.x - pressPoint.x, point.y - pressPoint.y)
                > Self.stillTolerance else { return }
            hasDragged = true
        }
        if zoom != nil {
            guard distanceAboveOrBelowRail(point) <= Self.zoomReleaseMargin else {
                releaseDragZoom(at: point)
                return
            }
            dragFocus = zoom?.drag(toX: Double(point.x)) ?? dragFocus
        } else {
            trackDragStillness(at: point)
            if let releasedX {
                guard abs(point.x - releasedX) > Self.stillTolerance else { return }
                self.releasedX = nil
            }
            dragFocus = TimeInputState.rounded(minutes(atX: point.x + dragOffset))
        }
        guard state.select(from: anchor, to: dragFocus) else { return }
        selectionChanged()
    }

    override func mouseUp(with event: NSEvent) {
        isButtonDown = false
        // Nothing is chosen by a drag the keys or the panel ended
        guard dragAnchor != nil else { return }
        endDrag()
        confirm()
    }

    private func startStillnessTracking(at point: NSPoint) {
        stopStillnessTracking()
        stillOrigin = point
        stillSince = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.checkStillness()
        }
        stillnessTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        RunLoop.main.add(timer, forMode: .eventTracking)
    }

    private func stopStillnessTracking() {
        stillnessTimer?.invalidate()
        stillnessTimer = nil
    }

    private func noteMovement(to point: NSPoint) {
        guard hypot(point.x - stillOrigin.x, point.y - stillOrigin.y)
            > Self.stillTolerance else { return }
        stillOrigin = point
        stillSince = ProcessInfo.processInfo.systemUptime
    }

    /// A drag zooms only at the rail's height; the stillness counts anew each
    /// time the pointer comes back there
    private func trackDragStillness(at point: NSPoint) {
        if distanceAboveOrBelowRail(point) > 0 {
            stopStillnessTracking()
        } else if stillnessTimer == nil {
            startStillnessTracking(at: point)
        } else {
            noteMovement(to: point)
        }
    }

    private func checkStillness() {
        let isStill = ProcessInfo.processInfo.systemUptime - stillSince
            >= Self.stillDuration
        if dragAnchor != nil, zoom == nil {
            if isStill { zoomDrag() }
        } else if dragAnchor == nil, hoverMinutes != nil {
            // The pointer can leave without an event, as when a window
            // opens over the rail
            guard let point = pointerInView, railRect.contains(point) else {
                endHover()
                return
            }
            if isStill, zoom == nil { zoomHover(at: point) }
        } else {
            stopStillnessTracking()
        }
    }

    private var pointerInView: NSPoint? {
        window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
    }

    /// Shows the hour around the hovered time; the pointer stays where it
    /// is, and the time follows its place in that hour
    private func zoomHover(at point: NSPoint) {
        guard let hoverMinutes else { return }
        zoom = TimeRangeFineDrag(
            minutes: Double(hoverMinutes),
            cursorX: Double(point.x),
            railWidth: Double(max(railRect.width, 1))
        )
        showHover(at: point)
        selectionChanged()
    }

    /// Shows the hour around the dragged time without changing either end,
    /// and brings the pointer to where that time went
    private func zoomDrag() {
        stopStillnessTracking()
        dragOffset = 0
        releasedX = nil
        zoom = TimeRangeFineDrag(
            minutes: Double(dragFocus),
            cursorX: Double(lastDragPoint.x),
            railWidth: Double(max(railRect.width, 1))
        )
        let zoomedPoint = NSPoint(x: x(forMinutes: dragFocus), y: lastDragPoint.y)
        if warpCursor(to: zoomedPoint) {
            zoom = TimeRangeFineDrag(
                minutes: Double(dragFocus),
                cursorX: Double(zoomedPoint.x),
                railWidth: Double(max(railRect.width, 1))
            )
            lastDragPoint = zoomedPoint
            ignoreDraggedEventsThrough = ProcessInfo.processInfo.systemUptime
        }
        hasDragged = true
        selectionChanged()
    }

    /// Shows the whole day again without ending the drag or changing either
    /// end, and brings the pointer to where the dragged time went
    private func releaseDragZoom(at point: NSPoint) {
        stopStillnessTracking()
        zoom = nil
        let dayPoint = NSPoint(x: x(forMinutes: dragFocus), y: point.y)
        if warpCursor(to: dayPoint) {
            dragOffset = 0
            lastDragPoint = dayPoint
            ignoreDraggedEventsThrough = ProcessInfo.processInfo.systemUptime
        } else {
            dragOffset = dayPoint.x - point.x
        }
        releasedX = lastDragPoint.x
        selectionChanged()
    }

    private func warpCursor(to localPoint: NSPoint) -> Bool {
        guard let window else { return false }
        let windowPoint = convert(localPoint, to: nil)
        let appKitScreenPoint = window.convertPoint(toScreen: windowPoint)
        let mainDisplayBounds = CGDisplayBounds(CGMainDisplayID())
        let quartzScreenPoint = CGPoint(
            x: appKitScreenPoint.x,
            y: mainDisplayBounds.maxY - appKitScreenPoint.y
        )
        return CGWarpMouseCursorPosition(quartzScreenPoint) == .success
    }

    // MARK: Geometry and drawing

    private var railRect: NSRect {
        // The space below holds the time
        NSRect(x: 28, y: 24, width: 414, height: 56)
    }

    /// 0 at the rail's height, even beyond its left and right ends
    private func distanceAboveOrBelowRail(_ point: NSPoint) -> CGFloat {
        max(railRect.minY - point.y, point.y - railRect.maxY, 0)
    }

    /// The rail's horizontal center in the view, which the panel aligns with
    /// the insertion point
    var railMidX: CGFloat { railRect.midX }

    private func x(forMinutes minutes: Int) -> CGFloat {
        let rail = railRect
        let fraction = zoom?.fraction(forMinutes: Double(minutes))
            ?? Double(minutes) / Double(TimeRangeSelection.dayMinutes)
        return rail.minX + rail.width * CGFloat(fraction)
    }

    /// The time at `x`, or at the nearer end of the rail beyond it
    private func minutes(atX x: CGFloat) -> Double {
        let rail = railRect
        let fraction = Double(min(max((x - rail.minX) / rail.width, 0), 1))
        return zoom?.minutes(atFraction: fraction)
            ?? fraction * Double(TimeRangeSelection.dayMinutes)
    }

    /// The part of the selection within the hours shown; a time has the
    /// same place for both ends
    private var shownSpan: (start: CGFloat, end: CGFloat) {
        let rail = railRect
        let shown = shown
        return (
            min(max(x(forMinutes: shown.start), rail.minX), rail.maxX),
            min(max(x(forMinutes: shown.end), rail.minX), rail.maxX)
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawClickArea()
        drawRail()
        drawPreview()
    }

    /// The panel is transparent, and macOS passes a click on a pixel with
    /// nothing drawn to the application below. A fill too faint to see keeps
    /// the clicks beside the rail and on the time here
    private func drawClickArea() {
        NSColor.black.withAlphaComponent(0.02).setFill()
        bounds.fill()
    }

    private static let backgroundSectionMinutes = 360

    /// The rail's color at a time, alternating every six hours. A zoomed rail
    /// has the one color of the hour it shows, up to its right end
    private func railBackgroundColor(atMinutes minutes: Int) -> NSColor {
        let shown = zoom.map { Int($0.windowStart) }
            ?? min(minutes, TimeRangeSelection.dayMinutes - 1)
        let isLighter = !(shown / Self.backgroundSectionMinutes).isMultiple(of: 2)
        return NSColor(calibratedWhite: isLighter ? 0.25 : 0.18, alpha: 0.98)
    }

    private func drawRailBackground() {
        let rail = railRect
        railBackgroundColor(atMinutes: 0).setFill()
        NSBezierPath(rect: rail).fill()
        guard zoom == nil else { return }
        let section = Self.backgroundSectionMinutes
        for start in stride(
            from: section,
            to: TimeRangeSelection.dayMinutes,
            by: section * 2
        ) {
            let startX = x(forMinutes: start)
            railBackgroundColor(atMinutes: start).setFill()
            // Replaces the darker color instead of adding to it, so that the
            // opacity is even and a boundary within a pixel leaves no seam
            NSRect(
                x: startX,
                y: rail.minY,
                width: x(forMinutes: start + section) - startX,
                height: rail.height
            ).fill(using: .copy)
        }
    }

    /// The time or range shown, as `13:00` or `13:00〜16:00`
    var previewText: String {
        let shown = shown
        let start = TimeRangeSelection.text(forMinutes: shown.start)
        guard shown.mode == .range else { return start }
        let end = TimeRangeSelection.text(forMinutes: shown.end)
        return "\(start)〜\(end)"
    }

    /// Right below the line, or the middle of the part of the range shown,
    /// moved only as far as needed to stay within the rail's width
    private var previewRect: NSRect {
        let rail = railRect
        let size = (previewText as NSString).size(withAttributes: [.font: previewFont])
        let span = shownSpan
        let x = (span.start + span.end) / 2 - size.width / 2
        return NSRect(
            x: min(max(x, rail.minX), rail.maxX - size.width),
            y: rail.minY - 4 - size.height,
            width: size.width,
            height: size.height
        )
    }

    private func drawPreview() {
        let text = previewText as NSString
        let origin = previewRect.origin
        // The rail's color around the glyphs keeps them readable on any
        // background, as for the labels at the rail's ends
        let backing = NSColor(calibratedWhite: 0.18, alpha: 0.98)
        text.draw(at: origin, withAttributes: [
            .font: previewFont,
            .foregroundColor: backing,
            .strokeColor: backing,
            .strokeWidth: -20
        ])
        text.draw(at: origin, withAttributes: [
            .font: previewFont,
            .foregroundColor: NSColor.controlAccentColor
        ])
    }

    private func drawRail() {
        let rail = railRect
        let ticks = tickMarks()
        // Below the rail, so that only the part outside it shows
        for tick in ticks where tick.isEndpoint {
            guard let label = tick.label else { continue }
            drawTickLabelBacking(
                label,
                atX: x(forMinutes: tick.minutes),
                color: railBackgroundColor(atMinutes: tick.minutes)
            )
        }
        drawRailBackground()
        let shown = shown
        if shown.mode == .range {
            let span = shownSpan
            NSColor.controlAccentColor.withAlphaComponent(0.55).setFill()
            NSRect(
                x: span.start,
                y: rail.minY,
                width: max(span.end - span.start, 0),
                height: rail.height
            ).fill(using: .sourceOver)
        }

        NSColor.separatorColor.setStroke()
        for y in [rail.minY, rail.maxY] {
            let border = NSBezierPath()
            border.move(to: NSPoint(x: rail.minX, y: y))
            border.line(to: NSPoint(x: rail.maxX, y: y))
            border.lineWidth = 1
            border.stroke()
        }

        for tick in ticks where !tick.isEndpoint {
            let tickX = x(forMinutes: tick.minutes)
            drawTickLine(atX: tickX, label: tick.label)
        }

        if shown.mode == .time {
            strokeRail(
                x: x(forMinutes: shown.start),
                from: rail.minY,
                to: rail.maxY,
                label: ticks.first { $0.minutes == shown.start }?.label,
                color: .controlAccentColor,
                width: 2
            )
        }
        for tick in ticks {
            guard let label = tick.label else { continue }
            drawTickLabel(label, atX: x(forMinutes: tick.minutes))
        }
    }

    private func drawTickLine(atX x: CGFloat, label: String?) {
        let rail = railRect
        let color = NSColor.white.withAlphaComponent(0.28)
        if let label {
            strokeRail(x: x, from: rail.minY, to: rail.maxY, label: label, color: color)
        } else {
            strokeRail(x: x, from: rail.minY, to: rail.minY + 8, color: color)
            strokeRail(x: x, from: rail.maxY - 8, to: rail.maxY, color: color)
        }
    }

    /// A vertical line in the rail, broken where its own label is
    private func strokeRail(
        x: CGFloat,
        from start: CGFloat,
        to end: CGFloat,
        label: String? = nil,
        color: NSColor,
        width: CGFloat = 1
    ) {
        var lineStart = start
        if let label {
            let gap = labelRect(label, atX: x).insetBy(dx: 0, dy: -3)
            strokeVertical(
                x: x,
                from: start,
                to: min(gap.minY, end),
                color: color,
                width: width
            )
            lineStart = max(start, gap.maxY)
        }
        strokeVertical(x: x, from: lineStart, to: end, color: color, width: width)
    }

    private struct TickMark {
        let minutes: Int
        let label: String?
        let isEndpoint: Bool
    }

    private func tickMarks() -> [TickMark] {
        guard let zoom else {
            return stride(from: 0, through: TimeRangeSelection.dayMinutes, by: 60)
                .map { minutes in
                    TickMark(
                        minutes: minutes,
                        // Even hours carry their number, odd hours only a tick
                        label: minutes.isMultiple(of: 120) ? String(minutes / 60) : nil,
                        isEndpoint: minutes == 0 || minutes == TimeRangeSelection.dayMinutes
                    )
                }
        }
        let first = Int(zoom.windowStart)
        let last = Int(zoom.windowEnd)
        return stride(from: first, through: last, by: 5)
            .map { minutes in
                let isEndpoint = minutes == first || minutes == last
                let label: String?
                if isEndpoint {
                    label = "\(minutes / 60)時"
                } else if minutes.isMultiple(of: 10) {
                    label = String(format: "%02d", minutes % 60)
                } else {
                    label = nil
                }
                return TickMark(minutes: minutes, label: label, isEndpoint: isEndpoint)
            }
    }

    private func labelRect(_ label: String, atX x: CGFloat) -> NSRect {
        let attributes: [NSAttributedString.Key: Any] = [.font: tickFont]
        let size = (label as NSString).size(withAttributes: attributes)
        return NSRect(
            x: x - size.width / 2,
            y: railRect.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    private func drawTickLabel(_ label: String, atX x: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: tickFont,
            .foregroundColor: NSColor.white.withAlphaComponent(0.82)
        ]
        let rect = labelRect(label, atX: x)
        (label as NSString).draw(at: rect.origin, withAttributes: attributes)
    }

    /// The endpoint labels extend past the rail onto the transparent panel.
    /// The adjacent rail color behind and around their glyphs keeps them
    /// readable on any background without thinning the label drawn on top
    private func drawTickLabelBacking(_ label: String, atX x: CGFloat, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: tickFont,
            .foregroundColor: color,
            .strokeColor: color,
            // Percent of the font size; a negative width also fills the glyphs
            .strokeWidth: -20
        ]
        let rect = labelRect(label, atX: x)
        (label as NSString).draw(at: rect.origin, withAttributes: attributes)
    }

    private func strokeVertical(
        x: CGFloat,
        from start: CGFloat,
        to end: CGFloat,
        color: NSColor,
        width: CGFloat = 1
    ) {
        guard end > start else { return }
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x, y: start))
        path.line(to: NSPoint(x: x, y: end))
        color.setStroke()
        path.lineWidth = width
        path.stroke()
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityChildren() -> [Any]? {
        [previewElement, startElement, endElement]
    }

    private func updateAccessibility() {
        let shown = shown
        let rail = railRect
        let span = shownSpan
        let isRange = shown.mode == .range
        previewElement.setAccessibilityValue(previewText)
        previewElement.setAccessibilityFrameInParentSpace(previewRect)
        startElement.setAccessibilityLabel(isRange ? "開始時刻" : "時刻")
        endElement.setAccessibilityLabel("終了時刻")
        for (element, minutes, x) in [
            (startElement, shown.start, span.start),
            (endElement, shown.end, span.end)
        ] {
            element.setAccessibilityValue(TimeRangeSelection.text(forMinutes: minutes))
            element.setAccessibilityFrameInParentSpace(NSRect(
                x: x - 7,
                y: rail.minY,
                width: 14,
                height: rail.height
            ))
        }
    }
}
