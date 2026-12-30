@preconcurrency import AppKit
@preconcurrency import ApplicationServices
import Carbon
import MyIMECore
import os

/// Runs on the main thread only
final class PasswordInputSourceRecoveryController: NSObject {
    enum Status: Equatable {
        case notAsked
        case declined
        case accessibilityPermissionRequired
        /// Agreed to and permitted, but not watching
        case stopped
        case monitoring

        var description: String {
            switch self {
            case .notAsked:
                return "未確認"
            case .declined:
                return "拒否"
            case .accessibilityPermissionRequired:
                return "「\(SelectionBracketClipboardRoute.accessibilitySettingName)」の許可が必要"
            case .stopped:
                return "停止中"
            case .monitoring:
                return "監視中"
            }
        }
    }

    static let shared = PasswordInputSourceRecoveryController()

    private static let logger = Logger(
        subsystem: "io.github.sendarionn.inputmethod.myime",
        category: "PasswordInputSourceRecovery"
    )
    /// Reads repeated while the focus cannot be read or acted on yet: from
    /// 0.1 seconds apart to 3, about 24 seconds in all
    private static let maximumRetryCount = 12
    private static let maximumRetryDelay: TimeInterval = 3
    /// Time a read already under way has to arrive before its switch expires
    private static let readAllowance: TimeInterval = 1

    private let settings = InputFeatureSettings()
    private var state = PasswordInputSourceRecoveryState(
        myIMInputSourceIdentifier: InputSourceRegistrationManager.myIMIdentifier,
        currentInputSourceIdentifier: nil,
        currentApplicationIdentifier: nil
    )
    private var observesInputSource = false
    private var applicationObserver: NSObjectProtocol?
    private var started = false
    /// Every Accessibility call to other applications happens on its thread
    private lazy var focusMonitor = AccessibilityFocusMonitor { report in
        PasswordInputSourceRecoveryController.shared.focusDidChange(report)
    }
    /// Results of an older generation describe an earlier application or
    /// state and are ignored
    private var focusGeneration: UInt = 0
    private var observedProcessIdentifier: pid_t?
    private var retry: DispatchWorkItem?
    private var retryCount = 0
    private var expiration: DispatchWorkItem?
    private var loggedStatus: Status?
    private var loggedPhase = PasswordInputSourceRecoveryState.Phase.idle

    private override init() {
        super.init()
    }

    /// Watching other applications takes both the user's consent and the
    /// permission of macOS; the permission alone, given for another
    /// feature, is not the consent
    var status: Status {
        switch settings.passwordInputSourceRecoveryConsent {
        case nil:
            return .notAsked
        case false?:
            return .declined
        case true?:
            guard AXIsProcessTrusted() else {
                return .accessibilityPermissionRequired
            }
            return isMonitoring ? .monitoring : .stopped
        }
    }

    /// The focus is watched only during a temporary switch, so it does not
    /// count here
    private var isMonitoring: Bool {
        observesInputSource && applicationObserver != nil
    }

    /// Taken back, it stops the monitoring at once and leaves the
    /// permission of macOS, which other features share, as it is
    func setConsent(_ consent: Bool) {
        settings.passwordInputSourceRecoveryConsent = consent
        refreshConfiguration(promptForAuthorization: consent)
    }

    func start() {
        guard !started else { return }
        started = true
        refreshConfiguration(promptForAuthorization: false)
    }

    /// Called whenever input begins too, so a permission given in System
    /// Settings counts from then on; what is being waited for is kept
    func refreshConfiguration(promptForAuthorization: Bool = false) {
        guard settings.passwordInputSourceRecoveryConsent == true else {
            stopMonitoring()
            logStatusIfChanged(status)
            return
        }
        let trusted: Bool
        if promptForAuthorization {
            trusted = AXIsProcessTrustedWithOptions([
                kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:
                    true
            ] as CFDictionary)
        } else {
            trusted = AXIsProcessTrusted()
        }
        guard trusted else {
            stopMonitoring()
            logStatusIfChanged(.accessibilityPermissionRequired)
            return
        }
        if isMonitoring {
            synchronizeApplication()
            synchronizeInputSource()
            stateDidChange(reason: "refresh")
        } else {
            startMonitoring()
        }
        logStatusIfChanged(status)
    }

