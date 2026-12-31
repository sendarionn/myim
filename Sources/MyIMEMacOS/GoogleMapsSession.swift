@preconcurrency import AppKit
import MyIMECore

/// One use of the Google Maps panel, from the shortcut to the URL inserted
/// or given up. It outlives the input session it was opened from, which
/// ends for a while when the panel takes the focus.
///
/// The URL is kept only from the panel's button until the original input is
/// back, for a limited time. Used only on the main thread
final class GoogleMapsSession {
    enum Purpose {
        case insertURL(String)
        case openMapKit
    }

    enum Attempt {
        /// The original input is not back, or not yet as it was
        case waiting
        case refused
        case ready(() -> Void)
    }

    struct Actions {
        /// Looks once whether the original input can take the purpose
        let attempt: (GoogleMapsSession, Purpose) -> Attempt
        /// After a click in the original application
        let isUnchanged: (GoogleMapsSession) -> Bool
        /// Called once; the URL is there when it was to be inserted and
        /// was not
        let ended: (GoogleMapsSession, String?) -> Void
    }

    private static let returnTime: TimeInterval = 2
    private static let returnInterval: TimeInterval = 0.05
    /// Until a click has moved the cursor
    private static let clickSettleTime: TimeInterval = 0.2

    private(set) weak var controller: InputController?
    /// Nil where the URL could not be inserted safely; the panel can be
    /// used all the same, and the URL copied
    let target: MapInsertionTarget?
    let applicationProcess: pid_t
    let anchorFrame: NSRect

    private let id = UUID()
    private let actions: Actions
    private var process: GoogleMapsPanelProcess?
    private var purpose: Purpose?
    private var hasEnded = false
    private var returnTimer: Timer?
    private var applicationObserver: NSObjectProtocol?
    private var clickMonitor: Any?

    init(
        controller: InputController,
        target: MapInsertionTarget?,
        applicationProcess: pid_t,
        anchorFrame: NSRect,
        actions: Actions
    ) {
        self.controller = controller
        self.target = target
        self.applicationProcess = applicationProcess
        self.anchorFrame = anchorFrame
        self.actions = actions
    }

    func start(shortcut: MyIMShortcut) {
        let process = GoogleMapsPanelProcess(
            onResult: { [weak self] in self?.receive($0) },
            onEnd: { [weak self] in self?.panelEnded(failed: $0) }
        )
        self.process = process
        observe()
        process.start(GoogleMapsPanel.Opening(
            session: id,
            origin: InputPanelPositioning.placement(
                anchorFrame: anchorFrame,
                panelSize: MapPanelController.size
            ).frame.origin,
            returnProcess: applicationProcess,
            shortcut: GoogleMapsPanel.Shortcut(
                keyCodes: shortcut.keyCodes,
                character: shortcut.key,
                modifiers: shortcut.modifiers.rawValue
            )
        ))
    }

    /// Ended by the user: nothing is inserted or told
    func cancel() {
        end()
    }

    /// The original input was changed or left. Before the button is pressed
    /// this only closes the panel
    func invalidate() {
        if case let .insertURL(url) = purpose {
            end(failedURL: url)
        } else {
            end()
        }
    }

    /// Closes the panel and opens the MapKit panel in the original input
    func returnForMapKit() {
        guard !hasEnded, purpose == nil else { return }
        beginReturn(.openMapKit)
        process?.close()
    }

    // MARK: The panel

    /// Only the first result of this very opening counts
    private func receive(_ result: GoogleMapsPanel.Result) {
        guard !hasEnded, purpose == nil, result.session == id else { return }
        switch result.action {
        case .insertURL:
            guard let url = result.mapsURL else {
                NSSound.beep()
                end()
                return
            }
            beginReturn(.insertURL(url))
        case .openMapKit:
            beginReturn(.openMapKit)
        }
    }

    private func panelEnded(failed: Bool) {
        guard !hasEnded, purpose == nil else { return }
        if failed { NSSound.beep() }
        end()
    }

    // MARK: Back to the original input

    private func beginReturn(_ purpose: Purpose) {
        self.purpose = purpose
        let deadline = ProcessInfo.processInfo.systemUptime + Self.returnTime
        returnTimer = Timer.scheduledTimer(
            withTimeInterval: Self.returnInterval,
            repeats: true
        ) { [weak self] _ in
            self?.tryReturn(until: deadline)
        }
    }

    private func tryReturn(until deadline: TimeInterval) {
        guard !hasEnded, let purpose else { return }
        switch actions.attempt(self, purpose) {
        case .waiting:
            if ProcessInfo.processInfo.systemUptime >= deadline { giveUp() }
        case .refused:
            giveUp()
        case let .ready(perform):
            // Ended first, so it can be done only once
            end()
            perform()
        }
    }

    private func giveUp() {
        if case .openMapKit = purpose { NSSound.beep() }
        invalidate()
    }

    // MARK: Changes of the original input

    private func observe() {
        applicationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let application = notification.userInfo?[
                    NSWorkspace.applicationUserInfoKey
                  ] as? NSRunningApplication,
                  application.processIdentifier != self.applicationProcess,
                  application.bundleIdentifier != GoogleMapsPanel.bundleIdentifier
            else { return }
            self.invalidate()
        }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            let point = NSEvent.mouseLocation
            DispatchQueue.main.async { self?.clicked(at: point) }
        }
    }

    /// The panel's own clicks come here too, and are told by the window
    private func clicked(at point: NSPoint) {
        guard !hasEnded, purpose == nil,
              Self.windowOwner(at: point) == applicationProcess else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.clickSettleTime) {
            [weak self] in
            guard let self, !self.hasEnded, self.purpose == nil,
                  !self.actions.isUnchanged(self) else { return }
            self.invalidate()
        }
    }

    private static func windowOwner(at point: NSPoint) -> pid_t? {
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        guard number > 0 else { return nil }
        let windows = CGWindowListCopyWindowInfo(
            .optionIncludingWindow,
            CGWindowID(number)
        ) as? [[String: Any]]
        return (windows?.first?[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
    }

    // MARK: End

    private func end(failedURL: String? = nil) {
        guard !hasEnded else { return }
        hasEnded = true
        purpose = nil
        returnTimer?.invalidate()
        returnTimer = nil
        if let applicationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(applicationObserver)
            self.applicationObserver = nil
        }
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        process?.close()
        process = nil
        actions.ended(self, failedURL)
    }
}
