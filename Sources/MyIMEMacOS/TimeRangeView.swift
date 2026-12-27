@preconcurrency import AppKit
import CoreGraphics
import MyIMECore

private final class TimeHandleAccessibilityElement: NSAccessibilityElement {
    var incrementAction: (() -> Bool)?
    var decrementAction: (() -> Bool)?

    override func accessibilityPerformIncrement() -> Bool {
        incrementAction?() ?? false
    }

    override func accessibilityPerformDecrement() -> Bool {
        decrementAction?() ?? false
    }
}

/// A single 24-hour rail used for both a time and a time range
final class TimeRangeView: NSView {
    typealias Handle = TimeInputState.Handle
    typealias Role = TimeInputState.Role

    /// The rail between the whole hit circles of the upper and lower knobs
    static let height: CGFloat = 100

    var timeAction: ((TimeSelectionState) -> Void)?
    var rangeAction: ((TimeRangeSelection) -> Void)?
    var cancelAction: (() -> Void)?
    /// Delete closes the whole panel at once, unlike Esc's steps back
    var closeAction: (() -> Void)?
    /// The time or range was operated and is shown as this text
    var previewChanged: ((String) -> Void)?

    private(set) var state = TimeInputState(
        time: TimeSelectionState(hour: 0, minute: 0)!
    )
    private var focusedHandle: Handle = .upper
    private var draggingHandle: Handle?
    private var dragOriginX: CGFloat = 0
    private var dragOriginMinutes: Double = 0
    private var exactDragMinutes: Double = 0
    private var fineDrag: TimeRangeFineDrag?
    private var stillnessTimer: Timer?
    private var stillOrigin: NSPoint = .zero
    private var stillSince: TimeInterval = 0
    private var lastDragPoint: NSPoint = .zero
    private var ignoreDraggedEventsThrough: TimeInterval?
    private static let stillDuration: TimeInterval = 0.6
    private static let stillTolerance: CGFloat = 3
    private static let step = TimeRangeSelection.dragStep

