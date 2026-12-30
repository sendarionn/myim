@preconcurrency import ApplicationServices
import Foundation
import MyIMECore
import os

/// Owns every Accessibility call to other applications on a thread of its
/// own. An application that does not answer, or is itself waiting for the
/// input method, can only hold up this thread and only until the messaging
/// timeout, never the main thread that handles typing
final class AccessibilityFocusMonitor: @unchecked Sendable {
    /// Seconds an application has to answer one Accessibility message
    static let messagingTimeout: Float = 0.25
    private static let slowQueryMilliseconds = 100

    private static let logger = Logger(
        subsystem: "io.github.sendarionn.inputmethod.myime",
        category: "PasswordInputSourceRecovery"
    )

    struct Report: Sendable {
        /// The generation of the request the focus was read for
        let generation: UInt
        let kind: PasswordInputFocusKind
        /// System uptime just before the application was asked
        let observedAt: TimeInterval
        /// Later focus changes are reported without being asked for
        let isObserving: Bool
    }

    /// Called on the main thread
    private let focusChanged: @Sendable (Report) -> Void
    private var workerRunLoop: CFRunLoop?

    // Touched only on the worker thread
    private var observer: AXObserver?
    private var application: AXUIElement?
    private var processIdentifier: pid_t = 0
    private var generation: UInt = 0
    private var refreshScheduled = false

    init(focusChanged: @escaping @Sendable (Report) -> Void) {
        self.focusChanged = focusChanged
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            self?.workerRunLoop = CFRunLoopGetCurrent()
            // Applies to every element this process creates
            AXUIElementSetMessagingTimeout(
                AXUIElementCreateSystemWide(),
                Self.messagingTimeout
            )
            // Keeps the run loop waiting while nothing is observed
            var context = CFRunLoopSourceContext()
            let source = CFRunLoopSourceCreate(nil, 0, &context)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "myim.accessibility-focus"
        thread.qualityOfService = .utility
        thread.start()
        ready.wait()
    }

    /// Watches focus changes in the application and reads its focus once
    func observe(processIdentifier: pid_t, generation: UInt) {
        perform { [self] in
            removeObserver()
            self.generation = generation
            self.processIdentifier = processIdentifier
            application = AXUIElementCreateApplication(processIdentifier)
            addObserver()
            scheduleRefresh()
        }
    }

    /// Reads the focus again, for a decision about to be acted on or after
    /// it could not be read, and watches the application if that failed
    func refresh(generation: UInt) {
        perform { [self] in
            guard generation == self.generation else { return }
            addObserver()
            scheduleRefresh()
        }
    }

    /// The element focused in the application and its selected text, read
    /// once on the worker thread; nil when it cannot be read. Compared later with `CFEqual`,
    /// which asks the application nothing
    func focusedElement(
        processIdentifier: pid_t,
        completion: @escaping @Sendable (FocusedElement?) -> Void
    ) {
        perform {
            let application = AXUIElementCreateApplication(processIdentifier)
            var value: CFTypeRef?
            let element: FocusedElement?
            if AXUIElementCopyAttributeValue(
                application,
                kAXFocusedUIElementAttribute as CFString,
                &value
            ) == .success, let value,
               CFGetTypeID(value) == AXUIElementGetTypeID() {
                let focused = value as! AXUIElement
                let kind = PasswordInputFocusClassifier.classify(
                    role: Self.stringAttribute(kAXRoleAttribute as CFString, from: focused),
                    subrole: Self.stringAttribute(kAXSubroleAttribute as CFString, from: focused)
                )
                // The selected text of a password field is never read
                let readsSelection = kind != .secureText && kind != .unavailable
                element = FocusedElement(
                    element: focused,
                    kind: kind,
                    selectedText: readsSelection
                        ? Self.stringAttribute(
                            kAXSelectedTextAttribute as CFString,
                            from: focused
                        )
                        : nil,
                    characterCount: readsSelection
                        ? Self.intAttribute(
                            kAXNumberOfCharactersAttribute as CFString,
                            from: focused
                        )
                        : nil
                )
            } else {
                element = nil
            }
            DispatchQueue.main.async { completion(element) }
        }
    }

