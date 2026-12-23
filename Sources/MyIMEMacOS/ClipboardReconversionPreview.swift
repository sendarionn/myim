@preconcurrency import AppKit
import MyIMECore
import OSLog

/// Shows the candidate a reconversion through the clipboard would commit
/// over the selection, in a window of its own that neither takes the focus
/// nor the mouse. The document is never touched: nothing is pasted, typed
/// or marked. It is shown only where accessibility tells where the copied
/// selection is drawn on one line, and it closes for good for the session
/// as soon as that can no longer be confirmed; the candidate panel stays
/// either way. Runs on the main thread only
final class ClipboardReconversionPreview {
    private static let logger = Logger(
        subsystem: "io.github.sendarionn.inputmethod.myime",
        category: "clipboard-reconversion-preview"
    )
    /// How often the selection is read again to keep the preview over it
    private static let revalidationInterval: TimeInterval = 0.25
    /// The smallest share of the line's font size a candidate is drawn at
    /// to fit the selection
    private static let minimumFontScale: CGFloat = 0.75

    private let panel: PassiveInputPanel
    private let previewView = PreviewView()
    private var generation: UInt = 0
    private var route: SelectionBracketClipboardRoute?
    /// The selection as first read, which every later read has to match
    private var geometry: AccessibilitySelectionGeometry?
    private var frame: NSRect?
    private var candidate: String?
    private var timer: Timer?
    private var scrollMonitor: Any?
    private var screenObserver: NSObjectProtocol?

    init() {
        panel = PassiveInputPanel(
            contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.applyInputPanelStyle(
            backgroundColor: .clear,
            isOpaque: false,
            hasShadow: false
        )
        // Below the candidate panel, which stays readable over it
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        panel.ignoresMouseEvents = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        panel.contentView = previewView
    }

    deinit {
        stopObserving()
    }

    /// Reads where the copied selection is drawn; the preview is shown
    /// only when it is the same text, on one line, within a screen
    func start(route: SelectionBracketClipboardRoute, text: String) {
        stop()
        guard Self.isPreviewable(text) else { return }
        let generation = generation
        self.route = route
        route.readSelectionGeometry { [weak self] geometry in
            guard let self, self.generation == generation,
                  self.route === route else { return }
            guard let geometry,
                  let frame = Self.previewFrame(of: geometry, text: text) else {
                Self.logger.notice("clipboard reconversion preview unavailable")
                self.stop()
                return
            }
            self.geometry = geometry
            self.frame = frame
            self.startObserving()
            self.render()
        }
    }

    /// The candidate to show, or nil while an input is chosen. Only the
    /// preview is redrawn
    func show(candidate: String?) {
        self.candidate = candidate
        render()
    }

    /// Closes the preview; a read still under way is not used
    func stop() {
        generation &+= 1
        route = nil
        geometry = nil
        frame = nil
        candidate = nil
        stopObserving()
        panel.orderOut(nil)
    }

    private func render() {
        guard let frame, let candidate, !candidate.isEmpty,
              let font = Self.font(fitting: candidate, in: frame) else {
            panel.orderOut(nil)
            return
        }
        previewView.text = candidate
        previewView.font = font
        panel.setFrame(frame, display: false)
        previewView.needsDisplay = true
        panel.orderFrontRegardless()
    }

    // MARK: Keeping the place

    private func startObserving() {
        stopObserving()
        let timer = Timer(timeInterval: Self.revalidationInterval, repeats: true) {
            [weak self] _ in
            self?.revalidate()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // A scroll moves the text under the preview before it can be read
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) {
            [weak self] _ in
            self?.invalidate(reason: "scroll")
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.invalidate(reason: "screen")
        }
    }

    private func stopObserving() {
        timer?.invalidate()
        timer = nil
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
        }
        scrollMonitor = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        screenObserver = nil
    }

    /// The same selection has to be read in the same place; otherwise the
    /// preview closes and is not shown again in the session
    private func revalidate() {
        guard let route, let expected = geometry else { return }
        let generation = generation
        route.readSelectionGeometry { [weak self] geometry in
            guard let self, self.generation == generation,
                  self.geometry == expected else { return }
            guard let geometry, Self.isSamePlace(geometry, as: expected) else {
                self.invalidate(reason: "moved")
                return
            }
        }
    }

    private func invalidate(reason: String) {
        guard geometry != nil else { return }
        Self.logger.notice(
            "clipboard reconversion preview closed reason=\(reason, privacy: .public)"
        )
        stop()
    }

    // MARK: Geometry

    /// A word without surrounding white space or a break, which the
    /// selection is pasted over as it is
    private static func isPreviewable(_ text: String) -> Bool {
        !text.isEmpty
            && !text.contains(where: \.isNewline)
            && text.trimmingCharacters(in: .whitespacesAndNewlines) == text
    }