    private let previewElement = NSAccessibilityElement()
    private let upperKnobElement = TimeHandleAccessibilityElement()
    private let lowerKnobElement = TimeHandleAccessibilityElement()
    private let knobRadius: CGFloat = 7
    private let knobHitRadius: CGFloat = 14
    private let tickFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        previewElement.setAccessibilityRole(.staticText)
        previewElement.setAccessibilityLabel("選択時刻")
        previewElement.setAccessibilityParent(self)
        for (element, handle) in [(upperKnobElement, Handle.upper),
                                  (lowerKnobElement, .lower)] {
            element.setAccessibilityRole(.slider)
            element.setAccessibilityParent(self)
            element.incrementAction = { [weak self] in
                self?.adjust(handle, by: Self.step) ?? false
            }
            element.decrementAction = { [weak self] in
                self?.adjust(handle, by: -Self.step) ?? false
            }
        }
    }

    required init?(coder: NSCoder) { nil }
    /// The panel never has the keys, so every click is a first one
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isFlipped: Bool { false }

    func begin(with time: TimeSelectionState) {
        state = TimeInputState(time: time)
        focusedHandle = .upper
        resetInteraction()
    }

    func begin(with range: TimeRangeSelection) {
        state = TimeInputState(range: range)
        focusedHandle = state.handle(for: .start)
        resetInteraction()
    }

    @discardableResult
    func returnToTimeMode() -> Bool {
        guard state.mode == .range else { return false }
        endDrag()
        _ = state.returnToTimeMode()
        focusedHandle = .upper
        selectionChanged()
        return true
    }

    private func selectionChanged() {
        updateAccessibility()
        needsDisplay = true
        previewChanged?(previewText)
    }

    var isDragging: Bool { draggingHandle != nil }

    private func resetInteraction() {
        endDrag()
        updateAccessibility()
        needsDisplay = true
    }

    // MARK: Keys

    func handleKey(_ event: NSEvent) {
        switch event.keyCode {
        case 53:
            cancelAction?()
        case 51:
            closeAction?()
        case 36, 76:
            confirm()
        case 123, 124, 125, 126:
            // The moved knob is shown as the focused one
            let modifiers = event.modifierFlags
            guard let move = TimeRailArrowMove(
                keyCode: event.keyCode,
                shift: modifiers.contains(.shift),
                option: modifiers.contains(.option)
            ) else { return }
            adjust(move.handle, by: move.delta)
        default:
            return
        }
    }

    @discardableResult
    private func adjust(_ handle: Handle, by delta: Int) -> Bool {
        focusedHandle = handle
        guard state.move(handle, by: delta) else { return false }
        selectionChanged()
        return true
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

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let handle = knobHandle(at: point) else { return }
        focusedHandle = handle
        draggingHandle = handle
        dragOriginX = point.x
        dragOriginMinutes = Double(state.minutes(of: handle))
        exactDragMinutes = dragOriginMinutes
        startStillnessTracking(at: point)
        updateAccessibility()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let handle = draggingHandle else { return }
        if let ignoreDraggedEventsThrough,
           event.timestamp <= ignoreDraggedEventsThrough {
            return
        }
        ignoreDraggedEventsThrough = nil
        let point = convert(event.locationInWindow, from: nil)
        lastDragPoint = point
        if fineDrag != nil {
            dragFinely(to: point)
        } else {
            let delta = Double(point.x - dragOriginX)
                * Double(TimeRangeSelection.dayMinutes) / Double(max(railRect.width, 1))
            exactDragMinutes = dragOriginMinutes + delta
            applyDragged(exactDragMinutes, to: handle)
            if hypot(point.x - stillOrigin.x, point.y - stillOrigin.y) > Self.stillTolerance {
                stillOrigin = point
                stillSince = ProcessInfo.processInfo.systemUptime
            }
        }
    }

    override func mouseUp(with event: NSEvent) { endDrag() }

    func endDrag() {
        stillnessTimer?.invalidate()
        stillnessTimer = nil
        ignoreDraggedEventsThrough = nil
        draggingHandle = nil
        if fineDrag != nil {
            fineDrag = nil
            updateAccessibility()
            needsDisplay = true
        }
    }

    private func startStillnessTracking(at point: NSPoint) {
        stillnessTimer?.invalidate()
        stillOrigin = point
        lastDragPoint = point
        stillSince = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.checkStillness()
        }
        stillnessTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        RunLoop.main.add(timer, forMode: .eventTracking)
    }

    private func checkStillness() {
        guard let handle = draggingHandle, fineDrag == nil else {
            stillnessTimer?.invalidate()
            stillnessTimer = nil
            return
        }
        guard ProcessInfo.processInfo.systemUptime - stillSince >= Self.stillDuration else { return }
        stillnessTimer?.invalidate()
        stillnessTimer = nil
        let initialFineDrag = TimeRangeFineDrag(
            handle: handle,
            state: state,
            cursorX: Double(lastDragPoint.x),
            railWidth: Double(max(railRect.width, 1)),
        )
        fineDrag = initialFineDrag
        let zoomedKnobCenter = knobCenter(for: handle)
        if warpCursor(to: zoomedKnobCenter) {
            fineDrag = TimeRangeFineDrag(
                handle: handle,
                state: state,
                cursorX: Double(zoomedKnobCenter.x),
                railWidth: Double(max(railRect.width, 1)),
            )
            lastDragPoint = zoomedKnobCenter
            ignoreDraggedEventsThrough = ProcessInfo.processInfo.systemUptime
        }
        updateAccessibility()
        needsDisplay = true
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

    private func dragFinely(to point: NSPoint) {
        guard var fineDrag else { return }
        let changed = fineDrag.drag(toX: Double(point.x), state: &state)
        self.fineDrag = fineDrag
        guard changed else { return }
        selectionChanged()
    }

    private func applyDragged(_ exactMinutes: Double, to handle: Handle) {
        guard state.move(handle, to: exactMinutes) else { return }
        selectionChanged()
    }

    private func knobHandle(at point: NSPoint) -> Handle? {
        for handle in Handle.allCases where showsKnob(handle) {
            let center = knobCenter(for: handle)
            if hypot(point.x - center.x, point.y - center.y) <= knobHitRadius {
                return handle
            }
        }
        return nil
    }

    // MARK: Geometry and drawing

    private var railRect: NSRect {
        // Keep the lower knob's complete hit circle inside the view
        NSRect(x: 28, y: knobHitRadius + 8, width: 414, height: 56)
    }

    /// The rail's horizontal center in the view, which the panel aligns with
    /// the insertion point
    var railMidX: CGFloat { railRect.midX }

    private func x(forMinutes minutes: Int) -> CGFloat {
        let rail = railRect
        let fraction = fineDrag?.fraction(forMinutes: Double(minutes))
            ?? Double(minutes) / Double(TimeRangeSelection.dayMinutes)
        return rail.minX + rail.width * CGFloat(fraction)
    }

    private func showsKnob(_ handle: Handle) -> Bool {
        guard let fineDrag, fineDrag.handle != handle else { return true }
        return fineDrag.contains(minutes: state.minutes(of: handle))
    }

    private func knobCenter(for handle: Handle) -> NSPoint {
        let rail = railRect
        return NSPoint(
            x: x(forMinutes: state.minutes(of: handle)),
            y: handle == .upper ? rail.maxY + 8 : rail.minY - 8
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawRail()
    }

    private static let backgroundSectionMinutes = 360

    /// The rail's color at a time, alternating every six hours. A zoomed rail
    /// has the one color of the hour it shows, up to its right end
    private func railBackgroundColor(atMinutes minutes: Int) -> NSColor {
        let shown = fineDrag.map { Int($0.windowStart) }
            ?? min(minutes, TimeRangeSelection.dayMinutes - 1)
        let isLighter = !(shown / Self.backgroundSectionMinutes).isMultiple(of: 2)
        return NSColor(calibratedWhite: isLighter ? 0.25 : 0.18, alpha: 0.98)
    }

    private func drawRailBackground() {
        let rail = railRect
        railBackgroundColor(atMinutes: 0).setFill()
        NSBezierPath(rect: rail).fill()
        guard fineDrag == nil else { return }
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

    /// The time or range as the input position shows it
    var previewText: String {
        let start = TimeRangeSelection.text(forMinutes: state.start)
        guard state.mode == .range else { return start }
        let end = TimeRangeSelection.text(forMinutes: state.end)
        return "\(start) 〜 \(end)"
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
        if state.mode == .range, state.end > state.start {
            let startX = x(forMinutes: state.start)
            let endX = x(forMinutes: state.end)
            NSColor.controlAccentColor.withAlphaComponent(0.20).setFill()
            NSRect(
                x: startX,
                y: rail.minY,
                width: max(endX - startX, 0),
                height: rail.height
            ).fill()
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

        for handle in Handle.allCases where showsKnob(handle) {
            drawHandleLine(handle, ticks: ticks)
        }
        for tick in ticks {
            guard let label = tick.label else { continue }
            drawTickLabel(label, atX: x(forMinutes: tick.minutes))
        }
        for handle in Handle.allCases where showsKnob(handle) {
            drawKnobHitArea(handle)
            drawKnob(handle)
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

    private func drawHandleLine(_ handle: Handle, ticks: [TickMark]) {
        let center = knobCenter(for: handle)
        let rail = railRect
        let color = NSColor.controlAccentColor
        if handle == .upper {
            strokeVertical(x: center.x, from: rail.maxY, to: center.y, color: color, width: 1.5)
        } else {
            strokeVertical(x: center.x, from: center.y, to: rail.minY, color: color, width: 1.5)
        }
        let label = ticks.first(where: { $0.minutes == state.minutes(of: handle) })?.label
        strokeRail(
            x: center.x,
            from: rail.minY,
            to: rail.maxY,
            label: label,
            color: color,
            width: 1.5
        )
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

    /// The panel is transparent, and macOS passes a click on a pixel with
    /// nothing drawn to the application below; the hollow lower knob let
    /// nearly every click through. A fill too faint to see makes the whole
    /// circle `knobHandle(at:)` accepts receive the click
    private func drawKnobHitArea(_ handle: Handle) {
        let center = knobCenter(for: handle)
        NSColor.black.withAlphaComponent(0.02).setFill()
        NSBezierPath(ovalIn: NSRect(
            x: center.x - knobHitRadius,
            y: center.y - knobHitRadius,
            width: knobHitRadius * 2,
            height: knobHitRadius * 2
        )).fill()
    }

    private func drawKnob(_ handle: Handle) {
        let center = knobCenter(for: handle)
        let knob = NSBezierPath(ovalIn: NSRect(
            x: center.x - knobRadius,
            y: center.y - knobRadius,
            width: knobRadius * 2,
            height: knobRadius * 2
        ))
        if state.mode == .time, handle == .lower {
            NSColor.clear.setFill()
            knob.fill()
            NSColor.controlAccentColor.setStroke()
            knob.lineWidth = 1.5
            knob.stroke()
        } else {
            NSColor.controlAccentColor.setFill()
            knob.fill()
            if handle == focusedHandle {
                NSColor.white.setStroke()
                knob.lineWidth = 1.5
                knob.stroke()
            }
        }
    }

    private struct TickMark {
        let minutes: Int
        let label: String?
        let isEndpoint: Bool
    }

    private func tickMarks() -> [TickMark] {
        guard let fineDrag else {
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
        let first = Int(fineDrag.windowStart)
        let last = Int(fineDrag.windowEnd)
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
        var children: [Any] = [previewElement]
        if showsKnob(.upper) { children.append(upperKnobElement) }
        if showsKnob(.lower) { children.append(lowerKnobElement) }
        return children
    }

    private func updateAccessibility() {
        previewElement.setAccessibilityValue(previewText)
        previewElement.setAccessibilityFrameInParentSpace(railRect)
        for (element, handle) in [
            (upperKnobElement, Handle.upper),
            (lowerKnobElement, .lower)
        ] {
            let role = state.role(of: handle)
            let label: String
            if state.mode == .time {
                label = handle == .upper
                    ? "時刻のつまみ"
                    : "終了時刻のつまみ。値を変えると時間帯を選択"
            } else {
                label = role == .start ? "開始時刻のつまみ" : "終了時刻のつまみ"
            }
            let center = knobCenter(for: handle)
            element.setAccessibilityLabel(label)
            element.setAccessibilityValue(
                TimeRangeSelection.text(forMinutes: state.minutes(of: handle))
            )
            element.setAccessibilityFrameInParentSpace(NSRect(
                x: center.x - knobHitRadius,
                y: center.y - knobHitRadius,
                width: knobHitRadius * 2,
                height: knobHitRadius * 2
            ))
        }
    }
}