    /// The selection of the element still focused in the application and
    /// where accessibility says it is drawn, read on the worker thread; nil
    /// when the focus moved or any of it cannot be read. Only read, never set
    func selectionGeometry(
        processIdentifier: pid_t,
        focus: FocusedElement,
        completion: @escaping @Sendable (AccessibilitySelectionGeometry?) -> Void
    ) {
        perform {
            let geometry = Self.readSelectionGeometry(
                processIdentifier: processIdentifier,
                focus: focus
            )
            DispatchQueue.main.async { completion(geometry) }
        }
    }

    private static func readSelectionGeometry(
        processIdentifier: pid_t,
        focus: FocusedElement
    ) -> AccessibilitySelectionGeometry? {
        guard focus.kind != .secureText, focus.kind != .unavailable else {
            return nil
        }
        let application = AXUIElementCreateApplication(processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            application,
            kAXFocusedUIElementAttribute as CFString,
            &value
        ) == .success, let value,
        CFGetTypeID(value) == AXUIElementGetTypeID(),
        CFEqual(value, focus.element) else {
            return nil
        }
        let element = focus.element
        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeValue
        ) == .success,
        let range = rangeValue.flatMap(cfRange(from:)),
        range.location >= 0, range.length > 0,
        let text = stringAttribute(kAXSelectedTextAttribute as CFString, from: element),
        let rangeText = parameterizedString(
            kAXStringForRangeParameterizedAttribute as CFString,
            range: range,
            from: element
        ),
        let bounds = parameterizedRect(range: range, from: element),
        let first = parameterizedRect(
            range: CFRange(location: range.location, length: 1),
            from: element
        ),
        let last = parameterizedRect(
            range: CFRange(location: range.location + range.length - 1, length: 1),
            from: element
        ) else {
            return nil
        }
        return AccessibilitySelectionGeometry(
            location: range.location,
            length: range.length,
            selectedText: text,
            rangeText: rangeText,
            bounds: bounds,
            firstCharacterBounds: first,
            lastCharacterBounds: last
        )
    }

    private static func cfRange(from value: CFTypeRef) -> CFRange? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = value as! AXValue
        var range = CFRange()
        guard AXValueGetType(axValue) == .cfRange,
              AXValueGetValue(axValue, .cfRange, &range) else {
            return nil
        }
        return range
    }

    private static func parameterizedValue(
        _ attribute: CFString,
        range: CFRange,
        from element: AXUIElement
    ) -> CFTypeRef? {
        var range = range
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            attribute,
            parameter,
            &value
        ) == .success else {
            return nil
        }
        return value
    }

    private static func parameterizedString(
        _ attribute: CFString,
        range: CFRange,
        from element: AXUIElement
    ) -> String? {
        parameterizedValue(attribute, range: range, from: element) as? String
    }

    /// In screen points from the top left of the main screen
    private static func parameterizedRect(
        range: CFRange,
        from element: AXUIElement
    ) -> CGRect? {
        guard let value = parameterizedValue(
            kAXBoundsForRangeParameterizedAttribute as CFString,
            range: range,
            from: element
        ), CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = value as! AXValue
        var rect = CGRect.zero
        guard AXValueGetType(axValue) == .cgRect,
              AXValueGetValue(axValue, .cgRect, &rect) else {
            return nil
        }
        return rect
    }

    func stop(generation: UInt) {
        perform { [self] in
            self.generation = generation
            removeObserver()
        }
    }

    private func perform(_ block: @escaping () -> Void) {
        guard let workerRunLoop else { return }
        CFRunLoopPerformBlock(
            workerRunLoop,
            CFRunLoopMode.commonModes.rawValue,
            block
        )
        CFRunLoopWakeUp(workerRunLoop)
    }

    private func addObserver() {
        guard observer == nil, let application else { return }
        var created: AXObserver?
        let creation = AXObserverCreate(
            processIdentifier,
            Self.callback,
            &created
        )
        guard creation == .success, let created else {
            Self.logger.notice(
                "focus observer not created error=\(creation.rawValue, privacy: .public)"
            )
            return
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let registration = AXObserverAddNotification(
            created,
            application,
            kAXFocusedUIElementChangedNotification as CFString,
            context
        )
        guard registration == .success
                || registration == .notificationAlreadyRegistered else {
            Self.logger.notice(
                "focus observer not registered error=\(registration.rawValue, privacy: .public)"
            )
            return
        }
        // The window that opens after a login may be all that is reported
        _ = AXObserverAddNotification(
            created,
            application,
            kAXFocusedWindowChangedNotification as CFString,
            context
        )
        observer = created
        CFRunLoopAddSource(
            CFRunLoopGetCurrent(),
            AXObserverGetRunLoopSource(created),
            .commonModes
        )
    }

    private func removeObserver() {
        if let observer {
            CFRunLoopRemoveSource(
                CFRunLoopGetCurrent(),
                AXObserverGetRunLoopSource(observer),
                .commonModes
            )
        }
        observer = nil
        application = nil
    }

    /// Focus changes in quick succession are read once
    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        perform { [self] in
            refreshScheduled = false
            guard let application else { return }
            let start = ProcessInfo.processInfo.systemUptime
            let kind = Self.focusKind(in: application)
            let milliseconds = Int(
                (ProcessInfo.processInfo.systemUptime - start) * 1000
            )
            if milliseconds >= Self.slowQueryMilliseconds {
                Self.logger.notice(
                    "slow accessibility query ms=\(milliseconds, privacy: .public) kind=\(String(describing: kind), privacy: .public)"
                )
            }
            let report = Report(
                generation: generation,
                kind: kind,
                observedAt: start,
                isObserving: observer != nil
            )
            let focusChanged = focusChanged
            DispatchQueue.main.async {
                focusChanged(report)
            }
        }
    }

    private static func focusKind(
        in application: AXUIElement
    ) -> PasswordInputFocusKind {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            application,
            kAXFocusedUIElementAttribute as CFString,
            &value
        ) == .success,
        let value,
        CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return .unavailable
        }
        let element = value as! AXUIElement
        return PasswordInputFocusClassifier.classify(
            role: stringAttribute(kAXRoleAttribute as CFString, from: element),
            subrole: stringAttribute(
                kAXSubroleAttribute as CFString,
                from: element
            )
        )
    }

    private static func stringAttribute(
        _ attribute: CFString,
        from element: AXUIElement
    ) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute,
            &value
        ) == .success else {
            return nil
        }
        return value as? String
    }

    private static func intAttribute(
        _ attribute: CFString,
        from element: AXUIElement
    ) -> Int? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute,
            &value
        ) == .success else {
            return nil
        }
        return value as? Int
    }

    private static let callback: AXObserverCallback = {
        _, _, _, context in
        guard let context else { return }
        Unmanaged<AccessibilityFocusMonitor>
            .fromOpaque(context)
            .takeUnretainedValue()
            .scheduleRefresh()
    }
}

/// The selection of a focused element as accessibility reports it, with
/// the bounds of the whole range and of its first and last characters, in
/// screen points from the top left of the main screen. Kept only in memory
struct AccessibilitySelectionGeometry: Equatable, Sendable {
    let location: Int
    let length: Int
    let selectedText: String
    let rangeText: String
    let bounds: CGRect
    let firstCharacterBounds: CGRect
    let lastCharacterBounds: CGRect
}

/// A focused element read by the monitor, kept to tell whether the focus
/// has moved since
final class FocusedElement: @unchecked Sendable {
    let element: AXUIElement
    let kind: PasswordInputFocusKind
    /// The selection as the application tells accessibility, kept only in
    /// memory; nil when it cannot be read or the field is a password field
    let selectedText: String?
    /// How many characters the field tells accessibility it has; nil when
    /// it cannot be read
    let characterCount: Int?

    init(
        element: AXUIElement,
        kind: PasswordInputFocusKind,
        selectedText: String?,
        characterCount: Int?
    ) {
        self.element = element
        self.kind = kind
        self.selectedText = selectedText
        self.characterCount = characterCount
    }

    func isSame(as other: FocusedElement) -> Bool {
        CFEqual(element, other.element)
    }
}