    private static func isSamePlace(
        _ geometry: AccessibilitySelectionGeometry,
        as expected: AccessibilitySelectionGeometry
    ) -> Bool {
        geometry.location == expected.location
            && geometry.length == expected.length
            && geometry.selectedText == expected.selectedText
            && geometry.rangeText == expected.rangeText
            && isClose(geometry.bounds, expected.bounds)
    }

    private static func isClose(_ rect: CGRect, _ other: CGRect) -> Bool {
        let tolerance: CGFloat = 0.5
        return abs(rect.minX - other.minX) <= tolerance
            && abs(rect.minY - other.minY) <= tolerance
            && abs(rect.width - other.width) <= tolerance
            && abs(rect.height - other.height) <= tolerance
    }

    /// The selection's frame on screen when accessibility reads the copied
    /// text as the selection, and the bounds of the range and of its first
    /// and last characters agree on one line within one screen. A range
    /// that wraps, an empty or caret-only rectangle and a placeholder at
    /// the corner of a screen are not used
    static func previewFrame(
        of geometry: AccessibilitySelectionGeometry,
        text: String
    ) -> NSRect? {
        guard geometry.selectedText == text,
              geometry.rangeText == text,
              geometry.length == text.utf16.count else {
            return nil
        }
        let bounds = geometry.bounds
        let first = geometry.firstCharacterBounds
        let last = geometry.lastCharacterBounds
        let rects = [bounds, first, last]
        guard rects.allSatisfy({ rect in
            rect.minX.isFinite && rect.minY.isFinite
                && rect.width.isFinite && rect.height.isFinite
        }),
        bounds.width >= 2, bounds.height >= 6, bounds.height <= 200,
        first.width > 0, last.width > 0 else {
            return nil
        }
        // One line: every character is as tall as the range and on its
        // middle, and the range starts at the first and ends at the last
        let edgeTolerance: CGFloat = 2
        for character in [first, last] {
            guard character.height >= bounds.height * 0.5,
                  character.height <= bounds.height * 1.25,
                  abs(character.midY - bounds.midY) <= bounds.height * 0.25 else {
                return nil
            }
        }
        guard abs(first.minX - bounds.minX) <= edgeTolerance,
              abs(last.maxX - bounds.maxX) <= edgeTolerance,
              first.minX <= last.minX else {
            return nil
        }
        // From the top left of the main screen to AppKit's bottom left
        guard let mainScreen = NSScreen.screens.first else { return nil }
        let frame = NSRect(
            x: bounds.minX,
            y: mainScreen.frame.maxY - bounds.maxY,
            width: bounds.width,
            height: bounds.height
        )
        guard NSScreen.screens.contains(where: { $0.frame.contains(frame) }),
              !NSScreen.screens.contains(where: { screen in
                  [screen.frame, screen.visibleFrame].contains { area in
                      InputLocationQueryPolicy.isTopLeftScreenPlaceholder(
                          x: frame.minX,
                          y: frame.minY,
                          width: frame.width,
                          height: frame.height,
                          screenMinX: area.minX,
                          screenMaxY: area.maxY
                      )
                  }
              }) else {
            return nil
        }
        return frame
    }

    /// The font the candidate fits the selection in, about the size of the
    /// line's text; nil when it would have to be drawn much smaller
    private static func font(fitting text: String, in frame: NSRect) -> NSFont? {
        let lineFontSize = frame.height / 1.25
        let width = { (size: CGFloat) -> CGFloat in
            (text as NSString).size(
                withAttributes: [.font: NSFont.systemFont(ofSize: size)]
            ).width
        }
        let available = frame.width - PreviewView.horizontalInset * 2
        guard available > 0 else { return nil }
        let natural = width(lineFontSize)
        guard natural > available else {
            return .systemFont(ofSize: lineFontSize)
        }
        let size = lineFontSize * available / natural
        guard size >= lineFontSize * minimumFontScale,
              width(size) <= available else {
            return nil
        }
        return .systemFont(ofSize: size)
    }
}

/// Covers the selection and draws the candidate in it, marked as the text
/// being converted is
private final class PreviewView: NSView {
    static let horizontalInset: CGFloat = 1

    var text = ""
    var font = NSFont.systemFont(ofSize: NSFont.systemFontSize)

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // Opaque, so none of the selected text shows through
        (NSColor.selectedTextBackgroundColor.usingColorSpace(.sRGB)?
            .withAlphaComponent(1) ?? .textBackgroundColor).setFill()
        bounds.fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.selectedTextColor
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let origin = NSPoint(
            x: Self.horizontalInset,
            y: ((bounds.height - size.height) / 2).rounded()
        )
        (text as NSString).draw(at: origin, withAttributes: attributes)
        NSColor.controlAccentColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}