    func requestAccessibilityAuthorization() {
        refreshConfiguration(promptForAuthorization: true)
    }

    private func startMonitoring() {
        stopMonitoring()
        // myim is almost never the active application, and AppKit holds back
        // distributed notifications from inactive ones unless told not to
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(inputSourceDidChange),
            name: Notification.Name(
                kTISNotifySelectedKeyboardInputSourceChanged as String
            ),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        observesInputSource = true
        applicationObserver = NSWorkspace.shared.notificationCenter
            .addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.frontmostApplicationDidChange()
            }
        state = PasswordInputSourceRecoveryState(
            myIMInputSourceIdentifier:
                InputSourceRegistrationManager.myIMIdentifier,
            currentInputSourceIdentifier:
                InputSourceRegistrationManager.selectedSourceIdentifier(),
            currentApplicationIdentifier: frontmostApplicationIdentifier
        )
    }

    private func stopMonitoring() {
        if observesInputSource {
            DistributedNotificationCenter.default().removeObserver(self)
            observesInputSource = false
        }
        if let applicationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(
                applicationObserver
            )
            self.applicationObserver = nil
        }
        state.reset()
        stateDidChange(reason: "monitoring stopped")
    }

    /// Checked at every step, so a permission taken away in System Settings
    /// while monitoring stops it
    private func stopIfNotPermitted() -> Bool {
        let status = status
        guard status != .monitoring else { return false }
        stopMonitoring()
        logStatusIfChanged(status)
        return true
    }

    private func logStatusIfChanged(_ status: Status) {
        guard loggedStatus != status else { return }
        loggedStatus = status
        Self.logger.notice(
            "status changed value=\(status.description, privacy: .public)"
        )
    }

    // MARK: Events

    private func frontmostApplicationDidChange() {
        guard !stopIfNotPermitted() else { return }
        synchronizeApplication()
        stateDidChange(reason: "application changed")
    }

    @objc
    private func inputSourceDidChange() {
        guard !stopIfNotPermitted() else { return }
        synchronizeApplication()
        synchronizeInputSource(notified: true)
        stateDidChange(reason: "input source changed")
    }

    private func focusDidChange(_ report: AccessibilityFocusMonitor.Report) {
        guard report.generation == focusGeneration,
              !stopIfNotPermitted() else { return }
        let kind = String(describing: report.kind)
        Self.logger.debug(
            "focus read kind=\(kind, privacy: .public) observing=\(report.isObserving, privacy: .public)"
        )
        // Changes whose notifications are still to come
        synchronizeApplication()
        synchronizeInputSource()
        guard let observedProcessIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier
                == observedProcessIdentifier else {
            stateDidChange(reason: "application changed")
            return
        }
        let secureInputEnabled = SecureInputDetector.isEnabled
        if state.phase == .recovering {
            if report.kind == .ordinaryText, !secureInputEnabled {
                recoverMyIM()
                stateDidChange(reason: "recovery")
                scheduleRetryIfNeeded(after: report)
                return
            }
            state.resumeAwaitingFocus()
        }
        let request = state.focusChanged(
            to: report.kind,
            applicationIdentifier: frontmostApplicationIdentifier,
            secureInputEnabled: secureInputEnabled,
            now: report.observedAt
        )
        stateDidChange(reason: "focus \(kind)")
        if request != nil {
            // The focus is read once more just before acting on it
            focusMonitor.refresh(generation: focusGeneration)
        } else {
            scheduleRetryIfNeeded(after: report)
        }
    }

    // MARK: Actual state

    private var frontmostApplicationIdentifier: String? {
        NSWorkspace.shared.frontmostApplication.map {
            $0.bundleIdentifier ?? "pid.\($0.processIdentifier)"
        }
    }

    private func synchronizeApplication() {
        state.applicationChanged(
            to: frontmostApplicationIdentifier,
            now: ProcessInfo.processInfo.systemUptime
        )
    }

    private func synchronizeInputSource(notified: Bool = false) {
        let source = InputSourceRegistrationManager.currentSource
        guard notified
                || source?.identifier != state.currentInputSourceIdentifier
        else { return }
        let identifier = source?.identifier ?? "unavailable"
        let isASCII = source?.isASCIICapableKeyboardLayout ?? false
        Self.logger.debug(
            "input source changed identifier=\(identifier, privacy: .public) ascii=\(isASCII, privacy: .public)"
        )
        state.inputSourceChanged(
            to: source?.identifier,
            isTemporaryASCIIKeyboard: isASCII,
            applicationIdentifier: frontmostApplicationIdentifier,
            secureInputEnabled: SecureInputDetector.isEnabled,
            now: ProcessInfo.processInfo.systemUptime
        )
    }

    // MARK: Watching the focus

    private func stateDidChange(reason: String) {
        updateFocusObservation()
        scheduleExpiration()
        let phase = state.phase
        guard phase != loggedPhase else { return }
        loggedPhase = phase
        Self.logger.notice(
            "phase changed value=\(phase.rawValue, privacy: .public) reason=\(reason, privacy: .public)"
        )
    }

    /// Accessibility messages run on the main thread of the application they
    /// are sent to, so its focus is watched only while a temporary switch
    /// waits for it, not throughout ordinary typing
    private func updateFocusObservation() {
        guard state.isAwaitingFocus || state.phase == .recovering,
              let application = NSWorkspace.shared.frontmostApplication,
              application.bundleIdentifier
                != "io.github.sendarionn.inputmethod.myime" else {
            stopObservingFocus()
            return
        }
        guard observedProcessIdentifier != application.processIdentifier else {
            return
        }
        state.resumeAwaitingFocus()
        cancelRetry()
        focusGeneration &+= 1
        observedProcessIdentifier = application.processIdentifier
        focusMonitor.observe(
            processIdentifier: application.processIdentifier,
            generation: focusGeneration
        )
    }

    private func stopObservingFocus() {
        state.resumeAwaitingFocus()
        cancelRetry()
        guard observedProcessIdentifier != nil else { return }
        observedProcessIdentifier = nil
        focusGeneration &+= 1
        focusMonitor.stop(generation: focusGeneration)
    }

    /// Reads the focus again while the switch still waits and no
    /// notification can be counted on to tell when it is settled
    private func scheduleRetryIfNeeded(
        after report: AccessibilityFocusMonitor.Report
    ) {
        guard observedProcessIdentifier != nil, state.isAwaitingFocus else {
            return
        }
        // An ordinary field still waiting is held back by secure input or by
        // a selection that was not applied
        guard !report.isObserving
                || report.kind == .unavailable
                || report.kind == .ordinaryText
                || state.phase == .unconfirmed else {
            cancelRetry()
            return
        }
        guard retry == nil else { return }
        guard retryCount < Self.maximumRetryCount else {
            Self.logger.notice("focus not read again: retry limit reached")
            return
        }
        let delay = min(
            0.1 * pow(2, Double(retryCount)),
            Self.maximumRetryDelay
        )
        retryCount += 1
        let generation = focusGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, generation == self.focusGeneration else { return }
            self.retry = nil
            guard !self.stopIfNotPermitted() else { return }
            self.focusMonitor.refresh(generation: generation)
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelRetry() {
        retry?.cancel()
        retry = nil
        retryCount = 0
    }

    private func scheduleExpiration() {
        expiration?.cancel()
        expiration = nil
        guard let time = state.expiration else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.state.expire(
                now: ProcessInfo.processInfo.systemUptime - Self.readAllowance
            )
            self.stateDidChange(reason: "expired")
        }
        expiration = work
        // Slightly late, so that the time is over when it is checked
        let delay = max(0, time - ProcessInfo.processInfo.systemUptime)
            + Self.readAllowance + 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: Recovery

    /// Only right after the focus, the application, the input source, secure
    /// input and the permissions were checked together
    private func recoverMyIM() {
        do {
            try InputSourceRegistrationManager.selectMyIM()
        } catch {
            Self.logger.error(
                "recovery failed error=\(error.localizedDescription, privacy: .public)"
            )
        }
        // Settles the switch when myim is selected
        synchronizeInputSource()
        if InputSourceRegistrationManager.isSelected {
            Self.logger.notice("recovered myim after secure field")
        } else {
            Self.logger.error("recovery selection was not applied")
            state.resumeAwaitingFocus()
        }
    }
}
