@preconcurrency import AppKit
import MyIMECore

/// What the unified time rail ended with
enum TimePanelResult: Equatable {
    case time(TimeSelectionState)
    case range(TimeRangeSelection)
}

/// The rail is shown without taking the focus from the application, so the
/// input session, and the marked text in it, last until a format is chosen;
/// the keys reach the rail from the input controller
final class TimeWindowController: NSObject {
    /// What one time input is told, until `hide`
    struct Actions {
        let previewChanged: (String) -> Void
        let completed: (TimePanelResult) -> Void
        let cancelled: () -> Void
        /// Whether a click there belongs to the time input though it is not
        /// on the rail, as one on the formats does
        let ownsClick: (NSPoint) -> Bool
    }

    private let panel: PassiveInputPanel
    private let rangeView: TimeRangeView
    private var actions: Actions?
    private var outsideLocalMonitor: Any?
    private var outsideGlobalMonitor: Any?
    private var watchTimer: Timer?
    /// A button held since before the rail closed is not a click outside
    private var ignoresHeldButton = false

    override init() {
        let size = NSSize(width: 332, height: TimeRangeView.height)
        rangeView = TimeRangeView(frame: NSRect(
            origin: .zero,
            size: size
        ))
        panel = PassiveInputPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        super.init()

        panel.animationBehavior = .none
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [
            .moveToActiveSpace, .transient, .fullScreenAuxiliary
        ]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.contentView?.addSubview(rangeView)
        rangeView.autoresizingMask = [.width, .height]
        rangeView.cancelAction = { [weak self] in self?.handleEscape() }
        rangeView.closeAction = { [weak self] in self?.cancelSelection() }
        rangeView.timeAction = { [weak self] time in
            self?.complete(with: .time(time))
        }
        rangeView.rangeAction = { [weak self] range in
            self?.complete(with: .range(range))
        }
        rangeView.previewChanged = { [weak self] text in
            self?.actions?.previewChanged(text)
        }
    }

    var isVisible: Bool { panel.isVisible }

    /// Returns false for a key that closes the rail and is not its own
    func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard panel.isVisible else { return false }
        if MyIMFeatureShortcut.time.shortcut.matches(event) {
            return true
        }
        let modifiers = event.shortcutModifiers
        // Option with an arrow moves a knob by 30 minutes
        let isArrow = (123...126).contains(event.keyCode)
        let closingModifiers: NSEvent.ModifierFlags = isArrow
            ? [.command, .control]
            : [.command, .control, .option]
        if !modifiers.intersection(closingModifiers).isEmpty {
            hide()
            return false
        }
        if event.keyCode == 53 {
            handleEscape()
            return true
        }
        // Delete closes without choosing a time and never reaches the
        // application, where it would delete text
        if event.keyCode == 51 {
            cancelSelection()
            return true
        }
        rangeView.handleKey(event)
        return true
    }

    /// Opens the rail at the time now
    func begin(near anchorFrame: NSRect, actions: Actions) {
        hide()
        self.actions = actions
        startWatching()
        let components = Calendar.current.dateComponents(
            [.hour, .minute],
            from: Date()
        )
        let time = TimeSelectionState(
            hour: components.hour ?? 0,
            minute: components.minute ?? 0
        ) ?? TimeSelectionState(hour: 0, minute: 0)!
        rangeView.begin(with: time)
        show(near: anchorFrame)
    }

    /// Shows the rail again at the time or range chosen before
    func resume(at previous: TimePanelResult, near anchorFrame: NSRect) {
        guard actions != nil else { return }
        switch previous {
        case let .time(time): rangeView.begin(with: time)
        case let .range(range): rangeView.begin(with: range)
        }
        show(near: anchorFrame)
    }

    private func show(near anchorFrame: NSRect) {
        position(near: anchorFrame)
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        // Last, since the time input may end while the text is shown
        actions?.previewChanged(rangeView.previewText)
    }

    /// The rail closes for the formats; the time input goes on, and a click
    /// elsewhere still ends it
    private func complete(with result: TimePanelResult) {
        // A knob held when the rail closes leaves no timer behind
        rangeView.endDrag()
        ignoresHeldButton = NSEvent.pressedMouseButtons != 0
        panel.orderOut(nil)
        actions?.completed(result)
    }

    func hide() {
        actions = nil
        rangeView.endDrag()
        stopWatching()
        panel.orderOut(nil)
    }

    func handleEscape() {
        if !rangeView.returnToTimeMode() { cancelSelection() }
    }

    private func cancelSelection() {
        let cancelled = actions?.cancelled
        hide()
        cancelled?()
    }

    private func position(near anchor: NSRect) {
        let resolved = anchor == .zero
            ? NSRect(origin: NSEvent.mouseLocation, size: NSSize(width: 1, height: 1))
            : anchor
        let screen = NSScreen.screens.first(where: {
            $0.frame.intersects(resolved)
        }) ?? NSScreen.main
        let visible = screen?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let size = panel.frame.size
        // The rail's center sits under the insertion point; near a screen
        // edge the whole panel, knob hit areas included, moves just inside
        var x = resolved.midX - rangeView.railMidX
        if size.width <= visible.width {
            x = min(max(x, visible.minX), visible.maxX - size.width)
        }
        var y = resolved.minY - size.height - 6
        if y < visible.minY {
            y = min(resolved.maxY + 6, visible.maxY - size.height)
        }
        if size.height <= visible.height {
            y = max(y, visible.minY)
        }
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    /// Clicks outside and Secure Input end the time input, whether the rail
    /// or the formats are shown
    private func startWatching() {
        stopWatching()
        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown, .rightMouseDown, .otherMouseDown
        ]
        outsideLocalMonitor = NSEvent.addLocalMonitorForEvents(
            matching: mask
        ) { [weak self] event in
            self?.cancelIfOutside(NSEvent.mouseLocation)
            return event
        }
        outsideGlobalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: mask
        ) { [weak self] _ in
            DispatchQueue.main.async {
                self?.cancelIfOutside(NSEvent.mouseLocation)
            }
        }
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
            self?.watch()
        }
        watchTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func watch() {
        if SecureInputDetector.isEnabled {
            cancelSelection()
        } else if NSEvent.pressedMouseButtons == 0 {
            ignoresHeldButton = false
        } else if !ignoresHeldButton {
            cancelIfOutside(NSEvent.mouseLocation)
        }
    }

    private func stopWatching() {
        if let monitor = outsideLocalMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = outsideGlobalMonitor { NSEvent.removeMonitor(monitor) }
        outsideLocalMonitor = nil
        outsideGlobalMonitor = nil
        watchTimer?.invalidate()
        watchTimer = nil
        ignoresHeldButton = false
    }

    private func cancelIfOutside(_ point: NSPoint) {
        guard let actions,
              !rangeView.isDragging,
              !(panel.isVisible && panel.frame.contains(point)),
              !actions.ownsClick(point) else { return }
        cancelSelection()
    }
}
